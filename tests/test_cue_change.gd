extends SceneTree
# CuePlayer.change_cue(): the new cue on the exact frame of the old one's boundary, cuts and fades,
# options, replacing and stopping, signals, one-shots, and what comes out of the bus.
# Nearly everything runs on a clock the test moves (SynthTransport.frame_source) with _process()
# called by hand; the last part runs on the real clock of the Dummy driver and captures the output.
# Run: bash tests/verify.sh --no-build tests/test_cue_change.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const RATE := 44100

# 240 bpm in 4/4: a bar is 44100 frames.
const A := """tempo 240
param heat 0..1 = 0.1
param only_a 0..1 = 0.5
state one:
  s("kick*4")
  note("48").s("pad").slow(4)
state two:
  s("hat*4")
transition one -> two on bar
"""
# 150 bpm in 3/4: a bar is 52920 frames.
const B := """tempo 150 3/4
param heat 0..1 = 0.2
param only_b 0..1 = 0.3
state calm:
  s("snare*3")
  s("marker*3")
state wild:
  s("snare*6")
"""

# Records what the player's sink is given, in frames of the clock.
class Spy extends CueLiveSink:
	var notes: Array = [] # [track, on, off]
	var fades: Array = [] # [gain, at, length, stage, player]
	func note(track: String, number: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
		notes.append([track, origin_frame + on_frame, origin_frame + off_frame])
		super.note(track, number, velocity, on_frame, off_frame, controls)
	func fade_ramp(player: AudioSynthPlayer, gain: float, at: int, ramp_frames: int, stage: int) -> void:
		fades.append([gain, at, ramp_frames, stage, player])
		super.fade_ramp(player, gain, at, ramp_frames, stage)

var failures: Array[String] = []
var clock := 0
var got: Array = [] # [name, value, value]
var _wall := 0.0

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _initialize() -> void:
	_run()

func _process(delta: float) -> bool:
	_wall += delta
	if _wall > 100.0:
		check("test finished in time", false, "timeout")
		quit(1)
		return true
	return false

func _run() -> void:
	await process_frame
	await process_frame
	test_frames()
	test_errors()
	test_params_and_state()
	test_not_playing()
	test_replace()
	test_change_during_fade()
	await test_interruptions()
	test_signals()
	test_one_shots()
	test_other_cues()
	await test_pause()
	await test_output()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _clock() -> int:
	return clock

func make(source: String) -> CuePlayer:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	cp.set_process(false)
	cp.load_source(source)
	cp.transport.frame_source = _clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / RATE)
	cp._music.latency_source = func() -> float: return 0.0
	clock = 1000
	return cp

func drop(cp: CuePlayer) -> void:
	cp.stop()
	root.remove_child(cp)
	cp.free()

# Puts a spy in the place of a deck's sink.
func spy_on(deck: CueDeck) -> Spy:
	var spy := Spy.new()
	spy.tracks = deck.sink.tracks
	spy.groups = deck.sink.groups
	spy.origin_frame = deck.sink.origin_frame
	spy.clock = deck.sink.clock
	deck.sink = spy
	deck.conductor.sink = spy
	deck.conductor.scheduler.sink = spy
	return spy

func run_to(cp: CuePlayer, frame: int) -> void:
	while clock < frame:
		clock = mini(frame, clock + 1024)
		cp._process(0.0)

# The clock frame of cycle c of the running cue.
func at(cp: CuePlayer, c: float) -> int:
	return cp.transport.cycle_to_absolute_frame(c)

# Plays `from`, changes to `to` at cycle 0.3 and returns what both cues scheduled.
func change(from: String, to: String, options: Dictionary, bar: float) -> Dictionary:
	var cp := make(from)
	cp.play()
	var old := spy_on(cp._deck)
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	var boundary := at(cp, bar)
	var fade_end := at(cp, bar + float(options.get("fade", 0.0)))
	var found := cp.change_source(to, options)
	var new: Spy = spy_on(cp._next) if cp._next != null else Spy.new()
	var next_at := cp._next_at
	run_to(cp, boundary + 4 * RATE)
	var out := {"cp": cp, "old": old.notes, "new": new.notes, "old_fades": old.fades, "new_fades": new.fades,
			"boundary": boundary, "end": fade_end, "found": found, "at": next_at}
	return out

func first(notes: Array) -> int:
	return notes.reduce(func(low: int, n: Array) -> int: return mini(low, n[1]), 1 << 60)

func last(notes: Array) -> int:
	return notes.reduce(func(high: int, n: Array) -> int: return maxi(high, n[1]), -1)

func test_frames() -> void:
	var waltz := "tempo 180 3/4\nstate a:\n  s(\"hat*3\")\n"
	var cases := [
		["cut 4/4 to 3/4", A, B, {}, 1.0],
		["fade 4/4 to 3/4", A, B, {"fade": 2}, 1.0],
		["cut 3/4 to 4/4", waltz, A, {}, 1.0],
		["on the beat of a 3/4", waltz, A, {"at": "beat"}, 2.0 / 3.0],
		["on a 2 bar line", A, B, {"at": "2 bars"}, 2.0],
		["fade of half a bar on the beat", A, B, {"at": "beat", "fade": 0.5}, 0.5],
	]
	for case: Array in cases:
		var r := change(case[1], case[2], case[3], case[4])
		check("%s: the boundary" % case[0], is_equal_approx(r["at"], case[4]) and r["found"].is_empty(), "%s %s" % [r["at"], r["found"]])
		check("%s: the new cue's first note is on the old boundary's frame" % case[0], first(r["new"]) == r["boundary"],
				"%d, boundary %d" % [first(r["new"]), r["boundary"]])
		var end: int = r["end"]
		check("%s: no old note begins at or after %s" % [case[0], "the end of the fade" if case[3].has("fade") else "the boundary"],
				last(r["old"]) < end and last(r["old"]) >= 0, "last %d, end %d" % [last(r["old"]), end])
		if case[3].has("fade"):
			check("%s: the old cue keeps playing through the fade" % case[0], last(r["old"]) > r["boundary"], str(last(r["old"])))
		drop(r["cp"])

	# "now": as soon as can still be scheduled.
	var cp := make("tempo 240\nstate a:\n  s(\"hat*16\")\n")
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	var sent := cp._deck.made_to
	var from := clock
	cp.change_source(B, {"at": "now"})
	var boundary := at(cp, cp._next_at)
	check("now: past what is scheduled, within the lookahead", cp._next_at >= sent and boundary - from >= roundi(0.1 * RATE)
			and boundary - from <= roundi(0.2 * RATE), "%d frames ahead" % (boundary - from))
	drop(cp)

	# Scheduled past the next bar already: the one after.
	cp = make(A)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.9))
	check("too near: the next bar is already sent", cp._deck.made_to > 1.0, str(cp._deck.made_to))
	cp.change_source(B)
	check("too near: the bar after it is taken", cp._next_at == 2.0, str(cp._next_at))
	drop(cp)

	# Right after play(), before anything is scheduled.
	cp = make(A)
	cp.play()
	cp.change_source(B)
	check("change right after play(): a boundary and a handover", cp._next != null, str(cp._next_at))
	run_to(cp, clock + 3 * RATE)
	check("change right after play(): the new cue runs", cp._next == null and cp.get_state() == "calm" and cp.get_heard_cycle() > 0.0,
			"%s %f" % [cp.get_state(), cp.get_heard_cycle()])
	drop(cp)

	# The old tempo changes while the change waits: the new cue moves with the boundary.
	cp = make(A)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B, {"at": "4 bars"})
	var new := spy_on(cp._next)
	var before := at(cp, 4.0)
	cp.set_tempo(120.0)
	boundary = at(cp, 4.0)
	run_to(cp, boundary + RATE)
	check("a tempo change while waiting moves the new cue with it", boundary > before and first(new.notes) == boundary,
			"%d, boundary %d, was %d" % [first(new.notes), boundary, before])
	drop(cp)

	# Fade curves: equal power, on a stage the cue does not use.
	var r := change(A, B, {"fade": 2}, 1.0)
	var down: Array = r["old_fades"].filter(func(f: Array) -> bool: return f[4].name.begins_with("one_kick"))
	var up: Array = r["new_fades"].filter(func(f: Array) -> bool: return f[4].name.begins_with("calm_snare"))
	var worst := 0.0
	for i in mini(down.size(), up.size() - 1):
		worst = maxf(worst, absf(down[i][0] ** 2 + up[i + 1][0] ** 2 - 1.0))
	check("fade: the new players are silent before the boundary", up[0][1] < r["boundary"] and up[0][1] > 0 and up[0][2] == 0, str(up[0].slice(0, 3)))
	check("fade: equal power over %d points" % CueDeck.FADE_SEGMENTS, down.size() == 16 and up.size() == 17 and worst < 1.0e-5
			and down[15][0] == 0.0 and up[16][0] == 1.0 and up[0][0] == 0.0 and down[0][1] == r["boundary"]
			and down[15][1] + down[15][2] == r["end"] and down[0][3] == 1,
			"%d %d %f" % [down.size(), up.size(), worst])
	drop(r["cp"])

func nodes(cp: CuePlayer) -> int:
	return cp.get_children().filter(func(c: Node) -> bool: return not c.is_queued_for_deletion()).size()

func test_errors() -> void:
	var cp := make(A)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	var before := [nodes(cp), cp.conductor, cp.transport, cp.players.keys()]
	var bad := {
		"syntax": ["state a:\n  s(\"kick\"", {}],
		"unknown instrument": ["state a:\n  s(\"nothing\")\n", {}],
		"unknown option": [B, {"when": "bar"}],
		"bad at": [B, {"at": "beat/2"}],
		"no bars": [B, {"at": "0 bars"}],
		"at is a number": [B, {"at": 1}],
		"negative fade": [B, {"fade": -1}],
		"NaN fade": [B, {"fade": NAN}],
		"unknown state": [B, {"state": "nope"}],
		"unknown param": [B, {"params": {"only_a": 1}}],
		"bad param value": [B, {"params": {"heat": "hot"}}],
		"params is a list": [B, {"params": []}],
	}
	for name: String in bad:
		var found := cp.change_source(bad[name][0], bad[name][1])
		check("refused (%s): an error, and nothing changes" % name, found.any(func(d: Dictionary) -> bool: return d["severity"] == "error")
				and cp.get_pending_cue() == null and nodes(cp) == before[0] and cp.conductor == before[1]
				and cp.transport == before[2] and cp.players.keys() == before[3] and cp._deck.cap == INF, str(found.slice(0, 1)))
	check("refused: no cue at all", cp.change_cue(null)[0]["severity"] == "error" and cp.get_pending_cue() == null)
	drop(cp)

func test_params_and_state() -> void:
	var cp := make(A)
	cp.play()
	cp._process(0.0)
	cp.set_param("heat", 0.7)
	var file := CueFile.new()
	file.source = B
	cp.change_cue(file, {"state": "wild"})
	check("pending: the resource given", cp.get_pending_cue() == file)
	check("pending: everything is still about the old cue", cp.get_state() == "one" and cp.get_param_names() == PackedStringArray(["heat", "only_a"]), cp.get_state())
	check("params: a shared one keeps its value, a new one has its default",
			is_equal_approx(cp._next.conductor.get_param("heat"), 0.7) and is_equal_approx(cp._next.conductor.get_param("only_b"), 0.3))
	cp.set_param("heat", 0.9)
	run_to(cp, clock + 2 * RATE)
	check("start state", cp.get_state() == "wild" and cp.get_pending_cue() == null, cp.get_state())
	check("params: set_param while waiting counts for both", is_equal_approx(cp.get_param("heat"), 0.9), str(cp.get_param("heat")))

	cp.change_source(A, {"params": {"heat": 0.4, "only_a": 1.0}})
	cp.set_param("heat", 0.6)
	run_to(cp, clock + 2 * RATE)
	check("params: a given one holds against the old cue's", is_equal_approx(cp.get_param("heat"), 0.4)
			and is_equal_approx(cp.get_param("only_a"), 1.0) and cp.get_state() == "one", "%f %s" % [cp.get_param("heat"), cp.get_state()])
	drop(cp)

func test_not_playing() -> void:
	var cp := make(A)
	var found := cp.change_source(B, {"state": "wild", "params": {"heat": 0.8}})
	check("not playing: it loads and does not start", found.is_empty() and cp.is_loaded() and not cp.is_playing()
			and cp.get_state_names() == PackedStringArray(["calm", "wild"]) and cp.players.has("wild/snare")
			and nodes(cp) == cp.players.size() + 1, "%s %d" % [cp.players.keys(), nodes(cp)])
	cp.play()
	check("not playing: play() takes the state and params", cp.get_state() == "wild" and is_equal_approx(cp.get_param("heat"), 0.8), cp.get_state())
	cp.stop()
	var was := cp.players.keys()
	cp.change_source("state a:\n  s(\"nothing\")\n")
	check("not playing: an error leaves the loaded cue", cp.is_loaded() and cp.players.keys() == was)
	drop(cp)
	cp = PlayerScript.new()
	root.add_child(cp)
	cp.change_source(A)
	check("nothing loaded: it loads", cp.is_loaded() and not cp.is_playing())
	drop(cp)

func test_replace() -> void:
	var cp := make(A)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	var changes := []
	cp.cue_changed.connect(func(to: CueFile) -> void: changes.append(to.source))
	var one := nodes(cp)
	cp.change_source(B, {"fade": 1})
	cp.change_source("state z:\n  s(\"arp\")\n")
	check("replace: only the newest waits", nodes(cp) == one + 2 and cp.get_pending_cue().source.begins_with("state z") and cp._old.is_empty(),
			"%d nodes" % nodes(cp))
	run_to(cp, at(cp, 1.0) + RATE)
	check("replace: one change, to the newest", changes.size() == 1 and cp.get_state() == "z", str(changes.size()))
	drop(cp)

	# Replaced after the old cue was already capped at the boundary and fading.
	cp = make(A)
	cp.play()
	var old := spy_on(cp._deck)
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B, {"fade": 1})
	run_to(cp, at(cp, 0.95))
	check("replace late: the first one was committed", cp._next_committed, str(cp._next_at))
	var faded := old.fades.size()
	cp.change_source(B, {"at": "4 bars"})
	check("replace late: the old cue plays on up to the new boundary", cp._next_at == 4.0 and cp._deck.cap == 4.0 and cp._deck.end_frame < 0)
	var boundary := at(cp, 4.0)
	run_to(cp, boundary + RATE)
	var bars := {}
	for n: Array in old.notes:
		if String(n[0]) == "one/kick":
			bars[roundi((n[1] - (boundary - 4 * RATE)) / 11025.0)] = true
	check("replace late: no beat of the old cue is missing", bars.size() == 16, "%d of 16" % bars.size())
	var since: Array = old.fades.slice(faded)
	check("replace late: the gain is brought back and nothing of the fade follows", not since.is_empty()
			and since.all(func(f: Array) -> bool: return f[0] == 1.0), str(since.slice(0, 3).map(func(f: Array) -> float: return f[0])))
	drop(cp)

	# Again after the boundary has been mixed but before it is heard (a late output): the first
	# change has begun, so the second one follows it.
	cp = make(A)
	cp._music.latency_source = func() -> float: return 0.3
	changes = []
	cp.cue_changed.connect(func(to: CueFile) -> void: changes.append(to.source.get_slice("\n", 0)))
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B)
	boundary = at(cp, 1.0)
	run_to(cp, boundary + RATE / 10)
	check("not yet heard: the change still waits", cp.get_pending_cue() != null and changes.is_empty())
	cp.change_source(A, {"at": "beat"})
	run_to(cp, clock + 3 * RATE)
	check("not yet heard: both changes are told, in order", changes == ["tempo 150 3/4", "tempo 240"] and cp.get_state() == "one", str(changes))
	drop(cp)

func test_change_during_fade() -> void:
	var cp := make(A)
	cp.play()
	var oldest := spy_on(cp._deck)
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B, {"fade": 4})
	run_to(cp, at(cp, 1.5))
	check("during a fade: the first old cue is fading", cp._old.size() == 1 and cp._old[0].is_fading(), str(cp._old.size()))
	var first_old := cp._old[0]
	var middle := spy_on(cp._deck)
	var fades := oldest.fades.size()
	var from := clock
	cp.change_source(A, {"fade": 2})
	check("during a fade: the older cue is being ended", first_old.is_ending() and first_old.end_frame - from < roundi(0.3 * RATE),
			"%d frames" % (first_old.end_frame - from))
	run_to(cp, from + roundi(0.4 * RATE))
	var kill: Array = oldest.fades.slice(fades)
	check("during a fade: with a short ramp to silence", not kill.is_empty() and kill[0][0] == 0.0 and kill[0][2] == CueDeck.KILL_FRAMES, str(kill.slice(0, 1)))
	check("during a fade: and then its players go", not cp._old.has(first_old), str(cp._old.size()))
	var boundary := at(cp, cp._next_at)
	run_to(cp, boundary + RATE / 10)
	var out: Array = middle.fades.filter(func(f: Array) -> bool: return f[1] >= boundary)
	check("during a fade-in: the fade out starts from the gain it has", cp._old.size() == 1 and not out.is_empty() and out[0][0] < 1.0, str(out.slice(0, 1)))
	run_to(cp, boundary + 30 * RATE)
	check("during a fade: in the end only the current cue's nodes are left", cp._old.is_empty() and nodes(cp) == cp.players.size() + 1,
			"%d old, %d nodes" % [cp._old.size(), nodes(cp)])
	drop(cp)

	# Cuts in quick succession: the tails are bounded.
	cp = make(A)
	cp.play()
	cp._process(0.0)
	var most := 0
	for i in 8:
		cp.change_source(A if i % 2 == 0 else B, {"at": "beat"})
		run_to(cp, clock + RATE / 2)
		most = maxi(most, cp._old.filter(func(d: CueDeck) -> bool: return not d.is_ending()).size())
	check("many changes: at most 3 old cues ring out", most <= 3, str(most))
	drop(cp)

# Brings a player to the middle of a wait or of a fade.
func half_way(fading: bool) -> CuePlayer:
	var cp := make(A)
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B, {"fade": 2})
	if fading:
		run_to(cp, at(cp, 1.5))
	return cp

func test_interruptions() -> void:
	var orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	for fading: bool in [false, true]:
		var when := "in a fade" if fading else "in a wait"
		var cp := half_way(fading)
		var changes := [0]
		cp.cue_changed.connect(func(_to: CueFile) -> void: changes[0] += 1)
		cp.stop()
		check("stop() %s: only the current cue is left" % when, cp._next == null and cp._old.is_empty()
				and nodes(cp) == cp.players.size() + 1 and cp.players.values().all(func(p: AudioSynthPlayer) -> bool: return not p.playing), str(nodes(cp)))
		drop(cp)

		cp = half_way(fading)
		var states := cp.get_state_names()
		cp.play()
		run_to(cp, clock + 4 * RATE)
		check("play() %s: the current cue starts over, the change is gone" % when, cp.get_state_names() == states
				and cp._next == null and cp._old.is_empty() and nodes(cp) == cp.players.size() + 1 and cp._deck.made_to > 1.0, str(nodes(cp)))
		drop(cp)

		cp = half_way(fading)
		cp.load_source(B)
		check("load %s: only the loaded cue" % when, cp._next == null and cp._old.is_empty() and nodes(cp) == cp.players.size() + 1, str(nodes(cp)))
		drop(cp)

		cp = half_way(fading)
		root.remove_child(cp)
		check("leaving the tree %s: stopped, nothing but the current cue" % when, not cp.is_playing() and cp._next == null
				and cp._old.is_empty() and nodes(cp) == cp.players.size() + 1, str(nodes(cp)))
		cp.free()

		half_way(fading).free()

		# Settings reach every cue there is.
		cp = half_way(fading)
		cp.volume_db = -7.0
		cp.bus = &"Master"
		cp.meter_enabled = true
		var all := cp.get_children().filter(func(c: Node) -> bool: return c is AudioSynthPlayer and not c.is_queued_for_deletion())
		check("volume, bus and meters %s reach every player" % when, all.size() > cp.players.size()
				and all.all(func(p: AudioSynthPlayer) -> bool: return p.volume_db == -7.0 and p.bus == &"Master" and p.meter_enabled), str(all.size()))
		drop(cp)
	await process_frame
	await process_frame
	check("no orphan nodes", int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) <= orphans,
			"%d, was %d" % [int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)), orphans])

func listen(cp: CuePlayer) -> void:
	got.clear()
	cp.cue_changed.connect(func(_to: CueFile) -> void: got.append(["cue"]))
	cp.bar.connect(func(i: int) -> void: got.append(["bar", i, cp.get_state_names()[0]]))
	cp.beat.connect(func(i: int, b: int) -> void: got.append(["beat", i, b]))
	cp.note_played.connect(func(n: String, _m: int, _v: float) -> void: got.append(["note", n]))
	cp.state_changed.connect(func(f: String, t: String) -> void: got.append(["state", f, t]))
	cp.upcoming_notes_changed.connect(func() -> void: got.append(["upcoming"]))

func test_signals() -> void:
	for fade: int in [0, 1]:
		var cp := make(A)
		listen(cp)
		cp.play()
		cp._process(0.0)
		run_to(cp, at(cp, 0.3))
		cp.change_source(B, {"fade": fade})
		var boundary := at(cp, 1.0)
		var upcoming := cp.get_upcoming_notes("kick", 3.0)
		check("fade %d: upcoming notes end at the boundary" % fade, upcoming["until_cycle"] == 1.0
				and upcoming["notes"].all(func(n: Dictionary) -> bool: return n["cycle"] < 1.0), str(upcoming["until_cycle"]))
		run_to(cp, boundary - 1)
		check("fade %d: cue_changed waits until it is heard" % fade, not got.any(func(s: Array) -> bool: return s[0] == "cue"))
		var heard := cp.get_heard_cycle()
		run_to(cp, boundary)
		check("fade %d: the heard cycle goes to the new cue's count" % fade, heard > 0.99 and cp.get_heard_cycle() < 0.001, "%f then %f" % [heard, cp.get_heard_cycle()])
		run_to(cp, boundary + 52920 - 1)
		var only := got.filter(func(s: Array) -> bool: return s[0] != "upcoming")
		var changed := only.find(["cue"])
		var before := only.slice(0, changed)
		var after := only.slice(changed + 1)
		check("fade %d: the old cue's signals up to the boundary, once each" % fade,
				before.filter(func(s: Array) -> bool: return s[0] == "beat").size() == 4
				and before.filter(func(s: Array) -> bool: return s[0] == "bar").size() == 1
				and before.filter(func(s: Array) -> bool: return s[0] == "note" and s[1] == "kick").size() == 4
				and not before.any(func(s: Array) -> bool: return s[0] == "note" and s[1] == "snare"), str(before))
		check("fade %d: then the new cue's, from bar 0" % fade,
				only.count(["cue"]) == 1 and after.slice(0, 2) == [["bar", 0, "calm"], ["beat", 0, 0]]
				and after.filter(func(s: Array) -> bool: return s[0] == "beat").size() == 3
				and after.filter(func(s: Array) -> bool: return s[0] == "note" and s[1] == "snare").size() == 3
				and after.filter(func(s: Array) -> bool: return s[0] == "note" and s[1] == "marker").size() == 3
				and not after.any(func(s: Array) -> bool: return s[0] == "note" and s[1] == "kick"), str(after))
		check("fade %d: upcoming_notes_changed at the call and at the change" % fade,
				got.filter(func(s: Array) -> bool: return s[0] == "upcoming").size() >= 2)
		drop(cp)

	# A handler that stops at the change, and one that changes again.
	var cp2 := make(A)
	cp2.cue_changed.connect(func(_to: CueFile) -> void: cp2.stop())
	cp2.play()
	cp2.change_source(B)
	run_to(cp2, clock + 3 * RATE)
	check("a handler may stop at cue_changed", not cp2.is_playing() and cp2._old.is_empty())
	drop(cp2)
	var cp3 := make(A)
	cp3.bar.connect(func(i: int) -> void:
		if i == 1 and cp3.get_pending_cue() == null and cp3.get_state_names()[0] == "one":
			cp3.change_source(B))
	cp3.play()
	run_to(cp3, clock + 5 * RATE)
	check("a handler may change on a bar", cp3.get_state() == "calm", cp3.get_state())
	drop(cp3)

func test_one_shots() -> void:
	var cp := make(A)
	cp.prepare_one_shots(["snare"])
	cp.play()
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B)
	var boundary := at(cp, 1.0)
	var waiting := cp.play_quantized("snare", 60, "bar")
	check("one-shot while waiting: on the old grid", waiting["scheduled"] and waiting["frame"] == boundary, str(waiting))
	run_to(cp, boundary + 2000)
	check("one-shot: the waiting one is still queued", cp._one_shots._waiting["snare"].size() == 1, str(cp._one_shots._waiting))
	var after := cp.play_quantized("snare", 60, "beat")
	check("one-shot after the change: on the new grid", after["frame"] == boundary + 17640, "%d, expected %d" % [after["frame"], boundary + 17640])
	drop(cp)

func test_other_cues() -> void:
	var markers := "tempo 240\nstate m:\n  s(\"marker*4\")\n"
	var intro := "tempo 240\nstate a:\n  intro 1:\n    s(\"hat*4\")\n  s(\"kick*4\")\n"
	var duck := "tempo 240\nduck pad by kick to 0.3\nstate a:\n  s(\"kick*4\")\n  s(\"pad\")\n"
	var tempos := "tempo 240\nstate heavy tempo 120:\n  s(\"kick*4\")\nstate quick:\n  s(\"hat*4\")\n"
	for case: Array in [["markers to notes", markers, B], ["notes to markers", A, markers], ["intro", A, intro],
			["duck to duck", duck, duck], ["to state tempos", A, tempos], ["from state tempos", tempos, A]]:
		var cp := make(case[1])
		if cp.diagnostics.any(func(d: Dictionary) -> bool: return d["severity"] == "error"):
			check(case[0] + ": the test's cue loads", false, str(cp.diagnostics))
			drop(cp)
			continue
		listen(cp)
		cp.play()
		var old := spy_on(cp._deck)
		cp._process(0.0)
		run_to(cp, at(cp, 0.3))
		var boundary := at(cp, 1.0)
		var found := cp.change_source(case[2], {"fade": 1})
		check(case[0] + ": accepted", not found.any(func(d: Dictionary) -> bool: return d["severity"] == "error"), str(found))
		if cp._next == null:
			drop(cp)
			continue
		var new := spy_on(cp._next)
		run_to(cp, boundary + 2 * RATE)
		check(case[0] + ": the new cue is heard", got.count(["cue"]) == 1 and got.slice(got.find(["cue"])).any(func(s: Array) -> bool: return s[0] == "bar"), "")
		if case[2] != markers:
			check(case[0] + ": on the boundary's frame", first(new.notes) == boundary, "%d, %d" % [first(new.notes), boundary])
		check(case[0] + ": the old one stops after the fade", old.notes.is_empty() or last(old.notes) < boundary + 2 * RATE, str(last(old.notes)))
		if case[0] == "duck to duck":
			# The pad is ducked but not bound and no layer: stage 1 is free, the dips go on.
			check("duck: the new pad's fade has a stage of its own", new.fades.all(func(f: Array) -> bool: return f[3] == 1), "")
		if case[0] == "to state tempos":
			check("tempos: the new cue's state tempo", is_equal_approx(cp.get_tempo(), 120.0), str(cp.get_tempo()))
		drop(cp)

	# A layer that is ducked and has a bound gain uses all four: the fade takes the duck stage.
	var full := """tempo 240
param x 0..1 = 1
duck pad by kick to 0.3
state a:
  s("kick*4")
  layer pads when x > 0.5:
    s("pad")
bind pad.gain <- x 0.5..1
"""
	var cp := make(full)
	if not cp.is_loaded():
		check("all four stages: the test's cue loads", false, str(cp.diagnostics))
		return
	cp.play()
	var old := spy_on(cp._deck)
	cp._process(0.0)
	run_to(cp, at(cp, 0.3))
	cp.change_source(B, {"fade": 1})
	run_to(cp, at(cp, 1.3))
	var pad: AudioSynthPlayer = old.tracks["a#pads/pad"]
	var on_pad: Array = old.fades.filter(func(f: Array) -> bool: return f[4] == pad)
	check("all four stages: the fade takes the duck stage and the dips stay off it", not on_pad.is_empty() and on_pad[0][3] == 3
			and old.taken.get(pad, []).size() == 1, str(on_pad.slice(0, 1)))
	drop(cp)

func mix(frames: int) -> void:
	var probe := AudioSynthPlayer.new()
	probe.configuration = VASynthConfiguration.new()
	probe.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(probe)
	probe.restart_stream()
	while probe.get_mixed_frames() < frames:
		await process_frame
	probe.stop()
	probe.free()

func clocks(players: Array) -> Array:
	AudioServer.lock()
	var out := players.map(func(p: AudioSynthPlayer) -> int: return p.get_mixed_frames())
	AudioServer.unlock()
	return out

func test_pause() -> void:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	cp.load_source(A)
	cp.play()
	await mix(4096)
	cp.change_source(B, {"fade": 1})
	var offset := cp._next.offset
	for i in 10:
		paused = true
		await mix(1024)
		paused = false
		await mix(1024)
	var old := clocks(cp._deck.all_players())
	var new := clocks(cp._next.all_players()) if cp._next != null else []
	check("pause while waiting: every player of the new cue on one clock, at the same distance from the old",
			new.size() > 0 and new.min() == new.max() and old.min() == old.max() and new[0] - old[0] == offset, "%s %s %d" % [old, new, offset])
	paused = true
	var frozen := clocks(cp.get_children().filter(func(c: Node) -> bool: return c is AudioSynthPlayer))
	cp.change_source(A)
	await mix(2048)
	var held := clocks(cp._next.all_players())
	await mix(2048)
	check("change while paused: the new players stand still", clocks(cp._next.all_players()) == held and frozen.size() > 0, str(held))
	paused = false
	old = clocks(cp._deck.all_players())
	new = clocks(cp._next.all_players())
	check("change while paused: after it, the two cues' distance is the one the boundary is placed by",
			new[0] - old[0] == cp._next.offset, "%d, offset %d" % [new[0] - old[0], cp._next.offset])
	drop(cp)

var _capture: AudioEffectCapture

func drain(into: PackedVector2Array) -> void:
	var n := _capture.get_frames_available()
	if n > 0:
		into.append_array(_capture.get_buffer(n))

# Plays `from` on the real clock, changes to `to` after `after` seconds, records for `total`.
func record(from: String, to: String, options: Dictionary, after: float, total: float) -> Dictionary:
	var cp: CuePlayer = PlayerScript.new()
	root.add_child(cp)
	cp.load_source(from)
	cp.bus = &"CueChangeTest"
	var audio := PackedVector2Array()
	var changed := [-1, 0]
	cp.cue_changed.connect(func(_to: CueFile) -> void: changed[0] = audio.size())
	_capture.clear_buffer()
	cp.play()
	var asked := false
	var start := Time.get_ticks_msec()
	var took := 0
	while Time.get_ticks_msec() - start < total * 1000.0:
		await process_frame
		drain(audio)
		if to != "" and not asked and Time.get_ticks_msec() - start >= after * 1000.0:
			asked = true
			var usec := Time.get_ticks_usec()
			cp.change_source(to, options)
			took = Time.get_ticks_usec() - usec
	var out := {"audio": audio, "changed": changed[0], "late": cp.get_late_event_count(), "skipped": cp.get_skipped_note_count(),
			"old": cp._old.size(), "took": took}
	drop(cp)
	return out

func largest_step(audio: PackedVector2Array) -> float:
	var out := 0.0
	for i in range(1, audio.size()):
		out = maxf(out, absf(audio[i].x - audio[i - 1].x))
	return out

func rms(audio: PackedVector2Array, from: int, to: int) -> float:
	var sum := 0.0
	for i in range(maxi(0, from), mini(to, audio.size())):
		sum += audio[i].x * audio[i].x
	return sqrt(sum / maxi(1, mini(to, audio.size()) - maxi(0, from)))

func first_sound(audio: PackedVector2Array) -> int:
	for i in audio.size():
		if absf(audio[i].x) > 1.0e-4:
			return i
	return -1

func test_output() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "CueChangeTest")
	_capture = AudioEffectCapture.new()
	_capture.buffer_length = 2.0
	AudioServer.add_bus_effect(bus, _capture)
	var rate := int(AudioServer.get_mix_rate())

	# A pad held for four bars, cut after one: it must be released, not ring for three more.
	var held := "tempo 240\nstate a:\n  note(\"48\").s(\"pad\").slow(8)\n"
	var quiet := "tempo 240\nstate b:\n  s(\"marker\")\n"
	var plain := await record(held, "", {}, 0.0, 2.0)
	var cut := await record(held, quiet, {}, 0.5, 6.0)
	var audio: PackedVector2Array = cut["audio"]
	var start := first_sound(audio)
	var during := rms(audio, start + rate / 2, start + rate)
	var gone := rms(audio, start + rate * 4, start + rate * 9 / 2)
	check("output, cut: the held note is released at the boundary", start >= 0 and during > 0.005 and gone < during * 0.02,
			"rms %f before, %f 3 s after the bar" % [during, gone])
	check("output, cut: no step larger than the note's own", largest_step(audio) <= largest_step(plain["audio"]) * 1.2,
			"%f, alone %f" % [largest_step(audio), largest_step(plain["audio"])])
	check("output, cut: the old cue is gone once it has rung out", cut["old"] == 0, str(cut["old"]))

	# Two held chords, one fading into the other.
	var other := "tempo 240\nstate b:\n  note(\"55\").s(\"pad\").slow(8)\n"
	var alone := await record(other, "", {}, 0.0, 2.0)
	var faded := await record(held, other, {"fade": 2}, 0.5, 4.5)
	audio = faded["audio"]
	start = first_sound(audio)
	var level_a := rms(audio, start + rate / 2, start + rate)
	var level_b := rms(audio, start + rate * 7 / 2, start + rate * 4)
	var low := INF
	var high := 0.0
	for i in 8:
		var level := rms(audio, start + rate + i * rate / 4, start + rate + (i + 1) * rate / 4)
		low = minf(low, level)
		high = maxf(high, level)
	check("output, fade: the summed level holds", low > minf(level_a, level_b) * 0.6 and high < maxf(level_a, level_b) * 1.5,
			"%f and %f alone, %f to %f in the fade" % [level_a, level_b, low, high])
	var own := maxf(largest_step(plain["audio"]), largest_step(alone["audio"]))
	check("output, fade: no step larger than the notes' own", largest_step(audio) <= own * 1.5, "%f, alone %f" % [largest_step(audio), own])

	# Drums: the new cue's first hit lands a whole bar after the old one's.
	var kicks := "tempo 240\nstate a:\n  s(\"kick\")\n"
	var other_kicks := "tempo 150 3/4\nstate b:\n  s(\"kick\")\n"
	var drums := await record(kicks, other_kicks, {}, 0.3, 2.6)
	audio = drums["audio"]
	var hits: Array[int] = [first_sound(audio)]
	for i in range(1, 3):
		var from: int = hits[i - 1] + rate * 3 / 4
		var found := -1
		for j in range(from, audio.size()):
			if absf(audio[j].x) > 0.02:
				found = j
				break
		hits.append(found)
	check("output: the new cue comes in one old bar after the old downbeat", absi(hits[1] - hits[0] - rate) <= 64,
			"%d frames" % (hits[1] - hits[0]))
	check("output: and goes on in its own tempo", absi(hits[2] - hits[1] - rate * 6 / 5) <= 64, "%d frames" % (hits[2] - hits[1]))
	var faded_drums := await record(kicks, other_kicks, {"fade": 1}, 0.3, 1.6)
	check("output, fade: no late events either", faded_drums["late"] == 0 and faded_drums["skipped"] == 0, "%d %d" % [faded_drums["late"], faded_drums["skipped"]])
	check("output: no late events, no skipped notes", drums["late"] == 0 and drums["skipped"] == 0, "%d %d" % [drums["late"], drums["skipped"]])

	# A large cue: the running one must not lose notes while it is built.
	var big := "tempo 240\n"
	for i in 6:
		big += "state s%d:\n  s(\"kick\")\n  s(\"snare\")\n  s(\"hat\")\n  s(\"arp\")\n  s(\"bass\")\n  s(\"pad\")\n  s(\"lead\")\n" % i
	var large := await record("tempo 240\nstate a:\n  s(\"hat*16\")\n", big, {}, 0.5, 2.5)
	check("output: a large cue is built without the running one losing notes", large["late"] == 0 and large["skipped"] == 0 and large["changed"] > 0,
			"change_cue took %d ms, late %d, skipped %d" % [large["took"] / 1000, large["late"], large["skipped"]])
	AudioServer.remove_bus(bus)
