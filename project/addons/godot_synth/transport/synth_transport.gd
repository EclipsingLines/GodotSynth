class_name SynthTransport
extends Node
## Audio-clock transport: tempo map (cycles <-> frames), lookahead windows, synchronized start.
##
## A cycle is the unit of the tempo map (one cycle = one pattern repetition) and
## tempo is cycles per second (cps). The map is a list of segments
## [code]{start_frame, start_cycle, cps}[/code] relative to the transport origin
## (frame 0 = cycle 0); [member origin_frame] is the player clock value of cycle 0.
## [method poll_window] hands out contiguous cycle windows to schedule, and
## [method start] restarts every player in one mix step so their clocks agree.

## Cycles [from_cycle, to_cycle) to schedule next. 64-bit floats, so no Vector2.
class CycleWindow extends RefCounted:
	var from_cycle: float = 0.0
	var to_cycle: float = 0.0
	func is_empty() -> bool:
		return to_cycle <= from_cycle

## How far ahead of the audio clock [method poll_window] schedules, in seconds.
@export var lookahead_sec: float = 0.15
## How far in the future cycle 0 lies after [method start], in seconds.
@export var start_delay_sec: float = 0.1
## Seconds between drift checks of the players' clocks while running.
@export var drift_check_interval_sec: float = 1.0

## Beats (quarter notes) in one cycle. The players are told the tempo and the position in these
## (AudioSynthPlayer.schedule_tempo()), for LFOs and delays in beats; 0 leaves their tempo alone.
## A tempo outside the 1 to 1000 BPM a player takes is not passed on: the players keep theirs.
## A stopped player is not started for it, and only takes over the [code]tempo[/code].
@export var beats_per_cycle: float = 4.0

## Players started together by [method start] and scheduled on the same clock.
var players: Array[AudioSynthPlayer] = []
## Mix rate used by the tempo map, in frames per second.
var sample_rate: int = 44100
## Player clock value (frames) of cycle 0. Valid after start().
var origin_frame: int = 0
## Returns the current audio clock in frames (int). Default: players[0].get_mixed_frames().
var frame_source: Callable = Callable()
## The earliest frame (relative to the origin) still being converted to cycles, for a reader that
## follows behind the clock: the tempo of that frame is not forgotten.
var hold_frame: int = 9223372036854775807
## True between [method start] and [method stop].
var running: bool = false

var _segments: Array[Dictionary] = []
var _passed: Array[Dictionary] = []   # pruned segments that hold_frame has not passed yet
var _scheduled_to: float = 0.0
var _start_cycle: float = 0.0
var _drift_warned: bool = false
var _reanchored: bool = false
var _drift_timer: float = 0.0
var _queue_warned: bool = false
## Changes whenever the players are told a new tempo (see [method give_tempo]).
var tempo_revision: int = 0
## Set by a caller that changes the tempo inside the windows it schedules ([method set_cps_at]):
## [method poll_window] then leaves the players' tempo alone, and the caller calls
## [method send_tempo] once the window is scheduled, when what the players are told is final.
var manual_tempo_send: bool = false

func _init() -> void:
	reset_tempo(0.5)

## The tempo in BPM to give a player for [param bpm], or 0.0 if a player takes none like it. A
## tempo that went through cycles per second can be a rounding step past a limit.
static func player_tempo(bpm: float) -> float:
	if not (bpm >= 0.999999 and bpm <= 1000.000001):
		return 0.0
	return clampf(bpm, 1.0, 1000.0)

## Replaces the tempo map with a single segment at [param p_cps] and rewinds the window cursor to
## [param at_cycle], the cycle that lies at frame 0: 0 unless the music starts part way through.
func reset_tempo(p_cps: float, at_cycle: float = 0.0) -> void:
	assert(p_cps > 0.0)
	_segments.clear()
	_passed.clear()
	_segments.append({"start_frame": 0, "start_cycle": at_cycle, "cps": p_cps})
	_scheduled_to = at_cycle
	_start_cycle = at_cycle

## Tempo (cps) of the segment containing the end of what has been scheduled (the last segment).
func get_cps() -> float:
	return _segments[_segments.size() - 1]["cps"]

## Frame of [param c], relative to the origin, on the segment containing it.
func cycle_to_frame(c: float) -> int:
	var s := _segment_for_cycle(c)
	return int(s["start_frame"]) + roundi((c - float(s["start_cycle"])) / float(s["cps"]) * float(sample_rate))

## Cycle of [param f], relative to the origin, on the segment containing it.
func frame_to_cycle(f: int) -> float:
	var s := _segment_for_frame(f)
	return float(s["start_cycle"]) + float(f - int(s["start_frame"])) * float(s["cps"]) / float(sample_rate)

## Player-clock frame of cycle [param c]: [member origin_frame] plus the relative frame.
func cycle_to_absolute_frame(c: float) -> int:
	return origin_frame + cycle_to_frame(c)

## Changes the tempo at the next whole cycle at or after the end of what [method poll_window] handed out.
## A later call before the next poll replaces the pending change.
func set_cps(p_cps: float) -> void:
	assert(p_cps > 0.0)
	var boundary := ceilf(_scheduled_to)
	while _segments.size() > 1 and float(_segments[_segments.size() - 1]["start_cycle"]) >= boundary:
		_segments.pop_back()
	if float(_segments[0]["start_cycle"]) >= boundary:   # nothing scheduled beyond its start
		_segments[0]["cps"] = p_cps
		return
	if is_equal_approx(float(_segments[_segments.size() - 1]["cps"]), p_cps):
		return
	_segments.append({"start_frame": cycle_to_frame(boundary), "start_cycle": boundary, "cps": p_cps})

## Changes the tempo at [param cycle], which must not be before anything that has been turned
## into frames for good: what [method poll_window] handed out may be, as long as the caller has not
## scheduled it yet. Segments from [param cycle] on that the players have not been told are
## replaced. False, and nothing changes, if the players have been told of a later one.
func set_cps_at(cycle: float, p_cps: float) -> bool:
	assert(p_cps > 0.0)
	while _segments.size() > 1 and float(_segments[_segments.size() - 1]["start_cycle"]) >= cycle \
			and not _segments[_segments.size() - 1].get("sent", false):
		_segments.pop_back()
	var last: Dictionary = _segments[_segments.size() - 1]
	if float(last["start_cycle"]) > cycle:
		if last.get("sent", false):
			push_warning("SynthTransport: the players have a later tempo already")
			return false
		last["cps"] = p_cps
		return true
	if is_equal_approx(float(last["cps"]), p_cps):
		return true
	if float(last["start_cycle"]) == cycle and not last.get("sent", false):
		last["cps"] = p_cps
		return true
	_segments.append({"start_frame": cycle_to_frame(cycle), "start_cycle": cycle, "cps": p_cps})
	return true

## Tempo (cps) of the segment containing [param c].
func get_cps_at(c: float) -> float:
	return _segment_for_cycle(c)["cps"]

## A copy of the tempo map that is still needed: {start_frame, start_cycle, cps} per segment.
func get_segments() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for s: Dictionary in _passed + _segments:
		out.append(s.duplicate())
	return out

## Tells the players the tempo of what has been handed out. Only needed with
## [member manual_tempo_send].
func send_tempo() -> void:
	_send_tempo()

## Next cycles [from_cycle, to_cycle) to schedule: [code]from_cycle[/code] is the previous
## call's [code]to_cycle[/code] (0.0 on the first call) and [code]to_cycle[/code] is the
## lookahead horizon, so consecutive windows neither overlap nor leave gaps.
## [param at_least_sec] pushes the horizon further for this call only.
func poll_window(at_least_sec: float = 0.0) -> CycleWindow:
	var w := CycleWindow.new()
	w.from_cycle = _scheduled_to
	w.to_cycle = _scheduled_to
	if not running:
		return w
	var now := _now_frame() - origin_frame
	_prune_segments(now)
	var horizon := now + roundi(maxf(lookahead_sec, at_least_sec) * float(sample_rate))
	var to_cycle := frame_to_cycle(horizon)
	if to_cycle > _scheduled_to:
		w.to_cycle = to_cycle
		_scheduled_to = to_cycle
		if not manual_tempo_send:
			_send_tempo()
	return w

# A segment that lies before the end of what is scheduled is final: set_cps() cannot take it back.
func _send_tempo() -> void:
	if beats_per_cycle <= 0.0:
		return
	for s: Dictionary in _segments:
		if s.get("sent", false) or float(s["start_cycle"]) >= _scheduled_to:
			continue
		_drop_freed_players()
		var taken := true
		for p in players:
			taken = _schedule_tempo(p, s, 0) and taken
		# A full queue: the next poll tries again.
		if taken:
			s["sent"] = true
			tempo_revision += 1

## Tells [param player], whose clock is [param offset] frames ahead of this one, the tempo of every
## segment its players have been told. For a player outside [member players]. False if its queue is
## full.
func give_tempo(player: AudioSynthPlayer, offset: int) -> bool:
	var taken := true
	for s: Dictionary in _segments:
		if s.get("sent", false):
			taken = _schedule_tempo(player, s, offset) and taken
	return taken

func _schedule_tempo(player: AudioSynthPlayer, s: Dictionary, offset: int) -> bool:
	var bpm := player_tempo(float(s["cps"]) * beats_per_cycle * 60.0)
	if bpm == 0.0:
		return true
	if not player.playing and not player.stream_paused:
		player.tempo = bpm # scheduling would start it again
		return true
	# A full queue: no try, so that the player does not warn on every poll.
	if player.get_free_event_slots() < 1:
		if not _queue_warned:
			_queue_warned = true
			push_warning("SynthTransport: a player's event queue is full, its tempo will follow")
		return false
	_queue_warned = false
	return player.schedule_tempo(bpm, origin_frame + int(s["start_frame"]) + offset,
			float(s["start_cycle"]) * beats_per_cycle)

func now_frame() -> int:
	return _now_frame()

## Moves cycle 0 to [member start_delay_sec] from now if it has already passed and no window has
## been handed out yet (the main thread stalled between [method start] and the first poll), so
## the first beat is not lost. Works once per start(): where every frame is longer than the
## lookahead it would otherwise move the start away forever. Returns true if [member origin_frame] changed.
func reanchor_if_unscheduled() -> bool:
	if not running or _reanchored or _scheduled_to > _start_cycle or _now_frame() <= origin_frame:
		return false
	_reanchored = true
	origin_frame = _now_frame() + roundi(start_delay_sec * float(sample_rate))
	return true

## Drops the tempo segments that are over: both the clock and the window cursor have passed the
## start of the next one, so no later conversion needs them.
func _prune_segments(now: int) -> void:
	while _segments.size() > 1 and int(_segments[1]["start_frame"]) <= now and float(_segments[1]["start_cycle"]) <= _scheduled_to:
		_passed.append(_segments.pop_front())
	# One that is over for a reader behind the clock too is forgotten.
	while not _passed.is_empty() and int((_passed[1] if _passed.size() > 1 else _segments[0])["start_frame"]) <= hold_frame:
		_passed.pop_front()

## Restarts every player under [method AudioServer.lock] so their clocks start together,
## then places cycle 0 [member start_delay_sec] in the future. With [param from_cycle] it is that
## cycle that lies there: it is then frame 0 of the tempo map, and [member origin_frame] is its
## frame, not cycle 0's.
func start(from_cycle: float = 0.0) -> void:
	if frame_source.is_null():
		sample_rate = roundi(AudioServer.get_mix_rate())
	reset_tempo(get_cps(), from_cycle)
	hold_frame = 9223372036854775807
	_drop_freed_players()
	if players.is_empty():
		origin_frame = _now_frame() + roundi(start_delay_sec * float(sample_rate))
	else:
		AudioServer.lock()
		_restart_locked()
		AudioServer.unlock()
	_drift_warned = false
	_drift_timer = 0.0
	_reanchored = false
	running = true

## Like [method start] for players that take over from those of [param other] later on: under one
## [method AudioServer.lock] they are restarted and the two clocks are compared. Returns this
## clock minus the other one. The caller then sets [member origin_frame], on this clock, to where
## cycle 0 is to lie; it is not moved by [method reanchor_if_unscheduled]. With [param from_cycle]
## it is that cycle that lies there, as for [method start].
func start_beside(other: SynthTransport, from_cycle: float = 0.0) -> int:
	sample_rate = other.sample_rate
	frame_source = other.frame_source
	reset_tempo(get_cps(), from_cycle)
	hold_frame = 9223372036854775807
	_drop_freed_players()
	AudioServer.lock()
	var offset := _restart_beside_locked(other)
	AudioServer.unlock()
	_drift_warned = false
	_drift_timer = 0.0
	_reanchored = true
	running = true
	return offset

func _restart_beside_locked(other: SynthTransport) -> int:
	for p in players:
		p.restart_stream()
	return _now_frame() - other.now_frame()

## Stops every player under [method AudioServer.lock] and stops handing out windows.
func stop() -> void:
	running = false
	_drop_freed_players()
	if not players.is_empty():
		AudioServer.lock()
		_stop_locked()
		AudioServer.unlock()

## True while at least one of [member players] exists.
func has_players() -> bool:
	_drop_freed_players()
	return not players.is_empty()

# The locked parts are functions of their own: a script error ends only the function it is in,
# so the unlock after the call is always reached.
func _restart_locked() -> void:
	for p in players:
		p.restart_stream()
	origin_frame = _now_frame() + roundi(start_delay_sec * float(sample_rate))   # read while locked

func _stop_locked() -> void:
	for p in players:
		p.stop()

func _read_clocks_locked(into: Array[int]) -> void:
	for p in players:
		into.append(p.get_mixed_frames())

# Other code can free a player, for example by clearing its parent's children.
func _drop_freed_players() -> void:
	for i in range(players.size() - 1, -1, -1):
		if not is_instance_valid(players[i]):
			players.remove_at(i)

## Cycle at the audio clock, clamped to the cycle it started from; 0.0 while stopped.
func get_current_cycle() -> float:
	if not running:
		return 0.0
	return maxf(_start_cycle, frame_to_cycle(_now_frame() - origin_frame))

## True if all players report the same mixed_frames; warns once if not. Reads under AudioServer.lock().
func check_drift() -> bool:
	_drop_freed_players()
	if players.size() < 2:
		return true
	var counts: Array[int] = []
	AudioServer.lock()
	_read_clocks_locked(counts)
	AudioServer.unlock()
	return check_drift_values(counts)

## Compares the given mixed_frames counts and warns once when they differ.
func check_drift_values(counts: Array[int]) -> bool:
	for c in counts:
		if c != counts[0]:
			if not _drift_warned:
				_drift_warned = true
				push_warning("SynthTransport: players' mixed_frames differ: %s" % [counts])
			return false
	return true

func _process(delta: float) -> void:
	if running and players.size() > 1:
		_drift_timer += delta
		if _drift_timer >= drift_check_interval_sec:
			_drift_timer = 0.0
			check_drift()

func _now_frame() -> int:
	if frame_source.is_valid():
		return int(frame_source.call())
	if not players.is_empty() and not is_instance_valid(players[0]):
		_drop_freed_players()
	if players.is_empty():
		return 0
	return players[0].get_mixed_frames()

func _segment_for_cycle(c: float) -> Dictionary:
	for i in range(_segments.size() - 1, -1, -1):
		if float(_segments[i]["start_cycle"]) <= c:
			return _segments[i]
	for i in range(_passed.size() - 1, -1, -1):
		if float(_passed[i]["start_cycle"]) <= c:
			return _passed[i]
	return _segments[0] if _passed.is_empty() else _passed[0]

func _segment_for_frame(f: int) -> Dictionary:
	for i in range(_segments.size() - 1, -1, -1):
		if int(_segments[i]["start_frame"]) <= f:
			return _segments[i]
	for i in range(_passed.size() - 1, -1, -1):
		if int(_passed[i]["start_frame"]) <= f:
			return _passed[i]
	return _segments[0] if _passed.is_empty() else _passed[0]
