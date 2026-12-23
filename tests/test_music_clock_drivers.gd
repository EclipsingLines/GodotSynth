extends SceneTree
# The heard clock against simulated audio drivers (sim_driver.gd): how even the position is where the
# driver's block is not the mixer's, how it settles after an interruption, and how it follows a
# changed output latency. Time and random numbers are the test's own, so every run is the same.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_music_clock_drivers.gd

const Sim = preload("sim_driver.gd")

# name, mix rate, driver block, parts, jitter s, grid s, reported latency s,
# then the limits in ms around the middle: the share that must be within 3 ms, lowest, highest.
const PATTERNS := [
	["WASAPI 480 at 48 kHz", 48000, 480, 1, 0.002, 0.0, 0.010, 0.98, -3.0, 3.5],
	["WASAPI 960 at 48 kHz", 48000, 960, 1, 0.002, 0.0, 0.020, 0.98, -3.0, 3.5],
	["1024 in bursts, 20 ms mixer", 48000, 1024, 1, 0.001, 0.020, 0.0, 0.90, -12.0, 5.0],
	["PulseAudio 1024", 44100, 1024, 1, 0.003, 0.0, 0.030, 1.0, -1.5, 1.5],
	["web, 128-frame quanta", 48000, 128, 1, 0.001, 0.0, 0.040, 0.99, -3.5, 3.5],
	["Dummy 4096", 44100, 4096, 1, 0.001, 0.0, 0.0, 1.0, -1.0, 1.0],
	["CoreAudio 512", 44100, 512, 1, 0.001, 0.0, 0.0, 1.0, -1.0, 1.0],
	["CoreAudio 1024 in two parts", 44100, 1024, 2, 0.001, 0.0, 0.0, 1.0, -1.0, 1.0],
]

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _sim(pattern: Array, seed_value: int = 1) -> Sim:
	var s := Sim.new()
	s.setup(pattern[1], pattern[2], pattern[3], pattern[4], pattern[5], pattern[6], seed_value)
	return s

# Plays for `seconds` at `fps`. Each entry: [time, error in ms against the device's clock, position in
# ms as the game has it (never back), length of the frame in ms]. `passed` counts positions beyond
# what was mixed.
var passed := 0
func _play(s: Sim, seconds: float, fps: float, state: Dictionary) -> Array:
	var out: Array = []
	var until := s.time + seconds
	while s.time < until:
		var before := s.time
		var position := s.frame(fps)
		if position > s.mixed + 0.5:
			passed += 1
		if not s.paused:
			state["music"] = float(state.get("music", 0.0)) + (s.time - before) * s.rate * (1.0 + s.ppm * 1.0e-6)
		state["held"] = maxf(float(state.get("held", -INF)), position)
		out.append([s.time, (position - float(state.get("music", 0.0))) / s.rate * 1000.0,
				float(state["held"]) / s.rate * 1000.0, (s.time - before) * 1000.0])
	return out

func _errors(samples: Array) -> Array:
	var v: Array = samples.map(func(e: Array) -> float: return e[1])
	v.sort()
	return v

func _middle(samples: Array) -> float:
	return _errors(samples)[samples.size() / 2]

# Frames in which the position stood still, or nearly.
func _stood(samples: Array) -> int:
	var count := 0
	for i in range(1, samples.size()):
		if samples[i][2] - samples[i - 1][2] < 0.2 * samples[i][3]:
			count += 1
	return count

func _from(samples: Array, time: float) -> Array:
	return samples.filter(func(e: Array) -> bool: return e[0] >= time)

# The furthest any reading from `time` on is from `middle`.
func _worst(samples: Array, time: float, middle: float) -> float:
	var worst := 0.0
	for e: Array in _from(samples, time):
		worst = maxf(worst, absf(e[1] - middle))
	return worst

func _test_patterns() -> void:
	passed = 0
	for p: Array in PATTERNS:
		var middles: Array[float] = []
		for fps: int in [30, 60, 144]:
			var s := _sim(p, fps)
			var all := _play(s, 90.0, fps, {})
			var samples := _from(all, 5.0)
			var middle := _middle(samples)
			var errors := _errors(samples)
			var within := errors.filter(func(x: float) -> bool: return absf(x - middle) <= 3.0).size() / float(errors.size())
			var low: float = errors[errors.size() / 100] - middle
			var high: float = errors[errors.size() * 99 / 100] - middle
			check("%s at %d fps: even" % [p[0], fps], within >= p[7] and low >= p[8] and high <= p[9],
					"%.3f within 3 ms, p1 %.1f p99 %.1f" % [within, low, high])
			# The bursts let the position run into what was mixed and stand there.
			if p[5] == 0.0:
				check("%s at %d fps: settled and moving" % [p[0], fps], _worst(all, 3.0, middle) <= 4.0 and _stood(samples) == 0,
						"%.1f ms after 3 s, stood %d" % [_worst(all, 3.0, middle), _stood(samples)])
			middles.append(middle)
			s.free_transport()
		# What a player calibrates must not change with the frame rate.
		check("%s: the same middle at every frame rate" % p[0], middles.max() - middles.min() <= 1.0, str(middles))
	check("never past what was mixed", passed == 0, str(passed))

func _test_hour() -> void:
	var s := _sim(PATTERNS[0])
	var state := {}
	var first := _middle(_from(_play(s, 65.0, 60.0, state), 5.0))
	_play(s, 3600.0 - 125.0, 60.0, state)
	var last := _middle(_play(s, 60.0, 60.0, state))
	check("an hour with a device clock 80 ppm off: no drift", absf(last - first) < 1.0, "%.2f ms" % (last - first))
	s.free_transport()

# After an interruption the position is soon even again, around wherever its middle then is.
func _test_interruptions() -> void:
	for p: Array in [PATTERNS[0], PATTERNS[1], PATTERNS[3], PATTERNS[5]]:
		for what: String in ["a stall of the game", "a pause", "a stall of the audio thread", "a changed mix rate"]:
			var s := _sim(p, 3)
			var state := {}
			_play(s, 10.0, 60.0, state)
			match what:
				"a stall of the game":
					s.pass_time(0.7)
					state["music"] = float(state["music"]) + 0.7 * s.rate * (1.0 + s.ppm * 1.0e-6)
				"a pause":
					s.paused = true
					s.music.forget_mix()
					s.pass_time(1.3)
					s.paused = false
					s.music.forget_mix()
				"a stall of the audio thread":
					s.stall_audio(0.2)
				"a changed mix rate":
					s.change_rate(44100.0 if s.rate == 48000.0 else 48000.0)
			var at := s.time
			var after := _play(s, 12.0, 60.0, state)
			var middle := _middle(_from(after, at + 6.0))
			check("%s, %s: even again within 2 s" % [p[0], what], _worst(after, at + 2.0, middle) <= 4.0,
					"%.1f ms" % _worst(after, at + 2.0, middle))
			s.free_transport()

# The position through a change of the reported latency: the largest step ahead of the frame's
# length, and when it has arrived at the new distance (seconds after the change).
func _change(s: Sim, state: Dictionary, latency: float) -> Dictionary:
	var before := _play(s, 2.0, 60.0, state)
	var from := _middle(before)
	var shift := (s.latency - latency) * 1000.0
	s.latency = latency
	var at := s.time
	var after := _play(s, 6.0, 60.0, state)
	var leap := 0.0
	for i in range(1, after.size()):
		leap = maxf(leap, after[i][2] - after[i - 1][2] - after[i][3])
	var arrived := INF
	for i in range(after.size() - 1, -1, -1):
		if absf(after[i][1] - from - shift) > 5.0:
			break
		arrived = after[i][0] - at
	return {"leap": leap, "arrived": arrived}

func _test_latency() -> void:
	passed = 0
	var s := _sim(PATTERNS[3])
	var state := {}
	_play(s, 10.0, 60.0, state)
	var up := _change(s, state, 0.22)
	check("latency up, as to a Bluetooth device: followed", up["arrived"] <= 2.0, "%.2f s" % up["arrived"])
	var down := _change(s, state, 0.03)
	check("latency down again: followed", down["arrived"] <= 2.0, "%.2f s" % down["arrived"])
	# A quarter of a second per second is 4 ms in a frame at 60 fps.
	check("and glided to, not leapt", up["leap"] < 6.0 and down["leap"] < 6.0, "%.1f and %.1f ms in a frame" % [up["leap"], down["leap"]])
	check("latency changes: never past what was mixed", passed == 0, str(passed))
	s.free_transport()

	# PulseAudio's answer swings between 22 and 40 ms in normal play.
	s = _sim(PATTERNS[3], 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	var asked := [0]
	s.music.latency_source = func() -> float:
		asked[0] += 1
		return rng.randf_range(0.022, 0.040)
	state = {}
	var samples := _from(_play(s, 120.0, 60.0, state), 15.0)
	var middle := _middle(samples)
	check("a swinging latency hardly moves the position", _worst(samples, 15.0, middle) <= 4.0, "%.1f ms" % _worst(samples, 15.0, middle))
	check("the driver is asked about once a second", asked[0] >= 100 and asked[0] <= 130, str(asked[0]))
	var kept := s.music.latency_sec
	s.music.latency_source = func() -> float: return 0.022
	s.music.reset()
	s.music.start_latency()
	check("a new run keeps what was learnt", absf(s.music.latency_sec - kept) < 0.003,
			"%.4f then %.4f" % [kept, s.music.latency_sec])
	s.free_transport()

	# One wild answer is not another device.
	s = _sim(PATTERNS[3], 4)
	state = {}
	_play(s, 10.0, 60.0, state)
	var calls := [0]
	s.music.latency_source = func() -> float:
		calls[0] += 1
		return 0.4 if calls[0] == 3 else 0.030
	var through := _play(s, 8.0, 60.0, state)
	middle = _middle(through)
	check("one wild latency answer is not taken", calls[0] >= 4 and _worst(through, 0.0, middle) <= 3.0, "%.1f ms" % _worst(through, 0.0, middle))
	s.free_transport()

func _initialize() -> void:
	_test_patterns()
	_test_hour()
	_test_interruptions()
	_test_latency()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
