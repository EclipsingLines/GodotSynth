class_name SynthImpactSounder extends Node
## Turns collision impulses into struck-object notes on the resonator engine.
##
## Use impact_body_2d.gd / impact_body_3d.gd on a RigidBody, or call
## [method report] from your own [code]_integrate_forces[/code].
## Harder hits are louder and brighter; larger objects sound lower and ring
## longer. Impacts play without position for now (no panning or distance).

## Emitted for every hit that is played.
signal hit(note: float, velocity: float)

enum Substance { WOOD, METAL, GLASS, BELL, MEMBRANE, TUBE }

# Per Substance: material value, decay in seconds, brightness, noise.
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
## Impulses below this are silent. 0 uses the body script's default (2D physics
## works in pixels, so its impulses are far larger than in 3D).
@export var min_impulse: float = 0.0
## Impulse that plays at full velocity. 0 uses the body script's default.
@export var full_impulse: float = 0.0
## Limit on hits per second, for rattling and sliding objects.
@export_range(1.0, 60.0, 0.1) var max_hits_per_second: float = 12.0
## Optional shared player, so that many bodies don't each own voices. Its
## configuration is used as it is: [member substance] and the size's decay are
## then ignored. Without one, the node creates its own.
@export var player: AudioSynthPlayer
## Voices of the player this node creates.
@export_range(1, 32) var polyphony: int = 4

var _clock := 0.0
var _last_hit := -INF
var _previous_impulse := 0.0


func _ready() -> void:
	if player == null:
		player = AudioSynthPlayer.new()
		player.polyphony = polyphony
		player.configuration = make_configuration()
		add_child(player)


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


## The note an object of [member object_size] plays.
func get_note() -> float:
	return base_note - 12.0 * log(maxf(object_size, 0.01)) / log(2.0)


## Call once per physics step with the sum of the contact impulses. Only a rise
## of the impulse is a hit, so a body resting on the floor stays silent.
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
