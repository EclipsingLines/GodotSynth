extends Node3D
## An engine hum that drives around the listener: an [AudioSynthPlayer] heard through an
## [AudioStreamPlayer3D] that moves. The slider, or the up and down arrows, set its speed;
## with Doppler tracking the pitch rises while it comes closer and falls as it leaves.

const RADIUS := 12.0
const CENTRE := Vector3(0, 0, -7)   # off the listener, or it would never come closer
const MAX_SPEED := 40.0
const SAW := 3     # waveform numbers of the oscillator
const PULSE := 6

## Metres per second along the circle.
@export_range(0.0, 40.0) var speed: float = 14.0

var synth: AudioSynthPlayer
var car: MeshInstance3D
var speaker: AudioStreamPlayer3D
var _angle := 0.0
var _slider: HSlider
var _label: Label

func _ready() -> void:
	_build_world()
	_build_controls()

	speaker = AudioStreamPlayer3D.new()
	speaker.unit_size = 6.0
	speaker.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP
	car.add_child(speaker)

	synth = AudioSynthPlayer.new()
	synth.configuration = _engine_sound()
	add_child(synth)
	synth.set_host(speaker)   # or set host_path in the inspector
	synth.get_context().note_on(38, 0.8)

func _physics_process(delta: float) -> void:
	_angle = fposmod(_angle + speed / RADIUS * delta, TAU)
	car.position = CENTRE + Vector3(sin(_angle), 0.0, cos(_angle)) * RADIUS

func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_pressed() and event is InputEventKey:
		match (event as InputEventKey).keycode:
			KEY_UP:
				_slider.value += 2.0
			KEY_DOWN:
				_slider.value -= 2.0

func _engine_sound() -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	var waveform := ModulatedParameter.new()
	waveform.base_value = 0.5
	sound.waveform_modulation = waveform
	var amplitude := ModulatedParameter.new()
	amplitude.base_value = 0.5
	amplitude.mod_amount = 0.0
	sound.amplitude_modulation = amplitude
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.3
	sound.pulse_width_modulation = width
	sound.bottom_waveform = SAW
	sound.middle_waveform = PULSE
	sound.top_waveform = SAW
	var filter := LowPassFilter.new()
	filter.cutoff_base_value = 900.0
	var chain := EffectChain.new()
	chain.add_effect(filter)
	sound.effect_chain = chain
	return sound

func _build_world() -> void:
	var camera := Camera3D.new()
	camera.position = Vector3(0, 30, 8)
	add_child(camera)
	camera.look_at(Vector3(0, 0, -5))
	camera.current = true
	# The ears stay on the ground at the middle, looking the way the camera does.
	var ears := AudioListener3D.new()
	add_child(ears)
	ears.make_current()
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-60, 30, 0)
	add_child(light)
	add_child(_ball(0.6, Color(0.3, 0.6, 1.0)))
	car = _ball(1.0, Color(1.0, 0.5, 0.2))
	car.name = "Car"
	car.position = CENTRE + Vector3(0, 0, RADIUS)
	add_child(car)

func _ball(radius: float, colour: Color) -> MeshInstance3D:
	var mesh := SphereMesh.new()
	mesh.radius = radius
	mesh.height = 2.0 * radius
	var material := StandardMaterial3D.new()
	material.albedo_color = colour
	mesh.material = material
	var ball := MeshInstance3D.new()
	ball.mesh = mesh
	return ball

func _build_controls() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var box := VBoxContainer.new()
	box.position = Vector2(20, 20)
	layer.add_child(box)
	_label = Label.new()
	box.add_child(_label)
	_slider = HSlider.new()
	_slider.custom_minimum_size = Vector2(320, 24)
	_slider.max_value = MAX_SPEED
	_slider.value = speed
	_slider.focus_mode = Control.FOCUS_NONE   # the arrows are ours
	_slider.value_changed.connect(_set_speed)
	box.add_child(_slider)
	_set_speed(speed)

func _set_speed(value: float) -> void:
	speed = value
	_label.text = "The blue ball listens, the orange one hums. Speed: %d m/s (slider or up/down)" % roundi(speed)
