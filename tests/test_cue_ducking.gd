extends SceneTree
# "duck" in cues: the language, the ramps against a frame by frame model of the dips, the
# conductor, the offline render sample by sample and CuePlayer on a clock in hand.
# Run: bash tests/verify.sh --no-build tests/test_cue_ducking.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const LiveScript = preload("res://addons/godot_synth/cue/cue_live_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const DuckerScript = preload("res://addons/godot_synth/cue/cue_ducker.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const DEMO := "res://addons/godot_synth/cue/demo/duck_demo.cue"
const FRAMES := 8000   # per cycle
const A := 256

var failures: Array[String] = []
var catalog: CueCatalog
var clock := 0

class Spy extends CueLiveSink:
	var ducks: Array = []   # [player, gain, frame, ramp_frames]
	func _gain_stage(player: AudioSynthPlayer, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
		if stage == 3:
			ducks.append([player, gain, frame, ramp_frames])
		super(player, gain, frame, ramp_frames, stage)

class InTree extends Node:
	var test
	func _init(p_test) -> void:
		test = p_test
	func _ready() -> void:
		test.check_editor(self)
		test.check_player(self)
		test.check_held(self)
		test.finish()

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _initialize() -> void:
	catalog = CatalogScript.load_default()
	test_language()
	test_diagnostics()
	test_events()
	test_model()
	test_triggers()
	test_fades()
	test_bound_gain()
	test_windows_and_tempo()
	test_render()
	test_render_tail()
	test_demo()
	root.add_child.call_deferred(InTree.new(self))

# --- helpers --------------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func make(source: String) -> ConductorScript:
	var r: Dictionary = ParserScript.parse(source)
	if not r["ok"]:
		check("the test cue parses", false, str(r["diagnostics"]) + source)
	var c := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, SinkScript.new(), c2f, ScanScript.instruments(r["ast"]))
	c.log_limit = 0
	c.start()
	return c

func run(c: ConductorScript, to: float, step: float = 0.125) -> void:
	while c.get_scheduled_to() < to - 1.0e-9:
		c.process_window(c.get_scheduled_to(), minf(to, c.get_scheduled_to() + step))

# [gain, frame, ramp_frames] of a track's duck ramps.
func ducks(c: ConductorScript, track: String) -> Array:
	return (c.sink as SinkScript).of_type("duck_gain_ramp").filter(func(e: Dictionary) -> bool: return e["track"] == track) \
			.map(func(e: Dictionary) -> Array: return [snappedf(e["gain"], 0.0001), e["frame"], e["ramp_frames"]])

# The gain at every frame, as the playback's stage plays these ramps: a new one goes on from
# where the gain is.
static func played(ramps: Array, length: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(length)
	var next := 0
	var from := 1.0
	var to := 1.0
	var at := 0
	var over := 0
	var gain := 1.0
	for t in length:
		while next < ramps.size() and int(ramps[next][1]) <= t:
			gain = to if t - at >= over else lerpf(from, to, float(t - at) / over)
			from = gain
			to = ramps[next][0]
			at = ramps[next][1]
			over = ramps[next][2]
			next += 1
		gain = to if t - at >= over else lerpf(from, to, float(t - at) / over)
		out[t] = gain
	return out

# The lowest of all dips at every frame. A dip is [frame, bottom, release], in frame order.
static func model(hits: Array, length: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(length)
	var dips: Array = []   # [frame, from, bottom, release]
	var next := 0
	for t in length:
		var lowest := func() -> float:
			var gain := 1.0
			for d: Array in dips:
				var passed: int = t - d[0]
				gain = minf(gain, lerpf(d[1], d[2], passed / 256.0) if passed < 256 else lerpf(d[2], 1.0, minf(1.0, float(passed - 256) / d[3])))
			return gain
		while next < hits.size() and hits[next][0] == t:
			var now: float = lowest.call()
			dips.append([t, maxf(now, hits[next][1]), hits[next][1], hits[next][2]])
			next += 1
		out[t] = lowest.call()
	return out

static func apart(a: PackedFloat32Array, b: PackedFloat32Array) -> Array:
	var worst := 0.0
	var where := -1
	for i in a.size():
		if absf(a[i] - b[i]) > worst:
			worst = absf(a[i] - b[i])
			where = i
	return [worst, where]

func diagnose(source: String) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	return r["diagnostics"] if not r["ok"] else ValidatorScript.validate(r["ast"], catalog.validator_catalog())

# --- the language ---------------------------------------------------------------------------

const HEAD := "state a:\n  s(\"kick\")\n  s(\"pad\")\n  s(\"bass\")\n"

func test_language() -> void:
	var source := "duck pad by kick to 0.6 over 0.5  // comment\nduck * by kick\nduck\tbass by marker over 1\n" + HEAD + "  s(\"marker\")\n"
	var r: Dictionary = ParserScript.parse(source)
	check("duck parses", r["ok"], str(r.get("diagnostics")))
	if not r["ok"]:
		return
	check("and validates", diagnose(source).is_empty(), str(diagnose(source)))
	var got: Array = LibScript.compile(r["ast"], 0)["ducks"]
	check("its values and defaults", got == [{"target": "pad", "trigger": "kick", "to": 0.6, "over": 0.5},
			{"target": "*", "trigger": "kick", "to": 0.4, "over": 0.25},
			{"target": "bass", "trigger": "marker", "to": 0.4, "over": 1.0}], str(got))
	var grammar := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	check("the grammar takes it", grammar.accepts(source.replace("// comment", "")))
	var names := "let duck = s(\"kick\")\nlet by = s(\"pad\")\nlet to = duck\nlet over = by\nstate duck:\n  to\n  over\n"
	check("duck, by, to and over stay free as names", diagnose(names).is_empty(), str(diagnose(names)))
	for bad: String in ["duck pad kick", "duck pad by", "duck by kick", "duck pad by kick to", "duck pad by kick over 1 to 0.5", "duck pad by *"]:
		check("refused: " + bad, not ParserScript.parse(bad + "\n" + HEAD)["ok"] and not grammar.accepts(bad + "\n" + HEAD))

func test_diagnostics() -> void:
	var cases := {
		"duck horn by kick": "E_UNKNOWN_INSTRUMENT", "duck pad by horn": "E_UNKNOWN_INSTRUMENT",
		"duck kick by kick": "E_DUCK_SELF", "duck marker by kick": "E_DUCK_SILENT",
		"duck pad by kick to 1.5": "E_RANGE", "duck pad by kick to -0.1": "E_RANGE",
		"duck pad by kick over 0": "E_RANGE", "duck pad by kick over 17": "E_RANGE",
		"duck pad by kick\nduck pad by kick to 0.2": "E_DUPLICATE",
		"duck pad by snare": "W_DUCK_UNUSED", "duck lead by kick": "W_DUCK_UNUSED",
		"duck pad by kick\n".repeat(33): "E_LIMIT_DUCKS",
	}
	for source: String in cases:
		var codes := diagnose(source.strip_edges() + "\n" + HEAD).map(func(d: Dictionary) -> String: return d["code"])
		check("%s for %s" % [cases[source], source.left(40)], codes == [cases[source]], str(codes))
	var lone := diagnose("duck * by kick\nstate a:\n  s(\"kick\")\n")
	check("* with nothing to duck warns", lone.size() == 1 and lone[0]["code"] == "W_DUCK_UNUSED", str(lone))
	check("to 0, to 1 and over 16 are fine", diagnose("duck pad by kick to 0 over 16\nduck bass by kick to 1\n" + HEAD).is_empty())

# --- the ramps ------------------------------------------------------------------------------

func test_events() -> void:
	var c := make("duck pad by marker to 0.25 over 0.25\nstate a:\n  s(\"pad\")\n  s(\"marker*2\")\n")
	run(c, 1.0)
	check("down at the hit, back over the bars asked for", ducks(c, "a/pad") == [
			[0.25, 0, A], [1.0, A, 2000], [0.25, 4000, A], [1.0, 4256, 2000]], str(ducks(c, "a/pad")))
	c = make("duck * by kick\nstate a:\n  s(\"kick\")\n  s(\"pad\")\n  s(\"bass\")\n  s(\"marker\")\nstate b:\n  s(\"pad\")\n")
	run(c, 1.0)
	var tracks: Dictionary = {}
	for e: Dictionary in (c.sink as SinkScript).of_type("duck_gain_ramp"):
		tracks[e["track"]] = true
	var keys := tracks.keys()
	keys.sort()
	check("* ducks every track with sound but the trigger's", keys == ["a/bass", "a/pad", "b/pad"], str(keys))
	check("the players of a state to come are kept at the same gain", ducks(c, "a/pad") == ducks(c, "b/pad"))
	c = make("state a:\n  s(\"kick*4\")\n  s(\"pad\")\n")
	run(c, 2.0)
	check("a cue without duck sends none", (c.sink as SinkScript).of_type("duck_gain_ramp").is_empty() and c._ducker == null)

# Random hits, dense and on top of each other, against the lowest dip worked out frame by frame.
func test_model() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var length := 12000
	var worst := [0.0, -1]
	var windows_same := true
	var rest := true
	for round_no in 60:
		var hits: Array = []
		var t := rng.randi_range(0, 300)
		while t < 6000:
			hits.append([t, snappedf(rng.randf(), 0.05), rng.randi_range(A, [300, 1500, 4000].pick_random() if round_no % 2 == 0 else 3000)])
			var gap: int = [0, rng.randi_range(1, 255), rng.randi_range(256, 900), rng.randi_range(900, 3000)][rng.randi() % 4]
			t += gap
		var first: Array = []
		for step: int in [length, 64, 997]:
			var rec := SinkScript.new()
			var d := DuckerScript.new([{"target": "pad", "trigger": "kick", "to": 0.5, "over": 1.0}], {"a": ["pad", "kick"]}, catalog, rec)
			var given := 0
			var end := 0
			while end < length:
				end = mini(length, end + step)
				while given < hits.size() and hits[given][0] < end:
					d.hit("pad", hits[given][0], hits[given][1], hits[given][2])
					given += 1
				d.advance(end)
			var ramps := rec.events.map(func(e: Dictionary) -> Array: return [e["gain"], e["frame"], e["ramp_frames"]])
			if step == length:
				first = ramps
				var off := apart(played(ramps, length), model(hits, length))
				if off[0] > worst[0]:
					worst = off
				rest = rest and played(ramps, length)[length - 1] == 1.0
			else:
				windows_same = windows_same and ramps == first
	check("overlapping dips play as the lowest of them", worst[0] < 0.0001, str(worst))
	check("and end at full gain", rest)
	check("whatever the windows", windows_same)
	# A second hit inside the first one's way down must not lose its own dip to the first way up.
	var rec := SinkScript.new()
	var d := DuckerScript.new([{"target": "pad", "trigger": "kick", "to": 0.5, "over": 1.0}], {"a": ["pad", "kick"]}, catalog, rec)
	d.hit("pad", 0, 0.5, 2000)
	d.hit("pad", 100, 0.2, 2000)
	d.advance(5000)
	var gains := played(rec.events.map(func(e: Dictionary) -> Array: return [e["gain"], e["frame"], e["ramp_frames"]]), 5000)
	check("two hits closer than the attack", absf(gains[356] - 0.2) < 0.001 and gains[100] < 0.81 and gains[101] < gains[100], str([gains[100], gains[356]]))
	var steepest := 0.0
	for i in range(1, gains.size()):
		steepest = maxf(steepest, absf(gains[i] - gains[i - 1]))
	check("no step steeper than the attack", steepest <= 0.8 / A + 1.0e-6, str(steepest))

# --- what triggers --------------------------------------------------------------------------

func test_triggers() -> void:
	var c := make("duck pad by marker\nstate a:\n  s(\"pad\")\n  s(\"marker\").velocity(0)\n")
	run(c, 2.0)
	check("a hit of velocity 0 does not duck", ducks(c, "a/pad").is_empty(), str(ducks(c, "a/pad")))
	var source := "param d = 0\nduck pad by %s\nstate a:\n  s(\"pad\")\n  layer beat when d > 0.5:\n    s(\"%s\")\n"
	for trigger: String in ["kick", "marker"]:
		c = make(source % [trigger, trigger])
		run(c, 2.0)
		check("a muted %s does not duck" % trigger, ducks(c, "a/pad").is_empty(), str(ducks(c, "a/pad")))
		c.set_param("d", 1.0)
		run(c, 4.0)
		check("and does once its layer is on", ducks(c, "a/pad").size() == 4 and ducks(c, "a/pad")[0] == [0.4, 16000, A], str(ducks(c, "a/pad")))
	c = make("duck pad by marker\nstate a:\n  s(\"pad\")\nstinger boom: s(\"marker\")\n")
	run(c, 0.5)
	c.stinger("boom")
	run(c, 2.0)
	check("a stinger triggers", ducks(c, "a/pad").size() == 2 and ducks(c, "a/pad")[0][1] == 4000, str(ducks(c, "a/pad")))
	c = make("duck pad by marker to 0.8\nduck * by kick to 0.2\nstate a:\n  s(\"pad\")\n  s(\"kick\")\n  s(\"marker\")\n")
	run(c, 1.0)
	check("of several triggers at once the deepest counts", ducks(c, "a/pad")[0] == [0.2, 0, A], str(ducks(c, "a/pad")))

func test_fades() -> void:
	# A layer fading out over 2 bars: its hits duck less and less.
	var c := make("param d = 1\nduck pad by marker to 0.2\nstate a:\n  s(\"pad\")\n  layer beat when d > 0.5 fade 2:\n    s(\"marker*4\")\n")
	run(c, 1.0)
	c.set_param("d", 0.0)
	run(c, 4.0)
	var bottoms := ducks(c, "a/pad").filter(func(e: Array) -> bool: return e[2] == A and e[1] >= 8000).map(func(e: Array) -> float: return e[0])
	var want := range(8).map(func(i: int) -> float: return snappedf(1.0 - 0.8 * (1.0 - i / 8.0), 0.0001))
	check("a fading layer's hits duck in proportion", bottoms == want, str(bottoms) + " " + str(want))
	# A crossfade: the old state's kick goes by cos, and the switch can lie inside a window.
	c = make("duck pad by marker to 0.0 over 0.0625\nstate a:\n  s(\"pad\")\n  s(\"marker*8\")\nstate b:\n  s(\"pad\")\ntransition a -> b fade 1\n")
	run(c, 0.5)
	c.set_state("b")
	run(c, 3.0, 2.5)
	bottoms = ducks(c, "a/pad").filter(func(e: Array) -> bool: return e[2] == A and e[0] < 1.0 and e[1] >= 8000).map(func(e: Array) -> float: return e[0])
	check("a crossfade's hits duck as they are heard", bottoms.size() == 8 and bottoms[0] == 0.0 and absf(bottoms[4] - (1.0 - cos(PI / 4))) < 0.001
			and bottoms[7] > 0.8, str(bottoms))
	# A second switch half way through a fade, in a window that also holds hits from before it:
	# those keep the gain they had.
	var runs: Array = []
	for step: float in [0.0625, 4.0]:
		c = make("duck pad by marker to 0.0 over 0.0625\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\n  s(\"marker*16\")\ntransition a -> b fade 2\ntransition b -> a on bar fade 1\n")
		run(c, 0.5)
		c.set_state("b")
		run(c, 1.5)
		c.set_state("a")
		run(c, 5.0, step)
		runs.append(ducks(c, "a/pad").filter(func(e: Array) -> bool: return e[1] >= 12000 and e[1] < 16000))
	check("a switch back mid-fade, whatever the windows", runs[0] == runs[1] and runs[0].size() >= 8 and runs[0][0][0] > 0.2,
			str(apart_at(runs[0], runs[1])))

# A trigger turned down by "bind x.gain" ducks as much as its player lets it be heard.
func test_bound_gain() -> void:
	var source := "param p = %s\nbind kick.gain <- p 0..2\nduck pad by kick to 0.2 over 0.001\nstate a:\n  s(\"pad\")\n  s(\"kick*8\")\n"
	for case: Array in [[0.0, -1.0], [0.25, 0.6], [0.5, 0.2], [1.0, 0.2]]:
		var c := make(source % case[0])
		run(c, 1.0)
		var bottoms := ducks(c, "a/pad").filter(func(e: Array) -> bool: return e[0] < 1.0).map(func(e: Array) -> float: return e[0])
		var want: Array = [] if case[1] < 0.0 else range(8).map(func(_i: int) -> float: return snappedf(case[1], 0.0001))
		check("a bound gain of %s" % (2.0 * case[0]), bottoms == want, str(bottoms))
	# The param moves: in a long window, and in windows shorter than the gain's ramp, where the
	# next ramp starts while the last one runs.
	for changes: Array in [[1.0, [[1.0, 0.5]]], [0.0125, [[0.975, 0.4], [0.9875, 0.1], [1.0, 0.5]]]]:
		var c := make(source % 0.0)
		run(c, 0.9)
		for change: Array in changes[1]:
			run(c, change[0])
			c.set_param("p", change[1])
			c.process_window(c.get_scheduled_to(), c.get_scheduled_to() + changes[0])
		run(c, 2.0, changes[0])
		var level := (c.sink as SinkScript).of_type("level_gain_ramp").filter(func(e: Dictionary) -> bool: return e["track"] == "a/kick") \
				.map(func(e: Dictionary) -> Array: return [e["gain"], e["frame"], e["ramp_frames"]])
		var gain := played(level, 16000)
		var dips: Dictionary = {}
		for e: Array in ducks(c, "a/pad"):
			if e[0] < 1.0:
				dips[e[1]] = e[0]
		var wrong: Array = []
		var partly := 0
		for f in range(0, 16000, 1000):
			var want := 1.0 - 0.8 * minf(1.0, gain[f])
			partly += 1 if want > 0.21 and want < 0.99 else 0
			if absf(float(dips.get(f, 1.0)) - want) > 0.001:
				wrong.append([f, dips.get(f, 1.0), want])
		check("a moving bound gain (windows of %s)" % changes[0], wrong.is_empty() and partly > 0, str([wrong.slice(0, 4), partly]))

func apart_at(a: Array, b: Array) -> Array:
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			return [i, a[i], b[i]]
	return [a.size(), b.size()]

func test_windows_and_tempo() -> void:
	var source := """tempo 120
param d = 1
duck * by kick over 0.5
duck bass by hat to 0.7 over 0.125
state a:
  s("kick*4")
  s("pad")
  s("bass")
  layer top when d > 0.5 fade 1:
    s("hat*16")
state b tempo 180:
  s("kick(3,8)")
  s("bass")
  intro 1:
    s("kick*8")
transition a -> b fade 0.5 tempo 2
transition b -> a on beat
"""
	var runs: Array = []
	for step: float in [0.03, 0.125, 1.7]:
		var r: Dictionary = ParserScript.parse(source)
		var transport := SynthTransport.new()
		transport.sample_rate = 8000
		transport.reset_tempo(0.5)
		var c := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, SinkScript.new(), transport.cycle_to_frame, ScanScript.instruments(r["ast"]))
		c.set_cps_at = transport.set_cps_at
		c.cps_at = transport.get_cps_at
		c.start()
		run(c, 1.0, step)
		c.set_param("d", 0.0)
		c.set_state("b")
		run(c, 6.0, step)
		c.set_state("a")
		run(c, 8.0, step)
		runs.append([ducks(c, "a/bass"), ducks(c, "b/bass")])
		# Near cycle 5, at 180 BPM: half a bar back up.
		var late := ducks(c, "b/bass").filter(func(e: Array) -> bool: return e[2] > 4000 and e[1] > transport.cycle_to_frame(4.5))
		check("the way up follows the tempo (%s)" % step, not late.is_empty() and late[0][2] >= 5300 and late[0][2] <= 5340, str(late.slice(0, 3)))
		transport.free()
	check("duck events do not depend on the windows", runs[0] == runs[1] and runs[0] == runs[2] and runs[0][0].size() > 20,
			str(apart_at(runs[0][0], runs[1][0])) + str(apart_at(runs[0][0], runs[2][0])))

# --- sound ----------------------------------------------------------------------------------
# A bound gain works on both renders: the dips multiply with it, on a stage of their own.

func test_render() -> void:
	# The ducked pad is in a layer that fades out under the hits: the dips multiply with that too.
	var body := "tempo 120\nparam g = 0.5\nparam d = 1\nbind pad.gain <- g\n%sstate a:\n  s(\"<~ marker(3,8)>\")\n  layer soft when d > 0.5 fade 4:\n    note(\"48\").s(\"pad\")\n"
	var scenario := {"duration_cycles": 2.0, "sample_rate": 22050, "tail_sec": 0.0,
			"events": [{"at": 1.0, "set_param": "d", "value": 0.0}]}
	var plain: Dictionary = RendererScript.render(body % "", scenario, catalog)
	var ducked: Dictionary = RendererScript.render(body % "duck pad by marker to 0.25 over 0.25\n", scenario, catalog)
	check("the two render", plain["ok"] and ducked["ok"], str(ducked.get("diagnostics")))
	if not (plain["ok"] and ducked["ok"]):
		return
	var dry: PackedVector2Array = plain["frames"]
	var wet: PackedVector2Array = ducked["frames"]
	# marker(3,8) in the second bar: the 1st, 4th and 7th eighth of 44100 frames.
	var bar := 44100
	var hits: Array = [0, 3, 6].map(func(i: int) -> Array: return [bar + roundi(i * bar / 8.0), 0.25, roundi(bar / 4.0)])
	var gain := model(hits, dry.size())
	var worst := 0.0
	for i in dry.size():
		worst = maxf(worst, absf(wet[i].x - dry[i].x * gain[i]))
		worst = maxf(worst, absf(wet[i].y - dry[i].y * gain[i]))
	check("every sample of the pad is the plain one at the dip's gain", worst < 0.002 and wet.size() == dry.size(), str(worst))
	var rms := func(f: PackedVector2Array, from: int) -> float:
		var sum := 0.0
		for i in range(from, from + 512):
			sum += f[i].x * f[i].x
		return sqrt(sum / 512)
	var before: float = rms.call(wet, bar - 512) / rms.call(dry, bar - 512)
	var at: float = rms.call(wet, bar + A) / rms.call(dry, bar + A)
	var after: float = rms.call(wet, bar + bar / 4 + A) / rms.call(dry, bar + bar / 4 + A)
	check("RMS before, at and after the hit", rms.call(dry, bar) > 0.01 and absf(before - 1.0) < 0.01 and absf(at - 0.26) < 0.03
			and absf(after - 1.0) < 0.05, str([before, at, after, rms.call(dry, bar)]))

# The render goes on past its last window: the gain still comes back up, from two dips that cross
# there and from a hit just before the end.
func test_render_tail() -> void:
	var body := "tempo 120\n%sstate a:\n  note(\"48\").s(\"pad\")\n  s(\"~ ~ ~ marker\")\n  s(\"~ ~ ~ kick\").gain(0)\n"
	for case: Array in [[0.8, "duck pad by marker to 0.2 over 0.25\nduck * by marker to 0.6 over 1\n", 1.75], [0.752, "duck pad by marker to 0.2 over 0.25\n", 1.0]]:
		var scenario := {"duration_cycles": case[0], "sample_rate": 22050, "tail_sec": 4.0}
		var dry: Dictionary = RendererScript.render(body % "", scenario, catalog)
		var wet: Dictionary = RendererScript.render(body % case[1], scenario, catalog)
		var sent: Array = (wet.get("events", []) as Array).filter(func(e: Dictionary) -> bool: return e["type"] == "duck_gain_ramp")
		var ok: bool = dry["ok"] and wet["ok"] and not sent.is_empty() and sent.back()["gain"] == 1.0
		var worst := 0.0
		if ok:
			var full := roundi(float(case[2]) * 44100) + A * 2
			for i in range(full, mini((wet["frames"] as PackedVector2Array).size(), full + 4000)):
				worst = maxf(worst, absf(wet["frames"][i].x - dry["frames"][i].x))
			ok = (wet["frames"] as PackedVector2Array).size() > full + 4000 and worst < 0.002
		check("the tail of a render of %s bars comes back up" % case[0], ok, str([sent.slice(-2), worst]))

func test_demo() -> void:
	var source := FileAccess.get_file_as_string(DEMO)
	check("the demo cue validates", not source.is_empty() and diagnose(source).is_empty(), str(diagnose(source)))
	var c := make(source)
	run(c, 2.0)
	check("and pumps", (c.sink as SinkScript).of_type("duck_gain_ramp").size() > 10)

# --- the editor -----------------------------------------------------------------------------

func check_editor(at: Node) -> void:
	var highlighter := HighlighterScript.new()
	var keywords := func(line: String) -> int:
		return highlighter.scan(line).filter(func(span: Array) -> bool: return span[1] == "keyword").size()
	check("duck, by, to and over are highlighted there and nowhere else", keywords.call("duck * by kick to 0.4 over 0.25") == 4
			and keywords.call("let over = duck") == 1)
	var completion := CompletionScript.new(catalog)
	var code := CodeEdit.new()
	at.add_child(code)
	var offered := func(marked: String) -> Array:
		var caret := marked.find("¦")
		var before := marked.left(caret)
		code.text = marked.replace("¦", "")
		code.set_caret_line(before.count("\n"))
		code.set_caret_column(before.length() - before.rfind("\n") - 1)
		return completion.entries(code, code.get_caret_line(), code.get_caret_column(), true).map(func(e: Dictionary) -> String: return e["insert"])
	var target: Array = offered.call("duck ¦")
	check("completion of a duck", "duck " in offered.call("du¦") and "* " in target and "pad" in str(target)
			and offered.call("duck pad ¦") == ["by "] and "kick" in str(offered.call("duck pad by ¦"))
			and offered.call("duck pad by kick ¦") == ["to ", "over "] and offered.call("duck pad by kick to 0.4 ¦") == ["over "],
			str([target.slice(0, 3), offered.call("duck pad by kick ¦")]))
	code.text = "duck pad by kick to 0.4 over 0.25\n"
	check("hover help of a duck", completion.help(code, 0, 1).begins_with("duck target") and completion.help(code, 0, 10).begins_with("duck target by")
			and completion.help(code, 0, 18).begins_with("to gain") and completion.help(code, 0, 25).begins_with("over bars")
			and completion.help(code, 0, 13).begins_with("kick"), completion.help(code, 0, 13))
	code.free()

# --- live -----------------------------------------------------------------------------------

func run_to(cp: Node, cycle: float) -> void:
	var target: int = cp.transport.cycle_to_absolute_frame(cycle)
	while clock < target:
		clock = mini(target, clock + 512)
		cp._process(0.0)

func spy_on(cp: Node) -> Spy:
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	var spy := Spy.new()
	for group: String in cp.pairs:
		spy.register_group(group)
	for track: String in cp.players:
		spy.register_player(track.get_slice("/", 0), track.get_slice("/", 1), cp.players[track])
	cp._sink = spy
	cp.conductor.sink = spy
	return spy

func check_player(at: Node) -> void:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	var source := "tempo 240\nduck pad by kick to 0.3\nstate a:\n  s(\"kick*2\")\n  s(\"pad\")\n"
	cp.load_source(source)
	check("the player loads the cue", cp.is_loaded(), str(cp.diagnostics))
	var spy := spy_on(cp)
	for attempt in 2:
		spy.ducks.clear()
		clock = 0
		cp.play()
		run_to(cp, 2.0)
		var pad: Array = spy.ducks.filter(func(e: Array) -> bool: return e[0] == cp.players["a/pad"])
		var rate: float = cp.transport.sample_rate
		check("live: the pad's player gets the dips (play %d)" % attempt, pad.size() >= 8 and pad.size() == spy.ducks.size()
				and absf(pad[0][1] - 0.3) < 1.0e-6 and pad[0][2] == 0 and pad[0][3] == A
				and absi(pad[2][2] - roundi(rate / 2.0)) <= 1, str(pad.slice(0, 4)))
		cp.stop()
	cp.load_source(source.replace("duck pad by kick to 0.3\n", ""))
	spy = spy_on(cp)
	clock = 0
	cp.play()
	run_to(cp, 2.0)
	check("live: another cue without duck gets none", spy.ducks.is_empty())
	cp.stop()
	cp.free()

# A player with no room left holds the newest dips, the last of which brings the gain back.
func check_held(at: Node) -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = catalog.create_configuration("pad")
	at.add_child(player)
	var sink := LiveScript.new()
	sink.register_player("a", "pad", player)
	sink.clock = func() -> int: return 0
	var filled := 0
	while player.get_free_event_slots() > 0 and filled < 5000:
		sink.duck_gain_ramp("a/pad", 0.5, 100_000_000 + filled, A)
		filled += 1
	for i in 40:
		sink.duck_gain_ramp("a/pad", 1.0 if i == 39 else 0.5, 200_000_000 + i, A)
	check("live: held dips are capped, the newest kept", sink.get_held_count() == LiveScript.MAX_HELD_DUCKS
			and sink.get_first_held_frame() == 200_000_000 + 40 - LiveScript.MAX_HELD_DUCKS, str([filled, sink.get_held_count(), sink.get_first_held_frame()]))
	player.free()
