class_name CueMusicClock
extends RefCounted
## The music as it is heard: the position behind [method CuePlayer.get_heard_cycle], and the order
## in which the events of that position are reported as signals.
##
## [SynthTransport] counts the frames the mixer has made. That count moves in whole driver buffers
## and runs ahead of the speakers. The heard frame is
## [codeblock]
## min(estimate - behind, mixed frames) - calibration * mix rate
## behind = max(output latency, driver block and the slack of its mix count)
## [/codeblock]
## The estimate is "mixed frames + time since the last mix", followed smoothly. AudioServer answers
## that time only after a mix in progress has finished, which would hold up the game for as long as
## mixing takes, so it is asked in a quiet moment after a mix (an "anchor") and counted on from there
## with the system clock. One reading is off by up to a mix step of 512 frames, because the driver's
## block need not be a multiple of it (WASAPI takes 480), and by the lateness of the driver's thread.
## So each anchor only moves the estimate part of the way. The output latency is read again about once
## a second, and a changed one is glided to.
##
## With a latency of at least one buffer this is Godot's recipe for syncing gameplay with audio.
## Some drivers report less, even 0, and what has just been mixed cannot have been heard yet: the
## block's length is then used instead, so the position still moves smoothly and never passes what
## has been mixed. Its cycle never runs backwards within one run.
##
## Events are reported from two sources: beats and bars are counted from the position, notes are
## the ones the [CueScheduler] handed out, kept by reference until they have been heard. Keeping
## them costs one append per scheduling window, whoever listens.

# For float rounding only: beat and grid positions are exact fractions of a bar.
const _EPS := 1.0e-9
# More than half a frame at any tempo a cue can have.
const _ROUNDING_CYCLES := 0.001
# A new mix count that has stood this long is taken as a finished mix: asking will not wait. Only
# with a long buffer: a short one is soon mixed, and waiting for the count to stand would pick the
# blocks that mixed less than usual, which puts the estimate off.
const _SETTLED_USEC := 8000
const _LONG_BUFFER_SEC := 0.04
# Past this the mix times are asked for even if the count keeps moving, and with a short buffer they
# are asked for only then.
const _ANCHOR_USEC := 250000
# A mix count this far ahead of what the time passed explains is asked about at once.
const _UNEXPLAINED_SEC := 0.05
# Seconds over which the estimate follows the anchors: long against the unevenness of one reading,
# short enough for a clock that drifts 1000 ppm to stay 2 ms close.
const _FOLLOW_SEC := 2.0
# An anchor this far from the estimate says the audio stopped for a while: it is adopted.
const _LOST_SEC := 0.03
# How often the driver is asked for its latency, and sooner after an answer far from the last ones.
const _LATENCY_USEC := 1000000
const _RECHECK_USEC := 250000
# An answer within this of the last ones is averaged in (PulseAudio's swings by 20 ms), one further
# off is another output device: it is taken once a second answer agrees.
const _LATENCY_JUMP_SEC := 0.03
const _LATENCY_READS := 10
# How fast the position gets to a changed latency, in seconds per second: it then runs at 3/4 or 5/4.
const _GLIDE := 0.25
# The frames AudioServer mixes at a time, which is how the player's mix count moves.
const _MIX_STEP := 512
# A driver block is up to this many mix buffers where the driver asks for it in parts.
const _MAX_PARTS := 4
# How long the tempo map is kept behind the heard position, for judging an input that is older.
const _KEPT_BEHIND_SEC := 1.0
# For take_heard(): the notes of one call, how old one may be, and the windows kept unread.
const _MAX_HEARD := 128
const _STALE_SEC := 0.5
const _MAX_UNHEARD := 256

## Returns Vector2(seconds since the last mix, seconds its buffer lasts). Default: AudioServer.
## For tests.
var mix_times_source: Callable = Callable()
## Returns the current time in microseconds. Default: Time.get_ticks_usec. For tests.
var ticks_source: Callable = Callable()
## Returns the output latency in seconds. Default: AudioServer, and nothing is asked with a
## [member SynthTransport.frame_source] of your own. For tests.
var latency_source: Callable = Callable()
## Returns the rate the mixer runs at now. Default: AudioServer, and [member SynthTransport.sample_rate]
## with a frame_source of your own. For tests.
var mix_rate_source: Callable = Callable()
## Output latency of the audio driver in seconds, smoothed. It is kept from one run to the next.
var latency_sec: float = 0.0
## Keeps the notes a second time for [method take_heard], which the Cue dock reads to light up the
## words they come from. Off, as in a game, nothing is kept.
var keep_heard: bool = false

var _cycle: float = -INF          # the furthest heard position of this run, negative during the count-in
var _windows: Array[Dictionary] = []   # {to, entries}: scheduled notes, not all of them heard yet
var _next_note: int = 0           # index into _windows[0].entries
var _unheard: Array[Dictionary] = []   # the windows for take_heard(), with its own place in them
var _next_unheard: int = 0
var _next_beat: int = 0           # counted from the start of the cue
var _bar_sent: bool = false       # the bar signal of _next_beat
var _done_frame: int = -1         # events up to this frame were passed with nobody listening
# The last anchor: its mix count and time, and the estimate then, of "mixed + since" in frames.
var _anchor_mixed: int = -1
var _anchor_usec: int = 0
var _at_frame: float = 0.0
var _anchors: int = 0             # followed since the estimate was last adopted
var _buffer_sec: float = 0.0      # how long the buffer of the last mix lasts
var _mix_rate: float = 0.0        # at the last anchor: a changed output device may have changed it
var _parts: int = 1               # and how many of them make a driver block
var _sinces: PackedFloat64Array = []  # "since" of the last anchors, in buffers
var _steps: PackedInt64Array = []     # the last steps of the mix count, in frames
var _seen_mixed: int = -1         # the newest mix count, and since when
var _seen_usec: int = 0
var _lag_sec: float = -1.0        # "behind" as applied, gliding; -1: take it as it is
var _lag_usec: int = 0
var _latency_reads: int = 0       # answers averaged in latency_sec
var _latency_odd: bool = false    # the last answer was far from it
var _latency_usec: int = 0        # when the driver was last asked

## Forgets the run.
func reset() -> void:
	_cycle = -INF
	_windows.clear()
	_next_note = 0
	_unheard.clear()
	_next_unheard = 0
	_next_beat = 0
	_bar_sent = false
	_done_frame = -1
	_parts = 1
	_sinces.clear()
	_steps.clear()
	forget_mix()

## For a run that starts at [param cycle]: beats and bars are counted from there.
func start_at(cycle: float, beats: int) -> void:
	_next_beat = ceili(cycle * float(beats) - _EPS)

## Goes on with another cue, whose players' clock is [param shift] frames ahead of the one
## followed so far: the estimate of the heard frame carries over, the count of beats and the
## position start anew. [param windows] are the notes already scheduled for it.
func hand_over(shift: int, windows: Array[Dictionary]) -> void:
	if _anchor_mixed >= 0:
		_anchor_mixed += shift
	if _seen_mixed >= 0:
		_seen_mixed += shift
	_at_frame += float(shift)
	_cycle = -INF
	_windows = windows.duplicate()
	_next_note = 0
	_unheard = windows.duplicate() if keep_heard else ([] as Array[Dictionary])
	_next_unheard = 0
	_next_beat = 0
	_bar_sent = false
	_done_frame = -1

## Asks for the mix times anew at the next reading: after a pause the old ones say nothing.
func forget_mix() -> void:
	_anchor_mixed = -1
	_seen_mixed = -1
	_lag_sec = -1.0

## Reads the output latency for a run that starts: nothing is heard yet, so a changed one is taken
## at once. Without a [member latency_source] this asks AudioServer.
func start_latency() -> void:
	var latency := _latency()
	if _latency_reads > 0 and absf(latency - latency_sec) <= _LATENCY_JUMP_SEC:
		_average_latency(latency)
	else:
		latency_sec = latency
		_latency_reads = 1
	_latency_odd = false
	_latency_usec = now_usec()

func _latency() -> float:
	return float(latency_source.call()) if latency_source.is_valid() else AudioServer.get_output_latency()

func _average_latency(latency: float) -> void:
	_latency_reads = mini(_latency_reads + 1, _LATENCY_READS)
	latency_sec += (latency - latency_sec) / float(_latency_reads)

# The latency of a playing run, read again.
func _hear_latency(now: int) -> void:
	var latency := _latency()
	_latency_usec = now
	if absf(latency - latency_sec) <= _LATENCY_JUMP_SEC:
		_average_latency(latency)
		_latency_odd = false
	elif _latency_odd:
		latency_sec = latency
		_latency_reads = 1
		_latency_odd = false
	else:
		_latency_odd = true
		_latency_usec = now - _LATENCY_USEC + _RECHECK_USEC

## Takes the notes of one scheduling window ([member CueScheduler.on_window]).
func add_window(entries: Array[Dictionary], to_c: float) -> void:
	_windows.append({"to": to_c, "entries": entries})
	if keep_heard:
		_unheard.append(_windows.back())
		# Not read for a long time: what is that old is of no use any more.
		if _unheard.size() > _MAX_UNHEARD:
			_unheard.pop_front()
			_next_unheard = 0

## The notes heard since the last call, up to the position of the last [method advance], that say
## where in the text they come from (CueHap.from): {from, seconds: how long the note is}. Muted
## notes are left out, and what was heard long ago. Needs [member keep_heard].
func take_heard(transport: SynthTransport, catalog: CueCatalog) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _cycle < 0.0:
		return out
	var heard := transport.cycle_to_frame(_cycle)
	var rate := float(transport.sample_rate)
	while not _unheard.is_empty():
		var entries: Array[Dictionary] = _unheard[0]["entries"]
		if _next_unheard >= entries.size():
			_unheard.pop_front()
			_next_unheard = 0
			continue
		var entry: Dictionary = entries[_next_unheard]
		var on: float = entry["on"]
		if not _is_heard(transport, on, heard):
			break
		_next_unheard += 1
		var hap: CueHap = entry["hap"]
		var on_frame := transport.cycle_to_frame(on)
		if hap.from == null or out.size() >= _MAX_HEARD or float(heard - on_frame) / rate > _STALE_SEC \
				or _note_of(catalog, entry).is_empty():
			continue
		var off: float
		if entry.has("off"):
			off = entry["off"]
		else:
			off = on + (hap.whole.end.to_float() - hap.whole.begin.to_float()) * CueScheduler._legato_of(hap)
		out.append({"from": hap.from, "seconds": float(transport.cycle_to_frame(off) - on_frame) / rate})
	return out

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
		if _seen_mixed >= 0 and mixed > _seen_mixed:
			_keep(_steps, mixed - _seen_mixed)
		_seen_mixed = mixed
		_seen_usec = now
	if _anchor_mixed < 0 or mixed != _anchor_mixed \
			and (now - _seen_usec >= _SETTLED_USEC and (_buffer_sec <= 0.0 or _buffer_sec >= _LONG_BUFFER_SEC)
			or now - _anchor_usec >= _ANCHOR_USEC
			or float(mixed - _anchor_mixed) / rate > float(now - _anchor_usec) / 1000000.0 + 2.0 * _buffer_sec + _UNEXPLAINED_SEC):
		# All under the lock: a mix between two readings would put them a whole buffer apart, and the
		# driver's latency takes the same lock, which is free right now.
		AudioServer.lock()
		mixed = transport.now_frame()
		var times := _mix_times()
		now = now_usec()
		if (latency_source.is_valid() or transport.frame_source.is_null()) and now - _latency_usec >= _LATENCY_USEC:
			_hear_latency(now)
		AudioServer.unlock()
		var before := _mix_rate
		if mix_rate_source.is_valid():
			_mix_rate = mix_rate_source.call()
		else:
			_mix_rate = AudioServer.get_mix_rate() if transport.frame_source.is_null() else rate
		if _mix_rate != before:
			_anchor_mixed = -1   # the estimate was counted on at another rate
		_follow(mixed, times, now)
	var behind := maxf(latency_sec, _block_sec())
	# Glided to from a distance that knew the block: before that there is nothing to keep.
	if _lag_sec < 0.0 or _buffer_sec <= 0.0:
		_lag_sec = behind
	else:
		# A long frame counts as a tenth of a second: the position does not leap after it.
		_lag_sec = move_toward(_lag_sec, behind, minf(float(now - _lag_usec) / 1000000.0, 0.1) * _GLIDE)
	_lag_usec = now
	var frame := _at_frame + (float(now - _anchor_usec) / 1000000.0 - _lag_sec) * _mix_rate
	if _buffer_sec <= 0.0:
		_lag_sec = -1.0
	return minf(frame, float(mixed)) - float(transport.origin_frame) - offset_ms / 1000.0 * rate

# How far behind the estimate the position has to stay, so that it does not run into what has been
# mixed: a driver block, and where that is no multiple of the mix step, half of what the count can
# then be ahead of the driver at most, which the estimate holds on average (WASAPI: 5 ms).
func _block_sec() -> float:
	var frames := roundi(_buffer_sec * _mix_rate) * _parts
	if frames <= 0:
		return _buffer_sec
	var common := _MIX_STEP
	var rest := frames % common
	while rest > 0:
		var next := common % rest
		common = rest
		rest = next
	return float(frames + (_MIX_STEP - common) / 2) / _mix_rate

# Takes an anchor: moves the estimate towards "mixed + since", and learns the driver's block.
func _follow(mixed: int, times: Vector2, now: int) -> void:
	var seen := float(mixed) + maxf(times.x, 0.0) * _mix_rate
	var passed := float(now - _anchor_usec) / 1000000.0
	var expected := _at_frame + passed * _mix_rate
	if _anchor_mixed < 0 or absf(seen - expected) > _LOST_SEC * _mix_rate:
		_at_frame = seen
		_anchors = 1
	else:
		# The first ones are averaged, so that a run settles quickly.
		_anchors += 1
		_at_frame = expected + clampf(maxf(passed / _FOLLOW_SEC, 1.0 / _anchors), 0.0, 1.0) * (seen - expected)
	_anchor_mixed = mixed
	_anchor_usec = now
	if not is_equal_approx(times.y, _buffer_sec):
		_buffer_sec = times.y
		_parts = 1
		_sinces.clear()
		_steps.clear()
	# A driver that asks for its block in parts (CoreAudio can) reports the last part only. It shows
	# as a mix that is often longer ago than its buffer lasts, while the mix count moves in steps as
	# large. Either alone also happens without it: late callbacks, and several blocks in a frame.
	if _buffer_sec > 0.0:
		_keep(_sinces, times.x / _buffer_sec)
		if _sinces.size() >= 3 and _steps.size() >= 4:
			var sinces := _sinces.duplicate()
			sinces.sort()
			var steps := _steps.duplicate()
			steps.sort()
			var parts := mini(ceili(sinces[-3] - 0.5), floori(float(steps[3]) / (_buffer_sec * _mix_rate) + 0.25))
			if parts <= _MAX_PARTS:
				_parts = maxi(_parts, parts)

# Appends to one of the two short histories. Packed arrays are passed by reference.
func _keep(history: Variant, value: Variant) -> void:
	history.append(value)
	if history.size() > 16:
		history.remove_at(0)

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
## [param instrument] "" is every instrument.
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
		if not note.is_empty() and (instrument == "" or note["instrument"] == instrument):
			out.append({"cycle": on, "note": note["note"], "velocity": note["velocity"], "instrument": note["instrument"]})

# {instrument, note, velocity} of a scheduler entry, or {} for one that is not a note to report.
func _note_of(catalog: CueCatalog, entry: Dictionary) -> Dictionary:
	if entry.get("muted", false):
		return {} # a layer that is off: the player of the game does not hear it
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
	var deck := player._deck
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
		# From the boundary of a waiting change on, the other cue counts.
		var limit := player._next_at - _EPS if player._next != null else INF
		if at >= scheduled_to or at >= limit or not _is_heard(transport, at, heard):
			break
		# What nobody listens for is over up to here: a handler that connects now gets the rest.
		var before := transport.cycle_to_frame(at) - 1
		if not want_beats:
			_skip_beats(transport, beats, before)
		if not want_notes:
			_done_frame = maxi(_done_frame, before)
		if switch_at <= at + _EPS:
			var a: Dictionary = player._announce.pop_front()
			if a.has("section"):
				player.section_changed.emit(a["state"], a["section"])
			else:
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
		if not is_instance_valid(player) or player._run != run or player._deck != deck:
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
