class_name CueMusicClock
extends RefCounted
## The music as it is heard: the position behind [method CuePlayer.get_heard_cycle], and the order
## in which the events of that position are reported as signals.
##
## [SynthTransport] counts the frames the mixer has made. That count moves in whole driver buffers
## and runs ahead of the speakers. The heard frame is
## [codeblock]
## mixed frames + (min(since - behind, 0) - calibration) * mix rate
## behind = max(output latency, length of the last mix buffer)
## [/codeblock]
## where "since" is the time since the last mix. AudioServer answers that only after a mix in
## progress has finished, which would hold up the game for as long as mixing takes, so it is asked
## in a quiet moment after a mix and counted on from there with the system clock.
##
## With a latency of at least one buffer this is Godot's recipe for syncing gameplay with audio.
## Some drivers report less, even 0, and what has just been mixed cannot have been heard yet: the
## buffer's length is then used instead, so the position still moves smoothly and never passes what
## has been mixed. Its cycle never runs backwards within one run.
##
## Events are reported from two sources: beats and bars are counted from the position, notes are
## the ones the [CueScheduler] handed out, kept by reference until they have been heard. Keeping
## them costs one append per scheduling window, whoever listens.

# For float rounding only: beat and grid positions are exact fractions of a bar.
const _EPS := 1.0e-9
# More than half a frame at any tempo a cue can have.
const _ROUNDING_CYCLES := 0.001
# A new mix count that has stood this long is taken as a finished mix: asking will not wait.
const _SETTLED_USEC := 8000
# Past this the mix times are asked for even if the count keeps moving, as with very short buffers.
const _ANCHOR_USEC := 250000
# A mix count this far ahead of what the time passed explains is asked about at once.
const _UNEXPLAINED_SEC := 0.05
# How long the tempo map is kept behind the heard position, for judging an input that is older.
const _KEPT_BEHIND_SEC := 1.0

## Returns Vector2(seconds since the last mix, seconds its buffer lasts). Default: AudioServer.
## For tests.
var mix_times_source: Callable = Callable()
## Returns the current time in microseconds. Default: Time.get_ticks_usec. For tests.
var ticks_source: Callable = Callable()
## Output latency of the audio driver in seconds, read at each start (it is costly to ask).
var latency_sec: float = 0.0

var _cycle: float = -INF          # the furthest heard position of this run, negative during the count-in
var _windows: Array[Dictionary] = []   # {to, entries}: scheduled notes, not all of them heard yet
var _next_note: int = 0           # index into _windows[0].entries
var _next_beat: int = 0           # counted from the start of the cue
var _bar_sent: bool = false       # the bar signal of _next_beat
var _done_frame: int = -1         # events up to this frame were passed with nobody listening
# The anchor: the mix count, when that mix was and how long its buffer lasts.
var _anchor_mixed: int = -1
var _anchor_usec: int = 0
var _buffer_sec: float = 0.0
var _seen_mixed: int = -1         # the newest mix count, and since when
var _seen_usec: int = 0

## Forgets the run.
func reset() -> void:
	_cycle = -INF
	_windows.clear()
	_next_note = 0
	_next_beat = 0
	_bar_sent = false
	_done_frame = -1
	forget_mix()

## Asks for the mix times anew at the next reading: after a pause the old ones say nothing.
func forget_mix() -> void:
	_anchor_mixed = -1
	_seen_mixed = -1

## Takes the notes of one scheduling window ([member CueScheduler.on_window]).
func add_window(entries: Array[Dictionary], to_c: float) -> void:
	_windows.append({"to": to_c, "entries": entries})

## The heard position now in frames relative to cycle 0, not clamped. A clock of your own
## ([member SynthTransport.frame_source]) is taken as it is, less the latency and the calibration:
## AudioServer's mix times say nothing about it.
func raw_frame(transport: SynthTransport, offset_ms: float) -> float:
	var mixed := transport.now_frame()
	var rate := float(transport.sample_rate)
	if transport.frame_source.is_valid() and not mix_times_source.is_valid():
		return float(mixed - transport.origin_frame) - (latency_sec + offset_ms / 1000.0) * rate
	var now := now_usec()
	if mixed != _seen_mixed:
		_seen_mixed = mixed
		_seen_usec = now
	if _anchor_mixed < 0 or mixed != _anchor_mixed \
			and (now - _seen_usec >= _SETTLED_USEC or now - _anchor_usec >= _ANCHOR_USEC
			or float(mixed - _anchor_mixed) / rate > float(now - _anchor_usec) / 1000000.0 + 2.0 * _buffer_sec + _UNEXPLAINED_SEC):
		# Both under the lock: a mix between the two readings would put them a whole buffer apart.
		AudioServer.lock()
		mixed = transport.now_frame()
		var times := _mix_times()
		now = now_usec()
		AudioServer.unlock()
		_anchor_mixed = mixed
		_anchor_usec = now - int(maxf(times.x, 0.0) * 1000000.0)
		_buffer_sec = times.y
	var elapsed := float(now - _anchor_usec) / 1000000.0
	var frame := float(_anchor_mixed) + (elapsed - maxf(latency_sec, _buffer_sec)) * rate
	return minf(frame, float(mixed)) - float(transport.origin_frame) - offset_ms / 1000.0 * rate

## Moves the position to what is heard now (never back) and returns it, in cycles.
func advance(transport: SynthTransport, offset_ms: float) -> float:
	var frame := roundi(raw_frame(transport, offset_ms)) # the system time is in whole microseconds
	_cycle = maxf(_cycle, transport.frame_to_cycle(frame))
	transport.hold_frame = transport.cycle_to_frame(_cycle) - roundi(_KEPT_BEHIND_SEC * transport.sample_rate)
	return _cycle

## The position of the last [method advance].
func get_cycle() -> float:
	return _cycle

func now_usec() -> int:
	return int(ticks_source.call()) if ticks_source.is_valid() else Time.get_ticks_usec()

func _mix_times() -> Vector2:
	if mix_times_source.is_valid():
		return mix_times_source.call()
	var since := AudioServer.get_time_since_last_mix()
	return Vector2(since, since + AudioServer.get_time_to_next_mix())

## Milliseconds from the grid point nearest to the time [param time_usec] to that time: below 0
## early, above 0 late. [param steps] is the grid points per bar.
func offset_from_grid_ms(transport: SynthTransport, offset_ms: float, steps: int, time_usec: int) -> float:
	var age := float(now_usec() - time_usec) / 1000000.0
	var frame := roundi(raw_frame(transport, offset_ms) - age * float(transport.sample_rate))
	var below := floorf(transport.frame_to_cycle(frame) * float(steps))
	var best := INF
	# Compared in frames: across a tempo change the two neighbours are not equally far in cycles.
	for index: float in [below, below + 1.0]:
		var grid := transport.cycle_to_frame(maxf(0.0, index) / float(steps))
		var late := float(frame - grid) / float(transport.sample_rate) * 1000.0
		if absf(late) < absf(best):
			best = late
	return best

## The notes of [param instrument] that are still to be heard, before cycle [param end_c]:
## those already scheduled, then those [param scheduler] will produce with its present sources.
func upcoming(transport: SynthTransport, scheduler: CueScheduler, scheduled_to: float, instrument: String, end_c: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var heard := -1
	if _cycle > -INF:
		heard = transport.cycle_to_frame(_cycle)
	for window: Dictionary in _windows:
		_add_upcoming(out, transport, scheduler.catalog, window["entries"], instrument, heard, end_c)
	var from := scheduled_to
	while from < end_c:
		# A bar at a time, so that no query is far longer than the scheduler's own.
		var to := minf(floorf(from) + 1.0, end_c)
		_add_upcoming(out, transport, scheduler.catalog, scheduler.collect(from, to), instrument, heard, end_c)
		from = to
	return out

func _add_upcoming(out: Array[Dictionary], transport: SynthTransport, catalog: CueCatalog, entries: Array[Dictionary], instrument: String, heard: int, end_c: float) -> void:
	for entry: Dictionary in entries:
		var on: float = entry["on"]
		if on >= end_c or transport.cycle_to_frame(on) <= heard:
			continue
		var note := _note_of(catalog, entry)
		if not note.is_empty() and note["instrument"] == instrument:
			out.append({"cycle": on, "note": note["note"], "velocity": note["velocity"]})

# {instrument, note, velocity} of a scheduler entry, or {} for one that is not a note to report.
func _note_of(catalog: CueCatalog, entry: Dictionary) -> Dictionary:
	var value: Variant = (entry["hap"] as CueHap).value
	if not value is Dictionary:
		return {}
	var instrument := String((value as Dictionary).get("s", ""))
	if instrument == "" or not catalog.has_instrument(instrument):
		return {}
	var velocity := CueScheduler.velocity_of(value)
	if velocity <= 0.0:
		return {}
	return {"instrument": instrument, "note": roundi(CueScheduler.pitch_of(catalog, instrument, value)), "velocity": velocity}

## Emits, in the order of the music, everything [param player] has not reported up to the position
## of the last [method advance]. A signal handler may stop, restart, reload or free the player:
## nothing more of the old run is then emitted.
func dispatch(player: CuePlayer) -> void:
	var run := player._run
	var transport := player.transport
	if _cycle < 0.0:
		return
	var heard := transport.cycle_to_frame(_cycle)
	var beats := player.conductor.beats_per_bar
	var scheduled_to := player.conductor.get_scheduled_to()
	while true:
		# Checked on every turn: the handler of the last signal may have connected or left.
		var want_beats := player.beat.has_connections() or player.bar.has_connections()
		var want_notes := player.note_played.has_connections()
		var switch_at := INF
		if not player._announce.is_empty():
			switch_at = float(player._announce[0]["cycle"])
		var beat_at := INF
		if want_beats:
			beat_at = float(_next_beat) / float(beats)
		var note_at := INF
		var entry := _peek_note() if want_notes else {}
		if not entry.is_empty():
			note_at = entry["on"]

		# At the same position: the switch, then the bar, the beat and the notes.
		var at := minf(switch_at, minf(beat_at, note_at))
		if at >= scheduled_to or not _is_heard(transport, at, heard):
			break
		# What nobody listens for is over up to here: a handler that connects now gets the rest.
		var before := transport.cycle_to_frame(at) - 1
		if not want_beats:
			_skip_beats(transport, beats, before)
		if not want_notes:
			_done_frame = maxi(_done_frame, before)
		if switch_at <= at + _EPS:
			var a: Dictionary = player._announce.pop_front()
			player.state_changed.emit(a["from"], a["to"])
		elif beat_at <= at + _EPS:
			var bar_index := _next_beat / beats
			var beat_in_bar := _next_beat % beats
			if beat_in_bar == 0 and not _bar_sent:
				_bar_sent = true
				player.bar.emit(bar_index)
			else:
				_next_beat += 1
				_bar_sent = false
				player.beat.emit(bar_index, beat_in_bar)
		else:
			_next_note += 1
			if transport.cycle_to_frame(note_at) > _done_frame:
				var note := _note_of(player.conductor.scheduler.catalog, entry)
				if not note.is_empty():
					player.note_played.emit(note["instrument"], note["note"], note["velocity"])
		if not is_instance_valid(player) or player._run != run:
			return
	if not player.beat.has_connections() and not player.bar.has_connections():
		_skip_beats(transport, beats, heard)
	if not player.note_played.has_connections():
		_skip_notes(heard)

# In frames, as the notes are placed. Bounded in cycles too: at an absurd tempo the frame numbers
# overflow, and every point would look as if it had passed.
func _is_heard(transport: SynthTransport, at: float, heard: int) -> bool:
	return at <= _cycle + _ROUNDING_CYCLES and transport.cycle_to_frame(at) <= heard

# Nobody listens to beats: the count moves on to the first beat after `heard`, at no cost per beat.
func _skip_beats(transport: SynthTransport, beats: int, heard: int) -> void:
	_bar_sent = false
	_next_beat = maxi(_next_beat, floori(_cycle * float(beats)) - 1)
	while _is_heard(transport, float(_next_beat) / float(beats), heard):
		_next_beat += 1

# Nobody listens to notes: whole windows that are over are dropped, without looking at their notes.
# The one still sounding is kept, for a listener that connects now and for upcoming().
func _skip_notes(heard: int) -> void:
	_done_frame = heard
	while not _windows.is_empty() and float(_windows[0]["to"]) <= _cycle:
		_windows.pop_front()
		_next_note = 0

# The next scheduler entry, or {}.
func _peek_note() -> Dictionary:
	while not _windows.is_empty():
		var entries: Array[Dictionary] = _windows[0]["entries"]
		if _next_note < entries.size():
			return entries[_next_note]
		_windows.pop_front()
		_next_note = 0
	return {}
