@tool
extends VBoxContainer
## The contents of the "Instruments" dock: the list of the cue instruments and the form of the
## chosen one. All edits go through rack_model.gd. It asks nothing of the editor, so that a test
## can run it headless; rack_dock.gd connects it.

const ModelScript = preload("rack_model.gd")
const Sound = preload("rack_sound.gd")
const JsonScript = preload("rack_json.gd")
const CurveScript = preload("rack_curve.gd")
const Audition = preload("res://addons/godot_synth/audition/audition_player.gd")

## The file was written.
signal saved(path: String)

const ROLES: Array[String] = ["bass", "lead", "pad", "arp", "drums", "sfx", "ui"]
const MEASURE_MODES: Array[String] = ["auto", "held", "hit"]
## Semitones over the default note of the short phrase.
const PHRASE: Array[int] = [0, 0, 7, 3, 12, 7, 0]
const PHRASE_STEP := 0.28

var model := ModelScript.new()
## Writes the project setting. A test replaces it, so that project.godot stays as it is.
var store_setting: Callable = _store_setting
## The chosen instrument, and whether it is a built-in one.
var selected: String = ""
var selected_builtin: bool = false

var search: LineEdit
var list: ItemList
var details: VBoxContainer
var message: Label
var save_button: Button
var create_button: Button
var reload_button: Button
var keep_button: Button
var open_button: Button

## The widgets of the form, by key, rebuilt with it.
var fields: Dictionary = {}

var _scale: float
var _audition: Audition
var _phrase: Timer
var _phrase_step: int = 0
var _builtin: Dictionary = {}
var _problems: Dictionary = {}    # text of an entry -> PackedStringArray
var _sound: SynthConfiguration    # the chosen instrument's, a copy of its own
var _sound_key: String = ""
var _targets: Array[Dictionary] = []
var _building := false
var _bar: HFlowContainer
var _split: SplitContainer
var _add_menu: MenuButton
var _more_menu: MenuButton
var _file_button: Button
var _undo_button: Button
var _redo_button: Button
var _file_dialog: FileDialog
var _dialog: AcceptDialog
var _status: String = ""
var _disk_stamp: int = 0


func _init(p_scale: float = 1.0) -> void:
	_scale = p_scale
	name = "Instruments"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	custom_minimum_size = Vector2(220.0, 180.0) * _scale

	_bar = HFlowContainer.new()
	add_child(_bar)
	_add_menu = _menu(_bar, "Add", "Add a built-in preset or a silent marker as an instrument.")
	_add_menu.about_to_popup.connect(_fill_add_menu)
	_add_menu.get_popup().id_pressed.connect(_on_add_menu)
	_file_button = _button(_bar, "Add Patch...", "Add a saved SynthConfiguration (.tres or .res).\nYou can also drag one from the FileSystem dock onto this panel.", _pick_file)
	save_button = _button(_bar, "Save", "Write the catalog (Ctrl+S).", save)
	_undo_button = _button(_bar, "Undo", "Undo (Ctrl+Z, with the panel in focus)", undo)
	_redo_button = _button(_bar, "Redo", "Redo (Ctrl+Shift+Z)", redo)
	_more_menu = _menu(_bar, "More", "")
	_more_menu.get_popup().add_item("Copy instrument table for prompts", 0)
	_more_menu.get_popup().add_item("Open catalog file", 1)
	_more_menu.get_popup().id_pressed.connect(_on_more_menu)

	message = _label(self, "")
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var answers := HFlowContainer.new()
	add_child(answers)
	create_button = _button(answers, "Create", "", create_catalog)
	open_button = _button(answers, "Open file", "", _open_file)
	reload_button = _button(answers, "Reload from disk", "Drops your unsaved edits.", reload)
	keep_button = _button(answers, "Keep my edits", "The next save writes over the other change.", _keep_mine)

	_split = SplitContainer.new()
	_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_split)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.size_flags_stretch_ratio = 0.35
	left.custom_minimum_size = Vector2(130.0, 90.0) * _scale
	_split.add_child(left)
	search = LineEdit.new()
	search.placeholder_text = "Search name, role or tag"
	search.clear_button_enabled = true
	search.text_changed.connect(func(_text: String) -> void: _fill_list())
	left.add_child(search)
	list = ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.item_selected.connect(_on_item_selected)
	left.add_child(list)
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_split.add_child(scroll)
	details = VBoxContainer.new()
	details.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(details)

	# A patch dropped anywhere on the panel is added.
	for control: Control in [self, list, scroll, details, search]:
		control.set_drag_forwarding(Callable(), _can_drop, _drop)

	_audition = Audition.new()
	_audition.name = "RackAudition"
	add_child(_audition)
	_phrase = Timer.new()
	_phrase.wait_time = PHRASE_STEP
	_phrase.timeout.connect(_phrase_next)
	add_child(_phrase)

	# Read so that a copy to the project has integers where the built-in catalog has them.
	var builtin: Variant = JsonScript.new().parse(FileAccess.get_file_as_string(CueCatalog.DEFAULT_PATH))
	if builtin is Dictionary:
		_builtin = builtin.get("instruments", {})


func _ready() -> void:
	_audition.set_process(is_visible_in_tree())


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_RESIZED:
			# One above the other when there is no room for both side by side.
			if _split != null:
				_split.vertical = size.x < 520.0 * _scale
		NOTIFICATION_THEME_CHANGED:
			_apply_theme.call_deferred()
		NOTIFICATION_VISIBILITY_CHANGED:
			if _audition == null or not is_inside_tree():
				return
			var shown := is_visible_in_tree()
			_audition.set_process(shown)
			if shown:
				check_disk()
			else:
				stop()
		NOTIFICATION_APPLICATION_FOCUS_IN:
			if is_visible_in_tree():
				check_disk()


func _shortcut_input(event: InputEvent) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null or not (focus == self or is_ancestor_of(focus)) or not event.is_pressed():
		return
	if event.is_action("ui_redo", true):
		redo()
	elif event.is_action("ui_undo", true):
		undo()
	else:
		return
	get_viewport().set_input_as_handled()


## Reads the catalog the project setting names. Unsaved edits of the same file stay.
func load_project() -> void:
	var path := CueCatalog.project_catalog_path()
	if path == model.path:
		check_disk()
		return
	if model.is_dirty():
		# The setting changed under unsaved edits: they must not be lost.
		_status = "The project setting names another file now. Save or undo your edits to %s to switch." % model.path
		_update_bar()
		return
	model.open(path)
	_problems.clear()
	refresh()


## Looks for changes made outside the panel.
func check_disk() -> void:
	# What is being typed is an edit too: taken over first, so that reading the file again
	# cannot drop it.
	if model.changed_outside():
		flush()
	var result := model.check_disk()
	if result == "reloaded":
		_status = "Read again: %s was changed outside." % model.path
		refresh()
	elif result == "conflict":
		_update_bar()


## A patch or the file system changed: the sounds and their problems are looked at again.
func sounds_changed() -> void:
	_problems.clear()
	_sound_key = ""
	if not is_visible_in_tree():
		return
	var focus := get_viewport().gui_get_focus_owner()
	# A rebuild would take the field away from someone who is typing in it.
	if focus != null and is_ancestor_of(focus):
		_fill_list()
		_show_problems()
	else:
		refresh()


func create_catalog() -> void:
	var path := CueCatalog.project_catalog_path()
	var fresh := path.is_empty()
	if fresh:
		path = ModelScript.DEFAULT_PROJECT_PATH
	var error := model.create(path)
	if not error.is_empty():
		_status = error
	elif fresh:
		store_setting.call(path)
		saved.emit(path)
	_problems.clear()
	refresh()


static func _store_setting(path: String) -> void:
	ProjectSettings.set_setting(CueCatalog.PROJECT_SETTING, path)
	ProjectSettings.save()


## Writes the file. "" on success, also with nothing to write.
func save() -> String:
	flush()
	if not model.is_dirty():
		return ""
	var error := model.save()
	_status = error if not error.is_empty() else "Saved " + model.path
	if error.is_empty():
		saved.emit(model.path)
		# The setting may have named another file while there were unsaved edits.
		if model.path != CueCatalog.project_catalog_path():
			load_project()
	_update_bar()
	return error


func reload() -> void:
	_stop_edit()
	model.open(model.path if model.path == CueCatalog.project_catalog_path() else CueCatalog.project_catalog_path())
	_problems.clear()
	_status = ""
	refresh()


## Shows a message above the list, with everything shown anew.
func tell(text: String) -> void:
	_status = text
	refresh()


func _keep_mine() -> void:
	model.keep_mine()
	_update_bar()


func unsaved_message() -> String:
	return "Save changes in the cue instrument catalog before closing?\n" + model.path if model.is_dirty() else ""


## Takes over what is typed into a field and not entered yet.
func flush() -> void:
	for widget: Variant in fields.values():
		if widget is SpinBox:
			# Only the one being typed in: the others show the model's numbers.
			if (widget as SpinBox).get_line_edit().has_focus():
				(widget as SpinBox).apply()
		elif widget is LineEdit and widget.has_meta("commit") and widget.has_focus():
			(widget.get_meta("commit") as Callable).call()


func undo() -> void:
	flush()
	model.undo()
	refresh()


func redo() -> void:
	flush()
	model.redo()
	refresh()


func stop() -> void:
	_phrase.stop()
	_audition.stop_all()


func shutdown() -> void:
	_phrase.stop()
	_audition.shutdown()


# ---- adding ----

## Adds a saved patch. Returns the instrument's name, or "" with the reason shown.
func add_sound(resource_path: String) -> String:
	if not model.is_editable():
		_status = "Create the project catalog first." if model.path.is_empty() else "The catalog cannot be edited."
		_update_bar()
		return ""
	var stored := ModelScript.stored_path(resource_path)
	var error: Array[String] = []
	var cfg := Sound.configuration({"config": stored}, error)
	if cfg == null:
		_status = "Not added: " + (error[0] if not error.is_empty() else resource_path + " is no sound")
		_update_bar()
		return ""
	var entry := {"config": stored, "role": "", "tags": [], "description": "", "polyphony": 4,
			"default_note": clampi(int(cfg.get_meta("synth_note", 60)), 0, 127), "trim_db": 0,
			"controls": Sound.suggest(cfg)}
	return _added(model.add(_new_name(ModelScript.shown_path(stored).get_file().get_basename().to_snake_case()), entry))


func add_preset(preset_class: String) -> String:
	var cfg := Sound.configuration({"preset": preset_class})
	if cfg == null:
		return ""
	var wanted := preset_class.trim_suffix("Preset").trim_suffix("Synth").to_snake_case()
	return _added(model.add(_new_name(wanted), {"preset": preset_class, "polyphony": 4, "default_note": 60,
			"controls": Sound.suggest(cfg)}))


func add_silent() -> String:
	return _added(model.add(_new_name("marker"), {"silent": true}))


# A free name for something new. A built-in instrument's name would replace it in every cue:
# only "Copy to project" and a rename do that.
func _new_name(wanted: String) -> String:
	var free := model.unique_name(wanted)
	return model.unique_name("my_" + free) if _builtin.has(free) else free


# What to say when an instrument takes a built-in one's name.
func _replaces(instrument: String) -> String:
	return " It replaces the built-in %s: existing cues that play %s now play this sound." % [instrument, instrument] \
			if _builtin.has(instrument) else ""


## Makes the project's own version of a built-in instrument. With the same name it replaces the
## built-in one.
func copy_builtin(builtin: String, as_name: String) -> String:
	if not _builtin.has(builtin) or not ModelScript.is_valid_name(as_name) or model.has(as_name):
		_status = "'%s' is taken or cannot be written in a cue." % as_name
		_update_bar()
		return ""
	var added := _added(model.add(as_name, _builtin[builtin]))
	_status += _replaces(added)
	_update_bar()
	return added


func duplicate_selected() -> String:
	return _added(model.duplicate(selected)) if not selected_builtin else ""


func remove_selected() -> void:
	if selected_builtin or not model.has(selected):
		return
	_stop_edit()
	model.remove(selected)
	selected = ""
	refresh()


func _added(new_name: String) -> String:
	if not new_name.is_empty():
		search.text = ""
		select(new_name)
		_status = "Added %s. Save to use it in cues." % new_name
		_update_bar()
	return new_name


func _can_drop(_at: Vector2, data: Variant) -> bool:
	return model.is_editable() and data is Dictionary and data.get("type") == "files" \
			and Array(data.get("files", [])).any(_is_resource_file)


func _drop(_at: Vector2, data: Variant) -> void:
	for path: String in data["files"]:
		if _is_resource_file(path):
			add_sound(path)


static func _is_resource_file(path: String) -> bool:
	return path.get_extension().to_lower() in ["tres", "res"]


func _fill_add_menu() -> void:
	var popup := _add_menu.get_popup()
	popup.clear()
	popup.add_item("Silent marker", 0)
	popup.add_separator("Built-in preset")
	var classes := Array(ClassDB.get_inheriters_from_class("VASynthPreset"))
	classes.sort()
	for i in classes.size():
		popup.add_item(classes[i], i + 1)


func _on_add_menu(id: int) -> void:
	if id == 0:
		add_silent()
		return
	var popup := _add_menu.get_popup()
	add_preset(popup.get_item_text(popup.get_item_index(id)))


func _pick_file() -> void:
	if _file_dialog == null:
		_file_dialog = FileDialog.new()
		_file_dialog.access = FileDialog.ACCESS_RESOURCES
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILES
		_file_dialog.filters = PackedStringArray(["*.tres,*.res ; SynthConfiguration"])
		_file_dialog.files_selected.connect(func(paths: PackedStringArray) -> void:
				for path: String in paths:
					add_sound(path))
		add_child(_file_dialog)
	_file_dialog.popup_centered_ratio(0.6)


func _on_more_menu(id: int) -> void:
	if id == 0:
		DisplayServer.clipboard_set(CueCatalog.load_project().to_prompt_table())
		_status = "Copied the table of the saved instruments."
		_update_bar()
	else:
		_open_file()


func _open_file() -> void:
	if not model.path.is_empty():
		OS.shell_open(ProjectSettings.globalize_path(model.path))


# ---- the list ----

## Shows everything anew from the model.
func refresh() -> void:
	if not selected.is_empty() and not (_builtin.has(selected) if selected_builtin else model.has(selected)):
		selected = ""
	_update_bar()
	_fill_list()
	_build_details()


func select(instrument: String, builtin: bool = false) -> void:
	_stop_edit()
	selected = instrument
	selected_builtin = builtin
	_status = ""
	refresh()


func _on_item_selected(index: int) -> void:
	var item: Array = list.get_item_metadata(index)
	select(item[0], item[1])


## Problems of a project instrument, in the catalog's words.
func problems_of(instrument: String) -> PackedStringArray:
	var entry := model.entry(instrument)
	var key := instrument + var_to_str(entry)
	if not _problems.has(key):
		_problems[key] = PackedStringArray([instrument + ": the entry must be an object"]) if entry.is_empty() \
				else Sound.problems(instrument, entry)
	return _problems[key]


func _fill_list() -> void:
	list.clear()
	var wanted := search.text.strip_edges().to_lower()
	var groups: Array = [[false, model.names()], [true, PackedStringArray(_builtin.keys())]]
	for group: Array in groups:
		var builtin: bool = group[0]
		var header_done := false
		for instrument: String in group[1]:
			var entry: Dictionary = _builtin[instrument] if builtin else model.entry(instrument)
			var words := "%s %s %s" % [instrument, entry.get("role", ""), " ".join(PackedStringArray(entry.get("tags", []) if entry.get("tags") is Array else []))]
			if not wanted.is_empty() and not wanted in words.to_lower():
				continue
			if not header_done:
				var header := list.add_item("Built-in (read-only)" if builtin else "Project", null, false)
				list.set_item_disabled(header, true)
				list.set_item_metadata(header, ["", builtin])
				header_done = true
			var replaced := builtin and model.has(instrument)
			var index := list.add_item(instrument + ("  (replaced)" if replaced else ""))
			list.set_item_metadata(index, [instrument, builtin])
			if not builtin and not problems_of(instrument).is_empty():
				list.set_item_icon(index, _icon("StatusWarning"))
				list.set_item_tooltip(index, "\n".join(problems_of(instrument)))
			if instrument == selected and builtin == selected_builtin:
				list.select(index)


func _update_bar() -> void:
	var editable := model.is_editable()
	var text := _status
	if model.path.is_empty():
		text = "This project has no cue instrument catalog of its own yet. Create makes %s and sets the project setting %s.\n%s" % [
				ModelScript.DEFAULT_PROJECT_PATH, CueCatalog.PROJECT_SETTING, _status]
	elif not model.problem.is_empty():
		text = "%s cannot be edited here and is left as it is: %s. Correct the file." % [model.path, model.problem]
	elif model.conflict:
		text = "%s was changed outside while you have unsaved edits." % model.path
	message.text = text.strip_edges()
	message.visible = not message.text.is_empty()
	create_button.visible = model.path.is_empty() or model.problem == "the file does not exist"
	open_button.visible = not model.problem.is_empty() and FileAccess.file_exists(model.path)
	reload_button.visible = model.conflict
	keep_button.visible = model.conflict
	save_button.disabled = not model.is_dirty()
	save_button.text = "Save *" if model.is_dirty() else "Save"
	_undo_button.disabled = not model.can_undo()
	_redo_button.disabled = not model.can_redo()
	_add_menu.disabled = not editable
	_file_button.disabled = not editable


func _apply_theme() -> void:
	if not is_inside_tree():
		return
	for pair: Array in [[save_button, "Save"], [_undo_button, "UndoRedo"], [_file_button, "Load"]]:
		if has_theme_icon(pair[1], "EditorIcons"):
			(pair[0] as Button).icon = _icon(pair[1])
	if has_theme_color("warning_color", "Editor"):
		message.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))
	refresh()


func _icon(icon_name: String) -> Texture2D:
	return get_theme_icon(icon_name, "EditorIcons") if has_theme_icon(icon_name, "EditorIcons") else null


# ---- the form ----

# Removing a focused field makes it commit; during a rebuild that would undo an undo.
func _stop_edit() -> void:
	flush()


func _build_details() -> void:
	_building = true
	fields.clear()
	for child: Node in details.get_children():
		details.remove_child(child)
		child.queue_free()
	_targets = []
	if not selected.is_empty():
		if selected_builtin:
			_build_builtin()
		else:
			_build_entry()
	elif model.is_editable():
		_wrapped("Choose an instrument, or drop a saved patch (.tres) here to add one.")
	_building = false


func _build_builtin() -> void:
	var entry: Dictionary = _builtin[selected]
	_wrapped("%s (built-in, read-only)\n%s" % [selected, entry.get("description", "")])
	_wrapped("Role: %s    Sound: %s" % [entry.get("role", ""), entry.get("preset", entry.get("config", "silent"))])
	var row := _row("Copy as")
	var copy_name := LineEdit.new()
	copy_name.text = selected if not model.has(selected) else model.unique_name(selected)
	copy_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	copy_name.tooltip_text = "With the same name the copy replaces the built-in instrument in this project."
	row.add_child(copy_name)
	fields["copy_name"] = copy_name
	var builtin := selected
	fields["copy"] = _button(row, "Copy to project", "", func() -> void: copy_builtin(builtin, copy_name.text))
	fields["copy"].disabled = not model.is_editable()
	_build_hear(entry)


func _build_entry() -> void:
	var instrument := selected
	var entry := model.entry(instrument)
	var warning := _wrapped("")
	fields["problems"] = warning
	_show_problems()
	var actions := HFlowContainer.new()
	details.add_child(actions)
	fields["duplicate"] = _button(actions, "Duplicate", "", func() -> void: duplicate_selected())
	fields["remove"] = _button(actions, "Remove", "Undo brings it back.", remove_selected)
	if entry.is_empty():
		return

	_line("name", "Name", instrument, func(text: String) -> void: rename_selected(text))
	var source := _wrapped("Silent marker: no sound, only a signal for the game." if entry.get("silent", false) == true
			else "Built-in preset " + str(entry.get("preset")) if entry.has("preset")
			else "Patch " + ModelScript.shown_path(str(entry.get("config", ""))))
	source.tooltip_text = str(entry.get("config", ""))
	fields["source"] = source
	var role := _line("role", "Role", str(entry.get("role", "")), func(text: String) -> void: _set_field(instrument, "role", text))
	var roles := _menu(role.get_parent(), "...", "Known roles")
	for known: String in ROLES:
		roles.get_popup().add_item(known)
	roles.get_popup().index_pressed.connect(func(index: int) -> void:
			role.text = ROLES[index]
			_set_field(instrument, "role", ROLES[index]))
	var tags: Array = entry.get("tags") if entry.get("tags") is Array else []
	_line("tags", "Tags", ", ".join(PackedStringArray(tags)), func(text: String) -> void:
			var list_of_tags: Array = []
			for tag: String in text.split(",", false):
				if not tag.strip_edges().is_empty():
					list_of_tags.append(tag.strip_edges())
			_set_field(instrument, "tags", list_of_tags))
	_line("description", "Description", str(entry.get("description", "")),
			func(text: String) -> void: _set_field(instrument, "description", text))
	var silent := CheckBox.new()
	silent.text = "Silent"
	silent.button_pressed = entry.get("silent", false) == true
	# Only a marker without a sound can be switched: a sound would be thrown away.
	silent.disabled = entry.has("preset") or entry.has("config")
	silent.tooltip_text = "A silent instrument has no sound: it marks moments for the game. Add one with Add > Silent marker."
	silent.toggled.connect(func(on: bool) -> void: _set_field(instrument, "silent", on))
	details.add_child(silent)
	fields["silent"] = silent
	if entry.get("silent", false) == true:
		return

	_spin("polyphony", "Voices", _number(entry.get("polyphony"), 4), 1, 32, 1,
			func(value: float) -> void: _set_field(instrument, "polyphony", int(value)))
	var note_name := Label.new()
	var note := _spin("default_note", "Default note", _number(entry.get("default_note"), 60), 0, 127, 1,
			func(value: float) -> void:
				note_name.text = _note_name(int(value))
				_set_field(instrument, "default_note", int(value)))
	note_name.text = _note_name(int(note.value))
	note.get_parent().add_child(note_name)
	fields["note_name"] = note_name
	var trim := _spin("trim_db", "Trim dB", _number(entry.get("trim_db"), 0.0), -CueCatalog.MAX_TRIM_DB, 0.0, 0.1,
			func(value: float) -> void: _set_field(instrument, "trim_db", snappedf(value, 0.1)))
	var mode := OptionButton.new()
	for text: String in ["Auto", "Held note", "Hit"]:
		mode.add_item(text)
	mode.tooltip_text = "Held: %d LUFS on a held note. Hit: %d dBFS peak." % [int(Sound.HELD_LUFS), int(Sound.HIT_PEAK_DBFS)]
	fields["measure_mode"] = mode
	trim.get_parent().add_child(mode)
	fields["measure"] = _button(trim.get_parent(), "Measure", "Sets the trim that brings the sound to the common loudness.", func() -> void: measure_selected())
	fields["measured"] = _wrapped("")
	fields["measured"].visible = false

	_build_controls(instrument, entry)
	_build_hear(entry)


func _build_controls(instrument: String, entry: Dictionary) -> void:
	_heading("Controls a cue can move")
	# A sound of its own: the sliders move the one that plays.
	var cfg := Sound.configuration(entry)
	var controls: Dictionary = entry["controls"] if entry.get("controls") is Dictionary else {}
	var used: Array = controls.values().map(func(spec: Variant) -> Variant:
			return spec.get("target") if spec is Dictionary else null)
	_targets = Sound.targets(cfg, used) if cfg != null else []
	for control: String in controls:
		if controls[control] is Dictionary:
			_build_control(instrument, control, controls[control])
	var actions := HFlowContainer.new()
	details.add_child(actions)
	var add := _menu(actions, "Add control", "The name a cue writes, such as lpf in .lpf(800).")
	var free: Array[String] = []
	for control: String in CueLib.CONTROL_METHODS:
		if not control in CueCatalog.BASE_CONTROLS and not controls.has(control):
			free.append(control)
			add.get_popup().add_item(control)
	add.get_popup().add_item("own name (for bind)")
	add.get_popup().index_pressed.connect(func(index: int) -> void:
			add_control(free[index] if index < free.size() else ""))
	add.disabled = _targets.is_empty()
	fields["add_control"] = add
	fields["suggest"] = _button(actions, "Suggest controls", "Adds the usual controls this sound has.", func() -> void: suggest_controls())
	fields["suggest"].disabled = _targets.is_empty()


func _build_control(instrument: String, control: String, spec: Dictionary) -> void:
	var box := PanelContainer.new()
	box.set_drag_forwarding(Callable(), _can_drop, _drop)
	details.add_child(box)
	var column := VBoxContainer.new()
	box.add_child(column)
	var top := HFlowContainer.new()
	column.add_child(top)
	var key := "control/" + control + "/"
	var name_edit := _edit_line(key + "name", control, func(text: String) -> void:
			if text != control and model.rename_control(instrument, control, text):
				_changed(true))
	name_edit.custom_minimum_size.x = 80.0 * _scale
	top.add_child(name_edit)
	var target := OptionButton.new()
	target.fit_to_longest_item = false
	target.clip_text = true
	target.custom_minimum_size.x = 230.0 * _scale
	var current := str(spec.get("target", ""))
	for info: Dictionary in _targets:
		target.add_item(info["label"])
		target.set_item_metadata(-1 + target.item_count, info["target"])
		if info["target"] == current:
			target.select(target.item_count - 1)
	if target.selected < 0 or target.get_item_metadata(target.selected) != current:
		target.add_item(current + " (not in this sound)")
		target.set_item_metadata(target.item_count - 1, current)
		target.select(target.item_count - 1)
	target.tooltip_text = "The parameter of the sound this control sets."
	target.item_selected.connect(func(index: int) -> void: choose_target(control, str(target.get_item_metadata(index))))
	top.add_child(target)
	fields[key + "target"] = target
	fields[key + "remove"] = _button(top, "x", "Remove this control", func() -> void:
			model.remove_control(instrument, control)
			_changed(true))

	var numbers := HFlowContainer.new()
	column.add_child(numbers)
	var curve := CurveScript.new(_scale)
	for part: Array in [["lo", "cue from", "lo"], ["hi", "to", "hi"], ["out_lo", "sets from", "lo"], ["out_hi", "to", "hi"]]:
		var label := Label.new()
		label.text = part[1]
		numbers.add_child(label)
		var which: String = part[0]
		var spin := _new_spin(_number(spec.get(which, spec.get(part[2])), 0.0), -100000.0, 100000.0, 0.001,
				func(value: float) -> void:
					model.set_control(instrument, control, {which: value})
					_changed(false)
					_show_control(control, curve))
		numbers.add_child(spin)
		fields[key + which] = spin
	var shape := OptionButton.new()
	shape.add_item("linear")
	shape.add_item("log")
	shape.select(1 if spec.get("curve", "linear") == "log" else 0)
	shape.tooltip_text = "log: equal ratios of what the cue writes are equal steps of the value. Needs \"cue from\" above 0."
	shape.item_selected.connect(func(index: int) -> void:
			model.set_control(instrument, control, {"curve": shape.get_item_text(index)})
			_changed(false)
			_show_control(control, curve))
	numbers.add_child(shape)
	fields[key + "curve"] = shape
	numbers.add_child(curve)
	curve.show_control(Sound.catalog_of(instrument, model.entry(instrument)), instrument, control)
	fields[key + "preview"] = curve


func _build_hear(entry: Dictionary) -> void:
	if entry.get("silent", false) == true:
		return
	_heading("Hear it")
	var row := HFlowContainer.new()
	details.add_child(row)
	fields["play"] = _button(row, "Play note", "The default note.", func() -> void: play_note())
	fields["phrase"] = _button(row, "Phrase", "A short phrase around the default note.", play_phrase)
	fields["stop"] = _button(row, "Stop", "", stop)
	var catalog := Sound.catalog_of(selected, entry)
	var cfg := _sound_of(entry)
	for control: String in catalog.control_names(selected):
		var range_in := catalog.control_range(selected, control)
		var line := _row(control)
		var slider := HSlider.new()
		slider.step = 0.0
		_fit_slider(slider, catalog, cfg, control)
		slider.custom_minimum_size.x = 80.0 * _scale
		slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		slider.tooltip_text = "Moves the control while a note plays. Not saved."
		var value_label := Label.new()
		value_label.custom_minimum_size.x = 56.0 * _scale
		value_label.text = "-"
		slider.value_changed.connect(func(value: float) -> void:
				value_label.text = str(snappedf(value, 0.01))
				try_control(control, value))
		line.add_child(slider)
		line.add_child(value_label)
		fields["try/" + control] = slider


# After an edit of a control's numbers: its picture and the range of its slider.
func _show_control(control: String, curve: CurveScript) -> void:
	var catalog := Sound.catalog_of(selected, model.entry(selected))
	curve.show_control(catalog, selected, control)
	var slider: HSlider = fields.get("try/" + control)
	if slider != null and control in catalog.control_names(selected):
		_fit_slider(slider, catalog, _sound, control)


# The slider spans what a cue writes, and stands where the sound has the parameter now, so that
# the first touch does not jump.
func _fit_slider(slider: HSlider, catalog: CueCatalog, cfg: SynthConfiguration, control: String) -> void:
	var range_in := catalog.control_range(selected, control)
	slider.set_block_signals(true)
	slider.min_value = minf(range_in.x, slider.max_value)
	slider.max_value = range_in.y
	slider.min_value = range_in.x
	var target := catalog.control_target(selected, control)
	var now: Variant = _audition.get_control(target) if cfg == _audition.get_configuration() else null
	if now == null:
		now = Sound.value_of(cfg, target)
	slider.value = _written_for(catalog, selected, control, float(now)) if now != null else range_in.x
	slider.set_block_signals(false)


# What a cue writes to get [param value] on the parameter: the mapping the other way round.
static func _written_for(catalog: CueCatalog, instrument: String, control: String, value: float) -> float:
	var range_in := catalog.control_range(instrument, control)
	var low := range_in.x
	var high := range_in.y
	var rising := catalog.map_control_value(instrument, control, high) >= catalog.map_control_value(instrument, control, low)
	for i in 40:
		var middle := (low + high) / 2.0
		if (catalog.map_control_value(instrument, control, middle) < value) == rising:
			low = middle
		else:
			high = middle
	return (low + high) / 2.0


func _show_problems() -> void:
	var warning: Label = fields.get("problems")
	if warning == null:
		return
	warning.text = "\n".join(problems_of(selected))
	warning.visible = not warning.text.is_empty()
	if has_theme_color("warning_color", "Editor"):
		warning.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))


# After an edit: the marks and the buttons, and the whole form when its shape changed.
func _changed(rebuild: bool) -> void:
	_update_bar()
	if rebuild:
		# Deferred: the widget that made the edit is still emitting its signal.
		refresh.call_deferred()
	else:
		_fill_list()
		_show_problems()


func _set_field(instrument: String, key: String, value: Variant) -> void:
	model.set_field(instrument, key, value)
	_changed(key == "silent")


## Renames the chosen instrument and says which cues still use the old name.
func rename_selected(to: String) -> bool:
	var from := selected
	if to == from or selected_builtin:
		return false
	if not model.rename(from, to):
		_status = "Not renamed: '%s' is taken or cannot be written in a cue (a letter, then letters, digits or _)." % to
		_update_bar()
		_changed(true)
		return false
	selected = to
	var using := Sound.cue_files_using(from)
	_status = "Renamed %s to %s." % [from, to] + _replaces(to)
	if not using.is_empty():
		_status += (" These cues name %s, which is the built-in instrument again now:\n%s" if _builtin.has(from)
				else " These cues still name %s and must be changed by hand:\n%s") % [from, "\n".join(using)]
		if is_inside_tree() and DisplayServer.get_name() != "headless":
			if _dialog == null:
				_dialog = AcceptDialog.new()
				_dialog.title = "Cues use the old name"
				add_child(_dialog)
			_dialog.dialog_text = _status
			_dialog.popup_centered()
	_changed(true)
	return true


## Adds a control with good values for the first target that suits its name. "" asks for a free
## name ("own", "own2", ...).
func add_control(control: String) -> void:
	if _targets.is_empty():
		return
	if control.is_empty():
		control = "own"
		var number := 2
		while model.entry(selected).get("controls", {}).has(control):
			control = "own%d" % number
			number += 1
	var usual: Dictionary = Sound.suggest(Sound.configuration(model.entry(selected)))
	var spec: Dictionary = usual.get(control, {})
	if spec.is_empty():
		var wanted: String = {"lpf": "cutoff", "hpf": "cutoff", "lpq": "resonance", "detune": "pitch"}.get(control, control)
		var best := _targets[0]
		for info: Dictionary in _targets:
			if info["key"] == wanted:
				best = info
				break
		spec = Sound.default_control(control, best)
	model.set_control(selected, control, spec)
	_changed(true)


## Points a control at another target, with that target's ranges.
func choose_target(control: String, target: String) -> void:
	for info: Dictionary in _targets:
		if info["target"] == target:
			var spec := Sound.default_control(control, info)
			spec["curve"] = "linear"
			model.set_control(selected, control, spec)
			_changed(true)


func suggest_controls() -> void:
	var controls: Variant = model.entry(selected).get("controls", {})
	var usual := Sound.suggest(Sound.configuration(model.entry(selected)))
	var added := 0
	for control: String in usual:
		if not (controls is Dictionary and controls.has(control)):
			model.set_control(selected, control, usual[control])
			added += 1
	_status = "Added %d controls." % added if added > 0 else "No further usual controls for this sound."
	_changed(added > 0)


## Sets the trim of the chosen instrument to the common loudness.
func measure_selected() -> Dictionary:
	var mode: OptionButton = fields.get("measure_mode")
	if mode == null:
		return {}
	var entry := model.entry(selected)
	var result := Sound.measure(Sound.configuration(entry), int(_number(entry.get("default_note"), 60)),
			MEASURE_MODES[mode.selected])
	var label: Label = fields["measured"]
	label.visible = true
	if result.has("error"):
		label.text = "Not measured: " + result["error"]
		return result
	label.text = "%s: %.1f %s, target %d. %s" % ["Held note" if result["kind"] == "held" else "Hit",
			result["level"], "LUFS" if result["kind"] == "held" else "dBFS peak", int(result["target"]), result["note"]]
	(fields["trim_db"] as SpinBox).value = result["trim"]
	return result


# ---- hearing ----

# The chosen entry's sound with its trim: a copy of the panel's own, never the saved patch.
func _sound_of(entry: Dictionary) -> SynthConfiguration:
	var key := var_to_str([entry.get("preset"), entry.get("config"), entry.get("silent")])
	if key != _sound_key or _sound == null:
		stop()
		_audition.clear()
		_sound_key = key
		_sound = Sound.configuration(entry)
		if _sound != null:
			_sound.set_meta("headroom", _sound.headroom_db)
	if _sound != null:
		var trim: Variant = entry.get("trim_db", 0.0)
		_sound.headroom_db = float(_sound.get_meta("headroom")) - (float(trim) if trim is float or trim is int else 0.0)
	return _sound


func _current_entry() -> Dictionary:
	return _builtin.get(selected, {}) if selected_builtin else model.entry(selected)


## Plays the default note of the chosen instrument, or [param semitones] over it.
func play_note(semitones: int = 0) -> bool:
	var entry := _current_entry()
	var cfg := _sound_of(entry)
	if cfg == null:
		return false
	_audition.activate(cfg)
	var note := clampi(int(_number(entry.get("default_note"), 60)) + semitones, 0, 127)
	_audition.play_once(note, 0.8)
	return true


func play_phrase() -> void:
	_phrase_step = 0
	_phrase_next()
	_phrase.start()


func _phrase_next() -> void:
	if _phrase_step >= PHRASE.size() or not play_note(PHRASE[_phrase_step]):
		_phrase.stop()
		return
	_phrase_step += 1


## Moves a control of the sound that plays, as a cue would. Nothing is saved.
func try_control(control: String, value: float) -> void:
	var entry := _current_entry()
	var cfg := _sound_of(entry)
	if cfg == null:
		return
	var catalog := Sound.catalog_of(selected, entry)
	if not control in catalog.control_names(selected):
		return
	var target := catalog.control_target(selected, control)
	var mapped := catalog.map_control_value(selected, control, value)
	var parameter := Sound.parameter_of(cfg, target)
	_audition.activate(cfg)
	if target.begins_with("macro."):
		_try_macro(cfg, target.trim_prefix("macro."), mapped)
	elif parameter != null:
		# The copy is the panel's own: the audition takes the new value over while the note plays.
		parameter.base_value = mapped
		_audition.mark_dirty()
	else:
		# Not a number of the copy: the notes get it, as from a cue.
		_audition.set_control(target, mapped)
		# The preview times its notes by the envelope, so the copy's follows.
		if target.begins_with("amplitude.source.") and cfg.get_parameter("amplitude") != null:
			var source := cfg.get_parameter("amplitude").source
			if source != null:
				source.set({"sustain": "sustain_level"}.get(target.get_extension(), target.get_extension()), mapped)
				_audition.mark_dirty()


# The default of the copy's macro, which the player glides to. A macro that only a source names is
# declared for it.
func _try_macro(cfg: SynthConfiguration, macro_name: String, value: float) -> void:
	var macro := Sound.macro_of(cfg, macro_name)
	if macro == null:
		var player := AudioSynthPlayer.new()
		player.configuration = cfg
		var known := player.has_macro(macro_name)
		player.free()
		if not known:
			return
		macro = SynthMacro.new()
		macro.name = macro_name
		var macros := cfg.macros.duplicate()
		macros.append(macro)
		cfg.macros = macros
	macro.default_value = value


func get_audition() -> Audition:
	return _audition


# ---- small widgets ----

# A value of a hand-written file, which may hold anything.
static func _number(value: Variant, otherwise: float) -> float:
	return float(value) if value is float or value is int else otherwise

static func _note_name(midi: int) -> String:
	return "%s%d" % [["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][midi % 12], midi / 12 - 1]


func _button(parent: Node, text: String, help: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = help
	button.pressed.connect(action)
	parent.add_child(button)
	return button


func _menu(parent: Node, text: String, help: String) -> MenuButton:
	var menu := MenuButton.new()
	menu.text = text
	menu.tooltip_text = help
	menu.flat = false
	parent.add_child(menu)
	return menu


func _label(parent: Node, text: String) -> Label:
	var label := Label.new()
	label.text = text
	parent.add_child(label)
	return label


func _wrapped(text: String) -> Label:
	var label := _label(details, text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 100.0 * _scale
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	return label


func _heading(text: String) -> void:
	details.add_child(HSeparator.new())
	_label(details, text)


# A flow, so that a narrow dock wraps the row instead of cutting it off.
func _row(title: String) -> HFlowContainer:
	var row := HFlowContainer.new()
	details.add_child(row)
	var label := _label(row, title)
	label.custom_minimum_size.x = 90.0 * _scale
	return row


# A text field that commits on Enter and when it loses focus.
func _edit_line(key: String, text: String, commit: Callable) -> LineEdit:
	var edit := LineEdit.new()
	edit.text = text
	var run := func() -> void:
		if not _building and edit.text != edit.get_meta("was"):
			edit.set_meta("was", edit.text)
			commit.call(edit.text)
	edit.set_meta("was", text)
	edit.set_meta("commit", run)
	edit.text_submitted.connect(func(_text: String) -> void: run.call())
	edit.focus_exited.connect(run)
	fields[key] = edit
	return edit


func _line(key: String, title: String, text: String, commit: Callable) -> LineEdit:
	var edit := _edit_line(key, text, commit)
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_row(title).add_child(edit)
	return edit


func _new_spin(value: float, low: float, high: float, step: float, commit: Callable) -> SpinBox:
	var spin := SpinBox.new()
	# A value the file holds outside the range stays visible instead of being changed.
	spin.min_value = minf(low, value)
	spin.max_value = maxf(high, value)
	spin.step = step
	spin.value = value
	spin.select_all_on_focus = true
	# Wide enough for "20000.0".
	spin.get_line_edit().add_theme_constant_override("minimum_character_width", 5)
	spin.value_changed.connect(func(new_value: float) -> void:
			if not _building:
				commit.call(new_value))
	return spin


func _spin(key: String, title: String, value: float, low: float, high: float, step: float,
		commit: Callable) -> SpinBox:
	var spin := _new_spin(value, low, high, step, commit)
	_row(title).add_child(spin)
	fields[key] = spin
	return spin
