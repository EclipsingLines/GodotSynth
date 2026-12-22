@tool
extends VBoxContainer
## Several cue files in tabs, each with its own cue_code_editor.gd, so that
## unsaved text and the undo history survive switching. It keeps track of what
## happens to the files: changed, moved or deleted by someone else, read-only.
## Nothing here needs the Godot editor; synth_plugin.gd connects it to that.
##
## A file is only written when its text was changed, and never over a version
## on disk that the panel has not seen.

## The panel wrote this file (saved or created it).
signal file_saved(path: String)

const CodeEditorScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const DocumentScript = preload("res://addons/godot_synth/cue/editor/cue_document.gd")

const EXAMPLE: String = """// A new cue. One cycle is one bar.
tempo 100

state main:
  s("kick ~ snare ~")
  n("0 2 4 2").scale("D:minor").s("bass")
"""


class Entry:
	var doc: DocumentScript
	var editor: CodeEditorScript
	var conflict: bool = false
	var missing: bool = false
	var read_only: bool = false
	var error: String = ""


## Where shutdown() keeps unsaved text for the next session.
var recovery_dir: String = "user://cue_editor_recovery"
var entries: Array[Entry] = []
var tabs: TabBar
var bar: HBoxContainer
var bar_label: Label
var recovery_bar: HBoxContainer
var close_dialog: ConfirmationDialog
var file_dialog: FileDialog

var _bar_buttons: Dictionary = {}
var _stack: VBoxContainer
var _placeholder: Label
var _save_button: Button
var _find_button: Button
var _recovery_label: Label
var _offers: Array[Dictionary] = []
var _closing: Entry
var _style: Dictionary = {}


func _init() -> void:
	custom_minimum_size.y = 320.0
	var top := HBoxContainer.new()
	add_child(top)
	_make_button(top, "New", _ask_new_file)
	_make_button(top, "Open", _ask_open_file)
	_save_button = _make_button(top, "Save", func() -> void: save_current())
	_find_button = _make_button(top, "Find", _open_find)
	tabs = TabBar.new()
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.tab_close_display_policy = TabBar.CLOSE_BUTTON_SHOW_ACTIVE_ONLY
	tabs.tab_changed.connect(_on_tab_changed)
	tabs.tab_close_pressed.connect(request_close)
	top.add_child(tabs)

	bar = HBoxContainer.new()
	add_child(bar)
	bar_label = _make_bar_label(bar)
	_bar_buttons["reload"] = _make_button(bar, "Reload from disk", func() -> void: reload(current_entry()))
	_bar_buttons["keep"] = _make_button(bar, "Keep my text", func() -> void: keep_mine(current_entry()))
	_bar_buttons["recreate"] = _make_button(bar, "Save it again", func() -> void: save_entry(current_entry(), true))

	recovery_bar = HBoxContainer.new()
	add_child(recovery_bar)
	_recovery_label = _make_bar_label(recovery_bar)
	_make_button(recovery_bar, "Restore", restore_offer)
	_make_button(recovery_bar, "Discard", discard_offer)

	_stack = VBoxContainer.new()
	_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_stack)

	_placeholder = Label.new()
	_placeholder.text = "Open a .cue file from the FileSystem dock, or make a new one."
	_placeholder.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_placeholder.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_placeholder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_stack.add_child(_placeholder)
	_refresh()


func _ready() -> void:
	load_offers()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN \
			or (what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree()):
		check_disk()


func current_entry() -> Entry:
	var index := tabs.current_tab
	return entries[index] if index >= 0 and index < entries.size() else null


func find_entry(path: String) -> Entry:
	for entry: Entry in entries:
		if entry.doc.path == path:
			return entry
	return null


## Opens a file in a tab, or shows the tab it already has.
func open_file(path: String) -> bool:
	var entry := find_entry(path)
	if entry != null:
		tabs.current_tab = entries.find(entry)
		check_disk_entry(entry)
		_refresh()
		return true
	var doc := DocumentScript.new(path)
	if not doc.read():
		push_warning("Cue editor: cannot read " + path)
		return false
	_add_entry(doc)
	return true


## Creates a small working cue and opens it. A file that exists is only opened.
func new_file(path: String) -> bool:
	if path.get_extension().to_lower() != "cue":
		path += ".cue"
	if not FileAccess.file_exists(path):
		var error := DocumentScript.new(path).write(EXAMPLE)
		if error != OK:
			push_warning("Cue editor: cannot create %s: %s" % [path, error_string(error)])
			return false
		file_saved.emit(path)
	return open_file(path)


func save_current() -> Error:
	var entry := current_entry()
	return OK if entry == null else save_entry(entry)


## Saves every changed file. Returns the paths that could not be written.
func save_all() -> PackedStringArray:
	var failed := PackedStringArray()
	for entry: Entry in entries:
		if save_entry(entry) != OK:
			failed.append(entry.doc.path)
	return failed


## Writes the entry's text if it was changed. With `force` also an unchanged
## one, to bring back a deleted file.
func save_entry(entry: Entry, force: bool = false) -> Error:
	if entry == null or (not force and not entry.editor.is_modified()):
		return OK
	entry.error = ""
	check_disk_entry(entry)
	if not force and not entry.editor.is_modified():
		_refresh()
		return OK
	if entry.conflict:
		_refresh()
		return ERR_BUSY
	var path := entry.doc.path
	if entry.doc.lossy or entry.doc.is_read_only():
		entry.read_only = true
		entry.error = "Not saved: the file is read-only."
		_refresh()
		return ERR_FILE_CANT_WRITE
	var text := entry.editor.get_text()
	var error := entry.doc.write(text)
	if error != OK:
		entry.error = "Not saved: " + error_string(error)
		_refresh()
		return error
	entry.missing = false
	entry.editor.set_saved_text(text)
	_update_resource(path)
	file_saved.emit(path)
	_refresh()
	return OK


func unsaved_paths() -> PackedStringArray:
	var out := PackedStringArray()
	for entry: Entry in entries:
		if entry.editor.is_modified():
			out.append(entry.doc.path)
	return out


## Looks for files that were changed or deleted by someone else.
func check_disk() -> void:
	for entry: Entry in entries:
		check_disk_entry(entry)
	_refresh()


func check_disk_entry(entry: Entry) -> void:
	var state := entry.doc.disk_state()
	entry.missing = state == DocumentScript.DiskState.MISSING
	if state != DocumentScript.DiskState.CHANGED:
		entry.conflict = false
		return
	var fresh := DocumentScript.new(entry.doc.path)
	if not fresh.read():
		return
	var text := fresh.get_text()
	# The same text as before or as typed (other line endings, for example).
	if text == entry.doc.get_text() or text == entry.editor.get_text():
		_adopt(entry, fresh)
	elif not entry.editor.is_modified():
		entry.editor.replace_text(text)
		_adopt(entry, fresh)
	else:
		entry.conflict = true


## Takes the text on disk. Undo brings the replaced text back.
func reload(entry: Entry) -> void:
	if entry == null:
		return
	var fresh := DocumentScript.new(entry.doc.path)
	if fresh.read():
		entry.editor.replace_text(fresh.get_text())
		_adopt(entry, fresh)
	_refresh()


## Keeps the typed text; the next save writes it over the version on disk.
func keep_mine(entry: Entry) -> void:
	if entry == null:
		return
	var fresh := DocumentScript.new(entry.doc.path)
	if fresh.read():
		_adopt(entry, fresh)
	_refresh()


## A file was renamed or moved; its tab follows.
func move_file(old_path: String, new_path: String) -> void:
	var entry := find_entry(old_path)
	if entry == null:
		return
	var other := find_entry(new_path)
	if other != null and other != entry and not other.editor.is_modified():
		close(other)
	entry.doc.path = new_path
	check_disk_entry(entry)
	_refresh()


func move_folder(old_folder: String, new_folder: String) -> void:
	var from := old_folder.trim_suffix("/") + "/"
	var to := new_folder.trim_suffix("/") + "/"
	for entry: Entry in entries.duplicate():
		if entry.doc.path.begins_with(from):
			move_file(entry.doc.path, to + entry.doc.path.substr(from.length()))


## Closes a tab, asking first when its text is not saved.
func request_close(index: int) -> void:
	if index < 0 or index >= entries.size():
		return
	var entry := entries[index]
	if not entry.editor.is_modified():
		close(entry)
		return
	_closing = entry
	if close_dialog == null:
		close_dialog = ConfirmationDialog.new()
		close_dialog.ok_button_text = "Save"
		close_dialog.add_button("Discard", true, "discard")
		close_dialog.confirmed.connect(_on_close_save)
		close_dialog.custom_action.connect(_on_close_action)
		add_child(close_dialog)
	close_dialog.dialog_text = "Save the changes in %s?" % entry.doc.path
	if is_inside_tree():
		close_dialog.popup_centered()


## Closes a tab and drops whatever was not saved.
func close(entry: Entry) -> void:
	var index := entries.find(entry)
	if index < 0:
		return
	var current := current_entry()
	entries.remove_at(index)
	entry.editor.shutdown()
	_stack.remove_child(entry.editor)
	entry.editor.queue_free()
	tabs.set_block_signals(true)
	tabs.remove_tab(index)
	if current != entry and current != null:
		tabs.current_tab = entries.find(current)
	tabs.set_block_signals(false)
	_refresh()


## Stops all checks and keeps unsaved text in recovery_dir. Call it before the
## panel is freed for good.
func shutdown() -> void:
	for entry: Entry in entries:
		if entry.editor.is_modified():
			_keep_for_later(entry.doc.path, entry.editor.get_text())
		entry.editor.shutdown()


## Colours, icons and font for the editors: {colors, error_icon, warning_icon,
## font, font_size, background}. Every key is optional.
func apply_style(style: Dictionary) -> void:
	_style = style
	for entry: Entry in entries:
		_style_editor(entry.editor)


## Reads the text that an earlier session left unsaved.
func load_offers() -> void:
	_offers.clear()
	if DirAccess.dir_exists_absolute(recovery_dir):
		for name: String in DirAccess.get_files_at(recovery_dir):
			var file := recovery_dir.path_join(name)
			var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
			if not (data is Dictionary and data.get("path") is String and data.get("text") is String):
				continue
			var doc := DocumentScript.new(data["path"])
			if doc.read() and doc.get_text() == data["text"]:
				DirAccess.remove_absolute(file)   # saved after all
				continue
			_offers.append({"file": file, "path": data["path"], "text": data["text"]})
	_refresh()


## Puts the offered text into the file's tab as an unsaved edit.
func restore_offer() -> void:
	if _offers.is_empty():
		return
	var offer: Dictionary = _offers[0]
	var path: String = offer["path"]
	if find_entry(path) == null and not open_file(path):
		var doc := DocumentScript.new(path)   # the file is gone
		_add_entry(doc)
		current_entry().missing = true
	var entry := find_entry(path)
	tabs.current_tab = entries.find(entry)
	entry.editor.replace_text(offer["text"])
	discard_offer()


func discard_offer() -> void:
	if _offers.is_empty():
		return
	DirAccess.remove_absolute(_offers[0]["file"])
	_offers.remove_at(0)
	_refresh()


func _keep_for_later(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(recovery_dir)
	# Named after the text too, so an offer that was not answered is not lost.
	var file := FileAccess.open(recovery_dir.path_join("%s-%s.json" % [path.md5_text(), text.md5_text()]), FileAccess.WRITE)
	if file == null:
		push_warning("Cue editor: could not keep the unsaved text of " + path)
		return
	file.store_string(JSON.stringify({"path": path, "text": text}))


func _add_entry(doc: DocumentScript) -> void:
	var entry := Entry.new()
	entry.doc = doc
	entry.editor = CodeEditorScript.new()
	entry.editor.size_flags_vertical = Control.SIZE_EXPAND_FILL
	entry.editor.visible = false
	_stack.add_child(entry.editor)
	_style_editor(entry.editor)
	var text := doc.get_text()
	entry.editor.set_text(text)
	# The control must hold the text exactly, or saving it would change the file.
	doc.lossy = doc.lossy or entry.editor.get_text() != text
	entry.editor.modified_changed.connect(func(_modified: bool) -> void: _refresh())
	entry.editor.save_requested.connect(func() -> void: save_entry(entry))
	entries.append(entry)
	_apply_read_only(entry)
	tabs.set_block_signals(true)
	tabs.add_tab(doc.path.get_file())
	tabs.current_tab = entries.size() - 1
	tabs.set_block_signals(false)
	_refresh()


func _adopt(entry: Entry, fresh: DocumentScript) -> void:
	entry.doc = fresh
	entry.conflict = false
	entry.missing = false
	entry.error = ""
	entry.editor.set_saved_text(fresh.get_text())
	_apply_read_only(entry)


func _apply_read_only(entry: Entry) -> void:
	entry.read_only = entry.doc.lossy or entry.doc.is_read_only()
	# A file that turns read-only must not lock away unsaved text.
	entry.editor.set_read_only(entry.read_only and not entry.editor.is_modified())


# A CueFile that is loaded gets the saved text.
func _update_resource(path: String) -> void:
	if not ResourceLoader.has_cached(path):
		return
	var cue := ResourceLoader.load(path) as CueFile
	var file := FileAccess.open(path, FileAccess.READ)
	if cue != null and file != null:
		cue.source = file.get_as_text()
		cue.emit_changed()


func _refresh() -> void:
	var current := current_entry()
	for i: int in entries.size():
		var entry := entries[i]
		var title := entry.doc.path.get_file()
		if entry.editor.is_modified():
			title += " (*)"
		if entry.missing:
			title += " [deleted]"
		elif entry.read_only:
			title += " [read-only]"
		tabs.set_tab_title(i, title)
		tabs.set_tab_tooltip(i, entry.doc.path)
		entry.editor.visible = entry == current
	_placeholder.visible = entries.is_empty()
	_save_button.disabled = current == null
	_find_button.disabled = current == null

	var message := ""
	var buttons: Array = []
	if current != null:
		if current.conflict:
			message = "%s changed on disk, and you have unsaved changes." % current.doc.path.get_file()
			buttons = ["reload", "keep"]
		elif current.missing:
			message = "%s was moved or deleted. The text is still here." % current.doc.path
			buttons = ["recreate"]
		elif current.error != "":
			message = current.error
		elif current.doc.lossy:
			message = "This file is not plain UTF-8 text, so it is read-only here."
		elif current.read_only:
			message = "This file is read-only."
	bar.visible = message != ""
	bar_label.text = message
	for key: String in _bar_buttons:
		(_bar_buttons[key] as Button).visible = key in buttons

	recovery_bar.visible = not _offers.is_empty()
	if not _offers.is_empty():
		_recovery_label.text = "Unsaved text of %s from an earlier session." % _offers[0]["path"]


func _style_editor(editor: CodeEditorScript) -> void:
	editor.set_colors(_style.get("colors", {}))
	if _style.has("error_icon") and _style.has("warning_icon"):
		editor.set_mark_icons(_style["error_icon"], _style["warning_icon"])
	if _style.has("font"):
		editor.code.add_theme_font_override("font", _style["font"])
		editor.messages.add_theme_font_override("font", _style["font"])
	if _style.has("font_size"):
		editor.code.add_theme_font_size_override("font_size", _style["font_size"])
	if _style.has("background"):
		var box := StyleBoxFlat.new()
		box.bg_color = _style["background"]
		box.set_content_margin_all(4.0)
		editor.code.add_theme_stylebox_override("normal", box)
		editor.code.add_theme_stylebox_override("read_only", box)
		editor.code.add_theme_color_override("font_color", _style["colors"]["text"])


func _on_tab_changed(_index: int) -> void:
	var entry := current_entry()
	if entry != null:
		check_disk_entry(entry)
	_refresh()


func _on_close_save() -> void:
	var entry := _closing
	_closing = null
	# The dialog's Save also brings back a deleted file.
	if entry != null and save_entry(entry) == OK:
		close(entry)


func _on_close_action(action: StringName) -> void:
	if action == &"discard" and _closing != null:
		close(_closing)
		_closing = null
		close_dialog.hide()


func _open_find() -> void:
	var entry := current_entry()
	if entry != null:
		entry.editor.open_find()


func _ask_new_file() -> void:
	_ask_file(FileDialog.FILE_MODE_SAVE_FILE, "New cue file")


func _ask_open_file() -> void:
	_ask_file(FileDialog.FILE_MODE_OPEN_FILE, "Open cue file")


func _ask_file(mode: FileDialog.FileMode, title: String) -> void:
	if file_dialog == null:
		file_dialog = FileDialog.new()
		file_dialog.access = FileDialog.ACCESS_RESOURCES
		file_dialog.filters = PackedStringArray(["*.cue ; Cue files"])
		# new_file() never overwrites, so the question would be misleading.
		file_dialog.overwrite_warning_enabled = false
		file_dialog.file_selected.connect(_on_file_selected)
		add_child(file_dialog)
	file_dialog.file_mode = mode
	file_dialog.title = title
	file_dialog.popup_centered_ratio(0.6)


func _on_file_selected(path: String) -> void:
	if file_dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE:
		new_file(path)
	else:
		open_file(path)


static func _make_button(parent: Control, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.pressed.connect(action)
	parent.add_child(button)
	return button


static func _make_bar_label(parent: Control) -> Label:
	var label := Label.new()
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.clip_text = true
	parent.add_child(label)
	return label
