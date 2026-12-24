extends SceneTree
# Tempo in cues: state tempos, glides and a bound tempo. The language, the work limit, the frames
# offline and live, window lengths, set_tempo() and the music clock.
# Run: bash tests/verify.sh --no-build tests/test_cue_tempo.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const CostScript = preload("res://addons/godot_synth/cue/cue_cost.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const EventScript = preload("res://addons/godot_synth/cue/cue_event_analysis.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")

const RATE := 44100.0

const STEP := """tempo 120
transition a -> b on bar
transition b -> a on bar
state a:
  s("kick*4")
state b tempo 180:
  s("hat*4")
"""

const GLIDE := """tempo 120
transition a -> b on bar tempo 2
transition b -> a on bar tempo 2
state a:
  s("kick*4")
state b tempo 180:
  s("hat*4")
"""

const BOUND := """tempo 100
param danger = 0
bind tempo <- danger 120..180
state a:
  s("kick*4")
"""

var failures: Array[String] = []
var catalog: CueCatalog
var clock := 0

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
	test_work_limit()
	test_charged_tempo()
	test_meters()
	test_declick()
	test_editor()
	test_docs()
	test_step()
	test_glide()
	test_bound()
	test_switch_in_glide()
	test_outro_and_fade()
	test_windows()
	test_long_run()
	root.add_child.call_deferred(InTree.new(self))

class InTree extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.test_player(self)
		test.test_set_tempo(self)
		test.test_player_across_runs(self)
		test.test_music_clock(self)
		test.finish()

# --- helpers --------------------------------------------------------------------------------

func codes(source: String) -> Array:
	var parsed: Dictionary = ParserScript.parse(source)
	var diagnostics: Array = parsed["diagnostics"]
	if parsed["ok"]:
		diagnostics = ValidatorScript.validate(parsed["ast"], catalog.validator_catalog())
	return diagnostics.filter(func(d: Dictionary) -> bool: return d["severity"] == "error").map(func(d: Dictionary) -> String: return d["code"])

func messages(source: String) -> String:
	var parsed: Dictionary = ParserScript.parse(source)
	var diagnostics: Array = parsed["diagnostics"]
	if parsed["ok"]:
		diagnostics = ValidatorScript.validate(parsed["ast"], catalog.validator_catalog())
	return str(diagnostics.map(func(d: Dictionary) -> String: return d["message"]))

func render(source: String, cycles: float, events: Array = []) -> Dictionary:
	var result: Dictionary = RendererScript.render(source, {"duration_cycles": cycles, "events": events, "tail_sec": 0.0}, catalog)
	if not result["ok"]:
		check("the test cue renders", false, str(result["diagnostics"]) + source)
	return result

func onsets(events: Array, track_end: String = "") -> Array:
	var out: Array = []
	for event: Dictionary in events:
		if event["type"] == "note" and String(event["track"]).ends_with(track_end):
			out.append(int(event["on_frame"]))
	out.sort()
	return out

# Frames that `length` cycles of 4 beats take, gliding linearly in BPM from `a` to `b`.
func glide_frames(length: float, a: float, b: float) -> float:
	if is_equal_approx(a, b):
		return length * 4.0 * 60.0 / a * RATE
	return length * 4.0 * 60.0 / (b - a) * log(b / a) * RATE

func near(got: Array, want: Array, frames: float) -> bool:
	if got.size() != want.size():
		return false
	for i: int in got.size():
		if absf(float(got[i]) - float(want[i])) > frames:
			return false
	return true

func run_conductor(source: String, cycles: float, window: float, actions: Array) -> Array:
	var parsed: Dictionary = ParserScript.parse(source)
	var transport := SynthTransport.new()
	transport.reset_tempo(0.5)
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), catalog, sink, transport.cycle_to_frame, ScanScript.instruments(parsed["ast"]))
	conductor.set_cps_at = transport.set_cps_at
	conductor.cps_at = transport.get_cps_at
	conductor.start()
	var at := 0.0
	var next := 0
	while at < cycles:
		while next < actions.size() and float(actions[next][0]) <= at:
			if actions[next][1] == "state":
				conductor.set_state(actions[next][2])
			else:
				conductor.set_param(actions[next][1], actions[next][2])
			next += 1
		var to := minf(at + window, cycles)
		if next < actions.size():
			to = minf(to, float(actions[next][0]))
		conductor.process_window(at, to)
		at = to
	var notes: Array = []
	for event: Dictionary in sink.events:
		if event["type"] == "note":
			notes.append([event["track"], event["on_frame"], event["off_frame"]])
	notes.sort()
	transport.free()
	return notes

func drive(cp: Node) -> void:
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)

func run_to(cp: Node, cycle: float, step: int = 512) -> void:
	while cp.transport.get_current_cycle() < cycle:
		clock += step
		cp._process(0.0)

func player(at: Node, source: String) -> Node:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.load_source(source)
	check("the player loads the cue", cp.is_loaded(), str(cp.diagnostics))
	drive(cp)
	clock = 0
	return cp

# --- the language ---------------------------------------------------------------------------

func test_language() -> void:
	var parsed: Dictionary = ParserScript.parse("state a hold 2 tempo 90:\n  s(\"kick\")\nstate b tempo 150.5 hold 1:\n  s(\"kick\")\ntransition a -> b on bar fade 1 tempo 2 sync\n")
	check("hold and tempo in either order, and a glide", parsed["ok"], str(parsed["diagnostics"]))
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0)
	check("compiled", compiled["tempos"] == {"a": 90.0, "b": 150.5} and compiled["holds"] == {"a": 2.0, "b": 1.0}
			and compiled["transitions"][0]["glide"] == 2.0 and compiled["tempo_bind"] == null, str(compiled["tempos"]))
	parsed = ParserScript.parse(BOUND)
	compiled = LibScript.compile(parsed["ast"], 0)
	check("a bound tempo compiles", compiled["tempo_bind"] == {"param": "danger", "lo": 120.0, "hi": 180.0} and compiled["binds"].is_empty(), str(compiled))
	var head := "param d = 0\nstate a:\n  s(\"kick\")\n"
	check("a state tempo takes no meter", messages("state a tempo 140 3/4:\n  s(\"kick\")\n").contains("no time signature"),
			messages("state a tempo 140 3/4:\n  s(\"kick\")\n"))
	check("tempo and hold once each", codes("state a tempo 140 tempo 150:\n  s(\"kick\")\n") == ["E_SYNTAX"]
			and codes("state a hold 1 hold 2:\n  s(\"kick\")\n") == ["E_SYNTAX"])
	check("state tempo 0 and above 1000", codes("state a tempo 0:\n  s(\"kick\")\n") == ["E_RANGE"]
			and codes("state a tempo 1001:\n  s(\"kick\")\n") == ["E_LIMIT_TEMPO"] and codes("state a tempo 1000:\n  s(\"kick\")\n") == [])
	check("no tempo or glide below 0", codes("state a tempo -3:\n  s(\"kick\")\n") == ["E_RANGE"]
			and codes(head + "transition a -> a tempo -1\n") == ["E_RANGE"])
	check("a glide goes after fade", codes(head + "transition a -> a tempo 1 fade 1\n") == ["E_SYNTAX"])
	check("bind tempo needs its range", codes(head + "bind tempo <- d\n") == ["E_SYNTAX"] and messages(head + "bind tempo <- d\n").contains("90..140"))
	check("bind tempo: range, param, once", codes(head + "bind tempo <- d 0..100\n") == ["E_RANGE"] and codes(head + "bind tempo <- e 90..100\n") == ["E_UNKNOWN_PARAM"]
			and codes(head + "bind tempo <- d 90..100\nbind tempo <- d 90..100\n") == ["E_DUPLICATE"] and codes(head + "bind tempo <- d 90..1100\n") == ["E_LIMIT_TEMPO"]
			and codes(head + "bind tempo <- d 140..90\n") == [])
	check("the tempo has one owner", codes(head + "state b tempo 90:\n  s(\"hat\")\nbind tempo <- d 90..100\n") == ["E_BIND_CONFLICT"]
			and codes(head + "transition a -> a tempo 1\nbind tempo <- d 90..100\n") == ["E_BIND_CONFLICT"])
	var gbnf := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	for source: String in [STEP, GLIDE, BOUND, "state a hold 2 tempo 90:\n  s(\"kick\")\n", "state a tempo 90 hold 2:\n  s(\"kick\")\ntransition a -> a on bar fade 1 tempo 2 sync skip outro fill s(\"hat\")\n"]:
		check("the grammar takes " + source.get_slice("\n", 0) + " / " + source.get_slice("\n", 2), gbnf.accepts(source))

func test_work_limit() -> void:
	var dense := "s(\"hat*64\").gain(sine.range(0.2, 1)).off(0.25, add(n(7))).off(0.125, add(n(12)))"
	var at := func(bpm: int, extra: String) -> Array:
		return codes("tempo %d\n%sstate a:\n  %s\n" % [bpm, extra, dense])
	# The heaviest tempo this pattern still passes at, from the check itself.
	var top := 240
	while top < 1000 and at.call(top + 40, "") == []:
		top += 40
	check("the pattern has a limit below 1000 bpm", top < 960 and at.call(top + 40, "") == ["E_LIMIT_COMPLEXITY"], str(top))
	var fast := top + 40
	var light := "state b tempo %d:\n  s(\"kick\")\n" % fast
	var heavy := "state a:\n  %s\n" % dense
	check("a state is counted at its own tempo", codes("state a tempo %d:\n  %s\n" % [fast, dense]) == ["E_LIMIT_COMPLEXITY"]
			and codes("tempo %d\nstate a tempo 120:\n  %s\n" % [fast, dense]) == [])
	check("another state's tempo alone changes nothing", codes(heavy + light + "transition a -> b\n") == [])
	check("a crossfade counts at the faster", codes(heavy + light + "transition a -> b on bar fade 1\n") == ["E_LIMIT_COMPLEXITY"])
	check("a glide counts from the faster", codes(heavy + light + "transition b -> a on bar tempo 1\n") == ["E_LIMIT_COMPLEXITY"]
			and codes(heavy + light + "transition a -> b on bar tempo 1\n") == [])
	check("and on through the next one", codes(heavy + light + "state c:\n  s(\"kick\")\ntransition b -> c tempo 1\ntransition c -> a tempo 1\n") == ["E_LIMIT_COMPLEXITY"])
	check("a bound tempo counts at its upper end", at.call(120, "param d = 0\nbind tempo <- d 90..%d\n" % fast) == ["E_LIMIT_COMPLEXITY"]
			and at.call(fast, "param d = 0\nbind tempo <- d 90..120\n") == [])

func test_editor() -> void:
	var completion := CompletionScript.new(catalog)
	var code := CodeEdit.new()
	var offered := func(text: String) -> Array:
		code.text = text
		var line := code.get_line_count() - 1
		return completion.entries(code, line, code.get_line(line).length(), true).map(func(e: Dictionary) -> String: return e["insert"])
	check("completion of the state's clauses", offered.call("state calm ") == ["hold ", "tempo "] and offered.call("state calm tempo 90 ") == ["hold "]
			and offered.call("state calm hold 2 ") == ["tempo "], str([offered.call("state calm "), offered.call("state calm tempo 90 ")]))
	check("completion of a glide and of bind tempo", "tempo " in offered.call("transition a -> b on bar ") and "tempo <- " in offered.call("bind ")
			and "danger" in offered.call("param danger = 0\nbind tempo <- "), str([offered.call("transition a -> b on bar "), offered.call("param danger = 0\nbind tempo <- ")]))
	code.text = "state calm tempo 90:\n  s(\"pad\")\ntransition calm -> calm tempo 1\nbind tempo <- d 90..100\n"
	var helped := func(line: int, column: int) -> bool:
		return completion.help(code, line, column).replace("\n", " ").contains("bind tempo lets a param drive it")
	check("hover help on the tempo clauses", helped.call(0, 12) and helped.call(2, 25) and helped.call(3, 6), completion.help(code, 2, 25))
	code.free()

# The examples of the two pages that teach the tempo.
func test_docs() -> void:
	for page: Array in [["../docs/cue-language.md", "### Tempo"], ["../prompts/cue/system.md", "## Tempo"]]:
		var text := FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join(page[0]))
		var section := text.substr(text.find("\n" + page[1] + "\n"))
		section = section.substr(0, section.find("\n##", 5))
		var blocks := section.split("```cue\n")
		var bad: Array = []
		for i in range(1, blocks.size()):
			var source: String = blocks[i].get_slice("```", 0)
			if not codes(source).is_empty():
				bad.append(messages(source))
		check("the examples of %s load" % page[0].get_file(), blocks.size() > 1 and bad.is_empty(), str(bad))

# No note starts at a faster tempo than the work limit was applied at: random cues, random
# switches, and the tempo there is at each onset against the figure of what plays it.
func test_charged_tempo() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var wrong: Array[String] = []
	var seen := [0, 0]   # onsets, and those faster than the least tempo charged for
	for run in 300:
		var names := ["a", "b", "c", "d"].slice(0, rng.randi_range(2, 4))
		var source := "tempo %d\n" % rng.randi_range(60, 900)
		for name: String in names:
			source += "state %s%s:\n  s(\"kick*16\")\n" % [name, " tempo %d" % rng.randi_range(60, 1000) if rng.randf() < 0.6 else ""]
		for i in rng.randi_range(0, 5):
			var from: String = "*" if rng.randf() < 0.25 else names[rng.randi() % names.size()]
			source += "transition %s -> %s on %s%s%s%s\n" % [from, names[rng.randi() % names.size()], ["beat", "bar", "now"][rng.randi() % 3],
					" fade %d" % rng.randi_range(1, 6) if rng.randf() < 0.4 else "", " tempo %d" % rng.randi_range(1, 4) if rng.randf() < 0.3 else "",
					" fill s(\"hat*16\")" if rng.randf() < 0.3 else ""]
		source += "stinger x on beat len 3: s(\"snare*16\")\n"
		var parsed: Dictionary = ParserScript.parse(source)
		var figures: Dictionary = CostScript.measure(parsed["ast"])["patterns"]
		var charged := func(id: String) -> float:
			var kind := id.get_slice(":", 0)
			if kind == "fill":
				var least := INF
				for label: String in figures:
					if label.begins_with("fill "):
						least = minf(least, figures[label]["cps"])
				return least
			return figures[("state " if kind in ["state", "layer"] else kind + " ") + id.get_slice(":", 1).get_slice("#", 0)]["cps"]
		var transport := SynthTransport.new()
		transport.reset_tempo(0.5)
		var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), catalog, SinkScript.new(), transport.cycle_to_frame, ScanScript.instruments(parsed["ast"]))
		conductor.set_cps_at = transport.set_cps_at
		conductor.cps_at = transport.get_cps_at
		conductor.start()
		conductor.scheduler.on_window = func(entries: Array[Dictionary], _to: float) -> void:
			for entry: Dictionary in entries:
				var id: String = entry["src"]["id"]
				var cps := transport.get_cps_at(entry["on"])
				seen[0] += 1
				if cps > 1.0:
					seen[1] += 1
				if cps > charged.call(id) * (1.0 + 1.0e-6) and wrong.size() < 3:
					wrong.append("%s at %f cps, charged %f\n%s" % [id, cps, charged.call(id), source])
		var at := 0.0
		while at < 16.0:
			if rng.randf() < 0.12:
				conductor.set_state(names[rng.randi() % names.size()])
			if rng.randf() < 0.03:
				conductor.stinger("x")
			conductor.process_window(at, at + 0.2)
			at += 0.2
		transport.free()
	check("no onset is faster than its charge", wrong.is_empty() and seen[0] > 10000 and seen[1] > 1000, "%s %s" % [seen, "\n".join(wrong)])
	var heavy := "  s(\"hat*64\").gain(sine.range(0.2, 1)).off(0.25, add(n(7))).off(0.125, add(n(12)))\n  s(\"kick*32\").gain(sine.range(0.2, 1)).off(0.25, add(n(7))).off(0.125, add(n(12)))\n"
	var tail := "state b:\n  s(\"kick\")\nstate c tempo 1000:\n  s(\"kick\")\n"
	var chain := "tempo 120\nstate a:\n" + heavy + tail + "transition a -> b on bar fade 8\ntransition b -> c on bar\n"
	check("a state still fading is charged at the tempo of a later switch", codes(chain) == ["E_LIMIT_COMPLEXITY"], messages(chain))
	check("and without the fade it is not", codes(chain.replace(" fade 8", "")) == [], messages(chain.replace(" fade 8", "")))
	var line := heavy.get_slice("\n", 0).strip_edges()
	var fill := "tempo 120\nstate a:\n  s(\"kick\")\n" + tail + "transition a -> b on bar fill " + line + "\n"
	var stinger := "tempo 120\nstate a:\n  s(\"kick\")\n" + tail + "stinger x: " + line.replace("hat*64", "hat*96") + "\n"
	check("a fill is charged at the fastest tempo", codes(fill) == ["E_LIMIT_COMPLEXITY"] and codes(fill.replace("tempo 1000", "tempo 200")) == [], messages(fill))
	check("and so is a stinger", codes(stinger) == ["E_LIMIT_COMPLEXITY"] and codes(stinger.replace("tempo 1000", "tempo 200")) == [], messages(stinger))
	var ordinary := chain.replace("tempo 1000", "tempo 200").replace("tempo 120", "tempo 60")
	check("tempos of 60 to 200 change no charge", codes(ordinary) == [], messages(ordinary))

# A bound tempo in every meter, against the time each beat takes: one glided over where the param
# was moved, a constant one everywhere else.
func test_meters() -> void:
	for beats in range(2, 14):
		var source := "tempo 100 %d/4\nparam d = 0\nbind tempo <- d 120..180\nstate a:\n  s(\"kick*%d\")\n" % [beats, beats]
		var events: Array = []
		var count := beats * 14
		for k in range(1, int(count / 3)):
			# Set just after a beat, so read at the next: every third beat glides.
			events.append({"at": (3.0 * k - 0.5) / beats, "set_param": "d", "value": float(k % 2)})
		var res := render(source, 14.0, events)
		var got := onsets(res["events"])
		var bad: Array = []
		var bpm := 120.0
		for i in got.size() - 1:
			var target := bpm
			if i % 3 == 0 and i > 0 and i / 3 < int(count / 3):
				target = 180.0 if (i / 3) % 2 == 1 else 120.0
			var want := glide_frames(0.25, bpm, target) # a beat is a quarter of 4/4
			if absf(float(got[i + 1] - got[i]) - want) > RATE / 1000.0:
				bad.append([i, got[i + 1] - got[i], want])
			bpm = target
		check("a bound tempo lands on the beat in %d/4" % beats, got.size() == count and bad.is_empty(), "%d %s" % [got.size(), bad.slice(0, 4)])

# A switch back into a fading state has its 256 frames at whatever tempo plays them.
func test_declick() -> void:
	for tempo: int in [60, 150, 300, 1000]:
		for glide: String in ["", " tempo 1"]:
			var source := "tempo 60\ntransition a -> b on beat fade 4\ntransition b -> a on beat%s\nstate a tempo %d:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\n" % [glide, tempo]
			var res := render(source, 6.0, [{"at": 0.1, "set_state": "b"}, {"at": 0.6, "set_state": "a"}])
			var back: Array = res["log"].filter(func(e: Dictionary) -> bool: return e["type"] == "switch" and e["to"] == "a")
			var ramps: Array = res["events"].filter(func(e: Dictionary) -> bool: return e["type"] == "gain_ramp" and e["group"] == "a" and e["frame"] == back[0]["frame"])
			check("the ramp back to a state at %d bpm is 256 frames%s" % [tempo, glide], ramps.size() == 1 and ramps[0]["ramp_frames"] >= 256
					and ramps[0]["ramp_frames"] <= 300, str(ramps))

# --- frames ---------------------------------------------------------------------------------

func test_step() -> void:
	var res := render(STEP, 4.0, [{"at": 0.5, "set_state": "b"}, {"at": 2.5, "set_state": "a"}])
	var want: Array = []
	var frame := 0.0
	for bpm: float in [120.0, 180.0, 180.0, 120.0]:
		for beat in 4:
			want.append(frame)
			frame += 60.0 / bpm * RATE
	check("a state tempo steps in at the switch", near(onsets(res["events"]), want, 2.0), str(onsets(res["events"])))
	check("sections and the start tempo", res["cps"] == 0.5 and res["sections"][1]["start_frame"] == 88200
			and absi(int(res["sections"][2]["start_frame"]) - (88200 + 117600)) <= 1 and res["frames"].size() == int(res["sections"][2]["end_frame"]), str(res["sections"]))
	var switches: Array = EventScript.transitions(res["log"], res["cps"], 44100)
	check("the report has the frames of the switches", switches.size() == 2 and switches[0]["switch_frame"] == 88200
			and absi(switches[1]["switch_frame"] - 205800) <= 1, str(switches))
	res = render(STEP.replace("state a:", "state a tempo 90:"), 1.0)
	check("the first state's tempo counts from cycle 0", res["cps"] == 90.0 / 240.0 and near(onsets(res["events"]), [0, 29400, 58800, 88200], 2.0), str(onsets(res["events"])))

func test_glide() -> void:
	var res := render(GLIDE, 5.0, [{"at": 0.5, "set_state": "b"}])
	var want: Array = []
	for beat in 20:
		var cycle := beat / 4.0
		var frame := glide_frames(minf(cycle, 1.0), 120.0, 120.0)
		if cycle > 1.0:
			var x := minf(cycle - 1.0, 2.0)
			frame += glide_frames(x, 120.0, 120.0 + 60.0 * x / 2.0)
		if cycle > 3.0:
			frame += glide_frames(cycle - 3.0, 180.0, 180.0)
		want.append(frame)
	var got := onsets(res["events"])
	check("a glide is linear in BPM, within a millisecond", near(got, want, RATE / 1000.0), "%s\n%s" % [got, want])

func test_bound() -> void:
	var res := render(BOUND, 2.0, [{"at": 0.5, "set_param": "danger", "value": 1}])
	var beat := func(bpm: float) -> float: return 60.0 / bpm * RATE
	var want: Array = [0.0, beat.call(120.0), 2.0 * beat.call(120.0)]
	# Read on beat 2, glided to over that beat.
	var frame: float = want[2] + glide_frames(0.25, 120.0, 180.0)
	for i in 5:
		want.append(frame)
		frame += beat.call(180.0)
	check("a bound tempo is read on a beat and glided to over it", near(onsets(res["events"]), want, RATE / 1000.0), "%s\n%s" % [onsets(res["events"]), want])
	res = render(BOUND.replace("param danger = 0", "param danger 0..10 = 5"), 1.0)
	check("the first value counts at once", res["cps"] == 150.0 / 240.0 and near(onsets(res["events"]),
			[0.0, beat.call(150.0), 2.0 * beat.call(150.0), 3.0 * beat.call(150.0)], 2.0), str(onsets(res["events"])))
	res = render(BOUND, 1.0, [{"at": 0.0, "set_param": "danger", "value": 1}])
	check("also one set at cycle 0", near(onsets(res["events"]), [0.0, beat.call(180.0), 2.0 * beat.call(180.0), 3.0 * beat.call(180.0)], 2.0), str(onsets(res["events"])))

func test_switch_in_glide() -> void:
	# Back after one bar of a two bar glide: from 150 down to 120.
	var res := render(GLIDE, 5.0, [{"at": 0.5, "set_state": "b"}, {"at": 1.5, "set_state": "a"}])
	var want: Array = []
	var back := glide_frames(1.0, 120.0, 120.0) + glide_frames(1.0, 120.0, 150.0)
	for i in 20:
		var cycle := i / 4.0
		var frame := glide_frames(minf(cycle, 1.0), 120.0, 120.0)
		if cycle > 1.0:
			var x := minf(cycle - 1.0, 1.0)
			frame += glide_frames(x, 120.0, 120.0 + 30.0 * x)
		if cycle > 2.0:
			var x := minf(cycle - 2.0, 2.0)
			# The step the old glide was in when it was left, half a step past 150.
			var from := 150.0 + 60.0 / 32.0 / 2.0
			frame += glide_frames(x, from, from - (from - 120.0) * x / 2.0)
		if cycle > 4.0:
			frame += glide_frames(cycle - 4.0, 120.0, 120.0)
		want.append(frame)
	var notes := onsets(res["events"])
	check("a switch during a glide starts from the tempo there is", near(notes, want, RATE / 1000.0) and absf(float(notes[8]) - back) < RATE / 1000.0,
			"%s\n%s" % [notes, want])

func test_outro_and_fade() -> void:
	var source := "tempo 120\ntransition a -> b on bar\nstate a:\n  outro 1:\n    s(\"snare*4\")\n  s(\"kick*4\")\nstate b tempo 240:\n  intro 1:\n    s(\"lead*4\")\n  s(\"hat*4\")\n"
	var res := render(source, 4.0, [{"at": 0.5, "set_state": "b"}])
	check("the outro plays at the old tempo, the new state from its intro", near(onsets(res["events"], "snare"), [88200, 110250, 132300, 154350], 2.0)
			and near(onsets(res["events"], "lead"), [176400, 187425, 198450, 209475], 2.0), str(onsets(res["events"])))
	source = STEP.replace("on bar\ntransition b", "on bar fade 1\ntransition b")
	res = render(source, 3.0, [{"at": 0.5, "set_state": "b"}])
	check("during a crossfade both states play at the new tempo", near(onsets(res["events"], "kick").slice(4), [88200, 102900, 117600, 132300], 2.0)
			and near(onsets(res["events"], "hat").slice(0, 4), [88200, 102900, 117600, 132300], 2.0), str(onsets(res["events"])))
	var stinger := STEP + "stinger boom on beat: s(\"snare\")\nstate c tempo 60:\n  s(\"kick\")\n"
	res = render(stinger, 3.0, [{"at": 0.5, "set_state": "b"}, {"at": 1.6, "stinger": "boom"}])
	check("a stinger follows the tempo of the moment", near(onsets(res["events"], "snare"), [88200 + 3 * 14700], 2.0), str(onsets(res["events"], "snare")))

func test_windows() -> void:
	var source := "tempo 120\nparam d = 0\ntransition a -> b on beat fade 1.5 tempo 1.3\ntransition b -> a on bar tempo 2\nstate a:\n  s(\"kick*7\").legato(3)\n  layer l when d > 0.5 fade 1:\n    s(\"clap*3\")\nstate b tempo 173 hold 0.5:\n  s(\"hat*5\").legato(2.5)\n"
	var actions: Array = [[0.3, "state", "b"], [1.9, "d", 1.0], [2.7, "state", "a"], [3.1, "state", "b"]]
	var whole := run_conductor(source, 6.0, 0.29, actions)
	var same := true
	for window: float in [0.013, 0.11, 0.8, 6.0]:
		same = same and run_conductor(source, 6.0, window, actions) == whole
	check("state tempos and glides do not depend on the window length", same and whole.size() > 30, str(whole.size()))
	source = BOUND.replace("s(\"kick*4\")", "s(\"kick*7\").legato(3)")
	actions = [[0.3, "danger", 1.0], [1.9, "danger", 0.2], [1.95, "danger", 0.7], [3.0, "danger", 0.0]]
	whole = run_conductor(source, 5.0, 0.29, actions)
	same = true
	for window: float in [0.013, 0.11, 0.8, 5.0]:
		same = same and run_conductor(source, 5.0, window, actions) == whole
	check("nor does a bound tempo", same and whole.size() > 30, str(whole.size()))
	source = "tempo 120\ntransition a -> b on beat\nstate a:\n  outro 1:\n    s(\"snare*7\").legato(3)\n  s(\"kick*7\")\nstate b tempo 211:\n  s(\"hat*5\")\n"
	actions = [[0.3, "state", "b"]]
	whole = run_conductor(source, 3.0, 0.29, actions)
	same = true
	for window: float in [0.013, 0.11, 0.8, 3.0]:
		same = same and run_conductor(source, 3.0, window, actions) == whole
	check("nor the tempo change at the end of an outro", same and whole.size() > 10, str(whole.size()))

func test_long_run() -> void:
	var transport := SynthTransport.new()
	var parsed: Dictionary = ParserScript.parse(BOUND)
	var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), catalog, SinkScript.new(), transport.cycle_to_frame, ScanScript.instruments(parsed["ast"]))
	conductor.set_cps_at = transport.set_cps_at
	conductor.cps_at = transport.get_cps_at
	transport.frame_source = func() -> int: return clock
	transport.manual_tempo_send = true
	transport.running = true
	clock = 0
	conductor.start()
	var most := 0
	for i in 40000:
		clock += 735
		conductor.set_param("danger", float((i / 40) % 2))
		var window := transport.poll_window()
		if not window.is_empty():
			conductor.process_window(window.from_cycle, window.to_cycle)
			transport.send_tempo()
		most = maxi(most, transport.get_segments().size())
	check("a long run keeps a short tempo map", most < 16 and transport.get_current_cycle() > 300.0, "%d segments, cycle %f" % [most, transport.get_current_cycle()])
	transport.running = false
	transport.free()

# --- CuePlayer ------------------------------------------------------------------------------

# The live player hands out the same notes at the same frames as the renderer.
func test_player(at: Node) -> void:
	var source := GLIDE + "param d = 0\nwhen d > 0.5: b -> a\n"
	for case: Array in [[source, [{"at": 0.4, "set_state": "b"}, {"at": 2.4, "set_param": "d", "value": 1}], 6.0],
			[BOUND, [{"at": 0.4, "set_param": "danger", "value": 1}, {"at": 2.1, "set_param": "danger", "value": 0.3}], 4.0]]:
		var offline := render(case[0], case[2], case[1])
		for step: int in [256, 4410]:
			var cp := player(at, case[0])
			var sink := SinkScript.new()
			cp.conductor.sink = sink
			cp.play()
			for event: Dictionary in case[1]:
				run_to(cp, float(event["at"]) - 0.2, step)
				if event.has("set_state"):
					cp.set_state(event["set_state"])
				else:
					cp.set_param(event["set_param"], event["value"])
			run_to(cp, float(case[2]) + 0.2, step)
			var end: int = cp.transport.cycle_to_frame(float(case[2]) - 0.001)
			var live := onsets(sink.events).filter(func(f: int) -> bool: return f < end)
			var want := onsets(offline["events"]).filter(func(f: int) -> bool: return f < end)
			check("live and offline place the notes alike, frames of %d" % step, live == want and not live.is_empty(), "%s\n%s" % [live, want])
			check("the players have been told what is scheduled", cp.transport.get_segments().all(func(s: Dictionary) -> bool:
					return s.get("sent", false) or s["start_cycle"] >= cp.conductor.get_scheduled_to()), str(cp.transport.get_segments()))
			cp.stop()
			cp.free()
	var cp := player(at, STEP)
	check("a cue with state tempos tells its players after each window", cp.transport.manual_tempo_send)
	cp.set("state", "b")
	check("get_tempo() before play() is that of the state asked for", cp.get_tempo() == 180.0, str(cp.get_tempo()))
	cp.play()
	run_to(cp, 0.5)
	check("and that state starts at it", is_equal_approx(cp.get_tempo(), 180.0) and is_equal_approx(cp.transport.get_cps(), 0.75), str(cp.get_tempo()))
	cp.set_state("a")
	run_to(cp, 1.5)
	cp.stop()
	clock = 0
	cp.play()
	run_to(cp, 0.5)
	check("play() again starts at the first state's tempo", is_equal_approx(cp.get_tempo(), 120.0), str(cp.get_tempo()))
	cp.stop()
	cp.free()
	cp = player(at, "state a:\n  s(\"kick\")\n")
	check("a cue without any of it is scheduled as before", not cp.transport.manual_tempo_send and not cp.conductor.has_tempo_changes())
	cp.free()
	cp = player(at, BOUND)
	cp.set("params/danger", 0.5)
	check("a bound tempo refuses set_tempo()", not cp.set_tempo(90.0) and cp.get_tempo() == 150.0, str(cp.get_tempo()))
	cp.play()
	run_to(cp, 0.5)
	check("a param set before play() gives the first tempo", is_equal_approx(cp.get_tempo(), 150.0), str(cp.get_tempo()))
	cp.stop()
	cp.free()

# What a run leaves behind must not reach into the next, and what only shows while a run goes on.
func test_player_across_runs(at: Node) -> void:
	var cp := player(at, BOUND)
	for run in 2:
		clock = 0
		cp.play()
		run_to(cp, 6.0 if run == 0 else 0.3)
		cp.set_param("danger", 1.0)
		run_to(cp, 10.0 if run == 0 else 1.5)
		check("a bound param is followed in run %d" % (run + 1), is_equal_approx(cp.get_tempo(), 180.0), str(cp.get_tempo()))
		cp.stop()
	cp.free()
	cp = player(at, GLIDE)
	cp.play()
	run_to(cp, 4.5)
	cp.set_tempo(120.0)
	cp.stop()
	clock = 0
	cp.play()
	cp.set_state("b")
	run_to(cp, 1.5)
	check("get_tempo() in a glide is where the glide is", cp.get_tempo() > 125.0 and cp.get_tempo() < 170.0, str(cp.get_tempo()))
	cp.stop()
	cp.free()
	# From 60 to 1000 bpm: a window that was long enough is now far too short.
	cp = player(at, "tempo 60\ntransition a -> b on now\nstate a:\n  s(\"kick*4\")\nstate b tempo 1000:\n  s(\"hat*4\")\n")
	cp.play()
	run_to(cp, 0.1)
	cp.set_state("b")
	var least := INF
	while cp.transport.get_current_cycle() < 1.0:
		clock += 4410   # a long frame: all it scheduled turns out to be at the new tempo
		cp._process(0.0)
		least = minf(least, cp.get_scheduled_ahead())
	check("the lookahead stays filled through a jump in tempo", least > cp.lookahead - 0.01, str(least))
	cp.stop()
	cp.free()

func test_set_tempo(at: Node) -> void:
	var cp := player(at, STEP + "state c:\n  s(\"lead\")\n")
	cp.play()
	run_to(cp, 0.5)
	check("set_tempo() on a state without a tempo", cp.set_tempo(100.0) and is_equal_approx(cp.get_tempo(), 100.0), str(cp.get_tempo()))
	check("counts from the next bar", is_equal_approx(cp.transport.get_cps_at(0.9), 0.5) and is_equal_approx(cp.transport.get_cps_at(1.0), 100.0 / 240.0))
	run_to(cp, 1.5)
	cp.set_state("b")
	run_to(cp, 2.5)
	check("a state with its own tempo uses that", is_equal_approx(cp.get_tempo(), 180.0), str(cp.get_tempo()))
	cp.set_state("c")
	run_to(cp, 3.5)
	check("and one without takes set_tempo()'s", is_equal_approx(cp.get_tempo(), 100.0), str(cp.get_tempo()))
	cp.set_state("b")
	run_to(cp, 4.5)
	cp.set_tempo(150.0)
	run_to(cp, 5.5)
	check("set_tempo() also overrides the playing state's", is_equal_approx(cp.get_tempo(), 150.0), str(cp.get_tempo()))
	cp.stop()
	clock = 0
	cp.play()
	run_to(cp, 0.5)
	check("and it lasts over stop() and play()", is_equal_approx(cp.get_tempo(), 150.0), str(cp.get_tempo()))
	cp.stop()
	cp.free()

func test_music_clock(at: Node) -> void:
	for source: String in [STEP, GLIDE, BOUND]:
		var cp := player(at, source)
		var wrong: Array = []
		var beats: Array = []
		cp.beat.connect(func(bar_index: int, beat: int) -> void:
				var want: int = cp.transport.cycle_to_absolute_frame(bar_index + beat / 4.0)
				if clock < want or clock - want > 512:
					wrong.append([bar_index, beat, clock, want])
				beats.append(clock))
		cp.play()
		cp._music.latency_sec = 0.0
		run_to(cp, 0.3, 128)
		if source == BOUND:
			cp.set_param("danger", 1.0)
		else:
			cp.set_state("b")
		var preview: Dictionary = cp.get_upcoming_notes("kick", 3.0)
		run_to(cp, 4.0, 128)
		var label := source.get_slice("\n", 1)
		check("beats are heard on time through the change (%s)" % label, wrong.is_empty() and beats.size() >= 15, str(wrong.slice(0, 4)))
		check("the notes ahead stop at a waiting switch (%s)" % label, preview["until_cycle"] > 2.9 if source == BOUND else preview["until_cycle"] == 1.0, str(preview["until_cycle"]))
		var bpm: float = cp.get_tempo()
		var wait: float = cp.get_time_to_next("beat")
		var next: int = cp.transport.cycle_to_frame(ceilf(cp.get_heard_cycle() * 4.0 - 1.0e-6) / 4.0) - cp.transport.cycle_to_frame(cp.get_heard_cycle())
		check("get_time_to_next() and judge() at the new tempo (%s)" % label, bpm == 180.0 and wait <= 60.0 / bpm + 1.0e-3
				and absf(wait - next / RATE) < 1.0e-3 and absf(cp.judge("beat")) <= 30000.0 / bpm + 1.0, "%f %f %f" % [bpm, wait, cp.judge("beat")])
		cp.stop()
		cp.free()
