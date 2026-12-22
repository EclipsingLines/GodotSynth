@icon("res://addons/godot_synth/icons/synth_resonator.svg")
class_name SynthImpactSounder extends Node
## Turns collision impulses into struck-object notes on the resonator engine.
##
## Add it as a child of a RigidBody2D or RigidBody3D: it reads the body's
## contacts every physics step and leaves the body's own script alone. It turns
## [code]contact_monitor[/code] on and raises [code]max_contacts_reported[/code]
## to at least 16. Under any other parent, call [method report] yourself.
## Harder hits are louder and brighter; larger objects sound lower and ring
## longer. Impacts play without position for now (no panning or distance).

## Emitted for every hit that is played.
signal hit(note: float, velocity: float)

## What an object is made of.
enum Substance {
	WOOD, ## A wooden bar.
	METAL, ## A metal bar.
	GLASS, ## Glass.
	BELL, ## A bell.
	MEMBRANE, ## A drum skin.
	TUBE, ## A tube closed at one end.
}

## Per [enum Substance]: material value, decay in seconds, brightness and noise of the sound.
const SOUNDS: Array[Array] = [
	[0.0, 0.5, 0.5, 0.3],
	[1.0, 2.0, 0.7, 0.2],
	[2.0, 1.5, 0.75, 0.15],
	[3.0, 5.0, 0.7, 0.1],
	[4.0, 0.4, 0.45, 0.5],
	[5.0, 1.2, 0.6, 0.2],
]

## What the object is made of. Read when the node enters the tree.
@export var substance: Substance = Substance.WOOD
## Size relative to the reference: 2.0 sounds an octave lower and rings twice as
## long. Read when the node enters the tree.
@export_range(0.1, 10.0, 0.01, "or_greater") var object_size: float = 1.0
## MIDI note of an object of size 1.
@export_range(24.0, 96.0, 0.1) var base_note: float = 67.0
## Impulses below this are silent. 0 uses the default for the body's dimension
## (2D physics works in pixels, so its impulses are far larger than in 3D).
@export var min_impulse: float = 0.0
## Impulse that plays at full velocity. 0 uses the default.
@export var full_impulse: float = 0.0
## Limit on hits per second, for rattling and sliding objects.
@export_range(1.0, 60.0, 0.1) var max_hits_per_second: float = 12.0
## Optional shared player, so that many bodies don't each own voices. Its
## configuration is used as it is: [member substance] and the size's decay are
## then ignored. Without one, the node creates its own.
@export var player: AudioSynthPlayer
## Voices of the player this node creates.
@export_range(1, 32) var polyphony: int = 4

## Seconds at the start in which contacts are not hits, as those there when the scene starts.
const SETTLE_SECONDS := 0.1
## The least max_contacts_reported the node sets on its body, enough for a box in a stack:
## contacts past the limit are not reported, and which ones are left out changes from step to step.
const MIN_CONTACTS := 16

var _age := 0.0
var _clock := 0.0
var _last_hit := -INF
var _previous_impulse := 0.0


func _ready() -> void:
	if player == null:
		player = AudioSynthPlayer.new()
		player.polyphony = polyphony
		player.configuration = make_configuration()
		add_child(player)
	_watch_contacts(get_parent())


func _physics_process(_delta: float) -> void:
	var body := get_parent()
	if body is RigidBody2D:
		var state_2d := PhysicsServer2D.body_get_direct_state((body as RigidBody2D).get_rid())
		if state_2d == null or (body as RigidBody2D).sleeping:
			return
		_watch_contacts(body)
		var sum_2d := 0.0
		for i in state_2d.get_contact_count():
			sum_2d += state_2d.get_contact_impulse(i).length()
		_feel(sum_2d, state_2d.total_gravity.length(), state_2d.inverse_mass, state_2d.step, 40.0, 800.0)
	elif body is RigidBody3D:
		var state_3d := PhysicsServer3D.body_get_direct_state((body as RigidBody3D).get_rid())
		if state_3d == null or (body as RigidBody3D).sleeping:
			return
		_watch_contacts(body)
		var sum_3d := 0.0
		for i in state_3d.get_contact_count():
			sum_3d += state_3d.get_contact_impulse(i).length()
		_feel(sum_3d, state_3d.total_gravity.length(), state_3d.inverse_mass, state_3d.step, 0.5, 10.0)


# Without this the physics server reports no contacts. Only writes what differs:
# setting max_contacts_reported drops the contacts of the step.
func _watch_contacts(body: Node) -> void:
	if body is RigidBody2D or body is RigidBody3D:
		if not body.get(&"contact_monitor"):
			body.set(&"contact_monitor", true)
		if body.get(&"max_contacts_reported") < MIN_CONTACTS:
			body.set(&"max_contacts_reported", MIN_CONTACTS)


# Takes away the impulse that only holds the body up against gravity, so a
# heavy body does not sound for resting, then looks for a hit. A rise below one
# step of the body's weight (a speed change under g * step) is the solver's
# jitter: in a stack it is far above the impulse limits.
func _feel(impulse: float, gravity: float, inverse_mass: float, step: float, default_min: float, default_full: float) -> void:
	var support := gravity * step / inverse_mass if inverse_mass > 0.0 else 0.0
	var excess := maxf(impulse - support, 0.0)
	_age += step
	if _age <= SETTLE_SECONDS or excess - _previous_impulse < support:
		_clock += step
		_previous_impulse = excess
		return
	report(excess, step, default_min, default_full)


## The sound of this object.
func make_configuration() -> ResonatorSynthConfiguration:
	var sound: Array = SOUNDS[substance]
	var config := ResonatorSynthConfiguration.new()
	config.mode = ResonatorEngine.MODE_MODAL
	config.material = sound[0]
	config.decay = sound[1] * clampf(object_size, 0.25, 4.0)
	config.brightness = sound[2]
	config.noise = sound[3]
	return config


## The note an object of [member object_size] plays, within 0..127.
func get_note() -> float:
	var note := base_note - 12.0 * log(maxf(object_size, 0.01)) / log(2.0)
	return clampf(note, 0.0, 127.0) if is_finite(note) else clampf(base_note, 0.0, 127.0)


## For bodies the node does not read itself: call once per physics step with the
## sum of the contact impulses. Only a rise of the impulse is a hit, so a body
## resting on the floor stays silent.
func report(impulse: float, step: float, default_min: float, default_full: float) -> void:
	_clock += step
	var rise := impulse - _previous_impulse
	_previous_impulse = impulse
	var low := min_impulse if min_impulse > 0.0 else default_min
	var high := full_impulse if full_impulse > 0.0 else default_full
	if rise < low or _clock - _last_hit < 1.0 / max_hits_per_second:
		return
	_last_hit = _clock
	strike(clampf(lerpf(0.1, 1.0, (rise - low) / maxf(high - low, 0.001)), 0.1, 1.0))


## Plays one hit. The note is one-shot: it ends when the object has rung out.
func strike(velocity: float) -> void:
	if player == null:
		return
	var context := player.get_context()
	if context == null:
		return
	var note := get_note()
	context.note_on_deferred(note, velocity)
	hit.emit(note, velocity)
