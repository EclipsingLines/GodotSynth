extends RefCounted
## The one place where [SynthSfxPlayer] touches audio players: one per part of a
## recipe. To give sounds a position in 2D or 3D, change what this class makes.

var _player: AudioSynthPlayer


func _init(parent: Node, configuration: SynthConfiguration, polyphony: int) -> void:
	_player = AudioSynthPlayer.new()
	# Voices are built here, so that a shot builds nothing.
	_player.polyphony = polyphony
	_player.configuration = configuration
	parent.add_child(_player, false, Node.INTERNAL_MODE_BACK)


func set_output(bus: StringName, volume_db: float) -> void:
	_player.bus = bus
	_player.volume_db = volume_db


## The audio clock, in frames.
func now() -> int:
	return _player.get_mixed_frames()


## Whether a note with this many controls can still be queued before the mixer
## takes the queue, with places left for the note-offs.
func has_room(controls: int) -> bool:
	return _player.get_free_event_slots() >= controls + 32


## Queues a note. Returns null when it could not be queued.
func start(note: int, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> SynthNoteContext:
	return _player.schedule_note(note, velocity, on_frame, off_frame, controls)


func release(context: SynthNoteContext) -> void:
	_player.play_note_off_context(context)


func free_player() -> void:
	if is_instance_valid(_player):
		_player.queue_free()
