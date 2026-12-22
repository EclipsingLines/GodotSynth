class_name CueLiveSink
extends CueSink
## Plays cue events on AudioSynthPlayer nodes. Frames from the scheduler are relative to cycle 0;
## origin_frame is the players' clock value of cycle 0 (SynthTransport.origin_frame).
##
## A player takes only so many events at once. What does not fit is held here, in order, and sent
## by flush() as the player catches up, so a dense window loses nothing.

var tracks: Dictionary = {} # "group/instrument" -> AudioSynthPlayer
var groups: Dictionary = {} # group -> Array[AudioSynthPlayer]
var origin_frame: int = 0
## Returns the current audio clock in frames (int), on the same scale as origin_frame.
## Default: the mixed_frames of the note's own player.
var clock: Callable = Callable()
## Notes dropped because their start frame had already passed (see note()).
var skipped_notes: int = 0
## Notes handed to a player.
var sent_notes: int = 0
## The last SynthNoteContext returned per track by schedule_note (diagnostics and tests).
var last_contexts: Dictionary = {}

var _warned: Dictionary = {}
var _held: Array[Dictionary] = []   # {player, cost, frame, is_note, send}
var _blocked: Dictionary = {}       # players with something in _held: later events queue behind it

func register_player(group: String, instrument: String, player: AudioSynthPlayer) -> void:
	tracks[group + "/" + instrument] = player
	if not groups.has(group):
		groups[group] = []
	groups[group].append(player)

## A note whose start frame has already passed (the main thread stalled for longer than the
## lookahead) is skipped, or every missed note would sound at once when the game resumes. This
## also goes for a long held note that would still be sounding: a sink cannot tell a sustained
## pad from a drum hit with a long step, and starting either late is audibly off the beat. It is
## heard again from its next onset. Params and gain ramps are never skipped: they are state.
func note(track: String, note: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	if not tracks.has(track):
		_warn_unknown(track)
		return
	if origin_frame + on_frame < 0:
		return
	var player: AudioSynthPlayer = tracks[track]
	if origin_frame + on_frame < _now(player):
		skipped_notes += 1
		return
	# 3 events: the voice, note on and note off.
	_submit(player, 3 + controls.size(), origin_frame + on_frame, true,
			_send_note.bind(player, track, roundi(note), velocity, origin_frame + on_frame, origin_frame + off_frame, controls))

func param(track: String, name: String, value: float, frame: int) -> void:
	if not tracks.has(track):
		_warn_unknown(track)
		return
	var player: AudioSynthPlayer = tracks[track]
	# One event per voice.
	_submit(player, player.polyphony, origin_frame + frame, false,
			player.schedule_parameter.bind(name, value, origin_frame + frame))

func gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	if not groups.has(group):
		_warn_unknown(group)
		return
	for player: AudioSynthPlayer in groups[group]:
		_submit(player, 1, origin_frame + frame, false,
				player.schedule_gain_ramp.bind(gain, origin_frame + frame, ramp_frames))

## Sends what has been held back, as far as the players have room. Held notes whose start has
## passed in the meantime are skipped like any other late note.
func flush() -> void:
	if _held.is_empty():
		return
	var waiting := _held
	_held = []
	_blocked.clear()
	for item: Dictionary in waiting:
		var player: AudioSynthPlayer = item["player"]
		if item["is_note"] and int(item["frame"]) < _now(player):
			skipped_notes += 1
			continue
		_submit(player, item["cost"], item["frame"], item["is_note"], item["send"])

func get_held_count() -> int:
	return _held.size()

## The earliest start frame still held (player clock), or -1 when nothing is held.
func get_first_held_frame() -> int:
	var first := -1
	for item: Dictionary in _held:
		if first < 0 or int(item["frame"]) < first:
			first = item["frame"]
	return first

## Forgets what is held: the players it was meant for have been restarted or stopped.
func clear_held() -> void:
	_held.clear()
	_blocked.clear()

func _now(player: AudioSynthPlayer) -> int:
	return int(clock.call()) if clock.is_valid() else player.get_mixed_frames()

func _submit(player: AudioSynthPlayer, cost: int, frame: int, is_note: bool, send: Callable) -> void:
	if not _blocked.has(player) and player.get_free_event_slots() >= cost:
		send.call()
		return
	_blocked[player] = true
	_held.append({"player": player, "cost": cost, "frame": frame, "is_note": is_note, "send": send})

func _send_note(player: AudioSynthPlayer, track: String, note_number: int, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	var ctx: SynthNoteContext = player.schedule_note(note_number, velocity, on_frame, off_frame, controls)
	if ctx != null:
		sent_notes += 1
		last_contexts[track] = ctx

func _warn_unknown(name: String) -> void:
	if _warned.has(name):
		return
	_warned[name] = true
	push_warning("CueLiveSink: no player for '" + name + "'")
