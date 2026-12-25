@tool
extends PanelContainer
# One routing: source -> parameter, with its amount, type and invert switch. Built for one
# parameter and source, and replaced when either changes.

const Model := preload("modulation_view_model.gd")
const RackModel := preload("../effect_rack/effect_rack_model.gd")
const RangeBar := preload("modulation_range_bar.gd")
const TYPES: PackedStringArray = ["Additive", "Multiplicative", "Absolute", "Gate"]
const TYPE_TIPS: PackedStringArray = ["base + source x amount", "base x (1 + source x amount)",
		"source x amount, the base value is not used", "base + amount while the source is above 0.5"]
const OPEN_SOURCE := 0
const OPEN_PARAMETER := 1
const COPY := 2
const REMOVE := 3

var entry: Dictionary
var parameter: ModulatedParameter
var source: ModulationSource
var chip := Button.new()
var target := Label.new()
var menu := MenuButton.new()
var type_button := OptionButton.new()
var invert_box := CheckBox.new()
var slider := HSlider.new()
var spin := SpinBox.new()
var bar: RangeBar
var copy_menu := PopupMenu.new()

var _view: Control # modulation_view.gd, which owns this row
var _control: Dictionary
var _copy_targets: Array[Dictionary] = []
# The amount while its slider or number is being dragged: the drag is heard as it goes
# and becomes one undo step when it ends.
var _held := false
var _held_from := 0.0


func _init(p_view: Control, p_entry: Dictionary, shared: int, files: PackedStringArray) -> void:
	_view = p_view
	entry = p_entry
	parameter = entry.parameter
	source = parameter.source
	var scale_by: float = _view.editor_scale
	var box := VBoxContainer.new()
	add_child(box)

	var header := HBoxContainer.new()
	box.add_child(header)
	# The parameter goes on a line of its own when the two do not fit on one.
	var names := HFlowContainer.new()
	names.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(names)
	var icon := RackModel.icon_path(source.get_class())
	if icon != "":
		chip.icon = load(icon)
	chip.tooltip_text = "%s. Drag it onto another parameter to copy it there. Click to open it." % source.get_class()
	chip.mouse_default_cursor_shape = Control.CURSOR_DRAG
	chip.pressed.connect(func() -> void: _view.open_requested.emit(source))
	names.add_child(chip)
	var goal := HBoxContainer.new()
	goal.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	goal.custom_minimum_size.x = 180.0 * scale_by
	names.add_child(goal)
	var arrow := Label.new()
	arrow.text = "→"
	goal.add_child(arrow)
	target.text = entry.label.trim_prefix("Master: ") # The heading says it
	target.tooltip_text = "%s\nIn scripts and cues: %s" % [entry.label, entry.key]
	target.mouse_filter = Control.MOUSE_FILTER_PASS
	target.clip_text = true
	target.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	target.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	goal.add_child(target)
	menu.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	menu.text = "⋮"
	menu.tooltip_text = "More"
	menu.focus_mode = Control.FOCUS_ALL
	header.add_child(menu)
	var popup := menu.get_popup()
	popup.add_item("Open source in inspector", OPEN_SOURCE)
	popup.add_item("Open parameter in inspector", OPEN_PARAMETER)
	popup.add_child(copy_menu)
	popup.add_submenu_node_item("Copy source to", copy_menu, COPY)
	popup.add_item("Remove", REMOVE)
	popup.set_item_disabled(popup.get_item_index(COPY), _view.read_only)
	popup.set_item_disabled(popup.get_item_index(REMOVE), _view.read_only)
	if entry.name == "amplitude" and parameter.base_value <= 0.0:
		popup.set_item_tooltip(popup.get_item_index(REMOVE),
				"The amplitude's base value is 0: without a source the sound is silent.")
	popup.about_to_popup.connect(fill_copy_menu)
	# Deferred, as the drop is: both take this row away.
	popup.id_pressed.connect(menu_action, CONNECT_DEFERRED)
	copy_menu.id_pressed.connect(copy_to, CONNECT_DEFERRED)

	var notes := PackedStringArray()
	var tips := PackedStringArray()
	if shared > 1:
		notes.append("shared")
		tips.append("%d parameters of this sound use this one source: an edit of it changes all of them. Each voice still has its own copy for each parameter." % shared)
	if not files.is_empty():
		notes.append("in " + ", ".join(Array(files).map(func(path: String) -> String: return path.get_file())))
		tips.append("Saved in its own file (%s): a change here changes it for every sound that uses that file." % ", ".join(files))
	var outside := Model.outside(_view.config, source)
	if outside != "":
		notes.append("source from " + outside.get_file())
		tips.append("The source is the file %s. Opening and editing it changes every sound that uses it." % outside)
	if not entry.enabled:
		notes.append("effect off")
	if entry.master and source.get_class() in Model.NOTE_BASED:
		notes.append("no notes here")
		tips.append("The master chain plays no notes, so this source does not do what it does on a voice.")
	if not notes.is_empty():
		var note := Label.new()
		note.name = "Note"
		note.text = " · ".join(notes)
		note.tooltip_text = "\n".join(tips)
		note.mouse_filter = Control.MOUSE_FILTER_PASS
		note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		note.modulate.a = 0.7
		box.add_child(note)

	var switches := HFlowContainer.new()
	box.add_child(switches)
	for i in TYPES.size():
		type_button.add_item(TYPES[i], i)
		type_button.get_popup().set_item_tooltip(i, TYPE_TIPS[i])
	type_button.disabled = _view.read_only
	type_button.item_selected.connect(func(item: int) -> void:
			if item != parameter.mod_type:
				_view.change("Set type", [[parameter, "mod_type", item, parameter.mod_type]]))
	switches.add_child(type_button)
	invert_box.text = "Invert"
	invert_box.tooltip_text = "The source counts as 1 - source."
	invert_box.disabled = _view.read_only
	invert_box.toggled.connect(func(on: bool) -> void:
			if on != parameter.invert_mod:
				_view.change("Invert", [[parameter, "invert_mod", on, parameter.invert_mod]]))
	switches.add_child(invert_box)

	var amount := HBoxContainer.new()
	box.add_child(amount)
	var track := VBoxContainer.new()
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	amount.add_child(track)
	slider.max_value = 1.0
	slider.step = 0.001
	slider.scrollable = false # The wheel scrolls the inspector
	slider.editable = not _view.read_only
	slider.tooltip_text = "Amount"
	slider.custom_minimum_size.x = 40.0 * scale_by
	track.add_child(slider)
	bar = RangeBar.new(parameter, scale_by)
	track.add_child(bar)
	_control = Model.amount_control(parameter, entry.name)
	spin.step = _control.step
	spin.min_value = _control.bounds.x
	spin.max_value = _control.bounds.y
	spin.editable = not _view.read_only
	spin.tooltip_text = "Amount"
	spin.get_line_edit().add_theme_constant_override(&"minimum_character_width", 6)
	amount.add_child(spin)
	slider.drag_started.connect(_hold)
	slider.drag_ended.connect(func(_changed: bool) -> void: _release())
	slider.value_changed.connect(func(at: float) -> void:
			var value := Model.from_position(at, _control)
			_edit(value)
			spin.set_value_no_signal(value))
	spin.value_changed.connect(_edit)
	spin.gui_input.connect(_on_spin_input)

	chip.set_drag_forwarding(_drag_data, _can_drop, _drop)
	for control: Control in [self, target, type_button, invert_box, menu]:
		control.set_drag_forwarding(Callable(), _can_drop, _drop)
	update()


func update() -> void:
	chip.text = Model.label(source)
	type_button.select(parameter.mod_type)
	invert_box.set_pressed_no_signal(parameter.invert_mod)
	spin.set_value_no_signal(parameter.mod_amount)
	if not _held:
		slider.set_value_no_signal(Model.to_position(parameter.mod_amount, _control))
	bar.update()


func fill_copy_menu() -> void:
	_copy_targets = Model.targets(_view.config, source.get_class())
	_view.fill_targets(copy_menu, _copy_targets)


func copy_to(id: int) -> void:
	_view.copy_source(parameter, _copy_targets[id].parameter)


func menu_action(id: int) -> void:
	match id:
		OPEN_SOURCE:
			_view.open_requested.emit(source)
		OPEN_PARAMETER:
			_view.open_requested.emit(parameter)
		REMOVE:
			_view.remove(parameter)


func _drag_data(_at: Vector2) -> Variant:
	if _view.read_only:
		return null
	var preview := Label.new()
	preview.text = chip.text
	chip.set_drag_preview(preview)
	return {"type": _view.DRAG_TYPE, "view": _view.get_instance_id(), "from": parameter}


func _can_drop(_at: Vector2, data: Variant) -> bool:
	return _view.can_drop(data, entry)


func _drop(_at: Vector2, data: Variant) -> void:
	_view.copy_source.call_deferred(data.from, parameter)


func _edit(value: float) -> void:
	if _view.read_only or is_equal_approx(value, parameter.mod_amount):
		return
	if not _held:
		_view.change("Set amount", [[parameter, "mod_amount", value, parameter.mod_amount]])
		return
	parameter.mod_amount = value
	parameter.emit_changed() # The audition strip listens
	bar.update()


# A number is dragged by its arrows, and repeats while one is held down.
func _on_spin_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null and button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			_hold()
		else:
			_release()


func _hold() -> void:
	if not _held and not _view.read_only:
		_held = true
		_held_from = parameter.mod_amount


# gone: the row is leaving, so the step is made when that is over.
func _release(gone: bool = false) -> void:
	if not _held:
		return
	_held = false
	# Pressing a number's arrows leaves its text in editing, where it would take Ctrl+Z.
	var line := spin.get_line_edit()
	if not gone and line.is_editing():
		line.text = str(spin.value) # Ending the editing submits the text
		line.unedit()
	var value := parameter.mod_amount
	if value == _held_from:
		update()
	elif gone:
		_view.commit.call_deferred("Set amount", [[parameter, "mod_amount", value, _held_from]])
	else:
		_view.change("Set amount", [[parameter, "mod_amount", value, _held_from]])


func _notification(what: int) -> void:
	# The inspector shows something else while the amount is held.
	if what == NOTIFICATION_EXIT_TREE:
		_release(true)
