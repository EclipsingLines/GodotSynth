@tool
extends PanelContainer
# One effect of the rack. It is built for one place in the chain and replaced when
# the chain changes.

const Model := preload("effect_rack_model.gd")
const DRAG_TYPE := "synth_rack_effect"
const RESET := 1
const DUPLICATE := 0
const REMOVE := 2
const OPEN := 3
const MOVE_UP := 4
const MOVE_DOWN := 5
# A card narrower than this has its arrows in the menu only, so that the name fits.
const NARROW := 360.0

# Folded cards by effect, kept while the inspector builds its controls again.
static var folded := {}

var effect: SynthAudioEffect
var index: int
var grip := Label.new()
var enabled_box := CheckBox.new()
var fold_button := Button.new()
var up_button := Button.new()
var down_button := Button.new()
var menu := MenuButton.new()
var body := VBoxContainer.new()
# By parameter or setting name: {slider, spin, option, check, row}.
var controls := {}

var _rack: Control # effect_rack_view.gd, which owns this card
# The parameter or setting whose slider or number is being dragged, and its value
# before: the drag is heard as it goes and becomes one undo step when it ends.
var _held := ""
var _held_from: Variant


func _init(p_rack: Control, p_effect: SynthAudioEffect, p_index: int) -> void:
	_rack = p_rack
	effect = p_effect
	index = p_index
	var box := VBoxContainer.new()
	add_child(box)
	var header := HBoxContainer.new()
	header.add_theme_constant_override(&"separation", 0)
	box.add_child(header)

	grip.text = "≡"
	grip.tooltip_text = "Drag to move"
	grip.mouse_filter = Control.MOUSE_FILTER_STOP
	grip.mouse_default_cursor_shape = Control.CURSOR_MOVE
	grip.custom_minimum_size.x = 16.0 * _rack.editor_scale
	header.add_child(grip)

	enabled_box.tooltip_text = "Enabled. Off: the sound is played without this effect."
	enabled_box.disabled = effect == null or _rack.read_only
	header.add_child(enabled_box)

	fold_button.flat = true
	fold_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	fold_button.clip_text = true
	fold_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(fold_button)
	if effect == null:
		fold_button.text = "(empty slot)"
		fold_button.disabled = true
	else:
		fold_button.text = Model.title(effect.get_class())
		fold_button.tooltip_text = "%s. Click to fold." % effect.get_class()
		var icon := Model.icon_path(effect.get_class())
		if icon != "":
			fold_button.icon = load(icon)

	_header_button(header, up_button, "▲", "Move up", index == 0)
	_header_button(header, down_button, "▼", "Move down", index >= _rack.chain.get_effects().size() - 1)
	up_button.pressed.connect(func() -> void: _rack.move(index, index - 1))
	down_button.pressed.connect(func() -> void: _rack.move(index, index + 1))

	menu.text = "⋮"
	menu.tooltip_text = "More"
	menu.focus_mode = Control.FOCUS_ALL
	header.add_child(menu)
	var popup := menu.get_popup()
	popup.add_item("Move up", MOVE_UP)
	popup.add_item("Move down", MOVE_DOWN)
	popup.add_separator()
	popup.add_item("Duplicate", DUPLICATE)
	popup.add_item("Reset to defaults", RESET)
	popup.add_item("Remove", REMOVE)
	popup.add_item("Open in inspector", OPEN)
	for id: int in [DUPLICATE, RESET, REMOVE]:
		popup.set_item_disabled(popup.get_item_index(id), _rack.read_only or effect == null and id != REMOVE)
	popup.set_item_disabled(popup.get_item_index(OPEN), effect == null)
	popup.set_item_disabled(popup.get_item_index(MOVE_UP), up_button.disabled)
	popup.set_item_disabled(popup.get_item_index(MOVE_DOWN), down_button.disabled)
	_fit(_rack.size.x)
	# Deferred, as the drop is: both take this card away.
	popup.id_pressed.connect(menu_action, CONNECT_DEFERRED)

	grip.set_drag_forwarding(_drag_data, _can_drop, _drop)
	for target: Control in [self, fold_button, enabled_box]:
		target.set_drag_forwarding(Callable(), _can_drop, _drop)

	box.add_child(body)
	if effect == null:
		return
	for row: Dictionary in Model.rows(effect):
		_add_row(row)
	for info: Dictionary in Model.settings(effect):
		_add_setting(info)
	enabled_box.toggled.connect(func(on: bool) -> void:
			_rack.change("Enable effect" if on else "Bypass effect", effect, "enabled", on, not on))
	fold_button.pressed.connect(func() -> void:
			folded[effect.get_instance_id()] = body.visible
			body.visible = not body.visible)
	body.visible = not folded.get(effect.get_instance_id(), false)
	update()


func menu_action(id: int) -> void:
	match id:
		MOVE_UP:
			_rack.move(index, index - 1)
		MOVE_DOWN:
			_rack.move(index, index + 1)
		DUPLICATE:
			_rack.duplicate_effect(index)
		RESET:
			_rack.reset_effect(index)
		REMOVE:
			_rack.remove(index)
		OPEN:
			_rack.open_requested.emit(effect)


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		# The rack's width: a new card's own is not yet the one it will have.
		_fit(_rack.size.x)
	elif what == NOTIFICATION_EXIT_TREE:
		# The inspector shows something else while a value is held.
		_release(true)


func _fit(width: float) -> void:
	var narrow: bool = width > 0.0 and width < NARROW * _rack.editor_scale
	if narrow and (up_button.has_focus() or down_button.has_focus()):
		menu.grab_focus()
	up_button.visible = not narrow
	down_button.visible = not narrow


func _header_button(header: Control, button: Button, text: String, tip: String, off: bool) -> void:
	button.text = text
	button.flat = true
	button.tooltip_text = tip
	button.disabled = off or _rack.read_only
	header.add_child(button)


func _drag_data(_at: Vector2) -> Variant:
	if _rack.read_only:
		return null
	var preview := Label.new()
	preview.text = fold_button.text
	grip.set_drag_preview(preview)
	return {"type": DRAG_TYPE, "rack": _rack.get_instance_id(), "from": index}


func _can_drop(_at: Vector2, data: Variant) -> bool:
	return not _rack.read_only and data is Dictionary and data.get("type") == DRAG_TYPE \
			and data.get("rack") == _rack.get_instance_id()


func _drop(_at: Vector2, data: Variant) -> void:
	_rack.move.call_deferred(data.from, index)


# A row: the name, then what "value" holds. A narrow inspector puts them on two lines.
func _line(label: String, tip: String, mark: Label = null) -> HBoxContainer:
	var line := HFlowContainer.new()
	body.add_child(line)
	var head := HBoxContainer.new()
	head.custom_minimum_size.x = 120.0 * _rack.editor_scale
	head.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.size_flags_stretch_ratio = 0.6
	line.add_child(head)
	var name_label := Label.new()
	name_label.text = label
	name_label.tooltip_text = tip
	name_label.mouse_filter = Control.MOUSE_FILTER_PASS
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(name_label)
	if mark != null:
		head.add_child(mark)
	var value := HBoxContainer.new()
	value.custom_minimum_size.x = 190.0 * _rack.editor_scale
	value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(value)
	return value


func _slider(line: HBoxContainer) -> HSlider:
	var slider := HSlider.new()
	slider.max_value = 1.0
	slider.step = 0.001
	slider.scrollable = false # The wheel scrolls the inspector
	slider.editable = not _rack.read_only
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.custom_minimum_size.x = 40.0 * _rack.editor_scale
	line.add_child(slider)
	return slider


func _spin(line: HBoxContainer, bounds: Vector2, step: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.step = step
	spin.min_value = bounds.x
	spin.max_value = bounds.y
	spin.editable = not _rack.read_only
	spin.get_line_edit().add_theme_constant_override(&"minimum_character_width", 6)
	line.add_child(spin)
	return spin


func _options(line: HBoxContainer, options: PackedStringArray) -> OptionButton:
	var button := OptionButton.new()
	for i in options.size():
		var value := options[i].get_slice(":", 1) if ":" in options[i] else str(i)
		button.add_item(options[i].get_slice(":", 0), value.to_int())
	button.disabled = _rack.read_only
	button.clip_text = true
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(button)
	return button


func _add_row(row: Dictionary) -> void:
	var name: String = row.name
	var parameter: ModulatedParameter = row.parameter
	var mark: Label = null
	if parameter.source != null:
		mark = Label.new()
		mark.text = "~" + Model.source_name(parameter.source)
		mark.tooltip_text = "Modulated by %s. Edit it under Open in inspector." % parameter.source.get_class()
		mark.mouse_filter = Control.MOUSE_FILTER_PASS
		mark.modulate.a = 0.7
	var line := _line(name.capitalize(), name, mark)
	var entry := {"row": row}
	controls[name] = entry
	if not row.options.is_empty():
		entry.option = _options(line, row.options)
		entry.option.item_selected.connect(func(item: int) -> void:
				_edit(float(entry.option.get_item_id(item)), name))
	else:
		entry.slider = _slider(line)
		entry.spin = _spin(line, row.bounds, row.step)
		entry.slider.drag_started.connect(_hold.bind(name))
		entry.slider.value_changed.connect(_on_slid.bind(name))
		entry.slider.drag_ended.connect(func(_changed: bool) -> void: _release())
		entry.spin.value_changed.connect(_edit.bind(name))
		entry.spin.gui_input.connect(_on_spin_input.bind(name))


func _add_setting(info: Dictionary) -> void:
	var name: String = info.name
	var line := _line(name.capitalize(), name)
	var entry := {"setting": info}
	controls[name] = entry
	if info.type == TYPE_BOOL:
		entry.check = CheckBox.new()
		entry.check.disabled = _rack.read_only
		line.add_child(entry.check)
		entry.check.toggled.connect(_edit.bind(name))
	elif info.hint == PROPERTY_HINT_ENUM:
		entry.option = _options(line, info.hint_string.split(","))
		entry.option.item_selected.connect(func(item: int) -> void:
				_edit(entry.option.get_item_id(item), name))
	else:
		var parts: PackedStringArray = info.hint_string.split(",")
		var ranged: bool = info.hint == PROPERTY_HINT_RANGE and parts.size() > 1
		var bounds := Vector2(parts[0].to_float(), parts[1].to_float()) if ranged else Vector2(0.0, 100.0)
		var step: float = parts[2].to_float() if ranged and parts.size() > 2 and parts[2].is_valid_float() \
				else (1.0 if info.type == TYPE_INT else 0.001)
		entry.spin = _spin(line, bounds, step)
		entry.spin.allow_greater = not ranged or "or_greater" in parts
		entry.spin.allow_lesser = not ranged or "or_less" in parts
		entry.spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		entry.spin.value_changed.connect(_edit.bind(name))
		entry.spin.gui_input.connect(_on_spin_input.bind(name))


# What a control edits: [object, property].
func _target(name: String) -> Array:
	var entry: Dictionary = controls[name]
	return [entry.row.parameter, "base_value"] if entry.has("row") else [effect, name]


func _edit(value: Variant, name: String) -> void:
	var target := _target(name)
	var object: Object = target[0]
	var previous: Variant = object.get(target[1])
	if typeof(value) == TYPE_BOOL:
		if value == previous:
			return
	elif is_equal_approx(value, previous):
		return
	if _held != name:
		_rack.change("Set " + name, object, target[1], value, previous)
		return
	object.set(target[1], value)
	if object == effect:
		effect.emit_changed() # The audition strip listens; a parameter tells by itself


func _on_slid(position: float, name: String) -> void:
	var row: Dictionary = controls[name].row
	var value := Model.from_position(position, row.bounds, row.log, row.step)
	_edit(value, name)
	controls[name].spin.set_value_no_signal(value)


# A number is dragged by its arrows, and repeats while one is held down.
func _on_spin_input(event: InputEvent, name: String) -> void:
	var button := event as InputEventMouseButton
	if button != null and button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			_hold(name)
		else:
			_release()


func _hold(name: String) -> void:
	if _held == "" and not _rack.read_only:
		var target := _target(name)
		_held = name
		_held_from = target[0].get(target[1])


# Pressing a number's arrows leaves its text in editing, where it would take
# Ctrl+Z for itself and later write what it still shows.
func _end_editing(spin: SpinBox) -> void:
	var line := spin.get_line_edit()
	if line.is_editing():
		line.text = str(spin.value) # Ending the editing submits the text
		line.unedit()


# gone: the card is leaving, so the step is made when that is over.
func _release(gone: bool = false) -> void:
	if _held == "":
		return
	var name := _held
	_held = ""
	if not gone and controls[name].has("spin"):
		_end_editing(controls[name].spin)
	var target := _target(name)
	var value: Variant = target[0].get(target[1])
	if value == _held_from:
		update()
	elif gone:
		_rack.commit.call_deferred("Set " + name, target[0], target[1], value, _held_from)
	else:
		_rack.change("Set " + name, target[0], target[1], value, _held_from)


func update() -> void:
	if effect == null:
		return
	enabled_box.set_pressed_no_signal(effect.enabled)
	body.modulate.a = 1.0 if effect.enabled else 0.5
	for name: String in controls:
		var entry: Dictionary = controls[name]
		var value: Variant = entry.row.parameter.base_value if entry.has("row") else effect.get(name)
		if entry.has("check"):
			entry.check.set_pressed_no_signal(value)
		elif entry.has("option"):
			entry.option.select(entry.option.get_item_index(roundi(value)))
		elif name == _held:
			if entry.has("slider"): # The slider under the mouse stays where it is
				entry.spin.set_value_no_signal(value)
		else:
			entry.spin.set_value_no_signal(value)
			if entry.has("slider"):
				entry.slider.set_value_no_signal(Model.to_position(value, entry.row.bounds, entry.row.log))
