@tool
extends Node
## What the Sounds dock is heard through: one sound at a time. A SynthConfiguration plays
## through the audition player of the inspector's play strip, a recipe as one baked shot.

const Audition := preload("../audition/audition_player.gd")
const Thumbnail := preload("../thumbnails/sound_thumbnail.gd")

## A voice without an amplitude envelope may never end: everything is cut this long after
## its note was let go.
const RING_SECONDS := 10.0
## The least time a stopped player rests. A mix of the audio driver need not mix a new
## block, so one of them is not enough to know that the fade is done.
const FADE_MSEC := 100

# Two, used in turn: a stopped player fades out in the next mix, and one that starts
# another note before that cuts its old sound off with a click.
var _synths: Array[Audition] = [Audition.new(), Audition.new()]
var _stopped_at: Array[int] = [-1, -1] # Ticks in msec, -1 for never.
var _current := 0
# The sound asked for while both players were still fading out.
var _waiting: SynthConfiguration
var _shot := AudioStreamPlayer.new()
var _left := 0.0


func _init() -> void:
	name = "SynthSoundPlayer"
	process_mode = Node.PROCESS_MODE_ALWAYS
	for synth: Audition in _synths:
		add_child(synth)
	add_child(_shot)


## The audition player of the last note.
func get_audition() -> Audition:
	return _synths[_current]


func get_auditions() -> Array[Audition]:
	return _synths


func get_shot_player() -> AudioStreamPlayer:
	return _shot


## Whether a note waits for a player that has faded out.
func is_waiting() -> bool:
	return _waiting != null


## Ends what sounds and plays [param sound]: a note of a configuration, which is
## released by itself, or a shot of a recipe. False when there is nothing to hear.
## After quick calls a note starts only once the sound before has faded.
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
	if config == null or config.create_engine() == null:
		return false
	_waiting = config
	_start_waiting()
	return true


## Stopping a player fades it out.
func stop() -> void:
	_waiting = null
	_left = 0.0
	for i in _synths.size():
		_end(i)
	# Locked for the same reason as in _end().
	AudioServer.lock()
	_shot.stop()
	AudioServer.unlock()


func _process(delta: float) -> void:
	if _waiting != null:
		_start_waiting()
	if _left > 0.0:
		_left -= delta
		if _left <= 0.0:
			_end(_current)


func _start_waiting() -> void:
	for i: int in [1 - _current, _current]:
		if not _has_faded(i):
			continue
		var config := _waiting
		_waiting = null
		_current = i
		_synths[i].activate(config)
		_synths[i].play_once(Thumbnail.note_of(config), 0.8)
		_left = Audition.gate_times(config).x + RING_SECONDS
		return


func _end(i: int) -> void:
	if _synths[i].get_configuration() != null:
		# A stop that lands while the mixer is in a block ends the sound without the
		# fade. Locked, it lands between two blocks.
		AudioServer.lock()
		_synths[i].clear()
		AudioServer.unlock()
		_stopped_at[i] = Time.get_ticks_msec()


# Rested, and the audio thread has mixed since the player was stopped, as
# AudioSynthPlayer asks before it lets go of a stopped playback.
func _has_faded(i: int) -> bool:
	if _stopped_at[i] < 0:
		return true
	# The time passed first: held up in between, the answer is no, and is asked again.
	var passed := Time.get_ticks_msec() - _stopped_at[i]
	return passed >= FADE_MSEC and AudioServer.get_time_since_last_mix() * 1000.0 < passed - 1
