@tool
extends Node
## What the Sounds dock is heard through: one sound at a time. A SynthConfiguration plays
## through the audition player of the inspector's play strip, a recipe as one baked shot.

const Audition := preload("../audition/audition_player.gd")
const Thumbnail := preload("../thumbnails/sound_thumbnail.gd")

## A voice without an amplitude envelope may never end: everything is cut this long after
## its note was let go.
const RING_SECONDS := 10.0

var _synth := Audition.new()
var _shot := AudioStreamPlayer.new()
var _left := 0.0


func _init() -> void:
	name = "SynthSoundPlayer"
	process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_synth)
	add_child(_shot)


func get_audition() -> Audition:
	return _synth


func get_shot_player() -> AudioStreamPlayer:
	return _shot


## Ends what sounds and plays [param sound]: a note of a configuration, which is
## released by itself, or a shot of a recipe. False when there is nothing to hear.
func play(sound: Resource) -> bool:
	stop()
	var recipe := sound as SynthSfxRecipe
	if recipe != null:
		_shot.stream = recipe.bake(randi(), true)
		if _shot.stream == null:
			return false
		_shot.play()
		return true
	var config := sound as SynthConfiguration
	if config == null:
		return false
	_synth.activate(config)
	if not _synth.can_play():
		return false
	_synth.play_once(Thumbnail.note_of(config), 0.8)
	_left = Audition.gate_times(config).x + RING_SECONDS
	return true


## Stopping a player fades it out, so this does not click.
func stop() -> void:
	_left = 0.0
	_synth.clear()
	_shot.stop()


func _process(delta: float) -> void:
	if _left > 0.0:
		_left -= delta
		if _left <= 0.0:
			_synth.clear()
