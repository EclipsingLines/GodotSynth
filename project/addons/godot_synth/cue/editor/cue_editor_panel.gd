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
## A tab was closed, or the panel is shutting down (sent for every tab).
signal entry_closed(entry: Entry)
## The tabs or what they show may have changed.
signal refreshed

const CodeEditorScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")
const DocumentScript = preload("res://addons/godot_synth/cue/editor/cue_document.gd")
# Not preload: the dialog names this script, which would be a cycle.
const MIDI_IMPORT := "res://addons/godot_synth/cue/editor/cue_midi_import_dialog.gd"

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
	## Offers that were restored into this tab. Their files stay until the text
	## is saved or discarded.
	var drafts: Array[Dictionary] = []


## Where shutdown() keeps unsaved text for the next session. user:// is shared by
## copies of a project (it goes by the project's name), so the folder's name has
## the project's path in it.
var recovery_dir: String = new_recovery_dir()
var entries: Array[Entry] = []
var tabs: TabBar
var bar: HBoxContainer
var bar_label: Label
var recovery_bar: HBoxContainer
var close_dialog: ConfirmationDialog
var file_dialog: FileDialog
var midi_import: Node

var _bar_buttons: Dictionary = {}
var _stack: VBoxContainer
var _split: SplitContainer
var _beside: SplitContainer
var _placeholder: Label
var _alternates: Array[Button] = []
var _save_button: Button
var _find_button: Button
var _recovery_label: Label
var _offers: Array[Dictionary] = []
var _closing: Entry
var _style: Dictionary = {}
var _catalog_hash: int = EditorCheckScript.catalog_hash()


static func new_recovery_dir() -> String:
	return "user://cue_editor_recovery/" + ProjectSettings.globalize_path("res://").md5_text()


func _init() -> void:
	custom_minimum_size.y = 320.0
	var top := HFlowContainer.new()   # wraps in a narrow dock
	add_child(top)
	_make_button(top, "New", _ask_new_file)
	_make_button(top, "Open", _ask_open_file)
	_make_button(top, "Import MIDI...", _ask_import_midi)
	_save_button = _make_button(top, "Save", func() -> void: save_current())
	_find_button = _make_button(top, "Find", _open_find)
	tabs = TabBar.new()
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.custom_minimum_size.x = 120.0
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
	if what == NOTIFICATION_RESIZED:
		_fit_split()
	if what == NOTIFICATION_APPLICATION_FOCUS_IN \
			or (what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree()):
		check_disk()


func _fit_split() -> void:
	if _split != null and size.x > 0.0:
		_split.vertical = size.x < 640.0 * get_theme_default_base_scale()


# Text and the view beside it: one above the other where there is no room for both side by side.
func _fit_beside() -> void:
	if _beside.size.x > 0.0:
		_beside.vertical = _beside.size.x < 640.0 * get_theme_default_base_scale()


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
		var doc := DocumentScript.new(path)
		var error := doc.write(EXAMPLE)
		if error != OK:
			push_warning("Cue editor: cannot create %s: %s" % [path, error_string(error)])
			return false
		file_saved.emit(path)
	return open_file(path)


func save_current() -> Error:
	var entry := current_entry()
	return OK if entry == null else save_entry(entry)


## Saves every changed file, as when a scene is saved. Returns the paths that
## could not be written. A deleted file is not brought back by this: that takes
## Ctrl+S in the dock or a button.
func save_all() -> PackedStringArray:
	var failed := PackedStringArray()
	for entry: Entry in entries:
		if entry.editor.is_modified():
			check_disk_entry(entry)
			if entry.missing and entry.editor.is_modified():
				failed.append(entry.doc.path)
				continue
		if save_entry(entry) != OK:
			failed.append(entry.doc.path)
	_refresh()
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
		if entry.doc.lossy:
			entry.error = "Not saved: the file on disk is not plain UTF-8 text, so it is not written over. " \
					+ "Copy your text into another file, or repair the file and save again."
		_refresh()
		return ERR_FILE_CANT_WRITE
	var text := entry.editor.get_text()
	var error := entry.doc.write(text)
	if error != OK:
		entry.error = "Not saved: " + error_string(error)
		if entry.doc.kept_copy != "":
			# The old file is gone too; say where the text is.
			entry.error = "Not saved. The file is gone; a copy of your text is in " \
					+ ProjectSettings.globalize_path(entry.doc.kept_copy)
			entry.missing = true
		push_warning("Cue editor: %s: %s" % [path, entry.error])
		_refresh()
		return error
	entry.missing = false
	entry.editor.set_saved_text(text)
	_apply_read_only(entry)
	_settle_drafts(entry, text)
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


## Checks the open texts again when the project catalog was changed.
func refresh_catalog() -> void:
	var current := EditorCheckScript.catalog_hash()
	if current == _catalog_hash:
		return
	_catalog_hash = current
	for entry: Entry in entries:
		entry.editor.reload_catalog()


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
		# The read-only attribute can change without the content.
		if state == DocumentScript.DiskState.SAME:
			_apply_read_only(entry)
			if not entry.read_only and entry.error.begins_with("Not saved: the file is read-only"):
				entry.error = ""
		return
	var fresh := DocumentScript.new(entry.doc.path)
	if not fresh.read():
		entry.conflict = true   # there, but not seen: not to be written over
		return
	var text := fresh.get_text()
	# The same text as before or as typed (other line endings, for example).
	# Not for a lossy version under unsaved text, which only looks the same.
	var same := text == entry.doc.get_text() or text == entry.editor.get_text()
	if same and not (fresh.lossy and entry.editor.is_modified()):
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
		_release_drafts(entry)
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


## Puts a control beside the text: right of it in a wide panel, below it in a narrow one.
func set_side(side: Control) -> void:
	_split = SplitContainer.new()
	_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var text: Control = _beside if _beside != null else _stack
	var at := text.get_index()
	remove_child(text)
	add_child(_split)
	move_child(_split, at)
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.size_flags_stretch_ratio = 2.0
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split.add_child(text)
	_split.add_child(side)
	_fit_split()


## Adds a toolbar toggle that shows `view` next to the text, which stays usable.
func set_beside(text: String, view: Control) -> Button:
	_beside = SplitContainer.new()
	var parent := _stack.get_parent()
	var at := _stack.get_index()
	_beside.size_flags_horizontal = _stack.size_flags_horizontal
	_beside.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_beside.size_flags_stretch_ratio = _stack.size_flags_stretch_ratio
	parent.remove_child(_stack)
	parent.add_child(_beside)
	parent.move_child(_beside, at)
	_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stack.size_flags_stretch_ratio = 1.0
	view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	view.visible = false
	_beside.add_child(_stack)
	_beside.add_child(view)
	_beside.resized.connect(_fit_beside)
	var button := _add_toggle(text)
	button.toggled.connect(func(on: bool) -> void:
		if on:
			_release_others(button)
		view.visible = on)
	return button


## Adds a toolbar toggle that shows `view` above the text, which stays usable.
func set_strip(text: String, view: Control) -> Button:
	var button := Button.new()
	button.text = text
	button.toggle_mode = true
	tabs.get_parent().add_child(button)
	tabs.get_parent().move_child(button, tabs.get_index())
	view.visible = false
	add_child(view)
	var text_area: Control = _split if _split != null else (_beside if _beside != null else _stack)
	move_child(view, text_area.get_index())
	button.toggled.connect(func(on: bool) -> void: view.visible = on)
	return button


## Adds a toolbar toggle that shows `view` in place of the text and what is beside it.
func set_alternate(text: String, view: Control) -> Button:
	var button := _add_toggle(text)
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	view.visible = false
	add_child(view)
	button.toggled.connect(func(on: bool) -> void:
		# One view at a time.
		if on:
			_release_others(button)
		var usual: Control = _split if _split != null else (_beside if _beside != null else _stack)
		usual.visible = not on
		view.visible = on)
	return button


func _add_toggle(text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.toggle_mode = true
	tabs.get_parent().add_child(button)
	tabs.get_parent().move_child(button, tabs.get_index())
	_alternates.append(button)
	return button


func _release_others(button: Button) -> void:
	for other: Button in _alternates:
		if other != button:
			other.button_pressed = false


## Closes a tab and drops whatever was not saved.
func close(entry: Entry) -> void:
	var index := entries.find(entry)
	if index < 0:
		return
	_release_drafts(entry)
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
	entry_closed.emit(entry)
	_refresh()


## Stops all checks and keeps unsaved text in recovery_dir. Call it before the
## panel is freed for good.
func shutdown() -> void:
	for entry: Entry in entries:
		if entry.editor.is_modified():
			var text := entry.editor.get_text()
			var kept := _keep_for_later(entry.doc.path, text, entry.doc.bytes)
			if kept != "":
				_settle_drafts(entry, text, kept)
		entry.editor.shutdown()
		entry_closed.emit(entry)


## Colours, icons and font for the editors: {colors, error_icon, warning_icon,
## font, font_size, background}. Every key is optional.
func apply_style(style: Dictionary) -> void:
	_style = style
	for entry: Entry in entries:
		_style_editor(entry.editor)


## Reads the text that an earlier session left unsaved, newest first.
func load_offers() -> void:
	_offers.clear()
	if DirAccess.dir_exists_absolute(recovery_dir):
		for name: String in DirAccess.get_files_at(recovery_dir):
			if name.get_extension() != "json":
				continue
			var file := recovery_dir.path_join(name)
			var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
			if not (data is Dictionary and data.get("path") is String and data.get("text") is String
					and data.get("base") is String and data.get("time") is float):
				continue
			var text := _from_base64(data["text"]).get_string_from_utf8()
			var doc := DocumentScript.new(data["path"])
			if doc.read() and doc.get_text() == text:
				DirAccess.remove_absolute(file)   # saved after all
				continue
			_offers.append({"file": file, "path": data["path"], "text": text,
					"base": _from_base64(data["base"]), "time": data["time"]})
	_sort_offers()
	_refresh()
	if not _offers.is_empty():
		var paths := PackedStringArray()
		for offer: Dictionary in _offers:
			if not offer["path"] in paths:
				paths.append(offer["path"])
		print("Cue editor: text that was not saved last time is waiting in the Cue dock: ", ", ".join(paths))


## Puts the offered text into the file's tab as an unsaved edit. The offer's file
## stays until that text is saved or discarded.
func restore_offer() -> void:
	if _offers.is_empty():
		return
	var offer: Dictionary = _offers.pop_front()
	var path: String = offer["path"]
	if find_entry(path) == null and not (FileAccess.file_exists(path) and open_file(path)):
		var doc := DocumentScript.new(path)   # the file is gone
		doc.set_bytes(offer["base"])
		_add_entry(doc)
		current_entry().missing = true
	var entry := find_entry(path)
	tabs.current_tab = entries.find(entry)
	# An offer restored here before is not in the text any more.
	_release_drafts(entry)
	offer["before"] = entry.editor.get_text()
	offer["undone"] = false
	entry.editor.replace_text(offer["text"])
	# The version the text was based on: a newer one on disk is a conflict.
	entry.doc.set_bytes(offer["base"])
	check_disk_entry(entry)
	_apply_read_only(entry)
	if entry.editor.is_modified() or entry.missing:
		entry.drafts.append(offer)
	else:
		DirAccess.remove_absolute(offer["file"])   # the file has this text
	_refresh()


func discard_offer() -> void:
	if _offers.is_empty():
		return
	DirAccess.remove_absolute(_offers[0]["file"])
	_offers.remove_at(0)
	_refresh()


# Returns the recovery file, or "" when it could not be written.
func _keep_for_later(path: String, text: String, base: PackedByteArray) -> String:
	# Named after the text too, so an offer that was not answered is not lost.
	var file := recovery_dir.path_join("%s-%s.json" % [path.md5_text(), text.md5_text()])
	# Base64, because JSON.parse_string() rejects some escapes of JSON.stringify().
	var data := JSON.stringify({"path": path, "time": Time.get_unix_time_from_system(),
			"text": _to_base64(text.to_utf8_buffer()), "base": _to_base64(base)})
	var doc := DocumentScript.new(file)
	if doc.write(data) != OK:
		push_warning(("Cue editor: could not keep the unsaved text of %s %s" % [path, doc.kept_copy]).strip_edges())
		return ""
	return file


# The text of the tab was saved, discarded or kept for later: its restored offers
# are done with, unless the user went back to what was there before.
func _settle_drafts(entry: Entry, text: String, keep_file: String = "") -> void:
	for offer: Dictionary in entry.drafts.duplicate():
		if text != offer["before"] and not offer.get("undone", false):
			if offer["file"] != keep_file:
				DirAccess.remove_absolute(offer["file"])
			entry.drafts.erase(offer)
	_release_drafts(entry)


# Offers again what was restored but neither saved nor discarded.
func _release_drafts(entry: Entry) -> void:
	if entry.drafts.is_empty():
		return
	_offers.append_array(entry.drafts)
	entry.drafts.clear()
	_sort_offers()


func _sort_offers() -> void:
	_offers.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["time"] > b["time"])


# Marshalls reports an error for an empty array.
static func _to_base64(bytes: PackedByteArray) -> String:
	return "" if bytes.is_empty() else Marshalls.raw_to_base64(bytes)


static func _from_base64(text: String) -> PackedByteArray:
	return PackedByteArray() if text.is_empty() else Marshalls.base64_to_raw(text)


# "2026-01-31 18:05", in local time.
static func _local_time(unix_time: float) -> String:
	var bias: int = Time.get_time_zone_from_system()["bias"]
	return Time.get_datetime_string_from_unix_time(int(unix_time) + bias * 60, true).left(16)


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
	entry.editor.text_changed.connect(_on_entry_text_changed.bind(entry))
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
			message = current.error if current.error != "" \
					else "%s was moved or deleted. The text is still here." % current.doc.path
			buttons = ["recreate"]
		elif current.error != "":
			message = current.error
		elif current.doc.lossy:
			message = "This file is not plain UTF-8 text (or has a lone carriage return), so it is read-only here."
		elif current.read_only:
			message = "This file is read-only."
	bar.visible = message != ""
	bar_label.text = message
	for key: String in _bar_buttons:
		(_bar_buttons[key] as Button).visible = key in buttons

	recovery_bar.visible = not _offers.is_empty()
	if not _offers.is_empty():
		var offer: Dictionary = _offers[0]
		_recovery_label.text = "Not saved last time (%s): %s" % [_local_time(offer["time"]), offer["path"]]
		if _offers.size() > 1:
			_recovery_label.text += "  (1 of %d)" % _offers.size()
		_recovery_label.tooltip_text = _recovery_label.text
	refreshed.emit()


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


# A restore that was undone does not count as used, whatever is saved later.
func _on_entry_text_changed(entry: Entry) -> void:
	for offer: Dictionary in entry.drafts:
		var text := entry.editor.get_text()
		if text == offer["before"]:
			offer["undone"] = true
		elif text == offer["text"]:
			offer["undone"] = false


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
		_settle_drafts(_closing, _closing.editor.get_text())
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


func _ask_import_midi() -> void:
	if midi_import == null:
		midi_import = load(MIDI_IMPORT).new()
		midi_import.panel = self
		add_child(midi_import)
	midi_import.ask()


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
	label.mouse_filter = Control.MOUSE_FILTER_PASS   # for the tooltip
	parent.add_child(label)
	return label
