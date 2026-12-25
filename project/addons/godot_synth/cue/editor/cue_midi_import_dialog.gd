@tool
extends Node
## "Import MIDI..." of the cue editor: asks for a .mid, shows its tracks, the grid, the cue and what
## was changed or left out, then asks where to save the cue and opens it. A file with unsaved text
## in the editor is not written over.

const ImportScript = preload("res://addons/godot_synth/cue/cue_midi_import.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")

const LEFT_OUT := "(leave out)"
const BY_KEY := "drums"
const GRIDS: Array[String] = ["auto", "straight", "triplet", "4", "8", "16", "32", "12", "24"]

var panel: PanelScript
var open_dialog: FileDialog
var dialog: ConfirmationDialog
var save_dialog: FileDialog
var grid: OptionButton
var even: CheckBox
## One per part of the file, in its order.
var choices: Array[OptionButton] = []
var preview: TextEdit
var message: Label

var _track_list: GridContainer
var _track_scroll: ScrollContainer
var _path := ""
var _catalog: CueCatalog


func ask() -> void:
	if open_dialog == null:
		open_dialog = FileDialog.new()
		open_dialog.access = FileDialog.ACCESS_FILESYSTEM
		open_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		open_dialog.title = "Import a MIDI file"
		open_dialog.filters = PackedStringArray(["*.mid, *.midi ; MIDI files"])
		open_dialog.file_selected.connect(load_midi)
		add_child(open_dialog)
	open_dialog.popup_centered_ratio(0.6)


## Reads the file and shows the dialog with what it becomes.
func load_midi(path: String) -> void:
	_build()
	_path = path
	_catalog = CatalogScript.load_project()
	for child: Node in _track_list.get_children():
		_track_list.remove_child(child)
		child.queue_free()
	choices.clear()
	grid.select(0)
	even.set_pressed_no_signal(false)
	var result := ImportScript.convert_file(path, {"catalog": _catalog})
	for part: Dictionary in result["parts"]:
		var label := Label.new()
		label.text = "%s (%d notes)" % [part["name"], part["notes"]]
		_track_list.add_child(label)
		var choice := OptionButton.new()
		choice.add_item(LEFT_OUT)
		if not _catalog.has_instrument(BY_KEY):
			choice.add_item(BY_KEY)
		for instrument: String in _catalog.instrument_names():
			choice.add_item(instrument)
		for i in choice.item_count:
			if choice.get_item_text(i) == part["instrument"]:
				choice.select(i)
		choice.item_selected.connect(func(_index: int) -> void: refresh())
		_track_list.add_child(choice)
		choices.append(choice)
	# A few tracks show in full; many scroll, so that the buttons stay on the screen.
	_track_scroll.custom_minimum_size.y = minf(36.0 * choices.size(), 150.0)
	_show(result)
	if dialog.is_inside_tree():
		var screen := DisplayServer.screen_get_usable_rect().size
		if screen.y > 0:
			dialog.max_size = screen
		dialog.popup_centered_ratio(0.7)


## Converts again with what is chosen.
func refresh() -> void:
	var map := {}
	for i in choices.size():
		var chosen := choices[i].get_item_text(choices[i].selected)
		map[i] = "" if chosen == LEFT_OUT else chosen
	_show(ImportScript.convert_file(_path, {"catalog": _catalog, "map": map, "grid": GRIDS[grid.selected],
			"even_velocities": even.button_pressed}))


## Writes the previewed cue and opens it in the editor.
func save_to(path: String) -> void:
	if path.get_extension().to_lower() != "cue":
		path += ".cue"
	var entry := panel.find_entry(path)
	if entry != null and entry.editor.is_modified():
		message.text = "%s has unsaved changes in the editor. Save or close it first, or choose another name." % path.get_file()
		if dialog.is_inside_tree():
			dialog.popup_centered_ratio(0.7)
		return
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		message.text = "Cannot write %s: %s" % [path, error_string(FileAccess.get_open_error())]
		return
	file.store_string(preview.text)
	file.close()
	dialog.hide()
	panel.file_saved.emit(path)
	panel.open_file(path)


func _show(result: Dictionary) -> void:
	preview.text = result["source"] if result["ok"] else ""
	var lines := PackedStringArray()
	if not result["ok"]:
		lines.append(result["error"])
	for warning: String in result["warnings"]:
		lines.append(warning)
	message.text = "\n".join(lines)
	dialog.get_ok_button().disabled = not result["ok"]


func _ask_save() -> void:
	if save_dialog == null:
		save_dialog = FileDialog.new()
		save_dialog.access = FileDialog.ACCESS_RESOURCES
		save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		save_dialog.title = "Save the imported cue"
		save_dialog.filters = PackedStringArray(["*.cue ; Cue files"])
		save_dialog.file_selected.connect(save_to)
		# A child of the dialog it opens over: both are exclusive windows.
		dialog.add_child(save_dialog)
	save_dialog.current_file = _path.get_file().get_basename() + ".cue"
	save_dialog.popup_centered_ratio(0.6)


func _build() -> void:
	if dialog != null:
		return
	dialog = ConfirmationDialog.new()
	dialog.title = "Import MIDI"
	dialog.ok_button_text = "Save as..."
	dialog.dialog_hide_on_ok = false
	dialog.confirmed.connect(_ask_save)
	add_child(dialog)
	var box := VBoxContainer.new()
	dialog.add_child(box)
	_track_scroll = ScrollContainer.new()
	_track_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(_track_scroll)
	_track_list = GridContainer.new()
	_track_list.columns = 2
	_track_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_track_scroll.add_child(_track_list)
	var row := HBoxContainer.new()
	box.add_child(row)
	var label := Label.new()
	label.text = "Grid (or steps per bar)"
	row.add_child(label)
	grid = OptionButton.new()
	for choice: String in GRIDS:
		grid.add_item(choice)
	grid.item_selected.connect(func(_index: int) -> void: refresh())
	row.add_child(grid)
	even = CheckBox.new()
	even.text = "Even out velocities"
	even.toggled.connect(func(_on: bool) -> void: refresh())
	row.add_child(even)
	preview = TextEdit.new()
	preview.editable = false
	preview.custom_minimum_size = Vector2(560, 180)
	preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(preview)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.y = 80
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(scroll)
	message = Label.new()
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(message)
