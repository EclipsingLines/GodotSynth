extends SceneTree
# CuePlayer.play_quantized where it can go wrong: a long first frame, players freed by other code,
# the AudioServer lock (taken rarely, never kept), options and their warnings, sound effects
# without music, and what a new or changed player is given.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_one_shots_safety.gd
#
# Every wait is on an audio clock: under load the mixer falls behind the frame time.

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const OneShots = preload("res://addons/godot_synth/cue/cue_one_shots.gd")

const CUE := """tempo 240
state a:
  s("kick*4")
  s("hat*4")
"""

# Keeps the warnings, to check how many there are and what they say.
class Warnings extends Logger:
	var seen: Array[String] = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		seen.append(code + rationale)

var failures: Array[String] = []
var warnings := Warnings.new()
var metro: AudioSynthPlayer       # an audio clock that nothing here stops or pauses

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _initialize() -> void:
	OS.add_logger(warnings)
	_run()

func _run() -> void:
	await process_frame
	metro = AudioSynthPlayer.new()
	metro.configuration = CueCatalog.load_default().create_configuration("kick")
	metro.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(metro)
	await _audio(2000)
	_test_absurd_tempo()
	_test_margin()
	await _test_first_frame()
	await _test_options()
	await _test_no_music()
	await _test_lock_is_rare()
	await _test_freed_players()
	await _test_children_cleared()
	await _test_play_again()
	await _test_mix_and_counter()
	await _test_add_refused()
	await _test_note_length()
	await _audio(1000)
	metro.queue_free()
	await process_frame
	OS.remove_logger(warnings)
	finish()

# Waits until the audio has advanced that far. False when it does not: the mixer is locked out.
func _audio(frames: int) -> bool:
	var target := metro.get_mixed_frames() + frames
	var deadline := Time.get_ticks_msec() + 5000
	while metro.get_mixed_frames() < target:
		if Time.get_ticks_msec() > deadline:
			return false
		await process_frame
	return true

# Returns just after a mix, when the clocks of all players are settled. A call that reads them in
# the middle of one takes the lock to be sure, which would upset a count of locks. The Dummy
# driver mixes 4096 frames at once and then sleeps for as long.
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

# A bar note on "lead", with "locks": how many it took. A reading in the middle of a mix step
# takes the lock too, so it is asked for again (and merged) if it did.
func _without_lock(cp: CuePlayer, note: int) -> Dictionary:
	var result := {}
	for attempt in 5:
		_between_mixes()
		var locks: int = cp._one_shots.locked_calls
		result = cp.play_quantized("lead", note, "bar")
		result["locks"] = cp._one_shots.locked_calls - locks
		if result["locks"] == 0:
			break
	return result

# Waits until the music is between these two points of a bar.
func _bar_position(cp: CuePlayer, from: float, to: float) -> void:
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		var at := fposmod(cp.get_current_cycle(), 1.0)
		if cp.get_current_cycle() > 0.0 and at >= from and at <= to:
			return
		await process_frame
	check("the music reached %f..%f of a bar" % [from, to], false, "at %f" % cp.get_current_cycle())

func _new_player() -> CuePlayer:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	cp.load_source(CUE)
	return cp

func _remove(cp: CuePlayer) -> void:
	cp.stop()
	cp.queue_free()
	await _audio(1000)

func _one_shot(cp: CuePlayer, instrument: String) -> AudioSynthPlayer:
	return cp.get_node_or_null("one_shot_" + instrument)

# [a one-shot's clock minus the music's, the music's clock], with both standing still.
func _clocks(cp: CuePlayer, instrument: String) -> Array[int]:
	AudioServer.lock()
	var music: int = cp.transport.now_frame()
	var own := _one_shot(cp, instrument).get_mixed_frames()
	AudioServer.unlock()
	return [own - music, music]

# The queued note is where the result says, seen on the player's own clock.
func _queued_right(cp: CuePlayer, instrument: String, result: Dictionary) -> bool:
	var waiting: Array = cp._one_shots._waiting[instrument]
	return not waiting.is_empty() and waiting[-1]["frame"] == int(result["frame"]) + _clocks(cp, instrument)[0]

# At a tempo where the frame numbers overflow, the search for a grid point must still end: it runs
# with the AudioServer locked.
func _test_absurd_tempo() -> void:
	var t := SynthTransport.new()
	t.sample_rate = 48000
	var now := [1000]
	t.frame_source = func() -> int: return now[0]
	t.reset_tempo(0.5)
	t.running = true
	t.poll_window()
	t.set_cps(1.0e-17)
	now[0] = 100000 # past the bar line where the absurd tempo begins
	var skip: Dictionary = OneShots.plan(t, now[0], 1, INF, false)
	var later: Dictionary = OneShots.plan(t, now[0], 1, INF, true)
	check("absurd tempo: a grid point that never comes is too far", not skip["play"], str(skip))
	check("absurd tempo: or played at once", later["play"] and later["frame"] == now[0] and not later["on_grid"], str(later))
	t.free()

func _test_margin() -> void:
	var usual := OneShots.margin_frames(44100, 0.015)
	check("margin: nine mix blocks at 44.1 kHz, over the 4096 frames of the Dummy driver", usual == 4608, str(usual))
	check("margin: at least 0.1 s", OneShots.margin_frames(96000, 0.0) == 9600)
	check("margin: twice a large output latency and 0.05 s", OneShots.margin_frames(48000, 0.2) == 21600, str(OneShots.margin_frames(48000, 0.2)))

# play() and a sound effect in one frame, with a long frame before or after the call: the sound
# stays on the first note of the music.
func _test_first_frame() -> void:
	for case: Array in [[0.15, 0, 400], [0.15, 400, 0], [0.05, 0, 400], [0.05, 400, 0]]:
		var cp := _new_player()
		cp.lookahead = case[0]
		cp.prepare_one_shots(["kick"])
		var recording := CueRecordingSink.new()
		cp.conductor.sink = CueFanoutSink.new([cp.conductor.sink, recording])
		await _audio(1000)
		cp.play()
		OS.delay_msec(case[1])
		var r: Dictionary = cp.play_quantized("kick", 36, "beat", {"snap": false})
		OS.delay_msec(case[2])
		await _audio(30000)
		var first := -1
		for e: Dictionary in recording.events:
			var at := int(e.get("on_frame", -1))
			if at >= 0 and (first < 0 or at < first):
				first = at
		var label := "lookahead %.2f, stall %d ms before and %d ms after the call" % [case[0], case[1], case[2]]
		check(label + ": the sound is on the music's first note", r["scheduled"] and first == 0 \
				and r["frame"] == cp.transport.origin_frame + first,
				"sound %d, origin %d, first note %d" % [r["frame"], cp.transport.origin_frame, first])
		check(label + ": the sound was not late", _one_shot(cp, "kick").get_late_event_count() == 0,
				str(_one_shot(cp, "kick").get_late_event_count()))
		await _remove(cp)

func _test_options() -> void:
	var cp := _new_player()
	cp.play()
	var all: Dictionary = cp.play_quantized("lead", 61, "now", {"velocity": 1, "duration": 1, "max_wait": 2, "play_if_later": true, "snap": false})
	check("all options, whole numbers for decimals", all["scheduled"] and all["note"] == 61, str(all))
	check("a StringName key", cp.play_quantized("lead", 63, "now", {&"snap": false})["scheduled"])
	for wrong: Dictionary in [{"vel": 0.5}, {"velocity": "loud"}, {"velocity": NAN}, {"duration": 0.0},
			{"duration": INF}, {"max_wait": NAN}, {"snap": 0}, {"play_if_later": "yes"}, {3: 1}]:
		var before := warnings.seen.size()
		var first: Dictionary = cp.play_quantized("lead", 60, "now", wrong)
		cp.play_quantized("lead", 60, "now", wrong)
		var said := warnings.seen.slice(before)
		var lists := said.size() == 1
		for key: String in OneShots.OPTION_DEFAULTS:
			lists = lists and said[0].contains(key)
		check("option %s: refused, one warning that lists the keys" % str(wrong), not first["scheduled"] and first["reason"] == "bad_argument" and lists, str(said))
	var count := warnings.seen.size()
	var none: Dictionary = cp.play_quantized("lead", cp.scale_note(0))
	check("note -1 from scale_note() without a key: the warning names the key", none["reason"] == "bad_argument"
			and warnings.seen.size() == count + 1 and warnings.seen[-1].contains("key"), str(warnings.seen.slice(count)))
	# Grid notes that wait for a bar line do not keep a note from being played at once.
	await _bar_position(cp, 0.1, 0.4)
	var voices := _voices(cp, "kick")
	for i in voices:
		cp.play_quantized("kick", 36 + i, "bar", {"snap": false})
	check("the voices are all waiting", cp.play_quantized("kick", 50, "bar", {"snap": false})["reason"] == "full")
	var at_once: Dictionary = cp.play_quantized("kick", 60, "now", {"snap": false})
	check("now is not full because grid notes wait", at_once["scheduled"], str(at_once))
	var too_far: Dictionary = cp.play_quantized("kick", 61, "bar", {"snap": false, "max_wait": 0.0, "play_if_later": true})
	check("nor is a note too far from the grid", too_far["scheduled"] and not too_far["on_grid"], str(too_far))
	# No mix in between: a note that has started no longer waits, and does not count.
	AudioServer.lock()
	for i in voices:
		cp.play_quantized("kick", 70 + i, "now", {"snap": false})
	var over: Dictionary = cp.play_quantized("kick", 90, "now", {"snap": false})
	AudioServer.unlock()
	check("notes at once still have a limit", over["reason"] == "full", str(over))
	var copy: Node = cp.duplicate()
	check("duplicate() does not copy the sound effect players",
			copy.get_children(true).all(func(c: Node) -> bool: return not String(c.name).begins_with("one_shot_")),
			str(copy.get_children(true)))
	copy.free()
	await _remove(cp)

func _voices(cp: CuePlayer, instrument: String) -> int:
	cp.prepare_one_shots([instrument])
	return _one_shot(cp, instrument).polyphony

func _test_no_music() -> void:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	for loaded: bool in [false, true]:
		if loaded:
			cp.load_source(CUE)
			cp.play()
			cp.stop()
		var label := "music stopped" if loaded else "nothing loaded"
		for quant: String in ["beat", "bar", "beat/4"]:
			var r: Dictionary = cp.play_quantized("lead", 60, quant, {"play_if_later": true})
			check("%s, play_if_later: %s plays at once" % [label, quant], r["scheduled"] and r["delay"] == 0.0 and not r["on_grid"] and r["frame"] == -1, str(r))
		check("%s, without play_if_later" % label, cp.play_quantized("lead", 60, "beat")["reason"] == "not_playing")
	await _remove(cp)

func _test_lock_is_rare() -> void:
	var cp := _new_player()
	cp.prepare_one_shots(["lead"])
	var shots: RefCounted = cp._one_shots
	cp.play_quantized("lead", 60, "now")
	cp.play()
	await _bar_position(cp, 0.05, 0.3)
	var locks: int = shots.locked_calls
	for i in 3:
		cp.play_quantized("lead", 62 + i, "now")
	check("now takes no lock", shots.locked_calls == locks, str(shots.locked_calls - locks))
	var first: Dictionary = cp.play_quantized("lead", 60, "bar")
	check("the first grid note measures the clocks under the lock", first["on_grid"] and shots.locked_calls == locks + 1, str(shots.locked_calls - locks))
	var far: Dictionary = _without_lock(cp, 62)
	check("a far note takes no lock", far["on_grid"] and far["locks"] == 0, str(far))
	check("and is queued on the same frame", far["frame"] == first["frame"] and _queued_right(cp, "lead", far), str(far))
	locks = shots.locked_calls
	var near: Dictionary = cp.play_quantized("lead", 60, "beat/64")
	check("a near note takes the lock", near["on_grid"] and shots.locked_calls == locks + 1, str(shots.locked_calls - locks))

	# The distance changes without anyone being told.
	var apart := _clocks(cp, "lead")[0]
	_one_shot(cp, "lead").stream_paused = true
	await _audio(6000)
	_one_shot(cp, "lead").stream_paused = false
	await _audio(2000)
	check("pausing one player alone moves its clock", _clocks(cp, "lead")[0] != apart, "%d" % apart)
	await _bar_position(cp, 0.05, 0.5)
	locks = shots.locked_calls
	var moved: Dictionary = cp.play_quantized("lead", 64, "bar")
	check("a moved clock is measured again", shots.locked_calls == locks + 1 and _queued_right(cp, "lead", moved), str(moved))
	check("once", _without_lock(cp, 65)["locks"] == 0)

	for pause_tree: bool in [true, false]:
		if pause_tree:
			paused = true
		else:
			cp.process_mode = Node.PROCESS_MODE_DISABLED
		await _audio(6000)
		paused = false
		cp.process_mode = Node.PROCESS_MODE_INHERIT
		await _audio(2000)
		await _bar_position(cp, 0.05, 0.5)
		var r: Dictionary = cp.play_quantized("lead", 67 if pause_tree else 69, "bar")
		check("after a %s pause: queued on the music's frame" % ("tree" if pause_tree else "node"), r["on_grid"] and _queued_right(cp, "lead", r), str(r))

	cp.stop()
	cp.play()
	await _bar_position(cp, 0.05, 0.5)
	locks = shots.locked_calls
	var restarted: Dictionary = cp.play_quantized("lead", 60, "bar")
	check("after stop() and play(): measured again", shots.locked_calls == locks + 1 and _queued_right(cp, "lead", restarted), str(restarted))
	cp.load_source(CUE)
	cp.play()
	await _bar_position(cp, 0.05, 0.5)
	var reloaded: Dictionary = cp.play_quantized("lead", 62, "bar")
	check("after a reload: queued on the music's frame", reloaded["on_grid"] and _queued_right(cp, "lead", reloaded), str(reloaded))
	await _audio(50000)
	check("no queued note was late", _one_shot(cp, "lead").get_late_event_count() == 0, str(_one_shot(cp, "lead").get_late_event_count()))

	# A tempo so low that no bar line comes again: the call returns, and so does the lock.
	cp.set_tempo(1.0e-15)
	await _bar_position(cp, 0.0, 1.0)
	await _audio(60000)
	var never: Dictionary = cp.play_quantized("lead", 60, "bar")
	check("absurd tempo, live: the call ends", never["reason"] == "too_late" or never["scheduled"], str(never))
	check("absurd tempo, live: the audio runs", await _audio(8000))
	await _remove(cp)

# A player freed by other code must not end a locked part half way and leave the audio locked.
func _test_freed_players() -> void:
	for what: String in ["stop", "pause", "volume", "load"]:
		var cp := _new_player()
		cp.prepare_one_shots(["lead", "arp"])
		cp.play()
		await _audio(2000)
		_one_shot(cp, "lead").free()
		match what:
			"stop":
				cp.stop()
			"pause":
				paused = true
				paused = false
			"volume":
				cp.volume_db = -3.0
				cp.bus = &"Master"
			"load":
				cp.load_source(CUE)
				cp.play()
		check("one-shot player freed, then %s: the audio runs" % what, await _audio(8000))
		var again: Dictionary = cp.play_quantized("lead", 60, "now")
		check("one-shot player freed, then %s: the next note makes it again" % what, again["scheduled"]
				and _one_shot(cp, "lead") != null and _one_shot(cp, "lead").volume_db == cp.volume_db, str(again))
		await _remove(cp)

	# play() without stop() first: the second player, so that nothing has read its clock and noticed.
	var again := _new_player()
	again.play()
	await _audio(2000)
	again.players["a/hat"].free()
	again.play()
	check("music player freed, then play at once: the audio runs", await _audio(8000))
	check("music player freed, then play at once: the others run", again.players["a/kick"].playing and again.transport.now_frame() > 0)
	await _remove(again)

	for what: String in ["stop", "pause", "play", "drift check"]:
		var cp := _new_player()
		cp.play()
		await _audio(2000)
		var kept: AudioSynthPlayer = cp.players["a/hat"]
		cp.players["a/kick"].free() # the first one, whose clock the transport reads
		match what:
			"stop":
				cp.stop()
			"pause":
				paused = true
				paused = false
			"play":
				cp.stop()
				cp.play()
			"drift check":
				cp.transport.check_drift()
		check("music player freed, then %s: the audio runs" % what, await _audio(8000))
		if what == "stop":
			check("music player freed, then stop: the others are stopped", not kept.playing)
		elif what == "play":
			check("music player freed, then play: the others run", kept.playing and cp.transport.now_frame() > 0)
		await _remove(cp)

# All children freed by other code, the transport too.
func _test_children_cleared() -> void:
	var cp := _new_player()
	cp.play()
	await _audio(2000)
	for child: Node in cp.get_children():
		child.free()
	var before := warnings.seen.size()
	await _audio(8000)
	cp.prebuffer(0.2)
	cp.get_scheduled_ahead()
	cp.get_current_cycle()
	cp.play_quantized("lead", 60, "beat")
	check("children cleared: no errors", warnings.seen.size() == before, str(warnings.seen.slice(before)))
	cp.load_source(CUE)
	check("children cleared, then loaded: it plays", cp.play() and await _audio(8000) and cp.transport.now_frame() > 0)
	await _remove(cp)

# play() while playing starts the music over: a note that waits for the old grid must not sound.
func _test_play_again() -> void:
	var cp := _new_player()
	cp.play()
	await _bar_position(cp, 0.1, 0.5)
	var old: Dictionary = cp.play_quantized("lead", 60, "bar")
	check("play again: a note waited", old["scheduled"] and old["on_grid"] and not cp._one_shots._waiting["lead"].is_empty(), str(old))
	cp.play()
	check("play again: it waits no more", not _one_shot(cp, "lead").playing and cp._one_shots._waiting["lead"].is_empty())
	var fresh: Dictionary = cp.play_quantized("lead", 62, "bar")
	check("play again: a new note is on the new grid", fresh["scheduled"] and fresh["frame"] == cp.transport.origin_frame
			and _queued_right(cp, "lead", fresh), str(fresh))
	await _remove(cp)

func _test_mix_and_counter() -> void:
	for bus_name: String in ["SafetyMusic", "SafetyFx"]:
		AudioServer.add_bus()
		AudioServer.set_bus_name(AudioServer.bus_count - 1, bus_name)
	var cp := _new_player()
	cp.volume_db = -9.0
	cp.bus = &"SafetyMusic"
	cp.prepare_one_shots(["kick"])
	check("a new player takes volume and bus", _one_shot(cp, "kick").volume_db == -9.0 and _one_shot(cp, "kick").bus == &"SafetyMusic",
			"%f %s" % [_one_shot(cp, "kick").volume_db, _one_shot(cp, "kick").bus])
	cp.bus = &"SafetyFx"
	check("a bus change is followed", _one_shot(cp, "kick").bus == &"SafetyFx", str(_one_shot(cp, "kick").bus))
	cp.one_shot_bus = &"SafetyMusic"
	cp.prepare_one_shots(["lead"])
	check("a new player takes one_shot_bus", _one_shot(cp, "lead").bus == &"SafetyMusic", str(_one_shot(cp, "lead").bus))
	cp.play()
	for i in 20:
		cp.play_quantized("kick", 30 + i, "bar", {"snap": false})
	check("refused notes are counted", cp.get_dropped_one_shot_count() > 0)
	cp.stop()
	cp.play()
	check("play() resets the count", cp.get_dropped_one_shot_count() == 0, str(cp.get_dropped_one_shot_count()))
	await _remove(cp)

# add_child() is refused while the owner is setting up its children.
func _test_add_refused() -> void:
	var script := GDScript.new()
	script.source_code = """extends Node
var prepared: bool = true
var reason: String = ""

func _ready() -> void:
	prepared = get_parent().prepare_one_shots(["lead"])
	reason = get_parent().play_quantized("lead", 60, "now")["reason"]
"""
	script.reload()
	var cp: CuePlayer = PlayerScript.new()
	var child := Node.new()
	child.set_script(script)
	cp.add_child(child)
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) # cp and its child
	root.add_child(cp)
	check("from a child's _ready(): refused", not child.prepared and child.reason == "failed", "%s %s" % [child.prepared, child.reason])
	var left := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	check("and no node is left behind", left == orphans - 2 and cp._one_shots.players.is_empty(),
			"%d orphans before, %d after, %s" % [orphans, left, cp._one_shots.players])
	check("it works afterwards", cp.prepare_one_shots(["lead"]) and cp.play_quantized("lead", 60, "now")["scheduled"])
	await _remove(cp)

# A held note sounds as long as its duration says.
func _test_note_length() -> void:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "SafetyLength")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 8.0
	AudioServer.add_bus_effect(bus, capture)
	cp.one_shot_bus = &"SafetyLength"
	cp.prepare_one_shots(["pad"])
	var lengths: Array[float] = []
	for duration: float in [0.3, 1.3]:
		await _audio(4000)
		capture.clear_buffer()
		cp.play_quantized("pad", 60, "now", {"duration": duration})
		var audio := PackedVector2Array()
		var until := metro.get_mixed_frames() + roundi(4.0 * AudioServer.get_mix_rate())
		while metro.get_mixed_frames() < until:
			await process_frame
			audio.append_array(capture.get_buffer(capture.get_frames_available()))
		var peak := 0.0
		for v: Vector2 in audio:
			peak = maxf(peak, absf(v.x))
		var first := -1
		var last := -1
		for i in audio.size():
			if absf(audio[i].x) > peak * 0.1:
				last = i
				if first < 0:
					first = i
		lengths.append((last - first) / AudioServer.get_mix_rate())
		cp.stop() # no tail left for the next one
	check("a note 1 s longer sounds 1 s longer", absf(lengths[1] - lengths[0] - 1.0) < 0.2, str(lengths))
	await _remove(cp)
