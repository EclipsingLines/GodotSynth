class_name CueLiveSink
extends CueSink
## Plays cue events on AudioSynthPlayer nodes. Frames from the scheduler are relative to cycle 0;
## origin_frame is the players' clock value of cycle 0 (SynthTransport.origin_frame).
##
## A player takes only so many events at once. What does not fit is held here, in order, and sent
## by flush() as the player catches up, so a dense window loses no notes. Params and gain ramps are
## state, so only the newest of them is held: one value per player and param, and the last
## MAX_HELD_RAMPS ramps per player and gain (enough for a fade out and the fade back in), and
## MAX_HELD_DUCKS of "duck", whose dips come in quick succession.

const MAX_HELD_RAMPS := 4
const MAX_HELD_DUCKS := 16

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

## Gain stages a fade has taken over: player -> Array of {stage, from, until}, in clock frames.
var taken: Dictionary = {}

var _warned: Dictionary = {}
var _held: Array[Dictionary] = []   # {player, cost, frame, is_note, send, key, keep}
var _blocked: Dictionary = {}       # players with something in _held: later events queue behind it

## A group with no player of its own (only silent instruments) still gets gain ramps.
func register_group(group: String) -> void:
	if not groups.has(group):
		groups[group] = []

func register_player(group: String, instrument: String, player: AudioSynthPlayer) -> void:
	tracks[group + "/" + instrument] = player
	register_group(group)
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
	if not is_finite(note) or not is_finite(velocity):
		_warn_non_finite(track)
		return
	if not is_instance_valid(tracks[track]):
		return # freed by other code
	var player: AudioSynthPlayer = tracks[track]
	if origin_frame + on_frame < _now(player):
		skipped_notes += 1
		return
	# 3 events: the voice, note on and note off.
	_submit(player, 3 + controls.size(), origin_frame + on_frame, true,
			_send_note.bind(player, track, roundi(note), velocity, origin_frame + on_frame, origin_frame + off_frame, controls))

func param(track: String, name: String, value: float, frame: int) -> void:
	_param(track, name, value, frame, 0)

func param_ramp(track: String, name: String, value: float, frame: int, ramp_frames: int) -> void:
	_param(track, name, value, frame, ramp_frames)

func _param(track: String, name: String, value: float, frame: int, ramp_frames: int) -> void:
	if not tracks.has(track):
		_warn_unknown(track)
		return
	# The player would refuse it: holding it would also push out an older, good value.
	if not is_finite(value):
		_warn_non_finite(track + " " + name)
		return
	if not is_instance_valid(tracks[track]):
		return
	var player: AudioSynthPlayer = tracks[track]
	var at := origin_frame + frame
	var send := player.schedule_parameter.bind(name, value, at)
	if ramp_frames > 0:
		send = player.schedule_parameter_ramp.bind(name, value, maxi(at, 0), ramp_frames)
	_submit(player, 1, at, false, send, "param:" + name, 1)

func gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	_group_ramp(group, gain, frame, ramp_frames, 0)

func layer_gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	_group_ramp(group, gain, frame, ramp_frames, 1)

func level_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	_track_ramp(track, gain, frame, ramp_frames, 2)

func duck_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	_track_ramp(track, gain, frame, ramp_frames, 3)

func pitch_ramp(group: String, scale: float, frame: int, ramp_frames: int) -> void:
	if not groups.has(group):
		_warn_unknown(group)
		return
	for player: Variant in groups[group]:
		if is_instance_valid(player):
			var at := maxi(origin_frame + frame, 0)
			_submit(player, 1, at, false, player.schedule_pitch_scale_ramp.bind(scale, at, ramp_frames), "pitch", MAX_HELD_RAMPS)

func release(group: String, frame: int) -> void:
	for player: Variant in groups.get(group, []):
		# Without a playback nothing sounds, and this must not start one.
		if is_instance_valid(player) and player.has_stream_playback():
			var at := maxi(origin_frame + frame, 0)
			_submit(player, 1, at, false, player.schedule_release_all.bind(at), "release", MAX_HELD_RAMPS)

func _track_ramp(track: String, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
	if not tracks.has(track):
		_warn_unknown(track)
		return
	if not is_finite(gain):
		_warn_non_finite(track + " gain")
		return
	if is_instance_valid(tracks[track]):
		_gain_stage(tracks[track], gain, frame, ramp_frames, stage)

func _group_ramp(group: String, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
	if not groups.has(group):
		_warn_unknown(group)
		return
	if not is_finite(gain):
		_warn_non_finite(group + " gain")
		return
	for player: Variant in groups[group]:
		if is_instance_valid(player):
			_gain_stage(player, gain, frame, ramp_frames, stage)

# Held ramps are counted per stage, so that a sweep of one cannot push out another's.
func _gain_stage(player: AudioSynthPlayer, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
	for span: Dictionary in taken.get(player, []):
		if span["stage"] == stage and origin_frame + frame >= int(span["from"]) and origin_frame + frame < int(span["until"]):
			return
	_submit(player, 1, origin_frame + frame, false,
			player.schedule_gain_ramp.bind(gain, maxi(origin_frame + frame, 0), ramp_frames, stage),
			"gain%d" % stage, MAX_HELD_DUCKS if stage == 3 else MAX_HELD_RAMPS)

## Leaves out the ramps of [param stage] of [param player] that start from clock frame
## [param from] up to [param until]: a fade between cues uses it.
func take_stage(player: AudioSynthPlayer, stage: int, from: int, until: int) -> void:
	if not taken.has(player):
		taken[player] = []
	taken[player].append({"stage": stage, "from": from, "until": until})

## A ramp of a fade between cues, on the player's own clock ([param at], not relative to cycle 0).
func fade_ramp(player: AudioSynthPlayer, gain: float, at: int, ramp_frames: int, stage: int) -> void:
	_submit(player, 1, at, false, player.schedule_gain_ramp.bind(gain, at, ramp_frames, stage),
			"fade", MAX_HELD_DUCKS + 1)

## Sends what has been held back, as far as the players have room. Held notes whose start has
## passed in the meantime are skipped like any other late note.
func flush() -> void:
	if _held.is_empty():
		return
	var waiting := _held
	_held = []
	_blocked.clear()
	for item: Dictionary in waiting:
		if not is_instance_valid(item["player"]):
			continue
		var player: AudioSynthPlayer = item["player"]
		if item["is_note"] and int(item["frame"]) < _now(player):
			skipped_notes += 1
			continue
		_submit(player, item["cost"], item["frame"], item["is_note"], item["send"], item["key"], item["keep"])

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

## keep > 0: at most that many are held per player and key, the oldest making way.
func _submit(player: AudioSynthPlayer, cost: int, frame: int, is_note: bool, send: Callable, key: String = "", keep: int = 0) -> void:
	if not _blocked.has(player) and player.get_free_event_slots() >= cost:
		send.call()
		return
	_blocked[player] = true
	if keep > 0:
		_drop_oldest(player, key, keep - 1)
	_held.append({"player": player, "cost": cost, "frame": frame, "is_note": is_note, "send": send, "key": key, "keep": keep})

# Removes the oldest held items of this player and key until at most `left` remain.
func _drop_oldest(player: AudioSynthPlayer, key: String, left: int) -> void:
	var seen := 0
	for i in range(_held.size() - 1, -1, -1):
		if _held[i]["player"] == player and _held[i]["key"] == key:
			seen += 1
			if seen > left:
				_held.remove_at(i)

func _send_note(player: AudioSynthPlayer, track: String, note_number: int, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	var ctx: SynthNoteContext = player.schedule_note(note_number, velocity, on_frame, off_frame, controls)
	if ctx != null:
		sent_notes += 1
		last_contexts[track] = ctx

## Once per target: a bad value can arrive on every frame.
func _warn_non_finite(what: String) -> void:
	var key := "non-finite " + what
	if _warned.has(key):
		return
	_warned[key] = true
	push_warning("CueLiveSink: NaN or infinity for '" + what + "' ignored")

func _warn_unknown(name: String) -> void:
	if _warned.has(name):
		return
	_warned[name] = true
	push_warning("CueLiveSink: no player for '" + name + "'")
