class_name CueDeck
extends RefCounted
## What belongs to one running cue of a [CuePlayer]: its players, their clock, the conductor and
## the sink. The player has one deck that is current, one more while [method CuePlayer.change_cue]
## waits for its boundary, and the old ones while they fade or ring out.
##
## [b]The fade's gain stage.[/b] A player has four gains that multiply, and a cue writes them for
## state crossfades (0), layers (1), bound gains (2) and ducking (3). A fade between cues needs one
## that the cue leaves alone while it runs: 1 for a player whose group is no layer, else 2 if its
## instrument's gain is not bound, else 3, and the cue's own dips on that player are left out for
## the time of the fade.

## The points of a fade's curve: straight ramps between them.
const FADE_SEGMENTS := 16
## The ramp that ends a cue which may not ring out any longer.
const KILL_FRAMES := 2048
## The ramp to silence of a cue that is taken over in the middle of a wind-down without a fade.
const CUT_FRAMES := 1024
## A change of gain is queued this far ahead of the clock at least.
const SOON_FRAMES := 1024
## An old cue is over after this long without a sound, in seconds.
const QUIET_SEC := 1.5
## And at most this long after its end, whatever still sounds.
const TAIL_SEC := 20.0
const _SILENT := 0.0005

var sink: CueLiveSink
## The player's catalog, with the instruments the cue carries itself.
var catalog: CueCatalog
var conductor: CueConductor
var transport: SynthTransport
var players: Dictionary = {} # "group/instrument" -> AudioSynthPlayer
var pairs: Dictionary = {}
var clock_player: AudioSynthPlayer
var max_cps: float = INF
var log_seen: int = 0
var announce: Array[Dictionary] = []
## The cycle the music started on: 0 but after [method CuePlayer.play_from].
var from_cycle: float = 0.0
## What the run was started with by [method CuePlayer.play_from], as CueResume.read() returns it,
## {} for play() and a change of cue. The editor's session recorder reads it.
var start_data: Dictionary = {}
## The cue's source text.
var source: String = ""
## The file it came from, "" for text given by the game.
var path: String = ""
## The newest text of that cue, where it was saved after this deck was built, else "".
var newer: String = ""
## The tuning its instruments play in now: a copy, so that the game's amount can move it.
var tuned: SynthTuning
## The seed the cue was loaded with.
var seed: int = 0
## The cycle up to which the conductor has made its windows.
var made_to: float = 0.0
## No window is made past this cycle.
var cap: float = INF
## Set by the scheduling when answers about the notes to come no longer hold.
var changed: bool = false
## The scheduled notes while the deck waits for its turn, for the [CueMusicClock].
var windows: Array[Dictionary] = []
var cue: CueFile
## Params that change_cue() was given: the old cue's values do not replace them.
var given: Dictionary = {}
## Of a change: its options. Of one that is asked for while another can no longer be withdrawn,
## until it starts: the values of the params it is to take over.
var options: Dictionary = {}
var carried: Dictionary = {}
## Set once a release of the notes is queued in a player: it cannot be taken back.
var release_sent: bool = false
## This deck's clock minus the clock of the deck it follows.
var offset: int = 0
## The frame of this deck's clock at which it stops playing, -1 while it goes on.
var end_frame: int = -1

var _released: bool = false
var _die_frame: int = -1
var _quiet_from: int = -1
var _ramps: Array[Dictionary] = [] # fade ramps not yet sent: {frame, length, gain}
var _sent_frame: int = -1          # the start of the last fade ramp sent
var _sent_starts: Array[int] = []  # and of every one sent
var _fade_in_from: int = 0
var _fade_in_length: int = 0
var _fade_in_due: int = 0          # the length of a fade_in_at_start() that is not placed yet
var _fade_from: int = -1           # where this deck's fade out begins
var _fade_end: int = -1            # and ends
var _fade_gain: float = 1.0        # from this gain

## The players of the cue and the one that only counts time, without those freed by other code.
func all_players() -> Array:
	return (players.values() + [clock_player]).filter(func(p: Variant) -> bool: return is_instance_valid(p))

## The nodes this deck added to its CuePlayer.
func nodes() -> Array:
	var out := all_players()
	if is_instance_valid(transport):
		out.append(transport)
	return out

## Back to the start of the cue, for play().
func rewind() -> void:
	log_seen = 0
	from_cycle = 0.0
	start_data = {}
	made_to = 0.0
	cap = INF
	end_frame = -1
	announce.clear()
	windows.clear()
	_released = false
	release_sent = false
	_die_frame = -1
	_quiet_from = -1
	_ramps.clear()
	_sent_frame = -1
	_sent_starts.clear()
	_fade_from = -1
	_fade_end = -1
	_fade_in_length = 0
	_fade_in_due = 0
	if sink != null:
		sink.taken.clear()

## For CueScheduler.on_window while the deck waits.
func collect(entries: Array[Dictionary], to_c: float) -> void:
	windows.append({"to": to_c, "entries": entries})

## Sends what was held back, then schedules everything up to the lookahead horizon, or
## `at_least_sec` ahead if that is further.
func pump(at_least_sec: float = 0.0) -> void:
	if transport.reanchor_if_unscheduled():
		sink.origin_frame = transport.origin_frame
	sink.flush()
	schedule_window(at_least_sec)
	if _fade_in_due > 0 and made_to > from_cycle:
		_place_fade_in()
	_send_ramps(at_least_sec)
	if end_frame >= 0 and not _released and made_to >= cap:
		_release()

func schedule_window(at_least_sec: float = 0.0) -> void:
	if not conductor.has_tempo_changes():
		_schedule_next(at_least_sec)
		return
	# A tempo that went up inside a window leaves it short of the horizon: ask again. The players
	# are told once the window is scheduled, when the tempo up to its end is final.
	for i in 4:
		if not _schedule_next(at_least_sec):
			break
		transport.send_tempo()

# One window from the transport; false if there was none.
func _schedule_next(at_least_sec: float) -> bool:
	var w := transport.poll_window(at_least_sec)
	# From where the conductor is, not from the window: a cap that was lifted leaves no gap.
	var to := minf(w.to_cycle, cap)
	if to > made_to:
		conductor.process_window(made_to, to)
		made_to = to
		# log_seen counts all entries ever recorded; the conductor drops old ones.
		var log := conductor.get_log()
		var dropped := conductor.get_log_dropped()
		for i in range(maxi(0, log_seen - dropped), log.size()):
			var e: Dictionary = log[i]
			if e["type"] == "request" and e.has("when_line"):
				changed = true
			elif e["type"] == "stutter":
				changed = true
			elif e["type"] == "layer":
				changed = true # its notes are now reported, or no longer
			elif e["type"] == "switch":
				# A state that was left and, the game changing its mind during the outro, is
				# entered anew has not changed.
				if e["from"] != e["to"]:
					announce.append({"cycle": e["cycle"], "from": e["from"], "to": e["to"]})
				changed = true
			elif e["type"] == "section":
				announce.append({"cycle": e["cycle"], "state": e["state"], "section": e["section"]})
				changed = true
		log_seen = dropped + log.size()
	return not w.is_empty()

# Releases every note at end_frame, also those whose note-off lies far behind it.
#
# A deck that is winding down has sent notes that start later than they stand in the music, some
# after end_frame. Releasing does not stop those: the deck is silenced at end_frame instead, at a
# gain of 0 so that nothing clicks.
func _release() -> void:
	var cut := conductor.is_winding()
	if cut and _fade_from < 0 and not is_ending():
		var from := maxi(transport.now_frame() + SOON_FRAMES, end_frame - CUT_FRAMES)
		if from < end_frame:
			fade_out(from, end_frame - from)
			_send_ramps(float(end_frame - transport.now_frame()) / transport.sample_rate)
	var done := true
	for player: AudioSynthPlayer in players.values().filter(func(p: Variant) -> bool: return is_instance_valid(p)):
		if player.has_stream_playback():
			release_sent = true
			if cut:
				done = player.schedule_silence(maxi(0, end_frame)) and done
			else:
				done = player.schedule_release_all(maxi(0, end_frame)) and done
	_released = done

# The gain stage a fade may use on a track, see the class description.
func _stage(track: String) -> int:
	if not track.get_slice("/", 0).contains("#"):
		return 1
	var instrument := track.get_slice("/", 1)
	for bind: Dictionary in conductor.compiled["binds"]:
		if bind["control"] == "gain" and bind["inst"] == instrument:
			return 3
	return 2

# The cue's own ramps of that stage are left out from `from` to `until`.
func _take_stage(from: int, until: int) -> void:
	for track: String in players:
		if is_instance_valid(players[track]) and _stage(track) == 3:
			sink.take_stage(players[track], 3, from, until)

## Silent until `from`, then up over `length` frames from `from`.
func fade_in(from: int, length: int) -> void:
	_fade_in_from = from
	_fade_in_length = length
	_ramps.clear()
	_take_stage(0, from + length)
	# A little ahead of the clock: a ramp for a frame that is over counts as a late event.
	_ramps.append({"frame": clampi(transport.now_frame() + SOON_FRAMES, 0, maxi(0, from - 1)), "length": 0, "gain": 0.0})
	_curve(from, length, 0.0, 1.0, true)

## Like [method fade_in] for a deck whose clock has just started: silent from now on, then up over
## `length` frames from the first note. Where that lies is only final once a window has been made
## (a late first frame moves it), so the rise is placed then.
func fade_in_at_start(length: int) -> void:
	_fade_in_due = length
	_take_stage(0, 9223372036854775807)
	_ramps.clear()
	_ramps.append({"frame": transport.now_frame() + SOON_FRAMES, "length": 0, "gain": 0.0})
	_send_ramps(0.0)

func _place_fade_in() -> void:
	var from := maxi(transport.origin_frame, transport.now_frame() + SOON_FRAMES)
	_fade_in_from = from
	_fade_in_length = _fade_in_due
	_fade_in_due = 0
	sink.taken.clear()
	_take_stage(0, from + _fade_in_length)
	_curve(from, _fade_in_length, 0.0, 1.0, true)

## Down to silence over `length` frames from `from`, from the gain the deck has there.
func fade_out(from: int, length: int) -> void:
	var gain := _gain_at(from)
	_cut_ramps(from)
	_take_stage(from, 9223372036854775807)
	_fade_from = from
	_fade_end = from + length
	_fade_gain = gain
	var curve_at := _ramps.size()
	_curve(from, length, gain, 0.0, false)
	_overrule_sent(from, _ramps.slice(curve_at))

## Takes back a fade_out() or a cut whose release has not been sent: the deck plays on.
func stay() -> void:
	cap = INF
	end_frame = -1
	_released = false
	if _fade_from < 0:
		return
	_cut_ramps(_fade_from)
	# Back to full where the fade out has begun to be sent, or where it cut a fade in short.
	var sent := _sent_frame >= _fade_from
	var full := _fade_in_from + _fade_in_length
	if sent or full > _fade_from:
		var at := _sent_frame + 1 if sent else _fade_from
		_ramps.append({"frame": at, "length": maxi(SOON_FRAMES, full - at), "gain": 1.0})
	_fade_from = -1
	_fade_end = -1
	sink.taken.clear()

## How loud the deck is now, as a power: its meters (which read the sound before the gains), with
## the gain of its fade.
func loudness() -> float:
	var now := transport.now_frame()
	var gain := _gain_at(now)
	if _fade_from >= 0 and now >= _fade_from:
		gain = _fade_gain * cos(clampf(float(now - _fade_from) / float(maxi(1, _fade_end - _fade_from)), 0.0, 1.0) * PI / 2.0)
	var power := 0.0
	for player: AudioSynthPlayer in players.values().filter(func(p: Variant) -> bool: return is_instance_valid(p)):
		power += player.get_level() * player.get_level()
	return power * gain * gain

## The clock frames from now up to which everything this deck will play is in its players, -1 when
## it has nothing left to send.
func frames_ahead() -> int:
	var frame := -1
	if made_to < cap:
		frame = transport.cycle_to_absolute_frame(made_to)
	var held := sink.get_first_held_frame()
	if held >= 0:
		frame = held if frame < 0 else mini(frame, held)
	return -1 if frame < 0 else maxi(0, frame - transport.now_frame())

func _gain_at(frame: int) -> float:
	if _fade_in_length <= 0:
		return 1.0
	return sin(clampf(float(frame - _fade_in_from) / float(_fade_in_length), 0.0, 1.0) * PI / 2.0)

# The players may have ramps of a fade in already that begin inside the fade out (sent up to the
# horizon before the boundary was final). They cannot be taken back: a frame after each begins, the
# gain goes on along `curve`.
func _overrule_sent(from: int, curve: Array[Dictionary]) -> void:
	for start: int in _sent_starts:
		if start < from:
			continue
		var ramp := {"frame": start + 1, "length": 0, "gain": 0.0}
		for part: Dictionary in curve:
			var end := int(part["frame"]) + int(part["length"])
			if int(part["frame"]) <= start + 1 and start + 1 < end:
				ramp = {"frame": start + 1, "length": end - start - 1, "gain": part["gain"]}
		_ramps.append(ramp)
	# In order again: _send_ramps() stops at the first one past the horizon.
	_ramps.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["frame"]) < int(b["frame"]))

func _cut_ramps(from: int) -> void:
	_ramps = _ramps.filter(func(r: Dictionary) -> bool: return int(r["frame"]) < from)

# Equal power: a quarter of a sine up, of a cosine down.
func _curve(from: int, length: int, start_gain: float, end_gain: float, up: bool) -> void:
	var before := from
	for i in range(1, FADE_SEGMENTS + 1):
		var at := from + length * i / FADE_SEGMENTS
		var x := float(i) / float(FADE_SEGMENTS) * PI / 2.0
		var gain := sin(x) if up else start_gain * cos(x)
		if i == FADE_SEGMENTS:
			gain = end_gain
		_ramps.append({"frame": before, "length": at - before, "gain": gain})
		before = at

# Only up to the horizon: a ramp that has been sent cannot be taken back.
func _send_ramps(at_least_sec: float) -> void:
	if _ramps.is_empty():
		return
	var horizon := transport.now_frame() + roundi(maxf(transport.lookahead_sec, at_least_sec) * transport.sample_rate)
	while not _ramps.is_empty() and int(_ramps[0]["frame"]) <= horizon:
		var ramp: Dictionary = _ramps.pop_front()
		for track: String in players:
			if is_instance_valid(players[track]):
				sink.fade_ramp(players[track], ramp["gain"], maxi(0, ramp["frame"]), ramp["length"], _stage(track))
		_sent_frame = maxi(_sent_frame, int(ramp["frame"]))
		_sent_starts.append(int(ramp["frame"]))

## Whether kill() has been called.
func is_ending() -> bool:
	return _die_frame >= 0

## Ends the cue now, with a short ramp to silence.
func kill() -> void:
	if _die_frame >= 0:
		return
	var at := maxi(transport.now_frame() + SOON_FRAMES, _sent_frame + 1)
	_ramps.clear()
	_take_stage(at, 9223372036854775807)
	_ramps.append({"frame": at, "length": KILL_FRAMES, "gain": 0.0})
	_fade_end = at + KILL_FRAMES
	end_frame = at + KILL_FRAMES
	_released = false
	cap = made_to
	_die_frame = at + KILL_FRAMES + SOON_FRAMES
	_send_ramps(0.0)

## Whether an old cue has nothing left to be heard: its players can go.
func is_over() -> bool:
	var now := transport.now_frame()
	if _die_frame >= 0:
		return now >= _die_frame
	if end_frame < 0 or not _released or now < end_frame:
		return false
	var rate := float(transport.sample_rate)
	if now >= end_frame + roundi(TAIL_SEC * rate):
		kill()
		return false
	for player: AudioSynthPlayer in players.values().filter(func(p: Variant) -> bool: return is_instance_valid(p)):
		if player.get_level() > _SILENT:
			_quiet_from = -1
			return false
	if _quiet_from < 0:
		_quiet_from = now
	return now - _quiet_from >= roundi(QUIET_SEC * rate)
