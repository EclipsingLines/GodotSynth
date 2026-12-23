extends SceneTree
# CuePlayer.play_quantized and the key: grid timing, max_wait, snapping, refusals, floods, pause,
# stop, and the music left as it is.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_one_shots.gd
#
# The grid arithmetic (CueOneShots.plan) is checked with a fake clock, at several mix rates and
# tempos: the Dummy driver has one mix rate and its clock cannot be set. The live part then checks
# that real players are handed those frames on time, and compares captured audio onsets.

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const OneShots = preload("res://addons/godot_synth/cue/cue_one_shots.gd")

const CUE := """tempo 240
state a:
  s("kick")
  s("hat*4")
state b:
  s("snare*2")
transition a -> b on bar fade 0.5
"""
const SILENT_MUSIC := """tempo 240
state a:
  s("kick").gain(0)
"""

var failures: Array[String] = []
var cp = null
var step := 0
var until := 0.0              # where the music's clock or the metronome has to get to
var metro: AudioSynthPlayer   # an audio clock that a pause does not stop
var started := 0
var clock := 0
var seen: Array = []          # results to check against the audio clock
var music_runs: Array = []
var recording: CueRecordingSink = null
var offset := 0
var captures: Array[AudioEffectCapture] = []
var captured: Array[PackedVector2Array] = [PackedVector2Array(), PackedVector2Array()]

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

func _initialize() -> void:
	var probe = PlayerScript.new()
	var present: bool = probe.has_method("play_quantized")
	probe.free()
	if not present:
		check("CuePlayer has play_quantized", false, "missing")
		finish()
		return
	_test_words()
	_test_grid()
	_test_max_wait()
	_test_key()
	_test_without_audio()
	_test_live_start()

func _test_words() -> void:
	var expected := {"now": 0, "bar": 1, "beat": 3, "beat/1": 3, "beat/2": 6, "beat/3": 9, "beat/4": 12, "beat/64": 192}
	for word: String in expected:
		var got := OneShots.steps_per_bar(word, 3)
		check("quant " + word, got == expected[word], str(got))
	for word: String in ["", "bars", "beat/", "beat/0", "beat/65", "beat/-2", "beat/2.5", "beat/04", "1/16", "Beat"]:
		check("bad quant '%s'" % word, OneShots.steps_per_bar(word, 4) == -1)

# Never early, never late: the frame is that of the first grid point at or after "now".
func _check_grid(label: String, transport: SynthTransport, from: int, to: int, stride: int) -> void:
	var bad := ""
	var worst := 0.0
	for steps: int in [1, 4, 8, 12, 16]:
		var now := from
		while now < to and bad == "":
			var p: Dictionary = OneShots.plan(transport, now, steps, INF, false)
			var frame: int = p["frame"]
			var index := roundi(float(p["cycle"]) * steps)
			if frame < now:
				bad = "steps %d now %d: frame %d is in the past" % [steps, now, frame]
			elif frame != transport.cycle_to_absolute_frame(float(index) / steps):
				bad = "steps %d now %d: frame %d is not grid point %d" % [steps, now, frame, index]
			elif index > 0 and transport.cycle_to_absolute_frame(float(index - 1) / steps) >= now:
				bad = "steps %d now %d: grid point %d was passed over" % [steps, now, index - 1]
			# Exactly on a grid point: that one, not the next.
			var again: Dictionary = OneShots.plan(transport, frame, steps, INF, false)
			if again["frame"] != frame:
				bad = "steps %d: asking at frame %d gives %d" % [steps, frame, again["frame"]]
			worst = maxf(worst, float(frame - now) * steps)
			now += stride
	check(label, bad == "", bad)

func _test_grid() -> void:
	for rate: int in [22050, 44100, 48000, 96000]:
		for bpm: float in [60.0, 96.0, 137.0, 240.0, 999.0]:
			var t := SynthTransport.new()
			t.sample_rate = rate
			t.frame_source = fake_clock
			t.reset_tempo(bpm / 60.0 / 4.0)
			t.origin_frame = 12345
			var bar := t.cycle_to_frame(1.0)
			_check_grid("grid at %d Hz, %d bpm" % [rate, int(bpm)], t, 12345, 12345 + 3 * bar, maxi(1, bar / 331))
			var before: Dictionary = OneShots.plan(t, 12345 - rate / 20, 4, INF, false)
			check("before cycle 0 at %d Hz, %d bpm: the first grid point" % [rate, int(bpm)], before["frame"] == 12345, str(before))
			t.free()
	# A tempo change takes effect at a bar line after what has been scheduled.
	var t := SynthTransport.new()
	t.sample_rate = 48000
	t.frame_source = fake_clock
	t.reset_tempo(0.5)
	t.running = true
	clock = 100000            # cycle 1.04
	t.poll_window()           # scheduled to about cycle 1.1
	var kept: Dictionary = OneShots.plan(t, clock, 1, INF, false)
	t.set_cps(1.25)
	var after: Dictionary = OneShots.plan(t, clock, 1, INF, false)
	check("a note already on the next bar line stays on it through a tempo change", kept["frame"] == after["frame"] and after["frame"] == 192000, "%s %s" % [kept, after])
	_check_grid("grid across a tempo change", t, 100000, 400000, 887)
	t.free()

func _test_max_wait() -> void:
	var t := SynthTransport.new()
	t.sample_rate = 48000
	t.frame_source = fake_clock
	t.reset_tempo(0.5)        # a bar is 96000 frames
	var near: Dictionary = OneShots.plan(t, 72000, 1, 0.5, false)
	check("max_wait: exactly at the limit still waits", near["play"] and near["frame"] == 96000 and near["on_grid"], str(near))
	var skip: Dictionary = OneShots.plan(t, 71999, 1, 0.5, false)
	check("max_wait: too far, skip", not skip["play"], str(skip))
	var now: Dictionary = OneShots.plan(t, 71999, 1, 0.5, true)
	check("max_wait: too far, play at once", now["play"] and now["frame"] == 71999 and not now["on_grid"], str(now))
	t.free()

func _test_key() -> void:
	var p = PlayerScript.new()
	check("no key: snap_note returns its input", p.snap_note(61) == 61 and p.snap_note(-5) == -5)
	check("no key: scale_note is -1", p.scale_note(0) == -1)
	p.key = "C:major"
	check("key is kept", p.key == "C:major")
	check("notes of the key stay", p.snap_note(60) == 60 and p.snap_note(71) == 71)
	check("ties go down", p.snap_note(61) == 60 and p.snap_note(66) == 65 and p.snap_note(70) == 69, "%d %d %d" % [p.snap_note(61), p.snap_note(66), p.snap_note(70)])
	p.key = "C:majPent"       # C D E G A
	check("nearest wins over lower", p.snap_note(71) == 72 and p.snap_note(65) == 64, "%d %d" % [p.snap_note(71), p.snap_note(65)])
	p.key = "D:majPent"       # D E F# A B
	check("ends of the MIDI range", p.snap_note(0) == 2 and p.snap_note(127) == 126, "%d %d" % [p.snap_note(0), p.snap_note(127)])
	p.key = "C:major"
	var degrees: Array = []
	for d: int in [0, 2, 6, 7, 9, 14, -1, -7, -8]:
		degrees.append(p.scale_note(d, 4))
	check("degrees, negative and beyond the octave", degrees == [60, 64, 71, 72, 76, 84, 59, 48, 47], str(degrees))
	check("the default octave is the language's 3", p.scale_note(0) == 48, str(p.scale_note(0)))
	p.key = "D5:minor"
	check("the key's own octave", p.scale_note(0) == 74 and p.scale_note(0, 3) == 50 and p.scale_note(-1) == 72, "%d %d %d" % [p.scale_note(0), p.scale_note(0, 3), p.scale_note(-1)])
	p.key = "Cb4:major"
	check("a root that crosses the octave", p.scale_note(0) == 59 and p.scale_note(0, 5) == 71, "%d %d" % [p.scale_note(0), p.scale_note(0, 5)])
	check("out of range is -1", p.scale_note(200) == -1 and p.scale_note(-200) == -1)
	p.key = "D:minor"
	for wrong: String in ["D", "D:minr", "H:major", ":minor", "D:", "D minor"]:
		p.key = wrong
		check("bad key '%s' keeps the previous one" % wrong, p.key == "D:minor" and p.scale_note(0) == 50, p.key)
	p.key = ""
	check("an empty key clears it", p.key == "" and p.snap_note(61) == 61)
	p.free()

func _test_without_audio() -> void:
	var p = PlayerScript.new()
	var r: Dictionary = p.play_quantized("lead", 60, "now")
	check("outside the tree", not r["scheduled"] and r["reason"] == "not_in_tree" and r["delay"] == -1.0, str(r))
	check("prepare outside the tree is refused", not p.prepare_one_shots(["lead"]) and p.get_child_count(true) == 0)
	p.free()

func _test_live_start() -> void:
	cp = PlayerScript.new()
	root.add_child(cp)
	metro = AudioSynthPlayer.new()
	metro.configuration = CueCatalog.load_default().create_configuration("kick")
	metro.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(metro)

func _music_events() -> Array:
	var out: Array = []
	var limit: int = cp.transport.cycle_to_frame(1.5)
	for e: Dictionary in recording.events:
		if int(e.get("on_frame", e.get("frame", 0))) < limit:
			out.append(str(e))
	out.sort() # where the scheduler windows fall decides the call order, not the events
	return out

func _start_music() -> void:
	cp.load_source(CUE)
	recording = CueRecordingSink.new()
	cp.conductor.sink = CueFanoutSink.new([cp.conductor.sink, recording])
	cp.play()
	cp.set_state("b")

func _late_one_shots() -> int:
	var late := 0
	for name: String in cp._one_shots.players:
		if name == "bass":
			continue # only played at once, which may count as late when a mix step slips in
		late += cp._one_shots.players[name].get_late_event_count()
	return late

# The distance between a one-shot player's clock and the music's.
func _offset(instrument: String) -> int:
	AudioServer.lock()
	var d: int = cp._one_shots.players[instrument].get_mixed_frames() - cp.transport.now_frame()
	AudioServer.unlock()
	return d

# Waits are on an audio clock: under load the mixer falls behind the frame time.
func _step_to(next: int, p_until: float = 0.0) -> void:
	step = next
	until = p_until

# The bar line after "now", in cycles.
func _next_bar() -> float:
	return ceilf(cp.get_current_cycle())

func _process(_delta: float) -> bool:
	if cp == null:
		return false
	if started == 0:
		started = Time.get_ticks_msec()
	if Time.get_ticks_msec() - started > 120000:
		check("test finished in time", false, "timeout in step %d" % step)
		return finish()
	match step:
		0: # nothing loaded
			var r: Dictionary = cp.play_quantized("lead", 60, "beat")
			check("nothing loaded: a grid word is not scheduled", not r["scheduled"] and r["reason"] == "not_playing", str(r))
			var n: Dictionary = cp.play_quantized("lead", 61, "now")
			check("nothing loaded: now plays", n["scheduled"] and n["delay"] == 0.0 and not n["on_grid"] and n["frame"] == -1 and n["note"] == 61, str(n))
			var later: Dictionary = cp.play_quantized("lead", 60, "beat", {"play_if_later": true})
			check("nothing loaded: play_if_later plays at once", later["scheduled"] and later["delay"] == 0.0, str(later))
			cp.key = "C:major"
			check("snap is on with a key", cp.play_quantized("lead", 61, "now")["note"] == 60)
			check("snap can be off", cp.play_quantized("lead", 63, "now", {"snap": false})["note"] == 63)
			check("unknown instrument", cp.play_quantized("gong", 60, "now")["reason"] == "unknown_instrument" and not cp.prepare_one_shots(["gong"]))
			check("bad quant", cp.play_quantized("lead", 60, "1/16")["reason"] == "bad_quant")
			for bad: Array in [[-1, 0.8, 0.1, 1.0], [128, 0.8, 0.1, 1.0], [60, NAN, 0.1, 1.0], [60, 0.8, 0.0, 1.0], [60, 0.8, INF, 1.0], [60, 0.8, 0.1, NAN]]:
				var b: Dictionary = cp.play_quantized("lead", bad[0], "now", {"velocity": bad[1], "duration": bad[2], "max_wait": bad[3]})
				check("bad argument %s" % str(bad), not b["scheduled"] and b["reason"] == "bad_argument", str(b))
			var began := Time.get_ticks_usec()
			check("prepare", cp.prepare_one_shots(["kick", "bass", "pad"]))
			print("PERF one-shot players: %.1f ms for 3" % [(Time.get_ticks_usec() - began) / 1000.0])
			check("a player per prepared or used instrument", cp.get_child_count(true) == 4, str(cp.get_child_count(true)))
			check("preparing again makes nothing", cp.prepare_one_shots(["kick", "lead"]) and cp.get_child_count(true) == 4)
			cp.volume_db = -7.0
			cp.bus = &"Master"
			check("volume follows the node", cp._one_shots.players["kick"].volume_db == -7.0)
			cp.volume_db = 0.0
			_start_music()
			check("loading keeps the prepared players, apart from the cue's", cp.get_child_count(true) == 4 + cp.players.size() + 1 and not cp.players.values().has(cp._one_shots.players["kick"]), str(cp.get_child_count(true)))
			_step_to(1)
		1: # music only, to compare with later
			if not is_instance_valid(cp._one_shots.players["kick"]):
				check("a load frees no one-shot player", false, "freed")
				return finish()
			if cp.get_current_cycle() > 1.6:
				music_runs.append(_music_events())
				cp.stop()
				check("stop() stops the one-shot players", not cp._one_shots.players["kick"].playing)
				check("stopped: a grid word is not scheduled", cp.play_quantized("kick", 36, "bar")["reason"] == "not_playing")
				_start_music()
				_step_to(2)
		2: # the same music with one-shots on top
			if cp.get_current_cycle() < 1.5:
				for quant: String in ["beat/4", "beat/3", "beat", "bar"]:
					var r: Dictionary = cp.play_quantized("lead", 60 + seen.size() % 12, quant, {"duration": 0.02})
					if r["scheduled"] and r["reason"] == "":
						r["quant"] = quant
						r["asked"] = cp.transport.now_frame()
						seen.append(r)
			elif cp.get_current_cycle() > 1.6:
				music_runs.append(_music_events())
				_check_live_frames()
				check("music notes are the same with and without one-shots", music_runs[0] == music_runs[1] and music_runs[0].size() > 8, "%d and %d events" % [music_runs[0].size(), music_runs[1].size()])
				check("no music note was skipped or late", cp.get_skipped_note_count() == 0 and cp.get_late_event_count() == 0, "%d %d" % [cp.get_skipped_note_count(), cp.get_late_event_count()])
				check("no one-shot was late", _late_one_shots() == 0, str(_late_one_shots()))
				_step_to(3, _next_bar() + 0.1)
		3: # max_wait, live
			if cp.get_current_cycle() > until: # the queued ones have started
				var far: Dictionary = cp.play_quantized("bass", 40, "bar", {"duration": 0.05, "max_wait": 0.0})
				check("too far: skipped", not far["scheduled"] and far["reason"] == "too_late", str(far))
				var at_once: Dictionary = cp.play_quantized("bass", 40, "bar", {"duration": 0.05, "max_wait": 0.0, "play_if_later": true})
				check("too far: played at once", at_once["scheduled"] and at_once["delay"] == 0.0 and not at_once["on_grid"], str(at_once))
				_step_to(4, _next_bar() + 0.05)
		4: # a flood in one frame, early in a bar
			if cp.get_current_cycle() > until:
				var voices: int = cp._one_shots.players["lead"].polyphony
				var same: Array = []
				for i in 100:
					same.append(cp.play_quantized("lead", 72, "bar", {"duration": 0.05}))
				check("the same note 100 times is one note", same.all(func(r: Dictionary) -> bool: return r["scheduled"]) and same.filter(func(r: Dictionary) -> bool: return r["reason"] == "merged").size() == 99)
				var before: int = cp.get_dropped_one_shot_count()
				var queued := 0
				var full := 0
				for i in 500:
					var r: Dictionary = cp.play_quantized("lead", i % 100, "bar", {"duration": 0.05, "snap": false})
					queued += 1 if r["scheduled"] and r["reason"] == "" else 0
					full += 1 if r["reason"] == "full" else 0
				check("no more notes wait than there are voices", queued == voices - 1 and full > 400, "%d queued, %d full, %d voices" % [queued, full, voices])
				check("refused calls are counted", cp.get_dropped_one_shot_count() - before == full, str(cp.get_dropped_one_shot_count()))
				_step_to(5, _next_bar() + 0.1)
		5:
			if cp.get_current_cycle() > until: # past the bar line
				check("room again once they have started", cp.play_quantized("lead", 62, "beat")["scheduled"])
				check("the flood left nothing late", _late_one_shots() == 0, str(_late_one_shots()))
				offset = _offset("lead")
				paused = true
				_step_to(6, metro.get_mixed_frames() + 13000)
		6:
			if metro.get_mixed_frames() > until:
				var r: Dictionary = cp.play_quantized("kick", 36, "now")
				check("paused: nothing plays", not r["scheduled"] and r["reason"] == "paused", str(r))
				check("paused: one-shot players are paused", cp._one_shots.players["lead"].stream_paused)
				check("paused: a new player is paused too", cp.prepare_one_shots(["snare"]) and cp._one_shots.players["snare"].stream_paused)
				paused = false
				_step_to(7, metro.get_mixed_frames() + 13000)
		7:
			if metro.get_mixed_frames() > until:
				check("after a pause the clocks are as far apart as before", _offset("lead") == offset, "%d vs %d" % [_offset("lead"), offset])
				var r: Dictionary = cp.play_quantized("snare", 50, "beat/2")
				check("after a pause: on the grid", r["scheduled"] and r["on_grid"] and r["frame"] >= cp.transport.now_frame(), str(r))
				cp.stop()
				cp.play()
				var again: Dictionary = cp.play_quantized("kick", 36, "beat")
				check("after stop() and play(): the first beat", again["scheduled"] and again["frame"] == cp.transport.cycle_to_absolute_frame(0.0), str(again))
				_step_to(8, 0.5)
		8:
			if cp.get_current_cycle() > until:
				check("nothing late after a restart", _late_one_shots() == 0, str(_late_one_shots()))
				cp.stop()
				_setup_capture()
				_step_to(9)
		9:
			_drain()
			# One asked for in bar 0 (measured under the lock), one in bar 1 (queued without it).
			var cycle: float = cp.get_current_cycle()
			if (seen.is_empty() and cycle > 0.05 and cycle < 0.8) or (seen.size() == 1 and cycle > 1.05 and cycle < 1.7):
				_between_mixes() # a reading in the middle of a mix step would take the lock
				var locks: int = cp._one_shots.locked_calls
				var r: Dictionary = cp.play_quantized("kick", 36, "bar", {"duration": 0.25, "snap": false})
				if r["scheduled"] and r["reason"] == "":
					r["locks"] = cp._one_shots.locked_calls - locks
					seen.append(r)
			elif cycle > 2.3:
				_drain()
				_check_capture()
				var made: Array = cp._one_shots.players.values()
				cp.catalog = CueCatalog.load_default()
				cp.stop()
				check("a replaced catalog replaces the players", cp.prepare_one_shots(["kick"]) and cp._one_shots.players.size() == 1 and not made.has(cp._one_shots.players["kick"]))
				_step_to(10, metro.get_mixed_frames() + 9000)
		10:
			if metro.get_mixed_frames() > until:
				check("no leftover players", cp.get_children(true).filter(func(c: Node) -> bool: return c is AudioSynthPlayer).size() == cp.players.size() + 1, str(cp.get_child_count(true)))
				cp.queue_free()
				metro.queue_free()
				return finish()
	return false

# Returns just after a mix, when the clocks of all players are settled. The Dummy driver mixes
# 4096 frames at once and then sleeps for as long.
func _between_mixes() -> void:
	var at := metro.get_mixed_frames()
	var deadline := Time.get_ticks_msec() + 2000
	while metro.get_mixed_frames() == at and Time.get_ticks_msec() < deadline:
		OS.delay_usec(500)
	at = metro.get_mixed_frames()
	var quiet_since := Time.get_ticks_msec()
	while Time.get_ticks_msec() - quiet_since < 30 and Time.get_ticks_msec() < deadline:
		OS.delay_usec(500)
		if metro.get_mixed_frames() != at:
			at = metro.get_mixed_frames()
			quiet_since = Time.get_ticks_msec()

func _check_live_frames() -> void:
	var t: SynthTransport = cp.transport
	var bad := ""
	var worst := {}
	for r: Dictionary in seen:
		var steps := OneShots.steps_per_bar(r["quant"], 4)
		var index := roundi((t.frame_to_cycle(int(r["frame"]) - t.origin_frame)) * steps)
		var on := t.cycle_to_absolute_frame(float(index) / steps)
		if r["frame"] != on or not r["on_grid"]:
			bad = "%s is not on the grid (%d)" % [r, on]
		if float(r["delay"]) < 0.0 or float(r["delay"]) > 1.0 / steps + 0.1 + 0.001: # a bar lasts 1 s; 0.1 s before cycle 0
			bad = "%s waits more than a step" % r
		worst[r["quant"]] = maxf(worst.get(r["quant"], 0.0), r["delay"])
	check("live one-shots are on the grid, at most a step away", bad == "" and seen.size() > 20, "%d notes %s %s" % [seen.size(), str(worst), bad])

func _setup_capture() -> void:
	for name: String in ["OneShotTestMusic", "OneShotTestFx"]:
		var bus := AudioServer.bus_count
		AudioServer.add_bus(bus)
		AudioServer.set_bus_name(bus, name)
		var capture := AudioEffectCapture.new()
		capture.buffer_length = 5.0
		captures.append(capture)
	# Both captures start on the same mix block.
	AudioServer.lock()
	for i in 2:
		AudioServer.add_bus_effect(AudioServer.bus_count - 2 + i, captures[i])
	AudioServer.unlock()
	cp.load_source(SILENT_MUSIC.replace(".gain(0)", ""))
	cp.bus = &"OneShotTestMusic"
	cp.one_shot_bus = &"OneShotTestFx"
	check("one_shot_bus is the one-shots' own", cp._one_shots.players["kick"].bus == &"OneShotTestFx" and cp.players["a/kick"].bus == &"OneShotTestMusic")
	cp.play()
	seen = []

func _drain() -> void:
	AudioServer.lock()
	for i in 2:
		var n := captures[i].get_frames_available()
		if n > 0:
			captured[i].append_array(captures[i].get_buffer(n))
	AudioServer.unlock()

func _onset(audio: PackedVector2Array, from: int) -> int:
	for i in range(from, audio.size()):
		if absf(audio[i].x) > 1.0e-4:
			return i
	return -1

# The music's kick is on every bar line; each one-shot is the same kick, asked for during the bar
# before. Both must begin on the same captured sample.
func _check_capture() -> void:
	var rate := int(AudioServer.get_mix_rate())
	var first := _onset(captured[0], 0)
	var fx: Array[int] = [_onset(captured[1], 0)]
	fx.append(_onset(captured[1], fx[0] + rate / 2) if fx[0] >= 0 else -1)
	var music: Array[int] = [_onset(captured[0], first + rate / 2) if first >= 0 else -1]
	music.append(_onset(captured[0], music[0] + rate / 2) if music[0] >= 0 else -1)
	check("captured: one note was queued under the lock and one without", seen.size() == 2 and seen[0]["locks"] == 1 and seen[1]["locks"] == 0, str(seen))
	check("captured one-shots start on the same sample as the music's notes", fx[1] >= 0 and fx == music,
			"one-shots at %s, music at %s, bar 0 at %d" % [fx, music, first])
	cp.one_shot_bus = &""
	check("an empty one_shot_bus follows bus", cp._one_shots.players["kick"].bus == &"OneShotTestMusic")
