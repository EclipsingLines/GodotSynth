@tool
extends VBoxContainer
# The controls at the top of a SynthConfiguration's inspector. It owns no audio:
# everything goes to the plugin's one preview player.

const Keys := preload("audition_keys.gd")
const Audition := preload("audition_player.gd")
const Piano := preload("audition_piano.gd")
const View := preload("../view/sound_view.gd")

const PLAY_SOURCE := "play"
const LIVE_HELP := "Base values (and effect base values) change the playing notes at once.\nAny other edit, and anything in the master effect chain, restarts the held or last note."

var _audition: Audition
var _config: SynthConfiguration
var _scale: float

var piano: Piano
var play_button: Button
var once_button: Button
var loop_button: Button
var stop_button: Button
var down_button: Button
var up_button: Button
var velocity_slider: HSlider
var midi_button: CheckBox
var _octave_label: Label


func _init(p_audition: Audition, p_config: SynthConfiguration, p_scale: float) -> void:
	_audition = p_audition
	_config = p_config
	_scale = p_scale

	var row := HFlowContainer.new()
	add_child(row)
	play_button = _button(row, "Play", "Sounds the last note while held.")
	once_button = _button(row, "Once", "Plays the last note once.")
	loop_button = _button(row, "Loop", "Repeats the last note.")
	loop_button.toggle_mode = true
	stop_button = _button(row, "Stop", "Silences everything, release and effect tails included.")

	var octave := HBoxContainer.new()
	row.add_child(octave)
	down_button = _button(octave, "<", "Octave down (Z)")
	_octave_label = Label.new()
	octave.add_child(_octave_label)
	up_button = _button(octave, ">", "Octave up (X)")

	var loudness := HBoxContainer.new()
	loudness.tooltip_text = "Velocity of the mouse, computer keys, Play, Once and Loop. MIDI sends its own."
	row.add_child(loudness)
	var label := Label.new()
	label.text = "Vel"
	loudness.add_child(label)
	velocity_slider = HSlider.new()
	velocity_slider.min_value = 0.05
	velocity_slider.max_value = 1.0
	velocity_slider.step = 0.01
	velocity_slider.focus_mode = Control.FOCUS_NONE
	velocity_slider.custom_minimum_size = Vector2(60.0 * _scale, 0.0)
	velocity_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	velocity_slider.tooltip_text = loudness.tooltip_text
	loudness.add_child(velocity_slider)

	midi_button = CheckBox.new()
	midi_button.text = "MIDI"
	midi_button.focus_mode = Control.FOCUS_NONE
	midi_button.tooltip_text = "Play this sound from the connected MIDI inputs."
	row.add_child(midi_button)

	piano = Piano.new(_audition, _config, _scale)
	piano.tooltip_text = "Click or drag to play. When the keys have focus, the A and W rows play too, Z and X change the octave.\n" + LIVE_HELP
	add_child(piano)
	tooltip_text = LIVE_HELP
	add_child(View.new(_audition, _config, _scale))

	play_button.button_down.connect(_on_play_down)
	play_button.button_up.connect(_audition.note_off.bind(PLAY_SOURCE))
	once_button.pressed.connect(_on_once)
	loop_button.toggled.connect(_on_loop)
	stop_button.pressed.connect(_audition.stop_all)
	down_button.pressed.connect(_audition.shift_octave.bind(-1))
	up_button.pressed.connect(_audition.shift_octave.bind(1))
	velocity_slider.value_changed.connect(_on_velocity)
	midi_button.toggled.connect(_audition.set_midi_enabled)


func get_configuration() -> SynthConfiguration:
	return _config


func _enter_tree() -> void:
	_audition.state_changed.connect(_refresh)
	_audition.attach(self)
	_refresh()


func _exit_tree() -> void:
	# On editor quit the player can be freed before the inspector is.
	if not is_instance_valid(_audition):
		return
	_audition.state_changed.disconnect(_refresh)
	_audition.note_off(PLAY_SOURCE)
	_audition.detach(self)


func _notification(what: int) -> void:
	if not is_instance_valid(_audition):
		return
	match what:
		NOTIFICATION_THEME_CHANGED:
			_apply_icons()
		NOTIFICATION_WM_WINDOW_FOCUS_OUT, NOTIFICATION_APPLICATION_FOCUS_OUT:
			_audition.note_off(PLAY_SOURCE)
		NOTIFICATION_VISIBILITY_CHANGED:
			if not is_visible_in_tree():
				_audition.note_off(PLAY_SOURCE)


func _button(parent: Control, text: String, help: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = help
	# Focus stays on the keys, or wherever the user is typing.
	button.focus_mode = Control.FOCUS_NONE
	parent.add_child(button)
	return button


func _apply_icons() -> void:
	for pair: Array in [[play_button, "Play"], [loop_button, "Loop"], [stop_button, "Stop"]]:
		if has_theme_icon(pair[1], "EditorIcons"):
			(pair[0] as Button).icon = get_theme_icon(pair[1], "EditorIcons")


func _refresh() -> void:
	var active := _audition.get_configuration() == _config
	loop_button.set_pressed_no_signal(active and _audition.loop_enabled)
	midi_button.set_pressed_no_signal(_audition.midi_enabled)
	velocity_slider.set_value_no_signal(_audition.velocity)
	_octave_label.text = Keys.note_name(_audition.base_note)
	piano.queue_redraw()


func _on_play_down() -> void:
	_audition.activate(_config)
	_audition.note_on(PLAY_SOURCE, _audition.last_note, _audition.velocity)


func _on_once() -> void:
	_audition.activate(_config)
	_audition.play_once(_audition.last_note, _audition.velocity)


func _on_loop(enabled: bool) -> void:
	_audition.activate(_config)
	_audition.set_loop_enabled(enabled)


func _on_velocity(value: float) -> void:
	_audition.velocity = value
