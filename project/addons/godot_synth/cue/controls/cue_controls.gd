@tool
extends VBoxContainer
## Play, stop and the live controls of one cue: states, stingers, params, volume, tempo and position.
## Everything is made from a cue_controls_target.gd. It does not use EditorInterface; in the editor
## it takes its icons and colours from the editor theme, elsewhere it shows text only.
##
## Play and "Update" are only asked for (signals), because the target's owner knows what to play.
## Nothing is processed while the target plays nothing.

signal play_requested
## The "Update" button: play the newer version of the cue from where this one is.
signal update_requested
## The user set the volume (not while still dragging). For remembering it.
signal volume_committed(db: float)

const TargetScript = preload("res://addons/godot_synth/cue/controls/cue_controls_target.gd")

## Volume in dB. The default is moderate: cues are mixed for a game, not for an editor at night.
const DEFAULT_VOLUME_DB := -12.0
const MIN_VOLUME_DB := -48.0
const MAX_VOLUME_DB := 6.0
const PARAM_STEPS := 1000.0
## Longer state and stinger names are cut on their buttons; the tooltip has the whole name.
const NAME_LENGTH := 16

enum Kind { INFO, WARNING, ERROR }

var target: TargetScript
var play_button: Button
var stop_button: Button
var update_button: Button
var position_label: Label
var tempo_label: Label
var volume_slider: HSlider
var volume_label: Label
var message_label: Label
var note_label: Label
var body: VBoxContainer
var state_box: HFlowContainer
var stinger_box: HFlowContainer
var param_box: VBoxContainer
## Name -> Button, Button, HSlider and Label.
var state_buttons: Dictionary = {}
var stinger_buttons: Dictionary = {}
var param_sliders: Dictionary = {}
var param_values: Dictionary = {}

var _sections: Dictionary = {}   # "States" etc. -> VBoxContainer
var _signature: String = ""
var _message_kind: Kind = Kind.INFO
var _dragging_volume: bool = false
var _dragged: Dictionary = {}   # param name -> true while its slider is held


func _init() -> void:
	var bar := HFlowContainer.new()
	add_child(bar)
	play_button = _make_button(bar, "Play", "Play the cue from the start.")
	play_button.pressed.connect(func() -> void: play_requested.emit())
	stop_button = _make_button(bar, "Stop", "Stop the music.")
	stop_button.pressed.connect(_on_stop)
	stop_button.disabled = true
	update_button = _make_button(bar, "Update",
			"Hear the new version: it starts over with the same state and param values.")
	update_button.pressed.connect(func() -> void: update_requested.emit())
	update_button.visible = false
	position_label = _make_label(bar, "Position: bar and beat.")
	tempo_label = _make_label(bar, "Tempo of the cue.")

	var volume := HBoxContainer.new()
	bar.add_child(volume)
	volume_slider = HSlider.new()
	volume_slider.min_value = MIN_VOLUME_DB
	volume_slider.max_value = MAX_VOLUME_DB
	volume_slider.step = 1.0
	volume_slider.value = DEFAULT_VOLUME_DB
	volume_slider.custom_minimum_size.x = 80.0
	volume_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	volume_slider.tooltip_text = "Volume of the playback here. The game's volume is not changed."
	volume_slider.value_changed.connect(_on_volume_changed)
	volume_slider.drag_started.connect(func() -> void: _dragging_volume = true)
	volume_slider.drag_ended.connect(_on_volume_drag_ended)
	volume.add_child(volume_slider)
	volume_label = _make_label(volume, volume_slider.tooltip_text)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	scroll.custom_minimum_size.y = 48.0
	add_child(scroll)
	body = VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(body)
	message_label = _make_wrapped_label(body)
	note_label = _make_wrapped_label(body)
	state_box = _make_section("States", HFlowContainer.new()) as HFlowContainer
	stinger_box = _make_section("Stingers", HFlowContainer.new()) as HFlowContainer
	param_box = _make_section("Params", VBoxContainer.new()) as VBoxContainer
	_show_volume()


func _ready() -> void:
	# Godot turns processing on at ready, whatever _init() asked for.
	set_process(target != null and target.is_active())
	_apply_theme()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_apply_theme()


func _process(_delta: float) -> void:
	refresh()


func set_target(p_target: TargetScript) -> void:
	if target != null and target.changed.is_connected(rebuild):
		target.changed.disconnect(rebuild)
	target = p_target
	if target != null:
		target.changed.connect(rebuild)
		target.set_volume_db(volume_slider.value)
	rebuild()


## Sets the volume without reporting it as the user's choice. Takes a stored value as it is:
## anything but a finite number gives the default.
func set_volume_db(stored: Variant) -> void:
	var db: float = stored if stored is float or stored is int else NAN
	volume_slider.set_value_no_signal(clampf(db, MIN_VOLUME_DB, MAX_VOLUME_DB) if is_finite(db) else DEFAULT_VOLUME_DB)
	_show_volume()
	if target != null:
		target.set_volume_db(volume_slider.value)


## A line above the controls: what is playing, or why not. "" hides it.
func set_message(text: String, kind: Kind = Kind.INFO) -> void:
	message_label.text = text
	message_label.tooltip_text = text
	message_label.visible = text != ""
	_message_kind = kind
	_colour_message()


## Shows the Update button, and lets it be pressed if `ready_to_play`.
func set_update(shown: bool, ready_to_play: bool = true) -> void:
	if not shown:
		_keep_focus(update_button)
	update_button.visible = shown
	update_button.disabled = not ready_to_play


## Forgets which sliders are held, for when they are taken from the hand without drag_ended.
func end_drags() -> void:
	_dragged.clear()


## Makes the buttons and sliders from the target. While the names and ranges stay the same they
## are kept, so that an update does not move the keyboard focus.
func rebuild() -> void:
	var active := target != null and target.is_active()
	var states := target.get_state_names() if active else PackedStringArray()
	var stingers := target.get_stinger_names() if active else PackedStringArray()
	var params := target.get_param_names() if active else PackedStringArray()
	var ranges: Array[Vector2] = []
	for name: String in params:
		ranges.append(target.get_param_range(name))
	var signature := str([states, stingers, params, ranges])
	if signature != _signature:
		_signature = signature
		_fill(states, stingers, params, ranges)
	stop_button.disabled = not active
	set_process(active)
	if not active:
		note_label.hide()
		set_update(false)
	refresh()


## Reads the state, values and position from the target.
func refresh() -> void:
	var active := target != null and target.is_active()
	position_label.visible = active
	tempo_label.visible = active
	if not active:
		return
	var cycles := maxf(0.0, target.get_position_cycles())
	var beats := maxi(1, target.get_beats_per_bar())
	var beat := mini(int(fposmod(cycles, 1.0) * beats), beats - 1)
	_set_text(position_label, "Bar %d, beat %d" % [int(cycles) + 1, beat + 1])
	_set_text(tempo_label, "%s bpm, %d/bar" % [String.num(target.get_tempo(), 1).trim_suffix(".0"), beats])
	var current := target.get_state()
	var pending := target.get_pending_state()
	for name: String in state_buttons:
		var button: Button = state_buttons[name]
		var waiting := name == pending
		var text := _short(name) + (" (waiting)" if waiting else "")
		if button.button_pressed != (name == current):
			button.set_pressed_no_signal(name == current)
		if button.text != text:
			button.text = text
			button.tooltip_text = _state_tooltip(name, name == current, waiting)
			_set_icon(button, "Time" if waiting else ("Play" if name == current else ""))
		elif button.get_meta("current", false) != (name == current):
			button.tooltip_text = _state_tooltip(name, name == current, waiting)
			_set_icon(button, "Play" if name == current else "")
		button.set_meta("current", name == current)
	for name: String in param_sliders:
		var slider: HSlider = param_sliders[name]
		var value := target.get_param(name)
		# A game may write the param while it is dragged; the hand wins until it lets go.
		if _dragged.has(name):
			value = slider.value
		elif absf(slider.value - value) > slider.step:
			slider.set_value_no_signal(value)
		_set_text(param_values[name], String.num(value, 3))
	var skipped := target.get_skipped_note_count()
	note_label.visible = skipped > 0
	if skipped > 0:
		_set_text(note_label, "%d note%s skipped: the editor could not keep up. A lighter cue, or a less busy editor, helps." \
				% [skipped, "" if skipped == 1 else "s"])


func _fill(states: PackedStringArray, stingers: PackedStringArray, params: PackedStringArray,
		ranges: Array[Vector2]) -> void:
	_keep_focus(body)
	for box: Container in [state_box, stinger_box, param_box]:
		for child: Node in box.get_children():
			box.remove_child(child)
			child.queue_free()
	state_buttons.clear()
	stinger_buttons.clear()
	param_sliders.clear()
	param_values.clear()
	_dragged.clear()
	for name: String in states:
		var button := _make_button(state_box, _short(name), _state_tooltip(name, false, false))
		button.toggle_mode = true
		button.pressed.connect(_on_state.bind(name))
		state_buttons[name] = button
	for name: String in stingers:
		var button := _make_button(stinger_box, _short(name), "Play the stinger \"%s\" on its next beat or bar." % name)
		button.pressed.connect(_on_stinger.bind(name))
		stinger_buttons[name] = button
	for i: int in params.size():
		_add_param(params[i], ranges[i])
	(_sections["States"] as Control).visible = not states.is_empty()
	(_sections["Stingers"] as Control).visible = not stingers.is_empty()
	(_sections["Params"] as Control).visible = not params.is_empty()


# The focus must not vanish with a control that goes away.
func _keep_focus(leaving: Control) -> void:
	if not is_inside_tree():
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus != null and (focus == leaving or leaving.is_ancestor_of(focus)):
		play_button.grab_focus()


func _add_param(name: String, limits: Vector2) -> void:
	var row := HBoxContainer.new()
	param_box.add_child(row)
	var tooltip := "Param \"%s\", %s to %s." % [name, String.num(limits.x, 3), String.num(limits.y, 3)]
	var label := _make_label(row, tooltip)
	label.text = name
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_stretch_ratio = 0.5
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var slider := HSlider.new()
	slider.min_value = limits.x
	slider.max_value = limits.y
	slider.step = (limits.y - limits.x) / PARAM_STEPS if limits.y > limits.x else 0.001
	# A range that does not start on a step must still reach both ends.
	slider.value = target.get_param(name)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.tooltip_text = tooltip
	slider.scrollable = false   # the wheel scrolls the list; it must not change a value on its way
	slider.value_changed.connect(_on_param.bind(name))
	slider.drag_started.connect(func() -> void: _dragged[name] = true)
	slider.drag_ended.connect(func(_changed: bool) -> void: _dragged.erase(name))
	row.add_child(slider)
	var value := _make_label(row, tooltip)
	value.custom_minimum_size.x = 40.0
	param_sliders[name] = slider
	param_values[name] = value


func _on_stop() -> void:
	if target != null:
		target.stop()


func _on_state(name: String) -> void:
	if target != null and target.is_active():
		target.set_state(name)
	# The button toggled itself; it shows what plays, not what was asked for.
	(state_buttons[name] as Button).set_pressed_no_signal(target.get_state() == name)
	refresh()


func _on_stinger(name: String) -> void:
	if target != null and target.is_active():
		target.stinger(name)


func _on_param(value: float, name: String) -> void:
	if target != null and target.is_active():
		target.set_param(name, value)
		refresh()


func _on_volume_changed(db: float) -> void:
	_show_volume()
	if target != null:
		target.set_volume_db(db)
	if not _dragging_volume:
		volume_committed.emit(db)


func _on_volume_drag_ended(_changed: bool) -> void:
	_dragging_volume = false
	volume_committed.emit(volume_slider.value)


func _show_volume() -> void:
	volume_label.text = "%d dB" % int(volume_slider.value)


static func _short(name: String) -> String:
	return name if name.length() <= NAME_LENGTH else name.left(NAME_LENGTH - 1) + "…"


static func _state_tooltip(name: String, current: bool, waiting: bool) -> String:
	if waiting:
		return "The cue switches to \"%s\" on the beat or bar its transition names." % name
	if current:
		return "\"%s\" is playing. Press it to cancel a switch that is waiting." % name
	return "Switch to the state \"%s\"." % name


func _apply_theme() -> void:
	var scale := get_theme_default_base_scale()
	volume_slider.custom_minimum_size.x = 80.0 * scale
	_set_icon(play_button, "Play")
	_set_icon(stop_button, "Stop")
	_set_icon(update_button, "Reload")
	for name: String in state_buttons:
		(state_buttons[name] as Button).text = ""   # refresh() sets the icon again
	_colour_message()
	note_label.add_theme_color_override("font_color", _colour("warning_color"))
	refresh()


func _colour_message() -> void:
	if _message_kind == Kind.INFO:
		message_label.remove_theme_color_override("font_color")
	else:
		message_label.add_theme_color_override("font_color",
				_colour("error_color" if _message_kind == Kind.ERROR else "warning_color"))


func _colour(name: String) -> Color:
	if has_theme_color(name, "Editor"):
		return get_theme_color(name, "Editor")
	return Color(1.0, 0.45, 0.45) if name == "error_color" else Color(1.0, 0.8, 0.3)


func _set_icon(button: Button, icon: String) -> void:
	button.icon = get_theme_icon(icon, "EditorIcons") if icon != "" and has_theme_icon(icon, "EditorIcons") else null


static func _set_text(label: Label, text: String) -> void:
	if label.text != text:
		label.text = text


func _make_section(title: String, box: Container) -> Container:
	var section := VBoxContainer.new()
	section.visible = false
	body.add_child(section)
	var label := Label.new()
	label.text = title
	section.add_child(label)
	section.add_child(box)
	_sections[title] = section
	return box


static func _make_button(parent: Control, text: String, tooltip: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	parent.add_child(button)
	return button


static func _make_label(parent: Control, tooltip: String) -> Label:
	var label := Label.new()
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	parent.add_child(label)
	return label


static func _make_wrapped_label(parent: Control) -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 100.0
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.visible = false
	parent.add_child(label)
	return label
