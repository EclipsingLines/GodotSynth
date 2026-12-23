extends SceneTree
# The music's time for a game: the heard position, the beat/bar/note_played signals, the queries,
# judge(), get_upcoming_notes(), silent markers and the demo.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_music_clock.gd
#
# Nearly everything runs on a clock the test moves: the transport's frames, the system time (which
# follows them) and the time since the last mix are set here, and _process() is called by hand, so nothing depends on how fast the
# machine is. The last part runs on the real clock of the Dummy driver.

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const DEMO := "res://addons/godot_synth/cue/demo/music_clock_demo.tscn"
const RATE := 44100

# 240 bpm: a bar is one second, a beat 11025 frames.
const PLAIN := """tempo 240
state a:
  s("kick*4")
  s("hat*8")
state b:
  s("snare*4")
transition a -> b on bar fade 0.5
transition b -> a on bar
"""
const RANDOM := """tempo 240
seed 11
param danger 0..1 = 0.5
state a:
  n("0 1 2 3 4 5 6 7").scale("D4:minor").s("lead").degradeBy(0.4)
  n(irand(8).segment(4)).scale("C4:major").s("lead")
  n("<0 [2 4] 5|7|9>").scale("D3:minor").s("lead").sometimes(fast(2))
  s("marker*8").degradeBy(game("danger"))
  note(perlin.range(40, 60).segment(3)).s("lead")
  n("0 3?").s("lead").gain(rand.range(0.2, 1)).every(3, rev())
state b:
  n("7 5 3").scale("D4:minor").s("lead").degrade()
  s("marker*4")
transition a -> b on bar fade 1 fill s("marker*3")
transition b -> a on bar
stinger sting on beat: n("12 14").scale("D4:minor").s("lead").fast(4)
"""

class ErrorCount extends Logger:
	var errors := 0
	var messages: Array[String] = []
	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		messages.append(code + " " + rationale)
		if error_type != ERROR_TYPE_WARNING:
			errors += 1

var failures: Array[String] = []
var clock := 0
var since := 0.0
var buffer := 0.0            # seconds the last mix buffer lasts
var extra_usec := 0          # system time passed beyond what the frames account for
var cp = null
var got: Array = []          # one entry per signal: {kind, a, b, c, frame (heard), cycle}
var voided := 0
var recording: CueRecordingSink = null
var step_frames := 700

var _live_step := 0
var _frames := 0
var _demo: Node = null
var _real: Array = []
var _real_back := 0
var _real_last := 0.0
var _real_moves: Dictionary = {}
var _wall := 0.0

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func finish() -> bool:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true

func fake_clock() -> int:
	return clock

func fake_mix_times() -> Vector2:
	return Vector2(since, buffer)

func fake_ticks() -> int:
	return 1_000_000 + roundi(clock * 1000000.0 / RATE) + extra_usec

# --- helpers ---

func _heard_frame(p) -> int:
	return p.transport.cycle_to_frame(p.get_heard_cycle()) if p.transport != null else -1

func _note(kind: String, a: Variant = null, b: Variant = null, c: Variant = null) -> void:
	got.append({"kind": kind, "a": a, "b": b, "c": c, "frame": _heard_frame(cp), "cycle": cp.get_heard_cycle()})

func _connect(p, kinds: Array = ["beat", "bar", "note", "state"]) -> void:
	if "beat" in kinds:
		p.beat.connect(func(bar_index: int, beat_in_bar: int) -> void: _note("beat", bar_index, beat_in_bar))
	if "bar" in kinds:
		p.bar.connect(func(bar_index: int) -> void: _note("bar", bar_index))
	if "note" in kinds:
		p.note_played.connect(func(instrument: String, note: int, velocity: float) -> void: _note("note", instrument, note, velocity))
	if "state" in kinds:
		p.state_changed.connect(func(from: String, to: String) -> void: _note("state", from, to))

func _make(source: String, kinds: Array = ["beat", "bar", "note", "state"], start := true) -> Variant:
	if cp != null and is_instance_valid(cp):
		cp.free()
	clock = 0
	since = 0.0
	buffer = 0.0
	extra_usec = 0
	got = []
	voided = 0
	cp = PlayerScript.new()
	cp.set_process(false)
	root.add_child(cp)
	cp.set_process(false)
	var diagnostics: Array = cp.load_source(source)
	if not cp.is_loaded():
		check("cue loads", false, str(diagnostics))
		return cp
	cp.transport.frame_source = fake_clock
	cp._music.mix_times_source = fake_mix_times
	cp._music.ticks_source = fake_ticks
	recording = CueRecordingSink.new()
	cp.conductor.sink = CueFanoutSink.new([cp.conductor.sink, recording])
	cp.upcoming_notes_changed.connect(func() -> void: voided += 1)
	_connect(cp, kinds)
	if start:
		_play()
	return cp

func _play() -> void:
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0

# One frame of the game at the clock's present reading.
func _frame() -> void:
	cp._process(0.0)

# Moves the clock to `frame` of the music (relative to cycle 0), a game frame every `stride`.
func _run_to(frame: int, stride: int = 0) -> void:
	var by := stride if stride > 0 else step_frames
	var target: int = cp.transport.origin_frame + frame
	while clock < target:
		clock = mini(clock + by, target)
		_frame()

func _run_to_cycle(c: float, stride: int = 0) -> void:
	_run_to(cp.transport.cycle_to_frame(c), stride)

func _of(kind: String) -> Array:
	return got.filter(func(g: Dictionary) -> bool: return g["kind"] == kind)

func _labels() -> Array:
	return got.map(func(g: Dictionary) -> String: return "%s %s %s %s" % [g["kind"], g["a"], g["b"], g["c"]])

func _first_difference(a: Array, b: Array) -> String:
	for i in maxi(a.size(), b.size()):
		if i >= a.size() or i >= b.size() or a[i] != b[i]:
			return "sizes %d and %d, first at %d: %s / %s" % [a.size(), b.size(), i, a.slice(i, i + 3), b.slice(i, i + 3)]
	return ""

# Every expected frame is reported once, on the first game frame at or after it.
func _check_frames(label: String, expected: Array, heard: Array, stride: int) -> void:
	var bad := ""
	if expected.size() != heard.size():
		bad = "expected %d, got %d" % [expected.size(), heard.size()]
	else:
		for i in expected.size():
			var late: int = int(heard[i]) - int(expected[i])
			if late < -1 or late > stride:
				bad = "number %d: due at %d, reported at %d" % [i, expected[i], heard[i]]
				break
	check(label, bad == "" and not expected.is_empty(), bad if bad != "" else "%d" % expected.size())

# --- tests ---

func _test_beats_and_notes() -> void:
	_make(PLAIN)
	_frame()
	check("nothing before cycle 0 is heard", got.is_empty() and cp.get_heard_cycle() == 0.0, str(got))
	_run_to_cycle(3.0, 700)
	var beats := _of("beat")
	var want: Array = []
	for i in 13:
		want.append(cp.transport.cycle_to_frame(i / 4.0))
	_check_frames("beats at their frames", want, beats.map(func(g: Dictionary) -> int: return g["frame"]), 700)
	check("beat numbering", beats.size() == 13 and beats[0]["a"] == 0 and beats[0]["b"] == 0 and beats[5]["a"] == 1 and beats[5]["b"] == 1, str(beats.slice(4, 6)))
	check("bar numbering", _of("bar").map(func(g: Dictionary) -> int: return g["a"]) == [0, 1, 2, 3], str(_of("bar")))
	var given: Array = recording.of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] <= cp.transport.cycle_to_frame(3.0))
	_check_frames("notes at the frames the scheduler gave out", given.map(func(e: Dictionary) -> int: return e["on_frame"]),
			_of("note").map(func(g: Dictionary) -> int: return g["frame"]), 700)
	var names: Array = given.map(func(e: Dictionary) -> String: return "%s %d %.3f" % [String(e["track"]).get_slice("/", 1), roundi(e["note"]), e["velocity"]])
	var reported: Array = _of("note").map(func(g: Dictionary) -> String: return "%s %d %.3f" % [g["a"], g["b"], g["c"]])
	check("instrument, note and velocity as scheduled, in order", names == reported, _first_difference(names, reported))
	check("at one time: bar, beat, then the notes in the pattern's order", _labels()[0].begins_with("bar") and _labels()[1].begins_with("beat")
			and _labels()[2].begins_with("note kick") and _labels()[3].begins_with("note hat"), str(_labels().slice(0, 4)))

func _test_latency_and_calibration() -> void:
	_make(PLAIN, ["beat"])
	cp._music.latency_sec = 0.05
	cp.calibration_offset_ms = 30.0
	var delay := roundi(0.08 * RATE)
	_run_to_cycle(1.5, 500)
	var want: Array = []
	for i in 6:
		want.append(cp.transport.cycle_to_frame(i / 4.0))
	var at_clock: Array = []
	var beats := _of("beat")
	for i in beats.size():
		at_clock.append(beats[i]["frame"])
	_check_frames("heard frames of the beats with latency", want, at_clock, 500)
	check("latency and calibration hold the position back", absi(_heard_frame(cp) - (clock - cp.transport.origin_frame - delay)) <= 1,
			"%d %d" % [_heard_frame(cp), clock - cp.transport.origin_frame - delay])
	var before: float = cp.get_heard_cycle()
	cp.calibration_offset_ms = 400.0
	check("raising the calibration does not move back", cp.get_heard_cycle() == before, str(cp.get_heard_cycle() - before))
	cp.calibration_offset_ms = -100.0
	check("a calibration below zero moves ahead", cp.get_heard_cycle() > before)
	cp.calibration_offset_ms = 5000.0
	var high: float = cp.calibration_offset_ms
	cp.calibration_offset_ms = NAN
	check("calibration is clamped, and NaN ignored", high == 500.0 and cp.calibration_offset_ms == 500.0, str(cp.calibration_offset_ms))

# A driver as the clock sees it: at `wall` frames of system time it has mixed the blocks up to then.
func _drive(wall: int, block: int, mixed_at: int) -> void:
	clock = cp.transport.origin_frame + mixed_at + block
	since = float(wall - mixed_at) / RATE
	extra_usec = roundi((wall + cp.transport.origin_frame - clock) * 1000000.0 / RATE)

# The output latency as play() and the running clock get it.
func _test_latency_read() -> void:
	_make(PLAIN, [], false)
	cp._music.latency_source = func() -> float: return 0.123
	cp.play()
	check("play() reads the output latency", is_equal_approx(cp._music.latency_sec, 0.123), str(cp._music.latency_sec))
	# The mix count, the mix times and the latency are read under one lock: a mix between them would
	# put them a buffer apart. Another thread cannot take the lock meanwhile.
	var other := Thread.new()
	var held := []
	cp._music.mix_times_source = func() -> Vector2:
		if held.is_empty():
			other.start(func() -> void:
				AudioServer.lock()
				AudioServer.unlock())
			OS.delay_msec(50)
			held.append(other.is_alive())
		return Vector2.ZERO
	cp._music.forget_mix()
	_frame()
	cp.get_heard_cycle()
	check("the clock readings are taken under the audio lock", held == [true], str(held))
	if other.is_started():
		other.wait_to_finish()

# Asking the driver costs: a paused or stopped player does not.
func _test_latency_not_asked() -> void:
	_make(PLAIN, [])
	var asked := [0]
	cp._music.latency_source = func() -> float:
		asked[0] += 1
		return 0.0
	_run_to(3 * RATE, 4000)
	var while_playing: int = asked[0]
	var ask_everything := func() -> void:
		for i in 10:
			extra_usec += 2_000_000
			cp._process(0.0)
			cp.get_heard_cycle()
			cp.get_time_to_next()
			cp.judge()
	paused = true
	ask_everything.call()
	var while_paused: int = asked[0] - while_playing
	paused = false
	cp.stop()
	ask_everything.call()
	check("the latency is asked while playing, not while paused or stopped", while_playing >= 2 and while_paused == 0
			and asked[0] == while_playing, "%d %d %d" % [while_playing, while_paused, asked[0]])

func _test_input_offset() -> void:
	_make(PLAIN, ["beat"])
	_run_to(16000)
	var heard := _heard_frame(cp)
	# Below 0 first: a clock moved ahead by it would show, one held back is hidden by "never back".
	cp.input_offset_ms = -30.0
	check("the input offset moves nothing else", _heard_frame(cp) == heard and absf(cp.get_time_to_next("beat") - (22050 - 16000) / float(RATE)) < 0.001,
			"%d %d" % [_heard_frame(cp), heard])
	cp.input_offset_ms = 30.0
	check("judge takes the input offset out of a press", absf(_judge_ms(11025) + 30.0) < 0.1, str(_judge_ms(11025)))
	check("and out of one without a time", absf(cp.judge() - ((16000 - 11025) * 1000.0 / RATE - 30.0)) < 0.1, str(cp.judge()))
	cp.input_offset_ms = 5000.0
	cp.input_offset_ms = NAN
	check("the input offset is clamped, and NaN ignored", cp.input_offset_ms == 500.0, str(cp.input_offset_ms))

# A switch that get_state() already shows, stopped before it is heard.
func _test_switch_then_stop() -> void:
	_make(PLAIN, ["state"])
	cp._music.latency_sec = 0.3
	_run_to(1000)
	cp.set_state("b")
	while cp.get_state() != "b" and clock < 10 * RATE:
		clock += 700
		_frame()
	check("get_state() runs ahead of state_changed", cp.get_state() == "b" and _of("state").is_empty(), str(_of("state")))
	cp.stop()
	for i in 30:
		clock += 700
		_frame()
	check("after stop() the switch is not reported", _of("state").is_empty() and cp.get_state() == "", str(_of("state")))
	_play()
	_run_to_cycle(2.0)
	check("nor in the next run", _of("state").is_empty(), str(_of("state")))

func _test_between_blocks() -> void:
	_make(PLAIN, ["beat"])
	_frame()
	var block := 4096
	buffer = float(block) / RATE
	# 700 frames of system time between the game's frames, a mix every 4096.
	var positions: Array = []
	var wall := 8192
	while wall < 60000:
		_drive(wall, block, (wall / block) * block)
		_frame()
		positions.append(_heard_frame(cp))
		wall += 700
	var moved := ""
	for i in range(1, positions.size()):
		if absi(positions[i] - positions[i - 1] - 700) > 2:
			moved = "step %d: %d to %d" % [i, positions[i - 1], positions[i]]
	check("the position moves evenly between mix blocks", moved == "", moved)
	check("a driver that reports no latency: one buffer behind", absi(positions[-1] - (wall - 700)) <= 2, "%d %d" % [positions[-1], wall - 700])
	# A mix thread that is late and early, and a clock read at any time: never backwards.
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var last: float = cp.get_heard_cycle()
	var back := 0
	var worst := 0.0
	var mixed_at: int = (wall / block) * block
	for i in 3000:
		var step := rng.randi_range(100, 1400)
		wall += step
		while mixed_at + block <= wall:
			mixed_at += block
		_drive(wall, block, maxi(0, mixed_at + rng.randi_range(-400, 400)))
		_frame()
		var now: float = cp.get_heard_cycle()
		if now < last:
			back += 1
		worst = maxf(worst, (now - last) * RATE - step)
		last = now
	check("never backwards with a jittering mix thread", back == 0, str(back))
	check("jitter does not jump further than itself", worst <= 1000.0, str(worst))
	# The device stops mixing: the position runs on to what was mixed, and no further.
	extra_usec += 9000
	_frame()
	extra_usec += 9000
	_frame()
	var reached: int = _heard_frame(cp)
	extra_usec += 100_000_000
	var held: int = _heard_frame(cp)
	check("a dead audio device: the position stops at what was mixed", held >= reached and held <= maxi(reached, clock - cp.transport.origin_frame + 1),
			"%d %d %d" % [reached, held, clock - cp.transport.origin_frame])
	# The latency counts when it is longer than the buffer.
	_make(PLAIN, ["beat"])
	buffer = 4096.0 / RATE
	since = 0.02
	_frame()
	clock = cp.transport.origin_frame + 20000
	cp._music.latency_sec = 0.2
	extra_usec = 0
	cp._music.forget_mix()
	check("a latency longer than the buffer: Godot's recipe", absi(_heard_frame(cp) - (20000 + roundi((0.02 - 0.2) * RATE))) <= 1, str(_heard_frame(cp)))
	# A mix in progress is not asked about until it has had time to finish.
	_make(PLAIN, ["beat"])
	_frame()
	var asked := [0]
	cp._music.mix_times_source = func() -> Vector2:
		asked[0] += 1
		return Vector2.ZERO
	clock = cp.transport.origin_frame + 2000
	_frame()
	cp.get_heard_cycle()
	check("a new mix count is not asked about at once", asked[0] == 0, str(asked))
	extra_usec += 9000
	_frame()
	_frame()
	check("but once, when it has settled", asked[0] == 1, str(asked))
	# More mixed than the time passed explains, as after an underrun: asked about at once.
	clock += RATE
	extra_usec -= 1_000_000
	cp.get_heard_cycle()
	check("a jump of the mix count is asked about at once", asked[0] == 2, str(asked))

func _test_tempo() -> void:
	_make(PLAIN)
	# Latency longer than the scheduling lookahead: the tempo that is heard is not the one scheduled.
	cp._music.latency_sec = 0.4
	var tempos := {"a": 240.0, "b": 100.0}
	cp.state_changed.connect(func(_from: String, to: String) -> void: cp.set_tempo(tempos[to]))
	var last := [0.0, 0]
	var target: int = cp.transport.origin_frame
	var asked := {}
	var voided_before := 0
	while cp.get_heard_cycle() < 9.0 and clock < target + 60 * RATE:
		clock += 700
		_frame()
		var now: float = cp.get_heard_cycle()
		if now < last[0]:
			last[1] += 1
		last[0] = now
		if now > 1.5 and not asked.has("b"):
			asked["b"] = true
			cp.set_state("b")
		if now > 4.5 and not asked.has("t"):
			asked["t"] = true
			voided_before = voided
			cp.set_tempo(180.0)
			_frame()
			check("set_tempo voids upcoming notes", voided == voided_before + 1, "%d %d" % [voided, voided_before])
		if now > 6.5 and not asked.has("a"):
			asked["a"] = true
			cp.set_state("a")
	check("never backwards over tempo changes", last[1] == 0 and cp.get_heard_cycle() >= 9.0, str(last))
	var beats := _of("beat")
	var numbers: Array = beats.map(func(g: Dictionary) -> int: return g["a"] * 4 + g["b"])
	check("each beat once over tempo changes", numbers == range(numbers.size()) and numbers.size() >= 36, str(numbers))
	var tempos_seen := {}
	var off_grid := ""
	var kicks: Array = recording.of_type("note").filter(func(e: Dictionary) -> bool: return String(e["track"]) == "a/kick")
	var by_frame := {}
	for g: Dictionary in beats:
		by_frame[g["a"] * 4 + g["b"]] = g["frame"]
	# Each kick of state a falls on a beat: the signal must come within one game frame of it.
	for e: Dictionary in kicks:
		var found := false
		for number: int in by_frame:
			var late: int = by_frame[number] - int(e["on_frame"])
			if late >= -1 and late <= 700:
				found = true
				break
		if not found and int(e["on_frame"]) <= _heard_frame(cp):
			off_grid = "kick at %d has no beat" % e["on_frame"]
	check("beats stay on the kicks over tempo changes", off_grid == "" and kicks.size() > 8, off_grid)
	for i in range(1, beats.size()):
		tempos_seen[roundi((beats[i]["frame"] - beats[i - 1]["frame"]) / 4000.0)] = true
	check("the tempos really differed", tempos_seen.size() >= 3, str(tempos_seen.keys()))
	var states: Array = _of("state")
	check("state_changed on the heard switch, before its bar", states.size() == 2 and absf(states[0]["cycle"] - roundf(states[0]["cycle"])) < 0.03,
			str(states))
	var at := got.find(states[0]) if states.size() > 0 else -1
	check("order at a switch: state, bar, beat", at >= 0 and got[at + 1]["kind"] == "bar" and got[at + 2]["kind"] == "beat", str(_labels().slice(at, at + 3)))

# The same run with smooth frames and with stalls: the same signals in the same order.
func _stalled_run(stalls: Array) -> Array:
	_make(RANDOM)
	var asked := false
	var i := 0
	while cp.get_heard_cycle() < 8.0:
		var by := 700
		if not stalls.is_empty() and i % 9 == 4:
			by = roundi(stalls[(i / 9) % stalls.size()] * RATE)
		# The request falls on the same scheduled cycle in every run.
		if not asked and cp.get_heard_cycle() < 2.3 and clock - cp.transport.origin_frame + by >= roundi(2.3 * RATE):
			_run_to(roundi(2.3 * RATE), 700)
			cp.set_state("b")
			asked = true
		else:
			clock += by
			_frame()
		i += 1
	var labels := _labels()
	var cut := labels.find("bar 8 <null> <null>")
	return labels.slice(0, cut)

func _test_stalls() -> void:
	var smooth := _stalled_run([])
	var stalled := _stalled_run([0.05, 0.2, 0.5, 1.0])
	check("stalls of 50 to 1000 ms: every signal once, in order", smooth == stalled and smooth.size() > 100, "%d %s" % [smooth.size(), _first_difference(smooth, stalled)])
	check("the stalls skipped audio notes, which were still reported", cp.get_skipped_note_count() > 0, str(cp.get_skipped_note_count()))
	_make(PLAIN)
	_run_to(100)
	clock += 3 * RATE
	_frame()
	var numbers: Array = _of("beat").map(func(g: Dictionary) -> int: return g["a"] * 4 + g["b"])
	check("a 3 s stall in one frame: all beats at once, in order", numbers == range(13), str(numbers))

func _test_pause() -> void:
	_make(PLAIN)
	_run_to_cycle(0.6)
	var before: float = cp.get_heard_cycle()
	var count := got.size()
	paused = true
	clock += 4096
	since = 0.05
	check("paused: the position stands still", cp.get_heard_cycle() == before and cp.get_time_to_next("beat") > 0.0, str(cp.get_heard_cycle() - before))
	check("paused: judge gives no verdict", cp.judge() == INF, str(cp.judge()))
	clock -= 4096
	since = 0.0
	paused = false
	check("unpaused: no jump back", cp.get_heard_cycle() >= before)
	_run_to_cycle(1.1)
	check("unpaused: it goes on", _of("beat").size() == 5 and got.size() > count, str(_of("beat").size()))
	# The mix times from before a pause say nothing after it: they are asked for anew.
	_make(PLAIN, ["beat"])
	buffer = 4096.0 / RATE
	since = 0.01
	_frame()
	clock = cp.transport.origin_frame + 20000
	_frame()
	extra_usec += 9000
	_frame()
	paused = true
	extra_usec += 1_000_000
	since = 0.03
	paused = false
	check("unpaused: counted from the mix times of now", absi(_heard_frame(cp) - (20000 - 4096 + roundi(0.03 * RATE))) <= 1, str(_heard_frame(cp)))
	_make(PLAIN)
	_run_to_cycle(1.1)
	cp.keep_playing_when_paused = true
	paused = true
	_run_to_cycle(1.6)
	check("keep_playing_when_paused: the position moves", cp.get_heard_cycle() > 1.5 and is_finite(cp.judge()), str(cp.get_heard_cycle()))
	paused = false

func _test_restart_and_handlers() -> void:
	_make(PLAIN)
	_run_to_cycle(1.3)
	got = []
	_play()
	check("restart: the position starts again", cp.get_heard_cycle() == 0.0)
	_run_to_cycle(0.6)
	var numbers: Array = _of("beat").map(func(g: Dictionary) -> int: return g["a"] * 4 + g["b"])
	check("restart: beats from 0, nothing left of the old run", numbers == [0, 1, 2] and _of("note").size() > 0 and _of("note")[0]["cycle"] < 0.1, str(numbers))

	for kind: String in ["beat", "bar", "note", "state"]:
		for action: String in ["stop", "play", "load"]:
			_make(PLAIN)
			var seen := [0, -1, false]
			var target: Signal = {"beat": cp.beat, "bar": cp.bar, "note": cp.note_played, "state": cp.state_changed}[kind]
			var act := func() -> void:
				if seen[2] and seen[0] == 0:
					seen[0] = 1
					seen[1] = got.size()
					match action:
						"stop": cp.stop()
						"play": cp.play()
						"load": cp.load_source(PLAIN)
			match kind:
				"beat": target.connect(func(_a: int, _b: int) -> void: act.call())
				"bar": target.connect(func(_a: int) -> void: act.call())
				"note": target.connect(func(_a: String, _b: int, _c: float) -> void: act.call())
				"state": target.connect(func(_a: String, _b: String) -> void: act.call())
			_run_to_cycle(0.3)
			cp.set_state("b")
			# One long frame, so that many events wait behind the one whose handler acts.
			seen[2] = true
			clock += 2 * RATE
			_frame()
			check("%s() in a %s handler: nothing more of that run" % [action, kind], seen[0] == 1 and got.size() == seen[1], "%s of %d" % [seen, got.size()])

	# A restart that is already audible inside the handler (the calibration is below zero and the
	# handler schedules ahead): the old frame's loop must not report the new run.
	_make(PLAIN)
	cp.calibration_offset_ms = -400.0
	_run_to_cycle(0.3)
	var restarted := [false, -1]
	cp.bar.connect(func(_b: int) -> void:
		if not restarted[0]:
			restarted[0] = true
			restarted[1] = got.size()
			cp.play()
			cp._music.latency_sec = 0.0
			cp.prebuffer(1.0)
			cp.get_heard_cycle())
	clock += 2 * RATE
	_frame()
	check("a restart heard at once: nothing more in that frame", restarted[0] and got.size() == restarted[1], "%s of %d" % [restarted, got.size()])
	_frame()
	check("and the new run is reported from the next", got.size() > restarted[1] and got[restarted[1]]["kind"] == "bar" and got[restarted[1]]["a"] == 0,
			str(_labels().slice(restarted[1], restarted[1] + 3)))

	# Freeing the player: queue_free(), or free() of its parent. (Godot itself refuses free() on the
	# node whose signal is running.)
	for kind: String in ["beat", "note", "upcoming", "state"]:
		for parent_freed: bool in [false, true]:
			_make(PLAIN)
			var holder := Node.new()
			root.add_child(holder)
			cp.reparent(holder)
			var player = cp
			cp.set_process(false)
			_play()
			_frame()
			if kind == "state" or kind == "upcoming":
				player.set_state("b")
			var calls := [0]
			var act := func() -> void:
				calls[0] += 1
				if parent_freed:
					holder.free()
				else:
					player.queue_free()
			match kind:
				"beat": player.beat.connect(func(_a: int, _b: int) -> void: act.call(), CONNECT_ONE_SHOT)
				"note": player.note_played.connect(func(_a: String, _b: int, _c: float) -> void: act.call(), CONNECT_ONE_SHOT)
				"state": player.state_changed.connect(func(_a: String, _b: String) -> void: act.call(), CONNECT_ONE_SHOT)
				"upcoming": player.upcoming_notes_changed.connect(act, CONNECT_ONE_SHOT)
			clock += 2 * RATE
			player._process(0.0)
			check("%s in a %s handler" % ["free() of the parent" if parent_freed else "queue_free()", kind], calls[0] == 1
					and (not is_instance_valid(player) or player.is_queued_for_deletion()), str(calls))
			if is_instance_valid(holder):
				holder.free()
			cp = null

func _test_meters() -> void:
	for meter: Array in [[3, "tempo 180 3/4"], [7, "tempo 420 7/8"], [5, "tempo 300 5/4"]]:
		var bpb: int = meter[0]
		_make(meter[1] + "\nstate a:\n  s(\"kick*%d\")\n" % bpb, ["beat", "bar", "note"])
		_run_to_cycle(2.99)
		var beats := _of("beat")
		var in_bar: Array = beats.map(func(g: Dictionary) -> int: return g["b"])
		var want: Array = []
		for i in bpb * 3:
			want.append(i % bpb)
		check("%d beats to the bar: numbering" % bpb, in_bar == want and _of("bar").size() == 3, str(in_bar))
		var on_kicks := _of("note").size() == beats.size()
		for i in mini(beats.size(), _of("note").size()):
			on_kicks = on_kicks and beats[i]["frame"] == _of("note")[i]["frame"]
		check("%d beats to the bar: beats on the notes" % bpb, on_kicks)
		_run_to_cycle(3.0 + 0.5 / bpb)
		check("%d beats to the bar: phases" % bpb, absf(cp.get_beat_phase() - 0.5) < 0.01 and absf(cp.get_bar_phase() - 0.5 / bpb) < 0.01,
				"%f %f" % [cp.get_beat_phase(), cp.get_bar_phase()])

func _test_many_notes() -> void:
	var source := "tempo 240\nstate a:\n"
	for i in 6:
		source += "  s(\"hat*64\")\n"
	source += "  note(\"[c4,e4,g4]*16\").s(\"marker\")\n"
	_make(source, ["note"])
	_run_to_cycle(0.999, 3000)
	clock += 3 * RATE
	var before := got.size()
	_frame()
	clock += 3 * RATE
	var start := Time.get_ticks_msec()
	_frame()
	var took := Time.get_ticks_msec() - start
	_run_to_cycle(8.0 - 0.001, 3000)
	check("thousands of notes, each once", got.size() == 8 * (6 * 64 + 48), "%d, %d before the stall, the stalled frame took %d ms" % [got.size(), before, took])
	var chords := got.filter(func(g: Dictionary) -> bool: return g["a"] == "marker")
	check("notes of a chord in one frame, in the pattern's order", chords.size() == 384 and [chords[0]["b"], chords[1]["b"], chords[2]["b"]] == [60, 64, 67]
			and chords[0]["frame"] == chords[2]["frame"], str(chords.slice(0, 3)))

func _test_listeners() -> void:
	_make(PLAIN, [])
	_run_to_cycle(20.0)
	check("nobody listening: scheduled notes do not pile up", cp._music._windows.size() <= 12, str(cp._music._windows.size()))
	# Just after the notes of cycle 20.5, which must not be sent to the new listener.
	_run_to(cp.transport.cycle_to_frame(20.5) + 200)
	_connect(cp, ["note", "beat"])
	var from: int = _heard_frame(cp)
	_run_to_cycle(22.0)
	var given: Array = recording.of_type("note").filter(func(e: Dictionary) -> bool:
		return e["on_frame"] > from and e["on_frame"] <= cp.transport.cycle_to_frame(22.0))
	_check_frames("connected mid-play: every note from then on, none from before", given.map(func(e: Dictionary) -> int: return e["on_frame"]),
			_of("note").map(func(g: Dictionary) -> int: return g["frame"]), step_frames)
	var numbers: Array = _of("beat").map(func(g: Dictionary) -> int: return g["a"] * 4 + g["b"])
	check("connected mid-play: beats from the next one", numbers == range(83, 89), str(numbers))
	# Connected from inside another signal's handler.
	_make(PLAIN, [])
	var late: Array = []
	cp.bar.connect(func(bar_index: int) -> void:
		if bar_index == 1:
			cp.note_played.connect(func(instrument: String, _n: int, _v: float) -> void: late.append(instrument)))
	_run_to_cycle(1.3)
	check("connected inside a handler: the notes of that moment on", late.count("kick") == 2 and late.count("hat") == 3, str(late))

func _judge_ms(frame: int, quant: String = "beat") -> float:
	# An input taken when the music was at `frame`, judged 30 ms later.
	var now: int = clock - cp.transport.origin_frame
	var age := roundi((now - frame) * 1000000.0 / RATE)
	return cp.judge(quant, fake_ticks() - age)

func _test_queries() -> void:
	_make(PLAIN, [])
	check("judge before the first frame", cp.judge() == INF)
	check("time to the first beat before it", absf(cp.get_time_to_next("beat") - 0.1) < 0.002, str(cp.get_time_to_next("beat")))
	_frame()
	check("an early press on the first beat", absf(cp.judge("beat", fake_ticks()) + 100.0) < 0.1, str(cp.judge("beat", fake_ticks())))
	_run_to(16000)
	var beat := 11025
	check("early", absf(_judge_ms(beat - 441) + 10.0) < 0.1, str(_judge_ms(beat - 441)))
	check("late", absf(_judge_ms(beat + 882) - 20.0) < 0.1, str(_judge_ms(beat + 882)))
	check("on it", absf(_judge_ms(beat)) < 0.1, str(_judge_ms(beat)))
	check("either side of halfway", absf(_judge_ms(beat + 5400) - 122.45) < 0.1 and absf(_judge_ms(beat + 5600) + 123.02) < 0.1,
			"%f %f" % [_judge_ms(beat + 5400), _judge_ms(beat + 5600)])
	check("a finer grid", absf(_judge_ms(beat + 5400, "beat/2") + 2.55) < 0.1, str(_judge_ms(beat + 5400, "beat/2")))
	check("the bar grid", absf(_judge_ms(44100 - 4410, "bar") + 100.0) < 0.1, str(_judge_ms(39690, "bar")))
	cp.calibration_offset_ms = 25.0
	check("calibration moves the verdict", absf(_judge_ms(beat) + 25.0) < 0.1, str(_judge_ms(beat)))
	cp.calibration_offset_ms = 0.0
	check("no grid in 'now' or a wrong word", cp.judge("now") == INF and cp.judge("beats") == INF)
	check("judge without a time is now", absf(cp.judge() - (16000 - beat) * 1000.0 / RATE) < 0.1, str(cp.judge()))
	check("time to the next beat, bar and fraction", absf(cp.get_time_to_next("beat") - (22050 - 16000) / float(RATE)) < 0.001
			and absf(cp.get_time_to_next("bar") - (44100 - 16000) / float(RATE)) < 0.001
			and absf(cp.get_time_to_next("beat/4") - (16538 - 16000) / float(RATE)) < 0.001 and cp.get_time_to_next("now") == 0.0,
			"%f %f" % [cp.get_time_to_next("beat"), cp.get_time_to_next("bar")])
	check("time to next of a wrong word", cp.get_time_to_next("bars") == INF)
	_run_to(22050)
	check("on a beat the time to it is 0", cp.get_time_to_next("beat") < 0.001 and cp.get_beat_phase() < 0.001, str(cp.get_time_to_next("beat")))
	# Across a tempo change: the neighbours are not equally far.
	_run_to(30000)
	cp.set_tempo(60.0)
	_run_to(44100 + 2000)
	var after: float = cp.get_time_to_next("beat")
	check("time to the next beat at the new tempo", absf(after - (44100 - 2000) / float(RATE)) < 0.001, str(after))
	check("late against the last beat of the old tempo", absf(_judge_ms(33075 + 4000) - 4000.0 / RATE * 1000.0) < 0.1, str(_judge_ms(37075)))
	check("early against the first beat of the new tempo", absf(_judge_ms(44100 + 30000) + 14100.0 / RATE * 1000.0) < 0.1, str(_judge_ms(74100)))
	cp.stop()
	check("stopped: no position, no verdict", cp.get_heard_cycle() == 0.0 and cp.judge() == INF and cp.get_time_to_next() == INF
			and cp.get_beat_phase() == 0.0 and cp.get_upcoming_notes("kick") == {"notes": [], "until_cycle": 0.0})
	var empty = PlayerScript.new()
	check("nothing loaded", empty.get_heard_cycle() == 0.0 and empty.get_beat_phase() == 0.0 and empty.get_bar_phase() == 0.0
			and empty.judge() == INF and empty.get_time_to_next() == INF and empty.get_upcoming_notes("kick")["notes"].is_empty())
	empty.free()

func _note_line(cycle: float, note: int, velocity: float) -> String:
	return "%.5f %d %.4f" % [cycle, note, velocity]

# Asks, plays on to "until_cycle" and compares with what note_played and the sink then got.
func _preview(label: String, instrument: String, cycles: float) -> Dictionary:
	var answer: Dictionary = cp.get_upcoming_notes(instrument, cycles)
	var until: float = answer["until_cycle"]
	var from_frame: int = cp.transport.cycle_to_frame(cp._music.get_cycle()) if cp._music.get_cycle() > -INF else -1
	var count := got.size()
	var scheduled: Array = answer["notes"].map(func(n: Dictionary) -> String:
		return "%d %d %.4f" % [cp.transport.cycle_to_frame(n["cycle"]), n["note"], n["velocity"]])
	_run_to(cp.transport.cycle_to_frame(until) + 2000)
	var until_frame: int = cp.transport.cycle_to_frame(until)
	var heard: Array = got.slice(count).filter(func(g: Dictionary) -> bool: return g["kind"] == "note" and g["a"] == instrument)
	var want: Array = answer["notes"]
	var bad := ""
	var matched := 0
	for g: Dictionary in heard:
		if matched < want.size():
			var due: int = cp.transport.cycle_to_frame(want[matched]["cycle"])
			if g["b"] == want[matched]["note"] and absf(g["c"] - want[matched]["velocity"]) < 0.00001 and g["frame"] >= due - 1 and g["frame"] <= due + step_frames:
				matched += 1
				continue
		if g["frame"] < until_frame:
			bad = "heard %s at %d, not foretold as number %d" % [g["b"], g["frame"], matched]
			break
	if bad == "" and matched != want.size():
		bad = "%d of %d foretold notes were heard" % [matched, want.size()]
	if instrument != "marker":
		var given: Array = recording.of_type("note").filter(func(e: Dictionary) -> bool:
			return e["on_frame"] > from_frame and e["on_frame"] < until_frame and String(e["track"]).ends_with("/" + instrument) and e["velocity"] > 0.0)
		var lines: Array = given.map(func(e: Dictionary) -> String: return "%d %d %.4f" % [e["on_frame"], roundi(e["note"]), e["velocity"]])
		lines.sort()
		scheduled.sort()
		if bad == "" and lines != scheduled:
			bad = "sink: " + _first_difference(scheduled, lines)
	check(label, bad == "" and want.size() > 0, bad if bad != "" else "%d notes up to cycle %.3f" % [want.size(), until])
	return answer

func _test_preview() -> void:
	_make(RANDOM)
	_frame()
	var first := _preview("preview from the start, six cycles of random patterns", "lead", 6.0)
	check("until_cycle is what was asked", absf(first["until_cycle"] - 6.0) < 0.001, str(first["until_cycle"]))
	_preview("preview of silent markers", "marker", 4.0)
	_run_to_cycle(cp.get_heard_cycle() + 0.37)
	var count := voided
	cp.set_param("danger", 0.0)
	_frame()
	check("a changed param voids", voided == count + 1, "%d %d" % [voided, count])
	cp.set_param("danger", 0.0)
	cp.set_state(cp.get_state())
	_frame()
	check("an unchanged param and state do not", voided == count + 1, "%d %d" % [voided, count])
	_preview("preview right after a param change, part of it already scheduled", "marker", 3.0)
	count = voided
	cp.set("params/danger", 0.3)
	_frame()
	check("a param written as a property voids", voided == count + 1, "%d %d" % [voided, count])
	count = voided
	check("stinger accepted", cp.stinger("sting"))
	_frame()
	check("a stinger voids", voided == count + 1, "%d %d" % [voided, count])
	_preview("preview with a stinger", "lead", 3.0)
	_run_to_cycle(floorf(cp.get_heard_cycle()) + 1.4)
	count = voided
	cp.set_state("b")
	_frame()
	check("a state request voids", voided == count + 1, "%d %d" % [voided, count])
	var pending: float = cp.conductor.get_pending_cycle()
	count = voided
	var cut := _preview("preview with a switch waiting", "lead", 8.0)
	check("it holds up to the switch only", cut["until_cycle"] == pending, "%s %s" % [cut["until_cycle"], pending])
	check("the scheduled switch voids", voided >= count + 1, "%d %d" % [voided, count])
	_preview("preview in the new state, the fade and fill still running", "marker", 4.0)
	_preview("preview of the degraded state", "lead", 4.0)
	# Asked on every frame: the answers must not change what is played.
	var played: Array = []
	for ask: bool in [false, true]:
		_make(RANDOM, ["note"])
		while cp.get_heard_cycle() < 5.0:
			clock += step_frames
			_frame()
			if ask:
				cp.get_upcoming_notes("lead", 2.0)
		played.append(recording.of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] < 5 * RATE))
	check("asking changes nothing that is played", str(played[0]) == str(played[1]) and played[0].size() > 30, "%d %d" % [played[0].size(), played[1].size()])
	check("cycles are capped", cp.get_upcoming_notes("marker", 1000.0)["until_cycle"] - cp.get_heard_cycle() <= 16.001)
	check("unknown instrument and NaN", cp.get_upcoming_notes("gong")["notes"].is_empty() and cp.get_upcoming_notes("lead", NAN)["notes"].is_empty())
	var count2 := voided
	cp.stop()
	check("stop voids at once", voided == count2 + 1, "%d %d" % [voided, count2])
	_play()
	_frame()
	count2 = voided
	cp.load_source(PLAIN)
	check("a load while playing tells nobody in the middle of it", voided == count2, "%d %d" % [voided, count2])
	_frame()
	_frame()
	check("a load while playing voids on the next frame", voided == count2 + 1, "%d %d" % [voided, count2])

# A param that only drives a bind changes no note; and telling is once a frame at most.
func _test_preview_voiding() -> void:
	_make("tempo 240\nparam bright 0..1 = 0.5\nparam busy 0..1 = 0.5\nstate a:\n  s(\"pad\")\n  s(\"marker*8\").degradeBy(game(\"busy\"))\nbind pad.lpf <- bright 400..4000\n", [])
	_run_to(3000)
	var count := voided
	for i in 20:
		cp.set_param("bright", i / 20.0)
		_run_to(3000 + 700 * (i + 1))
	check("a param that only drives a bind does not void", voided == count, str(voided - count))
	cp.set_param("busy", 0.1)
	cp.set_param("busy", 0.2)
	_frame()
	_frame()
	check("one a pattern reads does, once", voided == count + 1, str(voided - count))
	# Read by the preview's own query only: the answer depends on it just the same.
	_make("tempo 240\nparam busy 0..1 = 0.5\nstate a:\n  cat(s(\"kick\"), s(\"marker*4\").degradeBy(game(\"busy\")))\n", [])
	_run_to(3000)
	count = voided
	cp.get_upcoming_notes("marker", 4.0)
	cp.set_param("busy", 0.1)
	_frame()
	check("a param that only the preview has read voids it", voided == count + 1, str(voided - count))
	count = voided
	cp.stop()
	cp.play()
	cp._music.latency_sec = 0.0
	_frame()
	check("stop() and play() in one frame are told once in it", voided == count + 1, str(voided - count))
	_frame()
	check("and the rest a frame later", voided == count + 2, str(voided - count))

# A note that has just been heard is not upcoming.
func _test_preview_past() -> void:
	_make(PLAIN, [])
	for late: int in [1, 200, 1900]:
		_run_to(11025 * (2 if late == 1 else 3 if late == 200 else 5) + late)
		var notes: Array = cp.get_upcoming_notes("kick", 1.0)["notes"]
		var first: int = cp.transport.cycle_to_frame(notes[0]["cycle"]) if not notes.is_empty() else -1
		check("a note heard %d frames ago is not in the preview" % late, first > _heard_frame(cp), "%d %d" % [first, _heard_frame(cp)])

func _test_markers() -> void:
	_make("tempo 240\nstate a:\n  s(\"marker*2\")\n  s(\"marker:2*2\").gain(\"1 0\")\n")
	_run_to_cycle(1.9)
	var notes: Array = _of("note").map(func(g: Dictionary) -> String: return "%s %d %.2f" % [g["a"], g["b"], g["c"]])
	check("markers are reported, velocity 0 is not", notes.slice(0, 3) == ["marker 60 0.80", "marker 62 0.80", "marker 60 0.80"] and notes.size() == 6, str(notes))
	# All players are paused under one lock, before Godot gets to the children one by one.
	cp._set_players_paused(true)
	var stopped: bool = cp._clock_player.stream_paused
	cp._set_players_paused(false)
	check("the hidden clock player is paused with the node", stopped and not cp._clock_player.stream_paused)
	check("a marker has no player, the cue still has a clock", cp.players.is_empty() and cp.transport.players.size() == 1 and _of("beat").size() == 8,
			"%d %d" % [cp.players.size(), _of("beat").size()])
	check("nothing is sent to the sink for a marker", recording.of_type("note").is_empty())
	# On the real clock too: the clock player must count.
	cp.transport.frame_source = Callable()
	cp.play()
	OS.delay_msec(300)
	check("a cue of markers runs on the audio clock", cp.transport.now_frame() > 0, str(cp.transport.now_frame()))
	_make("tempo 240\nstate a:\n  s(\"kick\")\nstate b:\n  s(\"marker*4\")\ntransition a -> b on bar fade 0.5\n")
	_run_to_cycle(0.2)
	cp.set_state("b")
	_run_to_cycle(2.0)
	check("a group of markers only still takes gain ramps", cp._sink.groups.has("b"))
	check("a state of markers only", cp.get_state() == "b" and _of("note").filter(func(g: Dictionary) -> bool: return g["a"] == "marker").size() == 5,
			str(_of("note").size()))
	var errors := ErrorCount.new()
	OS.add_logger(errors)
	var r: Dictionary = cp.play_quantized("marker", 60, "now")
	OS.remove_logger(errors)
	check("play_quantized has nothing to play for a marker, says why, and no error", not r["scheduled"] and errors.errors == 0
			and errors.messages.size() == 1 and errors.messages[0].contains("silent instrument"), "%s %s" % [r, errors.messages])
	var own := CueCatalog.from_dict({"version": 1, "instruments": {"spawn": {"silent": true}}})
	check("a project's own silent instrument", own.errors.is_empty() and own.is_silent("spawn") and own.validate_presets().is_empty()
			and own.create_configuration("spawn") == null, str(own.errors))
	for wrong: Dictionary in [{"silent": true, "preset": "BassPreset"}, {"silent": "yes"}, {"silent": false},
			{"silent": true, "controls": {"lpf": {"target": "x", "lo": 0, "hi": 1}}}]:
		var bad := CueCatalog.from_dict({"version": 1, "instruments": {"spawn": wrong}})
		check("refused: %s" % wrong, not bad.errors.is_empty() and not bad.has_instrument("spawn"), str(bad.errors))
	var rendered: Dictionary = CueRenderer.render("state a:\n  s(\"kick\")\n  s(\"marker*4\")\nstate b:\n  s(\"marker\")\n",
			{"duration_cycles": 1.0}, CueCatalog.load_default())
	check("the offline renderer skips markers", bool(rendered.get("ok", false)), str(rendered.get("diagnostics", rendered.keys())))

# Frame numbers overflow at such a tempo: nothing may loop or report what has not been.
func _test_absurd_tempo() -> void:
	for listening: bool in [false, true]:
		_make(PLAIN, ["beat", "note"] if listening else [])
		_run_to_cycle(0.6)
		cp.set_tempo(1.0e-15)
		_run_to(3 * RATE, 4000)
		check("an absurd tempo, listening %s: the call returns" % listening, cp.get_heard_cycle() < 1.01 and _of("beat").size() <= 5,
				"%f %d" % [cp.get_heard_cycle(), _of("beat").size()])

# A test or an offline tool with its own frame_source, and no mix times given.
func _test_own_clock() -> void:
	_make(PLAIN, ["beat"])
	cp._music.mix_times_source = Callable()
	cp._music.ticks_source = Callable()
	_frame()
	clock = cp.transport.origin_frame + 30000
	_frame()
	check("a clock of one's own is taken as it is", absi(_heard_frame(cp) - 30000) <= 1 and _of("beat").size() == 3,
			"%d %d" % [_heard_frame(cp), _of("beat").size()])

# --- the real clock ---

# The tests with the clock in hand, in the first frame: nodes are in the tree from then on.
func _test_controlled() -> void:
	_test_beats_and_notes()
	_test_latency_and_calibration()
	_test_latency_read()
	_test_latency_not_asked()
	_test_input_offset()
	_test_switch_then_stop()
	_test_between_blocks()
	_test_tempo()
	_test_stalls()
	_test_pause()
	_test_restart_and_handlers()
	_test_meters()
	_test_many_notes()
	_test_listeners()
	_test_queries()
	_test_preview()
	_test_preview_voiding()
	_test_preview_past()
	_test_markers()
	_test_absurd_tempo()
	_test_own_clock()
	if cp != null and is_instance_valid(cp):
		cp.free()

func _process(delta: float) -> bool:
	_wall += delta
	_frames += 1
	match _live_step:
		0:
			_test_controlled()
			cp = PlayerScript.new()
			root.add_child(cp)
			cp.load_source(PLAIN)
			cp.lookahead = 0.6   # a busy machine must not turn this into a test of its speed
			got = []
			_connect(cp)
			cp.play()
			_wall = 0.0
			_live_step = 1
		1:
			var now: float = cp.get_heard_cycle()
			if now < _real_last:
				_real_back += 1
			if now > 0.0:
				_real_moves[now] = true
			_real_last = now
			if _wall > 3.0:
				var numbers: Array = _of("beat").map(func(g: Dictionary) -> int: return g["a"] * 4 + g["b"])
				check("real clock: never backwards", _real_back == 0, str(_real_back))
				check("real clock: the position moves between blocks", _real_moves.size() > 3.0 * RATE / 4096 * 2 or _frames < 100,
						"%d positions in %d frames" % [_real_moves.size(), _frames])
				check("real clock: each beat once", numbers.size() >= 4 and numbers == range(numbers.size()), str(numbers))
				check("real clock: no late events", cp.get_late_event_count() == 0, str(cp.get_late_event_count()))
				cp.free()
				got = []
				_demo = load(DEMO).instantiate()
				root.add_child(_demo)
				cp = _demo.player
				_wall = 0.0
				_live_step = 2
		2:
			if _wall > 1.5 and _demo.falling.size() > 0:
				check("demo: playing, notes falling", cp.is_playing() and not _demo.upcoming.is_empty(), str(_demo.upcoming.size()))
				var press := InputEventKey.new()
				press.keycode = KEY_SPACE
				press.pressed = true
				_demo._input(press)
				check("demo: Space is judged", _demo.judge_label.text.contains(" ms "), _demo.judge_label.text)
				_demo.free()
				cp = null
				return finish()
			elif _wall > 20.0:
				check("demo: notes fall", false, "%d %d" % [_demo.falling.size(), _demo.upcoming.size()])
				return finish()
	return false
