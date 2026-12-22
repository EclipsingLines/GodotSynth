extends SceneTree
# CuePlayer hardening: frame stalls, pause, bus and volume, tempo, seed, parameter properties,
# bounded log and prebuffer. Stalls are driven by a simulated clock (SynthTransport.frame_source)
# and _process() is called by hand, so nothing here depends on wall-clock timing.
# Run: bash tests/verify.sh --no-build tests/test_cue_player_hardening.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const FanoutScript = preload("res://addons/godot_synth/cue/cue_fanout_sink.gd")

# tempo 480 in 4/4 = 2 cycles per second = 22050 frames per cycle at 44.1 kHz.
const CYCLE := 22050
const STALL_CUE := """tempo 480
param p 0..1 = 0
state a:
  s("kick ~")
state b:
  s("snare ~")
  s("pad")
transition a -> b on bar fade 0.5
bind pad.lpf <- p 400..4000
"""

var failures: Array[String] = []
var _fake: int = 1000000
var _wall := 0.0
var _switches: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _fake_clock() -> int:
	return _fake

func _on_state_changed(_from: String, to: String) -> void:
	_switches.append(to)

# A loaded player in the tree. _process() is only run by the test.
func make_player(source: String) -> Node:
	var cp = PlayerScript.new()
	root.add_child(cp)
	cp.load_source(source)
	cp.set_process(false)
	return cp

func drop(cp: Node) -> void:
	cp.stop()
	root.remove_child(cp)
	cp.free()

func _initialize() -> void:
	_run()

func _process(delta: float) -> bool:
	_wall += delta
	if _wall > 60.0:
		check("test finished in time", false, "timeout")
		quit(1)
		return true
	return false

func _run() -> void:
	await process_frame
	await process_frame
	test_stall()
	await test_pause()
	test_bus_and_volume()
	test_tempo()
	test_seed()
	test_properties()
	test_bounded_log()
	await test_prebuffer()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# Advances the simulated clock to cycle `c` and runs one frame of the player.
func at_cycle(cp: Node, c: float) -> void:
	_fake = cp.transport.origin_frame + roundi(c * CYCLE)
	cp._process(0.0)

func test_stall() -> void:
	var cp = make_player(STALL_CUE)
	cp.transport.frame_source = _fake_clock
	cp.state_changed.connect(_on_state_changed)
	cp.play()
	var spy = SinkScript.new()
	var both = FanoutScript.new()
	both.sinks.assign([cp.conductor.sink, spy])
	cp.conductor.sink = both
	cp.conductor.scheduler.sink = both
	var live = both.sinks[0]

	cp._process(0.0)
	check("stall: the first beat is scheduled", live.last_contexts.has("a/kick"), str(live.last_contexts.keys()))
	live.last_contexts.clear()
	cp.set_state("b")
	cp.set_param("p", 1.0)
	spy.clear()

	# The main thread stalls from cycle 0 to 1.6: the switch at cycle 1 and its downbeat are missed.
	at_cycle(cp, 1.6)
	check("stall: missed notes do not fire late", live.last_contexts.is_empty(), "scheduled after the stall: %s" % [live.last_contexts.keys()])
	check("stall: the missed switch still applies", cp.get_state() == "b" and _switches == ["b"], "%s %s" % [cp.get_state(), _switches])
	check("stall: its gain ramps still reach the players", not spy.of_type("gain_ramp").is_empty(), str(spy.of_type("gain_ramp").size()))
	check("stall: binds still apply", not spy.of_type("param").is_empty(), str(spy.of_type("param").size()))

	# The next onsets are on time again.
	live.last_contexts.clear()
	at_cycle(cp, 1.9)
	check("stall: playback resumes on the next onset", live.last_contexts.has("b/snare") and live.last_contexts.has("b/pad"), str(live.last_contexts.keys()))
	drop(cp)

	# A hitch between play() and the first frame moves cycle 0 instead of dropping it.
	cp = make_player("tempo 480\nstate a:\n  s(\"kick ~\")\n")
	cp.transport.frame_source = _fake_clock
	cp.play()
	_fake += CYCLE
	cp._process(0.0)
	check("stall: a hitch right after play() keeps the downbeat", cp._sink.last_contexts.has("a/kick") and cp.transport.origin_frame > _fake, "origin %d, clock %d" % [cp.transport.origin_frame, _fake])
	drop(cp)

	# Every frame longer than start delay plus lookahead: the start moves once, then the cue runs.
	cp = make_player("tempo 480\nstate a:\n  s(\"kick*8\")\n")
	cp.transport.frame_source = _fake_clock
	cp.play()
	for i in 5:
		_fake += CYCLE / 2
		cp._process(0.0)
	check("stall: a slow frame rate cannot postpone the start for ever", cp.transport.get_current_cycle() > 0.0 and cp._sink.last_contexts.has("a/kick"), "cycle %f" % cp.transport.get_current_cycle())
	drop(cp)

# Sits before the players: notified after the CuePlayer and before any of them, so it sees what
# the CuePlayer itself did, independently of when the mix thread happens to run.
class PauseProbe extends Node:
	var seen: Array = []
	func _notification(what: int) -> void:
		if what == NOTIFICATION_PAUSED or what == NOTIFICATION_UNPAUSED:
			var states: Array = []
			for player: AudioSynthPlayer in get_parent().players.values():
				states.append(player.stream_paused)
			seen.append(states)

func clocks(cp: Node) -> Array[int]:
	var out: Array[int] = []
	AudioServer.lock()
	for player: AudioSynthPlayer in cp.players.values():
		out.append(player.get_mixed_frames())
	AudioServer.unlock()
	return out

# Waits for the audio thread to mix at least `frames` more frames on `player`.
func mix_on(player: AudioSynthPlayer, frames: int) -> void:
	var target := player.get_mixed_frames() + frames
	while player.get_mixed_frames() < target:
		await process_frame

func test_pause() -> void:
	var cp = make_player("tempo 480\nstate a:\n  s(\"kick\")\n  s(\"hat\")\n  s(\"snare\")\n  s(\"bass\")\n")
	var first: AudioSynthPlayer = cp.players["a/kick"]
	# A second player outside the cue: it keeps mixing while the tree is paused (ALWAYS), so
	# waiting on it measures mix time without depending on the wall clock.
	var metronome := AudioSynthPlayer.new()
	metronome.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(metronome)
	# Children are notified in the order they were added, so the probe has to go in before them.
	var probe := PauseProbe.new()
	cp.add_child(probe)
	for player: AudioSynthPlayer in cp.players.values():
		cp.remove_child(player)
		cp.add_child(player)
	cp.play()
	await mix_on(first, 2048)

	paused = true
	paused = false
	check("pause: all players change state together, before their own notifications", probe.seen == [[true, true, true, true], [false, false, false, false]], str(probe.seen))
	cp.remove_child(probe)
	probe.free()

	var spread := 0
	for i in 40:
		paused = not paused
		await mix_on(metronome, 512 * (1 + i % 3))
		var c := clocks(cp)
		spread = maxi(spread, c.max() - c.min())
	check("pause: players stay on one clock over 40 toggles", spread == 0, "spread %d frames" % spread)

	paused = true
	await mix_on(metronome, 2048)
	var frozen := clocks(cp)
	await mix_on(metronome, 4096)
	check("pause: the clocks stop with the tree", clocks(cp) == frozen, "%s then %s" % [frozen, clocks(cp)])
	first.schedule_gain_ramp(1.0, 0, 0)
	await mix_on(metronome, 2048)
	check("pause: scheduling while paused keeps the player's clock", clocks(cp) == frozen, "%s then %s" % [frozen, clocks(cp)])
	paused = false
	await mix_on(first, 2048)
	var resumed := clocks(cp)
	check("pause: they resume together", resumed.min() > frozen.max() and resumed.max() == resumed.min(), "%s -> %s" % [frozen, resumed])

	paused = true
	cp.stop()
	cp.play()
	await mix_on(metronome, 2048)
	var held := clocks(cp)
	await mix_on(metronome, 2048)
	check("pause: play() under a paused tree stays silent", clocks(cp) == held and held.max() == held.min(), "%s then %s" % [held, clocks(cp)])

	cp.keep_playing_when_paused = true
	var before := clocks(cp)
	await mix_on(metronome, 4096)
	check("pause: keep_playing_when_paused plays on", clocks(cp).min() > before.max() and cp.can_process(), "%s -> %s" % [before, clocks(cp)])
	cp.keep_playing_when_paused = false
	check("pause: turning it off restores process_mode", cp.process_mode == Node.PROCESS_MODE_INHERIT and not cp.can_process(), str(cp.process_mode))
	paused = false
	drop(cp)
	root.remove_child(metronome)
	metronome.free()

func add_bus(bus_name: String) -> void:
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, bus_name)

func outputs(cp: Node) -> Array:
	var out: Array = []
	for player: AudioSynthPlayer in cp.players.values():
		var pair := [String(player.bus), player.volume_db]
		if not pair in out:
			out.append(pair)
	return out

func test_bus_and_volume() -> void:
	add_bus("Music")
	add_bus("Sfx")

	# AudioSynthPlayer: what the user sets stays, and nothing changes for those who set nothing.
	var config := VASynthConfiguration.new()
	config.output_bus = "Sfx"
	var plain := AudioSynthPlayer.new()
	plain.configuration = config
	root.add_child(plain)
	check("bus: a player with none of its own takes the configuration's", plain.bus == &"Sfx" and plain.volume_db == 0.0, "%s %f" % [plain.bus, plain.volume_db])
	var other := VASynthConfiguration.new()
	other.output_bus = "Music"
	plain.configuration = other
	check("bus: and follows a new configuration", plain.bus == &"Music", String(plain.bus))

	var mine := AudioSynthPlayer.new()
	mine.bus = &"Music"
	mine.volume_db = -12.0
	mine.configuration = config
	root.add_child(mine)
	mine.restart_stream()
	mine.stop()
	mine.schedule_gain_ramp(1.0, 0, 0)   # restarts the stream
	check("bus: the user's bus and volume survive the configuration and restarts", mine.bus == &"Music" and mine.volume_db == -12.0, "%s %f" % [mine.bus, mine.volume_db])
	for player: AudioSynthPlayer in [plain, mine]:
		root.remove_child(player)
		player.free()

	var cp = make_player("tempo 480\nstate a:\n  s(\"kick\")\n  s(\"hat\")\n")
	check("bus: defaults are unchanged", outputs(cp) == [["Master", 0.0]], str(outputs(cp)))
	cp.bus = &"Music"
	cp.volume_db = -6.0
	check("bus: live changes reach every player", outputs(cp) == [["Music", -6.0]], str(outputs(cp)))
	cp.play()
	check("bus: play() keeps them", outputs(cp) == [["Music", -6.0]], str(outputs(cp)))
	cp.load_source("state a:\n  s(\"snare\")\n")
	check("bus: players created by a later load get them", outputs(cp) == [["Music", -6.0]], str(outputs(cp)))
	cp.bus = &""
	check("bus: empty gives the bus back to the configurations", outputs(cp) == [["Master", -6.0]], str(outputs(cp)))
	drop(cp)
	AudioServer.remove_bus(AudioServer.get_bus_index("Sfx"))
	AudioServer.remove_bus(AudioServer.get_bus_index("Music"))

func test_tempo() -> void:
	var cp = make_player("tempo 480\nstate a:\n  s(\"kick*4\")\n")
	cp.transport.frame_source = _fake_clock
	check("tempo: the cue's own", is_equal_approx(cp.get_tempo(), 480.0), str(cp.get_tempo()))
	cp.play()
	cp._process(0.0)
	check("tempo: set_tempo accepted", cp.set_tempo(240.0), "")
	var t = cp.transport
	check("tempo: it forwards to the transport", is_equal_approx(t.get_cps(), 1.0) and is_equal_approx(cp.get_tempo(), 240.0), str(t.get_cps()))
	check("tempo: it starts at the next bar", t.cycle_to_frame(1.0) == CYCLE and t.cycle_to_frame(2.0) == 3 * CYCLE, "%d %d" % [t.cycle_to_frame(1.0), t.cycle_to_frame(2.0)])
	check("tempo: nonsense is refused", not cp.set_tempo(0.0) and not cp.set_tempo(-10.0) and not cp.set_tempo(NAN) and is_equal_approx(cp.get_tempo(), 240.0), str(cp.get_tempo()))

	# A tempo change every bar must not grow the tempo map.
	var largest := 0
	for bar in range(1, 60):
		cp.set_tempo(200.0 + float(bar % 7) * 20.0)
		_fake = t.cycle_to_absolute_frame(float(bar) + 0.1)
		cp._process(0.0)
		largest = maxi(largest, t._segments.size())
	check("tempo: passed tempo segments are pruned", largest <= 2, "largest tempo map %d" % largest)
	var cycle: float = cp.get_current_cycle()
	check("tempo: the position stays continuous", absf(cycle - 59.1) < 0.001, str(cycle))
	drop(cp)

	var empty = PlayerScript.new()
	check("tempo: refused with nothing loaded", not empty.set_tempo(120.0) and empty.get_tempo() == 0.0, "")
	empty.free()

# Onset times of state "a" over 32 cycles: which random hits survive.
func hits(cp: Node) -> Array:
	var out: Array = []
	for hap: CueHap in cp.conductor.compiled["states"]["a"].onsets_in(CueFrac.make(0), CueFrac.make(32), {}):
		out.append(hap.whole.begin.to_float())
	return out

func load_with_seed(cp: Node, source: String, use: bool, value: int) -> Array:
	cp.override_seed = use
	cp.seed_override = value
	cp.load_source(source)
	return [cp.conductor.compiled["seed"], hits(cp)]

func test_seed() -> void:
	var seeded := "seed 7\nstate a:\n  s(\"hat*8?\")\n"
	var unseeded := "state a:\n  s(\"hat*8?\")\n"
	var cp = PlayerScript.new()
	var file := load_with_seed(cp, seeded, false, 99)
	check("seed: without an override the file's seed line wins", file[0] == 7, str(file[0]))
	var forced := load_with_seed(cp, seeded, true, 99)
	check("seed: an override wins over the file", forced[0] == 99 and forced[1] != file[1], str(forced[0]))
	var bare := load_with_seed(cp, unseeded, true, 99)
	check("seed: the same override gives the same hits", bare[1] == forced[1], "")
	var zero := load_with_seed(cp, seeded, true, 0)
	check("seed: 0 is a usable override", zero[0] == 0 and zero[1] != file[1], str(zero[0]))
	var none := load_with_seed(cp, unseeded, false, 99)
	check("seed: without an override an unseeded file is unchanged", none[0] == 0 and none[1] == zero[1], str(none[0]))
	cp.free()

func property_names(cp: Node) -> Array:
	var out: Array = []
	for entry: Dictionary in cp.get_property_list():
		var n := String(entry["name"])
		if n == "state" or n.begins_with("params/"):
			out.append(n)
	return out

func test_properties() -> void:
	var cp = PlayerScript.new()
	cp.name = "Cue"
	root.add_child(cp)
	cp.set_process(false)
	cp.set("state", "a")
	cp.set("params/p", 0.5)
	check("props: nothing loaded", property_names(cp).is_empty() and cp.get("state") == "" and cp.get("params/p") == null, str(property_names(cp)))

	cp.load_source("tempo 480\nparam p 0..10 = 2\nstate a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\n")
	check("props: state and params/<name> are listed", property_names(cp) == ["state", "params/p"], str(property_names(cp)))
	check("props: defaults before play", cp.get("state") == "" and cp.get("params/p") == 2.0, "%s %s" % [cp.get("state"), cp.get("params/p")])
	cp.set("params/p", 50.0)
	cp.set("state", "b")
	check("props: values written while stopped are kept", cp.get("params/p") == 10.0 and cp.get("state") == "b", "%s %s" % [cp.get("params/p"), cp.get("state")])
	cp.transport.frame_source = _fake_clock
	cp.play()
	check("props: and apply at play()", cp.get_state() == "b" and cp.get_param("p") == 10.0 and cp.get_pending_state() == "", "%s %f" % [cp.get_state(), cp.get_param("p")])

	var tween := create_tween()
	tween.tween_property(cp, "params/p", 4.0, 1.0)
	tween.pause()
	tween.custom_step(0.5)
	check("props: Tween drives a param", is_equal_approx(cp.get_param("p"), 7.0), str(cp.get_param("p")))
	tween.kill()

	var animation := Animation.new()
	var track := animation.add_track(Animation.TYPE_VALUE)
	animation.track_set_path(track, "Cue:params/p")
	animation.track_insert_key(track, 0.0, 0.0)
	animation.track_insert_key(track, 1.0, 8.0)
	var library := AnimationLibrary.new()
	library.add_animation("sweep", animation)
	var animator := AnimationPlayer.new()
	animator.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	root.add_child(animator)
	animator.add_animation_library("", library)
	animator.play("sweep")
	animator.advance(0.25)
	check("props: AnimationPlayer drives a param", is_equal_approx(cp.get_param("p"), 2.0), str(cp.get_param("p")))
	animator.free()

	cp._process(0.0)
	cp.set("state", "a")
	var switch_at: float = cp.conductor.get_pending_cycle()
	var entries: int = cp.conductor.get_log().size()
	_fake += CYCLE / 4
	cp._process(0.0)
	cp.set("state", "a")
	check("props: writing the pending state again changes nothing", cp.get_pending_state() == "a" and cp.conductor.get_pending_cycle() == switch_at and cp.conductor.get_log().size() == entries, "%f -> %f" % [switch_at, cp.conductor.get_pending_cycle()])
	cp.load_source("state z:\n  s(\"kick\")\n")
	check("props: the list follows the loaded cue", property_names(cp) == ["state"] and cp.get("params/p") == null, str(property_names(cp)))
	drop(cp)

func test_bounded_log() -> void:
	var cp = make_player("tempo 480\nparam p 0..1 = 0\nstate a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\n")
	cp.transport.frame_source = _fake_clock
	_switches.clear()
	cp.state_changed.connect(_on_state_changed)
	cp.play()
	cp._process(0.0)
	var largest := 0
	for i in 10000:
		cp.set_param("p", float(i % 100) / 100.0)
		largest = maxi(largest, cp.conductor.get_log().size())
	check("log: bounded however often a param is set", largest <= 1024, "%d entries" % largest)
	var last: Dictionary = cp.conductor.get_log().back()
	check("log: the newest entries are kept", last["type"] == "param" and last["value"] == 0.99, str(last))

	# The player reads the log by position, so it must still find switches after entries were dropped.
	for bar in range(1, 7):
		cp.set_state("b" if bar % 2 == 1 else "a")
		for i in 700:
			cp.set_param("p", 0.5)
		at_cycle(cp, float(bar) + 0.1)
	check("log: every switch is still announced", _switches == ["b", "a", "b", "a", "b", "a"], str(_switches))
	drop(cp)

func test_prebuffer() -> void:
	var cue := "tempo 480\nstate a:\n  s(\"kick*2\")\n  s(\"hat\")\n"
	var cp = make_player(cue)
	cp.transport.frame_source = _fake_clock
	check("prebuffer: refused before play", not cp.prebuffer(2.0), "")
	cp.play()
	var spy = SinkScript.new()
	var both = FanoutScript.new()
	both.sinks.assign([cp.conductor.sink, spy])
	cp.conductor.scheduler.sink = both
	cp._process(0.0)
	var normal: int = spy.of_type("note").size()
	check("prebuffer: accepted", cp.prebuffer(2.0), "")
	var ahead: int = spy.of_type("note").back()["on_frame"]
	check("prebuffer: schedules that much further ahead", ahead > int(1.5 * 44100) and spy.of_type("note").size() > normal, "%d notes up to frame %d" % [spy.of_type("note").size(), ahead])
	_fake += int(1.8 * 44100)   # the blocking load
	cp._process(0.0)
	var kicks: Array = []
	for note: Dictionary in spy.of_type("note"):
		if note["track"] == "a/kick":
			kicks.append(note["on_frame"])
	var gapless := true
	for i in kicks.size():
		gapless = gapless and kicks[i] == i * CYCLE / 2
	check("prebuffer: a shorter stall loses nothing", cp.get_skipped_note_count() == 0 and gapless and kicks.size() >= 8, "skipped %d, kicks %s" % [cp.get_skipped_note_count(), kicks])
	drop(cp)

	cp = make_player(cue)
	check("lookahead: default", cp.lookahead == 0.15 and cp.transport.lookahead_sec == 0.15, "")
	cp.lookahead = 0.6
	check("lookahead: applies live", cp.transport.lookahead_sec == 0.6, str(cp.transport.lookahead_sec))
	cp.load_source(cue)
	check("lookahead: and to a later load", cp.transport.lookahead_sec == 0.6, str(cp.transport.lookahead_sec))

	# Late events: ramps stamped for frame 0 arrive after their time on a running player.
	var kick: AudioSynthPlayer = cp.players["a/kick"]
	var hat: AudioSynthPlayer = cp.players["a/hat"]
	await mix_on(kick, 1024)
	await mix_on(hat, 1024)
	var before: int = cp.get_late_event_count()
	kick.schedule_gain_ramp(1.0, 0, 0)
	hat.schedule_gain_ramp(1.0, 0, 0)
	hat.schedule_gain_ramp(1.0, 0, 0)
	await mix_on(kick, 1024)
	await mix_on(hat, 1024)
	check("late events: summed over the players", cp.get_late_event_count() - before == 3, "%d -> %d" % [before, cp.get_late_event_count()])
	drop(cp)
