extends SceneTree
# The intro and outro of a state: the language, the editor, the conductor's events, the rendered
# sound and CuePlayer on a clock in hand.
# Run: bash tests/verify.sh --no-build tests/test_cue_sections.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CostScript = preload("res://addons/godot_synth/cue/cue_cost.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const FanoutScript = preload("res://addons/godot_synth/cue/cue_fanout_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const ReportScript = preload("res://addons/godot_synth/cue/cue_analysis_report.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const FRAMES := 1000          # per cycle in the event tests
const STEP := 1.0 / 16.0      # the window of the event tests
const SR := 22050             # of the sound tests; at "tempo 240" a cycle is a second

# Every part has a note of its own, so that a number says which part played.
const CUE := """tempo 240
param p 0..1 = 1
state calm:
  note("45*4").s("bass")
  outro 1:
    note("46*4").s("bass")
state fight:
  intro 2:
    note("60*4").s("lead")
  note("61*4").s("lead")
  layer l when p > 0.5 margin 0:
    note("62*4").s("lead")
  outro 1:
    note("63*4").s("lead")
state quiet:
  note("30*4").s("bass")
transition calm -> fight on bar
transition fight -> calm on beat
transition fight -> quiet on beat skip outro
"""

var failures: Array[String] = []
var catalog: CueCatalog
var gbnf: GbnfScript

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
	gbnf = GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	test_language()
	test_errors()
	test_entry_and_leaving()
	test_changes_of_mind()
	test_rules_between_states()
	test_layers()
	test_long_windows()
	test_odd_meters()
	test_layer_fades_end_before_the_body()
	test_leaving_an_intro_late()
	test_sound()
	test_render_and_report()
	root.add_child.call_deferred(Editor.new(self))

# --- helpers --------------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func make(source: String = CUE, initial: String = "") -> Array:
	var r: Dictionary = ParserScript.parse(source)
	assert(r["ok"], str(r["diagnostics"]))
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, sink, c2f, ScanScript.instruments(r["ast"]))
	conductor.start(initial)
	return [conductor, sink]

# Windows from where the conductor is up to `to`.
func run(conductor: ConductorScript, to: float, step: float = STEP) -> void:
	while conductor.get_scheduled_to() < to - 1.0e-9:
		var from := conductor.get_scheduled_to()
		conductor.process_window(from, minf(to, from + step))

# [[note, first onset, last onset]] in cycles, one entry per run of the same note: "what played
# when", with every part on quarter bars.
func parts(sink: SinkScript, types: Array = ["note"]) -> Array:
	var out: Array = []
	for e: Dictionary in sink.events:
		if not e["type"] in types or e["track"].begins_with("a#"):
			continue
		var at: float = e["on_frame"] / float(FRAMES)
		var note := int(e["note"])
		if note == 62:
			continue   # the layer plays along with 61
		if not out.is_empty() and out.back()[0] == note and at - out.back()[2] <= 0.25 + 1.0e-6:
			out.back()[2] = at
		else:
			out.append([note, at, at])
	return out

func log_of(conductor: ConductorScript, type: String) -> Array:
	return conductor.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == type)

func said(conductor: ConductorScript) -> Array:
	return log_of(conductor, "section").map(func(e: Dictionary) -> Array: return [e["state"], e["section"], e["cycle"]])

func codes(source: String) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	var diags: Array = r["diagnostics"]
	if r["ok"]:
		diags = ValidatorScript.validate(r["ast"], catalog.validator_catalog())
	return diags.map(func(d: Dictionary) -> String: return "%s %d" % [d["code"], d["line"]])

func messages(source: String) -> String:
	var r: Dictionary = ParserScript.parse(source)
	var diags: Array = r["diagnostics"]
	if r["ok"]:
		diags = ValidatorScript.validate(r["ast"], catalog.validator_catalog())
	return " | ".join(diags.map(func(d: Dictionary) -> String: return d["message"]))

# --- the language ---------------------------------------------------------------------------

func test_language() -> void:
	var good := "param p = 0\nstate a:\n  intro 2: // c\n    s(\"snare*8\")\n\n// c\n    s(\"hat*8\")\n      .gain(0.4)\n  s(\"kick*4\")\n  outro 1 :\n    s(\"snare\")\n  layer x when p > 0:\n    s(\"hat\")\n  s(\"bass\")\nstate b:\n  outro 1:\n    s(\"pad\")\ntransition a -> b on bar fade 1 sync skip outro fill s(\"snare\")\ntransition b -> a skip outro // c\nstate c:\n  s(\"pad\")\n"
	var r: Dictionary = ParserScript.parse(good)
	check("sections and skip outro parse", r["ok"] and codes(good).is_empty(), str(r["diagnostics"]) + str(codes(good)))
	check("the grammar accepts them", gbnf.accepts(good), str(gbnf.error_position()))
	var state: Dictionary = r["ast"]["items"][1]
	check("lines, layers and sections are kept apart", state["layers"].size() == 2 and state["blocks"].size() == 1
			and state["sections"].size() == 2 and state["sections"][0]["lines"].size() == 2, str(state))
	var compiled: Dictionary = LibScript.compile(r["ast"], 0)
	check("lengths and the clause are compiled", compiled["sections"]["a"]["intro"]["bars"] == 2 and compiled["sections"]["a"]["outro"]["bars"] == 1
			and compiled["sections"]["b"].keys() == ["outro"] and compiled["transitions"][0]["skip_outro"] and compiled["transitions"][1]["skip_outro"], str(compiled["sections"]))
	var groups: Dictionary = ScanScript.instruments(r["ast"])
	check("an intro and an outro play on the players of their state", groups["a"] == PackedStringArray(["bass", "hat", "kick", "snare"])
			and groups["b"] == PackedStringArray(["pad"]) and not groups.has("a#intro"), str(groups))
	var names := "let intro = s(\"kick\")\nlet outro = s(\"hat\")\nlet skip = s(\"snare\")\nstate a:\n  intro\n  intro.fast(2)\n  outro // c\n  skip\n"
	check("intro, outro and skip are still free names", codes(names).is_empty() and gbnf.accepts(names), str(codes(names)))
	var only := "state a:\n  intro 1:\n    s(\"hat\")\nstate b:\n  s(\"kick\")\n"
	check("a state can be an intro alone", codes(only).is_empty() and gbnf.accepts(only), str(codes(only)))
	# The random draws of a state's own lines do not move when it gets a section.
	var plain := "state a:\n  s(\"hat*8\").degrade()\n  layer x when p > 0:\n    s(\"hat*8\").degrade()\nparam p = 1\n"
	var more := plain.replace("  layer x", "  intro 1:\n    s(\"hat*8\").degrade()\n  layer x")
	var sites: Array = []
	for source: String in [plain, more]:
		var made := make(source)
		run(made[0], 4.0)
		var after := 1.0 if source == more else 0.0
		sites.append(made[1].of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] >= after * FRAMES)
				.map(func(e: Dictionary) -> int: return e["on_frame"] - int(after * FRAMES)).filter(func(f: int) -> bool: return f < 3000))
	check("adding an intro changes no random draw of the body", sites[0] == sites[1] and sites[0].size() > 5, str(sites))

func test_errors() -> void:
	var head := "state a:\n  s(\"pad\")\n"
	var other := "state b:\n  s(\"pad\")\n"
	# [source, "CODE line" of each diagnostic, words the message must have]
	var cases := [
		[head + "  intro:\n    s(\"hat\")\n", ["E_SYNTAX 3"], "needs its length in whole bars, as in intro 2:"],
		[head + "  outro :\n    s(\"hat\")\n", ["E_SYNTAX 3"], "needs its length"],
		[head + "  intro 0:\n    s(\"hat\")\n", ["E_RANGE 3"], "1 or more, not 0"],
		[head + "  intro -2:\n    s(\"hat\")\n", ["E_RANGE 3"], "not -2"],
		[head + "  intro 1.5:\n    s(\"hat\")\n", ["E_RANGE 3"], "whole number of bars"],
		[head + "  intro 2 bars:\n    s(\"hat\")\n", ["E_SYNTAX 3"], "a number of bars alone"],
		[head + "  intro 1:\n    s(\"hat\")\n  intro 1:\n    s(\"hat\")\n", ["E_DUPLICATE 5"], "one intro"],
		[head + "  outro 1:\n    s(\"hat\")\n  outro 2:\n    s(\"hat\")\n" + other, ["E_DUPLICATE 5"], "one outro"],
		[head + "  layer x when p > 0:\n    intro 1:\n      s(\"hat\")\n", ["E_SYNTAX 4"], "cannot sit inside"],
		[head + "  intro 1:\n    layer x when p > 0:\n      s(\"hat\")\n", ["E_SYNTAX 4"], "a layer cannot sit inside"],
		[head + "  intro 1:\n    outro 1:\n      s(\"hat\")\n", ["E_SYNTAX 4"], "an outro cannot sit inside"],
		[head + "\n    outro 1:\n      s(\"hat\")\n", ["E_SYNTAX 4"], "indented by two spaces"],
		[head + "  intro 1:\n" + other, ["E_SYNTAX 4"], "at least one line"],
		[head + "  intro 1:\n  s(\"hat\")\n", ["E_SYNTAX 4"], "at least one line"],
		[head + "  intro 1:\n", ["E_SYNTAX 4"], "at least one line"],
		[head + "  intro 1:\n    // c\n    s(\"hat\")\n", ["E_SYNTAX 4"], "a comment goes above the header"],
		[head + "  outro 1:\n  // c\n    s(\"hat\")\n", ["E_SYNTAX 4"], "a comment goes above the header"],
		["intro 1:\n  s(\"hat\")\n" + head, ["E_SYNTAX 1"], "belongs inside a state"],
		[head + "  outro 1:\n    s(\"hat\")\n", ["W_OUTRO_NEVER 3"], "no other state"],
		[head + "  outro 1:\n    s(\"hat\")\n" + other + "transition * -> b skip outro\n", ["W_OUTRO_NEVER 3"], "skips it"],
		[head + "  outro 1:\n    s(\"hat\")\n" + other + "state c:\n  s(\"pad\")\ntransition a -> b skip outro\n", [], ""],
		[head + "  outro 1:\n    s(\"hat\")\n" + other + "transition * -> b skip outro\ntransition a -> b on bar\n", [], ""],
		[head + "  intro 1:\n    s(\"nope\")\n", ["E_UNKNOWN_INSTRUMENT 4"], "nope"],
		[head + "transition a -> a skip\n", ["E_SYNTAX 3"], ""],
		[head + "transition a -> a skip intro\n", ["E_SYNTAX 3"], ""],
		[head + "transition a -> a skip outro sync\n", ["E_SYNTAX 3"], ""],
	]
	var wrong: Array[String] = []
	var grammar: Array[String] = []
	for case: Array in cases:
		var source: String = case[0]
		if codes(source) != case[1] or case[2] != "" and not messages(source).contains(case[2]):
			wrong.append("%s -> %s %s" % [source.c_escape(), codes(source), messages(source)])
		var syntax: bool = not (case[1] as Array).is_empty() and String(case[1][0]).begins_with("E_SYNTAX")
		if gbnf.accepts(source) == syntax:
			grammar.append(source.c_escape())
	check("every mistake is named with its line", wrong.is_empty(), "\n".join(wrong))
	check("the grammar draws the line where the parser does", grammar.is_empty(), "\n".join(grammar))
	var endless := head + "  intro 1000000000000:\n    s(\"hat\")\n"
	check("a length past the limit is named with the line of its section", codes(endless) == ["E_LIMIT_NUMBER 3"], str(codes(endless)))
	var long := "state a:\n  s(\"pad\")\n  intro 1:\n    s(\"hat!2000\")\n"
	check("a section is held to the limits", codes(long) == ["E_LIMIT_REPEAT 4"], str(codes(long)))
	var dense := "state a:\n  s(\"pad\")\n  outro 1:\n    s(\"hat*600\")\n" + other
	check("a dense outro is refused", codes(dense) == ["E_LIMIT_DENSITY 4"], str(codes(dense)))
	var cost := CostScript.measure(ParserScript.parse("state a:\n  s(\"hat\")\n  intro 1:\n    s(\"hat*32\")\n")["ast"])
	check("the cost estimate has the sections, each alone", cost["patterns"].has("intro a") and cost["events"] == cost["patterns"]["intro a"]["events"]
			and cost["patterns"]["state a"]["events"] < cost["events"], str(cost["patterns"].keys()))

# --- the conductor --------------------------------------------------------------------------

func test_entry_and_leaving() -> void:
	var made := make()
	var c: ConductorScript = made[0]
	var sink: SinkScript = made[1]
	check("a start state without an intro is in its body", c.get_section() == "body", c.get_section())
	run(c, 0.5)
	c.set_state("fight")
	run(c, 1.0)
	check("waiting for the bar, the outro has not begun", c.get_section() == "body" and c.get_pending_cycle() == 1.0, "%s %f" % [c.get_section(), c.get_pending_cycle()])
	run(c, 1.0 + STEP)
	check("during the outro the state is the old one", c.get_state() == "calm" and c.get_section() == "outro"
			and c.get_pending_state() == "fight" and c.get_pending_cycle() == 2.0, "%s %s %s %f" % [c.get_state(), c.get_section(), c.get_pending_state(), c.get_pending_cycle()])
	run(c, 2.0)
	check("the switch waits for the outro's end", c.get_state() == "calm" and log_of(c, "switch").is_empty())
	run(c, 2.0 + STEP)
	check("then the new state is in its intro", c.get_state() == "fight" and c.get_section() == "intro" and c.get_pending_state() == "", c.get_section())
	run(c, 4.0)
	check("still the intro when the body is next", c.get_section() == "intro")
	run(c, 6.0)
	check("then its body", c.get_section() == "body")
	check("calm, its outro at the bar, the intro, the body from its first bar",
			parts(sink) == [[45, 0.0, 0.75], [46, 1.0, 1.75], [60, 2.0, 3.75], [61, 4.0, 5.75]], str(parts(sink)))
	check("the log says when each part began", said(c) == [["calm", "body", 0.0], ["calm", "outro", 1.0], ["fight", "intro", 2.0], ["fight", "body", 4.0]], str(said(c)))
	check("the switch is where the outro ends", log_of(c, "switch")[0]["cycle"] == 2.0 and log_of(c, "request")[0]["t_sw"] == 1.0)
	check("an outro changes no gain", sink.of_type("gain_ramp").all(func(e: Dictionary) -> bool: return e["gain"] == 1.0), str(sink.of_type("gain_ramp")))

	made = make(CUE, "fight")
	run(made[0], 3.0)
	check("the start state plays its intro", parts(made[1]) == [[60, 0.0, 1.75], [61, 2.0, 2.75]] and said(made[0])[0] == ["fight", "intro", 0.0], str(parts(made[1])))
	# Left during the intro: it stops where the switch is, the body never plays, the outro does.
	made = make(CUE, "fight")
	run(made[0], 0.5)
	made[0].set_state("calm")
	run(made[0], 3.0)
	check("an intro can be left, and the outro still plays", parts(made[1]) == [[60, 0.0, 0.25], [63, 0.5, 1.25], [45, 1.5, 2.75]]
			and said(made[0]) == [["fight", "intro", 0.0], ["fight", "outro", 0.5], ["calm", "body", 1.5]], str(parts(made[1])) + str(said(made[0])))
	# A switch that falls on the intro's last moment: nothing of the body is heard or announced.
	made = make(CUE, "fight")
	run(made[0], 2.0)
	made[0].set_state("calm")
	check("asked at the end of the intro", made[0].get_pending_cycle() == 2.0, str(made[0].get_pending_cycle()))
	run(made[0], 4.0)
	check("the outro takes the place of the body", parts(made[1]) == [[60, 0.0, 1.75], [63, 2.0, 2.75], [45, 3.0, 3.75]]
			and said(made[0])[1] == ["fight", "outro", 2.0], str(parts(made[1])) + str(said(made[0])))
	# Every entry plays the intro again.
	made = make(CUE, "fight")
	c = made[0]
	run(c, 0.5)
	c.set_state("quiet")
	run(c, 1.0)
	c.set_state("calm")
	run(c, 2.25)
	c.set_state("fight")
	run(c, 7.0)
	check("entering again plays the intro again", parts(made[1]).filter(func(p: Array) -> bool: return p[0] == 60).size() == 2
			and parts(made[1]).any(func(p: Array) -> bool: return p[0] == 60 and p[2] - p[1] == 1.75), str(parts(made[1])))
	check("skip outro goes straight", not parts(made[1]).any(func(p: Array) -> bool: return p[0] == 63), str(parts(made[1])))

func test_changes_of_mind() -> void:
	# A request that is taken back before the outro begins leaves no trace.
	var made := make()
	var c: ConductorScript = made[0]
	run(c, 0.25)
	c.set_state("fight")
	run(c, 0.5)
	c.set_state("calm")
	run(c, 2.0)
	check("taken back before the outro", parts(made[1]) == [[45, 0.0, 1.75]] and c.get_pending_state() == "", str(parts(made[1])))
	# During the outro: back to the state being left. The outro is finished, the state entered anew.
	made = make()
	c = made[0]
	c.set_state("fight")
	run(c, 0.5)
	check("outro at bar 0", c.get_section() == "outro")
	check("back is accepted", c.set_state("calm") and c.get_pending_state() == "calm" and c.get_pending_cycle() == 1.0, "%s %f" % [c.get_pending_state(), c.get_pending_cycle()])
	run(c, 2.0)
	check("the outro is finished and the state entered anew", parts(made[1]) == [[46, 0.0, 0.75], [45, 1.0, 1.75]]
			and c.get_state() == "calm" and c.get_section() == "body", str(parts(made[1])))
	check("no gain moves for a state that comes back to itself", made[1].of_type("gain_ramp").all(func(e: Dictionary) -> bool: return e["gain"] == 1.0))
	# During the outro: on to a third one. It comes in where the outro ends, whatever its quant.
	made = make()
	c = made[0]
	c.set_state("fight")
	run(c, 0.25)
	c.set_state("quiet")
	check("the end of the outro stays", c.get_pending_cycle() == 1.0 and c.get_pending_state() == "quiet", str(c.get_pending_cycle()))
	run(c, 2.0)
	check("on to a third state", parts(made[1]) == [[46, 0.0, 0.75], [30, 1.0, 1.75]], str(parts(made[1])))
	# Asking every frame for what is wanted changes nothing and delays nothing.
	made = make()
	c = made[0]
	var log_size := 0
	while c.get_scheduled_to() < 4.0:
		c.set_state("fight")
		if c.get_section() == "outro" and log_size == 0:
			log_size = log_of(c, "request").size()
		c.process_window(c.get_scheduled_to(), c.get_scheduled_to() + STEP)
	check("a state asked for on every frame arrives on time", parts(made[1]) == [[46, 0.0, 0.75], [60, 1.0, 2.75], [61, 3.0, 3.75]]
			and log_of(c, "request").size() == log_size and log_size > 0, "%s %d %d" % [parts(made[1]), log_of(c, "request").size(), log_size])
	# A request in the last window of an outro still counts; after it, it is a new departure.
	made = make()
	c = made[0]
	c.set_state("fight")
	run(c, 1.0)
	c.set_state("quiet")
	run(c, 1.0 + STEP)
	check("until the outro's end is scheduled, the destination can change", c.get_state() == "quiet", c.get_state())
	made = make()
	c = made[0]
	c.set_state("fight")
	run(c, 1.0 + STEP)
	c.set_state("calm")
	run(c, 4.0)
	check("after it, the new state is left like any other", parts(made[1]) == [[46, 0.0, 0.75], [60, 1.0, 1.0], [63, 1.25, 2.0], [45, 2.25, 3.75]], str(parts(made[1])))
	# A stinger plays over a section and changes nothing.
	var with_sting := CUE + "stinger hit on beat: note(\"90\").s(\"lead\")\n"
	made = make(with_sting)
	c = made[0]
	c.set_state("fight")
	run(c, 0.3)
	c.stinger("hit")
	run(c, 2.0)
	check("a stinger during an outro", made[1].of_type("note").any(func(e: Dictionary) -> bool: return e["note"] == 90.0 and e["on_frame"] == 500)
			and c.get_state() == "fight" and log_of(c, "switch")[0]["cycle"] == 1.0, str(parts(made[1])))

const RULES := """tempo 240
state a:
  intro 1:
    note("40*4").s("bass")
  note("41*4").s("bass")
state b:
  intro 1:
    note("50*4").s("bass")
  note("51*4").s("bass")
  outro 2:
    note("52*4").s("bass")
state c:
  s("~")
transition a -> b on beat sync
transition b -> a on now sync
transition a -> c on now fade 2
transition c -> a on bar fade 1
transition b -> b on bar fade 3 fill note("70*4").s("lead")
transition b -> c on now fade 1 fill note("71*4").s("lead")
"""

func test_rules_between_states() -> void:
	# sync: no intro, and the count of the state that is replaced.
	var made := make(RULES)
	var c: ConductorScript = made[0]
	run(c, 1.5)
	c.set_state("b")
	run(c, 3.0)
	check("a synced entry skips the intro", parts(made[1]) == [[40, 0.0, 0.75], [41, 1.0, 1.25], [51, 1.5, 2.75]] and c.get_section() == "body", str(parts(made[1])))
	# The count of a body begins after its intro: entered synced half a bar into its sixth, the
	# third note of three is not the second.
	var threes := RULES.replace("note(\"51*4\")", "note(\"<51 53 54>*4\")")
	made = make(threes)
	c = made[0]
	run(c, 2.5)
	c.set_state("b")
	run(c, 3.0)
	var at_entry: Array = made[1].of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] == 2500)
	check("the count is that of the body, not of its intro", at_entry.size() == 1 and at_entry[0]["note"] == 51.0, str(at_entry))
	# Left during the intro: the count is where the intro began, never a bar that has not come.
	made = make(threes)
	c = made[0]
	run(c, 0.5)
	c.set_state("b")
	run(c, 1.0)
	at_entry = made[1].of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] == 500)
	check("synced from a state in its intro, the count is where that began", at_entry.size() == 1 and at_entry[0]["note"] == 54.0, str(at_entry))

	# The fade is at the switch, so after the outro: nothing of the old state's gain moves before.
	made = make(RULES, "b")
	c = made[0]
	var sink: SinkScript = made[1]
	run(c, 1.25)
	c.set_state("c")
	run(c, 6.0)
	var down: Array = sink.of_type("gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "b" and e["gain"] < 1.0)
	var switch: Dictionary = log_of(c, "switch")[0]
	check("a fade on the transition is after the outro", switch["cycle"] == 3.25 and down[0]["frame"] == 3250
			and down.back()["frame"] + down.back()["ramp_frames"] == 4250 and down.back()["gain"] == 0.0, "%s %s" % [switch, down])
	check("the outro plays in full, and no further", parts(sink).filter(func(p: Array) -> bool: return p[0] == 52) == [[52, 1.25, 3.0]], str(parts(sink)))
	check("the fill comes with the new state", parts(sink).filter(func(p: Array) -> bool: return p[0] == 71) == [[71, 3.25, 4.0]], str(parts(sink)))

	# Back into the same state: its own rule for the fill, and no crossfade with itself.
	made = make(RULES, "b")
	c = made[0]
	sink = made[1]
	run(c, 1.5)
	c.set_state("c")
	run(c, 2.0)
	c.set_state("b")
	run(c, 6.0)
	var frames_of := func(note: float) -> Array:
		return sink.of_type("note").filter(func(e: Dictionary) -> bool: return e["note"] == note).map(func(e: Dictionary) -> int: return e["on_frame"])
	check("a rule from a state to itself applies when it comes back", frames_of.call(70.0) == range(3500, 6000, 250)
			and frames_of.call(50.0) == range(0, 1000, 250) + range(3500, 4500, 250), "%s %s" % [frames_of.call(70.0), frames_of.call(50.0)])
	check("and does not fade it against itself", sink.of_type("gain_ramp").all(func(e: Dictionary) -> bool: return e["gain"] == 1.0), str(sink.of_type("gain_ramp")))

	# A state without an outro that is left with a fade goes on playing, its intro and then its body.
	made = make(RULES)
	c = made[0]
	sink = made[1]
	c.set_state("c")
	run(c, 4.0)
	check("an intro fading out goes on into its body", parts(sink) == [[40, 0.0, 0.75], [41, 1.0, 1.75]], str(parts(sink)))
	check("but the body of a state that was left is not announced", said(c) == [["a", "intro", 0.0], ["c", "body", 0.0]], str(said(c)))

func test_layers() -> void:
	# The layer begins with the body, as the param stands then: no fade of its own, whatever the
	# intro's param did.
	var source := CUE.replace("margin 0:", "margin 0 fade 4:")
	for wanted: float in [0.0, 1.0]:
		var made := make(source.replace("param p 0..1 = 1", "param p 0..1 = %d" % int(1.0 - wanted)), "fight")
		var c: ConductorScript = made[0]
		var sink: SinkScript = made[1]
		run(c, 1.0)
		c.set_param("p", wanted)
		run(c, 3.0)
		var layer: Array = sink.of_type("layer_gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "fight#l" and e["frame"] >= 1000)
		var played: Array = sink.events.filter(func(e: Dictionary) -> bool: return e["type"] in ["note", "muted_note"] and e["track"] == "fight#l/lead")
		check("a change during the intro is complete at the body's first bar (%d)" % wanted, not layer.is_empty()
				and layer.back()["gain"] == wanted and layer.back()["frame"] + layer.back()["ramp_frames"] <= 2000
				and played[0]["on_frame"] == 2000 and played.all(func(e: Dictionary) -> bool: return (e["type"] == "note") == (wanted == 1.0)),
				"%s %s" % [layer, played.slice(0, 3)])
	# Changed in the last window before the body: the gain is set where the body begins.
	var made := make(source.replace("= 1", "= 0"), "fight")
	var c: ConductorScript = made[0]
	var sink: SinkScript = made[1]
	run(c, 2.0 - 0.125, 0.125)
	c.set_param("p", 1.0)
	run(c, 2.0, 0.125)
	check("a gain for the body is not sent ahead of its window", sink.of_type("layer_gain_ramp").all(
			func(e: Dictionary) -> bool: return e["frame"] < 2000), str(sink.of_type("layer_gain_ramp")))
	run(c, 3.0, 0.125)
	var at_body: Array = sink.of_type("layer_gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "fight#l" and e["gain"] == 1.0)
	check("and in the last window before it", not at_body.is_empty() and at_body.all(func(e: Dictionary) -> bool: return e["frame"] + e["ramp_frames"] <= 2000 + 256),
			str(at_body))

func test_long_windows() -> void:
	# The same requests with windows of a 16th of a bar and of several bars, the long ones holding
	# an outro, the switch at its end and the body after the intro: the same notes.
	var runs: Array = []
	var logs: Array = []
	for long: bool in [false, true]:
		var made := make()
		var c: ConductorScript = made[0]
		run(c, 0.5)
		c.set_state("fight")
		run(c, 8.0, 7.5 if long else STEP)
		c.set_state("calm")
		run(c, 16.0, 8.0 if long else STEP)
		runs.append(made[1].of_type("note"))
		logs.append(said(c))
	check("a window as long as a stall gives the same notes", runs[0] == runs[1] and runs[0].size() > 40, "%d %d" % [runs[0].size(), runs[1].size()])
	check("and the same parts, in order", logs[0] == logs[1] and logs[0].size() == 6, "%s\n%s" % logs)
	# start() again forgets an outro that had begun.
	var made := make()
	var c: ConductorScript = made[0]
	c.set_state("fight")
	run(c, 0.5)
	c.start()
	run(c, 2.0)
	check("a restart during an outro starts clean", c.get_state() == "calm" and c.get_section() == "body" and c.get_pending_state() == ""
			and log_of(c, "switch").is_empty(), "%s %s" % [c.get_state(), c.get_section()])

# --- positions on a boundary -----------------------------------------------------------------

# A position worked out in one way can differ in the last bit from the same one worked out another
# way (in 3/4, 2/3 + 1 is not 5/3): never in 4/4. Every part here has one note on each beat, so
# that notes fall on the boundaries.
const METERS := [3, 6, 7]
# A bar some hours in. A bar added to a position is rounded anew where the sum passes a power of
# two, here 8192.
const LATE := 8191

func odd(beats: int, intro: int = 1, rule: String = "on beat") -> String:
	return """tempo 240 %d/4
param p 0..1 = 1
state calm:
  note("45*%d").s("bass")
state fight:
  intro %d:
    note("60*%d").s("lead")
  note("61*%d").s("lead")
  layer l when p > 0.5 margin 0:
    note("62*%d").s("lead")
  outro 1:
    note("63*%d").s("lead")
state rest:
  s("~")
transition calm -> fight %s
transition fight -> calm %s
stinger hit on 2 beats len 1: note("99*%d").s("lead")
""" % [beats, beats, intro, beats, beats, beats, beats, rule, rule, beats]

# "frame type track note" of every note, in order of time.
func notes_of(sink: SinkScript) -> Array:
	var out: Array = sink.events.filter(func(e: Dictionary) -> bool: return e["type"] in ["note", "muted_note"]).map(
			func(e: Dictionary) -> String: return "%09d %s %s %d" % [e["on_frame"], e["type"], e["track"], int(e["note"])])
	out.sort()
	return out

func doubled(sink: SinkScript) -> Array:
	var notes := notes_of(sink)
	var out: Array = []
	for i: int in range(1, notes.size()):
		if notes[i] == notes[i - 1]:
			out.append(notes[i])
	return out

# A conductor in "calm" at bar `from_bar`: hours of play go by in a silent state, at little cost.
func in_calm(source: String, from_bar: int) -> Array:
	var made := make(source, "rest" if from_bar > 0 else "calm")
	var c: ConductorScript = made[0]
	if from_bar > 0:
		while c.get_scheduled_to() < from_bar - 0.5:
			c.process_window(c.get_scheduled_to(), minf(from_bar - 0.5, c.get_scheduled_to() + 100.0))
		c.set_state("calm")
		c.process_window(c.get_scheduled_to(), from_bar)
	return made

# Enters "fight" on a beat and asks to leave in the last beat of its intro. What is wrong then, or "".
func leave_at_intro_end(beats: int, intro: int, beat: int, from_bar: int = 0) -> String:
	var made := in_calm(odd(beats, intro), from_bar)
	var c: ConductorScript = made[0]
	var entry := float(from_bar * beats + beat) / beats
	run(c, maxf(from_bar, entry - 0.5 / beats))
	c.set_state("fight")
	run(c, entry + intro - 0.5 / beats)
	c.set_state("calm")
	run(c, entry + intro + 2.5)
	var parts_said: Array = said(c).map(func(s: Array) -> String: return s[0] + " " + s[1])
	var body: Array = notes_of(made[1]).filter(func(n: String) -> bool: return n.ends_with(" 61") or n.ends_with(" 62"))
	if parts_said.has("fight body") or not body.is_empty() or not doubled(made[1]).is_empty():
		return "%d/4 intro %d, entered on beat %d from bar %d: %s, body %s, twice %s" % [beats, intro, beat, from_bar, parts_said, body.slice(0, 2), doubled(made[1]).slice(0, 2)]
	return ""

func switch_waits(beats: int, steps: int) -> Array:
	var rule := "on beat" if steps == 1 else "on %d beats" % steps
	var out: Array = []
	for index: int in range(1, 6 * beats + 1):
		for nudge: float in [0.0, 2.3e-16]:
			var made := make(odd(beats, 1, rule))
			var c: ConductorScript = made[0]
			var at := index * steps       # in beats
			run(c, (at - 0.5) / beats)
			c.set_state("fight")
			var edge := float(at) / beats
			c.process_window(c.get_scheduled_to(), edge * (1.0 + nudge))
			if c.get_state() != "calm" or c.get_pending_cycle() != edge:
				out.append("switch on beat %d: %s, at %s" % [at, c.get_state(), String.num(c.get_pending_cycle(), 15)])
				continue
			# The intro is a bar; leaving in the body, the outro ends a bar after its own boundary.
			var leave := (floori((at + beats + 1) / float(steps)) + 1) * steps
			run(c, (leave - 0.5) / beats)
			c.set_state("calm")
			edge = float(leave + beats) / beats
			c.process_window(c.get_scheduled_to(), edge * (1.0 + nudge))
			if c.get_section() != "outro" or c.get_pending_cycle() != edge:
				out.append("outro from beat %d: %s %s, ends %s" % [leave, c.get_state(), c.get_section(), String.num(c.get_pending_cycle(), 15)])
	return out

# Requests in the middle of beats, so that runs with other windows make them at the same places.
# `edges` are the beats that end a window besides; `nudge` moves each of those by that part of itself.
func played(source: String, beats: int, nudge: float, from_bar: int) -> Array:
	var made := in_calm(source, from_bar)
	var c: ConductorScript = made[0]
	var asked := {1: "fight", 2: "hit", 4 * beats + 1: "calm", 9 * beats + 1: "fight", 10 * beats + 1: "hit", 12 * beats + 2: "calm", 13 * beats + 1: "fight"}
	var done := float(from_bar)
	for half: int in range(1, 2 * 16 * beats + 1):
		var to := float(from_bar * beats * 2 + half) / (2 * beats)
		if half % 2 == 0:
			to *= 1.0 + nudge
		c.process_window(done, to)
		done = to
		@warning_ignore("integer_division")
		var what: String = asked.get(half / 2, "") if half % 2 == 1 else ""
		if what == "hit":
			c.stinger("hit")
		elif what != "":
			c.set_state(what)
	return [notes_of(made[1]), said(c).map(func(s: Array) -> String: return "%s %s %.6f" % s), doubled(made[1])]

func test_odd_meters() -> void:
	for beats: int in METERS:
		var wrong: Array[String] = []
		for intro: int in [1, 2]:
			for beat: int in range(1, 8 * beats + 1):
				var failure := leave_at_intro_end(beats, intro, beat)
				if failure != "":
					wrong.append(failure)
		check("%d/4: left at the end of its intro, a state has no body" % beats, wrong.is_empty(), "%d: %s" % [wrong.size(), "\n".join(wrong.slice(0, 3))])
		wrong = []
		for beat: int in range(1, 3 * beats + 1):
			var failure := leave_at_intro_end(beats, 1, beat, LATE)
			if failure != "":
				wrong.append(failure)
		check("%d/4: the same after hours of play" % beats, wrong.is_empty(), "%d: %s" % [wrong.size(), "\n".join(wrong.slice(0, 3))])
		# A window that ends where the switch or the outro's end is does not hold it: until the next
		# one, a request can still change where the music goes.
		for steps: int in [1, 2, 3]:
			var early := switch_waits(beats, steps)
			check("%d/4 on %d beats: the switch and the outro's end wait for their boundary" % [beats, steps], early.is_empty(),
					"%d: %s" % [early.size(), "\n".join(early.slice(0, 3))])
		# Windows that end on a beat, and a hair to either side of it: the switch, the end of the
		# outro, the intro's end, a layer's first note and a stinger all fall on such edges.
		for rule: String in ["on beat", "on 2 beats", "on bar"]:
			var source := odd(beats, 1, rule)
			for from_bar: int in [0, LATE]:
				var exact := played(source, beats, 0.0, from_bar)
				var differ: Array[String] = []
				for nudge: float in [2.3e-16, -2.3e-16]:
					var other := played(source, beats, nudge, from_bar)
					for i: int in 3:
						if other[i] != exact[i]:
							differ.append("nudged %s, %d against %d: only there %s, only exact %s" % [String.num_scientific(nudge), other[i].size(), exact[i].size(),
									other[i].filter(func(x: String) -> bool: return not x in exact[i]).slice(0, 3),
									exact[i].filter(func(x: String) -> bool: return not x in other[i]).slice(0, 3)])
				check("%d/4 %s from bar %d: a window that ends on a boundary changes nothing" % [beats, rule, from_bar],
						differ.is_empty() and exact[2].is_empty() and exact[1].size() > 6, "%s %s" % ["\n".join(differ.slice(0, 3)), exact[2].slice(0, 3)])
		# "on now" from a place between beats: the intro's end is between beats too.
		var made := make(odd(beats, 1, "on now"))
		var c: ConductorScript = made[0]
		run(c, 0.1)
		c.set_state("fight")
		var body := c.get_scheduled_to() + 1.0
		var past := body * (1.0 + 2.3e-16)
		c.process_window(c.get_scheduled_to(), past)
		c.process_window(past, 2.0)
		check("%d/4 on now: a window edge a hair past the intro's end plays no note twice" % beats, past > body and doubled(made[1]).is_empty(),
				str(doubled(made[1])))
		# The render's sections.
		var song := odd(beats)
		var bad: Array = []
		for beat: int in range(1, 4 * beats + 1):
			var entry := float(beat) / beats
			var out: Dictionary = RendererScript.render(song, {"duration_cycles": entry + 3.0, "sample_rate": 8000, "tail_sec": 0.0,
					"events": [{"at": entry - 0.5 / beats, "set_state": "fight"}, {"at": entry + 1.0 - 0.5 / beats, "set_state": "calm"}]}, catalog)
			var names: Array = out["sections"].map(func(x: Dictionary) -> String: return x["state"] + " " + x["part"])
			if names != ["calm body", "fight intro", "fight outro", "calm body"] or out["sections"].any(func(x: Dictionary) -> bool: return x["end_frame"] <= x["start_frame"]):
				bad.append("beat %d: %s" % [beat, names])
		check("%d/4: the render has no part of no length" % beats, bad.is_empty(), str(bad.slice(0, 3)))

# --- a layer's fade and the body ---------------------------------------------------------------

# `steps` are [cycle, state name or new value of p]. At `body`, where the last entry's lines
# begin, the layer has to be at `wanted` and stay there.
func layer_at_body(what: String, source: String, steps: Array, body: float, wanted: float) -> void:
	var made := make(source)
	var c: ConductorScript = made[0]
	var sink: SinkScript = made[1]
	for step: Array in steps:
		run(c, step[0])
		if step[1] is String:
			c.set_state(step[1])
		else:
			c.set_param("p", step[1])
	run(c, body + 2.0)
	var from := c2f(body)
	var ramps: Array = sink.of_type("layer_gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "fight#l")
	var before: Array = ramps.filter(func(e: Dictionary) -> bool: return e["frame"] < from + 256)
	var after: Array = ramps.filter(func(e: Dictionary) -> bool: return e["frame"] >= from + 256)
	var body_notes: Array = sink.events.filter(func(e: Dictionary) -> bool:
		return e["type"] in ["note", "muted_note"] and e["track"] == "fight#l/lead" and e["on_frame"] >= from)
	check(what, c.get_state() == "fight" and not before.is_empty() and before.back()["gain"] == wanted
			and before.back()["frame"] + before.back()["ramp_frames"] <= from + 256
			and after.all(func(e: Dictionary) -> bool: return e["gain"] == wanted) and body_notes.size() >= 4
			and body_notes.all(func(e: Dictionary) -> bool: return (e["type"] == "note") == (wanted == 1.0)),
			"%s %s %s %s" % [c.get_state(), before.slice(-2), after.slice(0, 2), body_notes.slice(0, 2)])

const FADES := """tempo 240
param p 0..1 = 1
state calm:
  note("45*4").s("bass")
state fight:
  intro 1:
    note("60*4").s("lead")
  note("61*4").s("lead")
  layer l when p > 0.5 margin 0 fade 4:
    note("62*4").s("lead")
  outro 1:
    note("63*4").s("lead")
transition calm -> fight on bar
transition fight -> calm on bar
"""

func test_layer_fades_end_before_the_body() -> void:
	var bare := FADES.replace("  intro 1:\n    note(\"60*4\").s(\"lead\")\n", "")
	# Back during the outro: entered anew at bar 5. The fade that began in the outro does not go on.
	for wanted: float in [0.0, 1.0]:
		var start := 1.0 - wanted
		var steps := [[0.0, start], [0.125, "fight"], [3.5, "calm"], [4.0, wanted], [4.5, "fight"]]
		layer_at_body("a fade from the outro ends with the intro of a state entered anew (%d)" % wanted, FADES, steps, 6.0, wanted)
		steps = [[0.0, start], [0.125, "fight"], [1.5, "calm"], [2.0, wanted], [2.5, "fight"]]
		layer_at_body("and at once in one without an intro (%d)" % wanted, bare, steps, 3.0, wanted)
		# Left without its outro, fading, and asked back before the fade is over.
		var turned := FADES.replace("fight -> calm on bar", "fight -> calm on bar fade 4 skip outro")
		steps = [[0.0, start], [0.125, "fight"], [2.5, wanted], [2.75, "calm"], [3.5, "fight"]]
		layer_at_body("a crossfade turned around: the layer's fade ends in the intro (%d)" % wanted, turned, steps, 5.0, wanted)
	# A stall holds the whole intro and the start of the body.
	var made := make(FADES.replace("= 1", "= 0"))
	var c: ConductorScript = made[0]
	c.set_state("fight")
	run(c, 2.5)
	c.set_state("calm")
	run(c, 3.5)
	c.set_param("p", 1.0)
	c.set_state("fight")
	c.process_window(c.get_scheduled_to(), 8.0)
	var notes: Array = made[1].of_type("muted_note").filter(func(e: Dictionary) -> bool: return e["track"] == "fight#l/lead" and e["on_frame"] >= 5000)
	var last: Dictionary = made[1].of_type("layer_gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "fight#l").back()
	check("the same in one long window", notes.is_empty() and last["gain"] == 1.0 and last["frame"] + last["ramp_frames"] <= 5000, "%s %s" % [notes.slice(0, 2), last])
	# The layer of a state to come is left to its own fade until the window of the entry, which is
	# where the outro ends, not where it begins.
	var waiting := """tempo 240
param p 0..1 = 1
state b:
  note("50*4").s("bass")
  layer l when p > 0.5 margin 0 fade 8:
    note("52*4").s("lead")
state a:
  note("40*4").s("bass")
  outro 2:
    note("43*4").s("bass")
"""
	made = make(waiting)
	c = made[0]
	run(c, 0.5)
	c.set_param("p", 0.0)
	c.set_state("a")
	run(c, 1.5)
	c.set_state("b")
	run(c, 3.5)
	var ramp: Dictionary = made[1].of_type("layer_gain_ramp").filter(func(e: Dictionary) -> bool: return e["group"] == "b#l").back()
	check("a layer waiting for an outro to end goes on fading", ramp["frame"] >= 3400 and ramp["gain"] > 0.5, str(ramp))

# Two things that only show where a state is left during its intro.
func test_leaving_an_intro_late() -> void:
	var source := """tempo 240
state fight:
  intro 1:
    note("60*4").s("lead")
  note("61*4").s("lead")
  outro 2:
    note("63*4").s("lead")
state next:
  note("<51 53 54>*4").s("bass")
transition fight -> next on beat sync
"""
	# The outro runs past where the body would have begun: the count is still the intro's start.
	var made := make(source)
	var c: ConductorScript = made[0]
	run(c, 0.5)
	c.set_state("next")
	run(c, 3.0)
	var at_entry: Array = made[1].of_type("note").filter(func(e: Dictionary) -> bool: return e["on_frame"] == 2500)
	check("synced after an outro longer than the rest of the intro", at_entry.size() == 1 and at_entry[0]["note"] == 53.0, str(at_entry))
	# An outro that starts later does not draw out an intro that is over, also in one long window.
	made = make(source.replace("on beat sync", "on 4 bars"))
	c = made[0]
	run(c, 0.25)
	c.set_state("next")
	c.process_window(c.get_scheduled_to(), 7.0)
	var intro: Array = parts(made[1]).filter(func(x: Array) -> bool: return x[0] == 60)
	check("an intro that is over stays over", intro == [[60, 0.0, 0.75]], str(parts(made[1])))

# --- sound, render, report ------------------------------------------------------------------

const SONG := """tempo 240
state a:
  s("~")
  outro 1:
    note("57*4").s("lead").legato(0.5)
state b:
  intro 1:
    s("snare*8")
  s("~")
transition a -> b on bar
"""

func peak(frames: PackedVector2Array, from: float, to: float) -> float:
	var out := 0.0
	for i: int in range(roundi(from * SR), mini(frames.size(), roundi(to * SR))):
		out = maxf(out, absf(frames[i].x))
	return out

func test_sound() -> void:
	var out: Dictionary = RendererScript.render(SONG, {"duration_cycles": 4.0, "sample_rate": SR, "tail_sec": 0.0,
			"events": [{"at": 0.5, "set_state": "b"}]}, catalog)
	assert(out["ok"], str(out["diagnostics"]))
	var frames: PackedVector2Array = out["frames"]
	check("silence, the outro, then the intro", peak(frames, 0.0, 1.0) == 0.0 and peak(frames, 1.05, 1.95) > 0.02 and peak(frames, 2.0, 2.9) > 0.02,
			"%f %f %f" % [peak(frames, 0.0, 1.0), peak(frames, 1.05, 1.95), peak(frames, 2.0, 2.9)])
	check("and the body after it", peak(frames, 3.7, 4.0) < 0.002, str(peak(frames, 3.7, 4.0)))

func test_render_and_report() -> void:
	var out: Dictionary = RendererScript.render(SONG, {"duration_cycles": 4.0, "sample_rate": SR, "tail_sec": 0.0,
			"events": [{"at": 0.5, "set_state": "b"}]}, catalog)
	var spans: Array = out["sections"].map(func(s: Dictionary) -> Array: return [s["state"], s.get("part", ""), s["start_cycle"], s["end_cycle"]])
	check("the render's sections are divided at intros and outros", spans == [["a", "body", 0.0, 1.0], ["a", "outro", 1.0, 2.0], ["b", "intro", 2.0, 3.0], ["b", "body", 3.0, 4.0]], str(spans))
	var report: Dictionary = ReportScript.build(out, {}, "")
	var summary := "\n".join(PackedStringArray(report["summary"]))
	check("and the report names them", report["sections"][1]["part"] == "outro" and summary.contains("section a (outro): ")
			and summary.contains("transition a -> b: requested at cycle 0.50, switch at cycle 2.00"), summary)
	var plain: Dictionary = RendererScript.render("state a:\n  s(\"hat\")\n", {"duration_cycles": 1.0, "sample_rate": SR}, catalog)
	check("a cue without sections has them as before", plain["sections"].size() == 1 and not plain["sections"][0].has("part")
			and plain["log"].is_empty(), str(plain["sections"]) + str(plain["log"]))

# --- the editor, then CuePlayer on a clock in hand (both need the tree) ---------------------

class Editor extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.check_editor(self)
		test.check_player(self)
		test.check_player_in_odd_meters(self)
		test.finish()

func check_editor(at: Node) -> void:
	var highlighter := HighlighterScript.new()
	var kinds := func(line: String) -> Array:
		return highlighter.scan(line).map(func(span: Array) -> String: return span[1]).filter(func(kind: String) -> bool: return kind == "keyword")
	check("headers and the clause are highlighted", kinds.call("  intro 2:").size() == 1 and kinds.call("  outro 1:").size() == 1
			and kinds.call("transition a -> b skip outro").size() == 3 and kinds.call("  intro.fast(2)").is_empty()
			and kinds.call("  outro").is_empty(), str(kinds.call("transition a -> b skip outro")))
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
	var head := "state a:\n  intro 2:\n"
	check("completion in a section and a layer", "s(\"\")" in offered.call(head + "    s¦") and "kick" in offered.call(head + "    s(\"ki¦")
			and "fast()" in offered.call(head + "    s(\"kick\").fa¦") and "stack()" in offered.call(head + "    s(\"hat\")\n    st¦")
			and "stack()" in offered.call("state a:\n  layer x when p > 0:\n    st¦"), str(offered.call(head + "    s¦")))
	check("completion of the words", "intro " in offered.call("state a:\n  in¦") and "outro " in offered.call("state a:\n  s(\"pad\")\n  ou¦")
			and "skip outro " in offered.call("transition a -> b on bar sk¦") and offered.call("transition a -> b skip ¦") == ["outro "], str(offered.call("transition a -> b skip ¦")))
	code.text = "state a:\n  intro 2:\n    s(\"kick\")\n  outro 1:\n    s(\"hat\")\n  s(\"pad\")\ntransition a -> a skip outro\n"
	check("hover help", completion.help(code, 1, 3).begins_with("intro bars:") and completion.help(code, 3, 3).begins_with("outro bars:")
			and completion.help(code, 6, 19).begins_with("skip outro") and completion.help(code, 6, 25).begins_with("skip outro"), completion.help(code, 6, 19))
	check("a state's help tells its sections and counts its lines alone", completion.help(code, 0, 6).contains(", 1 layer. Has an intro of 2 bars and an outro of 1")
			, completion.help(code, 0, 6))
	code.free()

# --- CuePlayer ------------------------------------------------------------------------------

var clock := 0

func check_player(at: Node) -> void:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	var diagnostics: Array = cp.load_source(CUE)
	check("the player loads the cue", cp.is_loaded(), str(diagnostics))
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	var got: Array = []
	cp.state_changed.connect(func(from: String, to: String) -> void: got.append(["state", from, to, cp.get_heard_cycle()]))
	cp.section_changed.connect(func(state: String, section: String) -> void: got.append(["section", state, section, cp.get_heard_cycle()]))
	cp.bar.connect(func(_i: int) -> void: got.append(["bar", cp.get_heard_cycle()]))
	check("no section while stopped", cp.get_section() == "")
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	var run_to := func(cycle: float) -> void:
		var target: int = cp.transport.cycle_to_absolute_frame(cycle)
		while clock < target:
			clock = mini(target, clock + 512)
			cp._process(0.0)
	run_to.call(0.3)
	cp.set_state("fight")
	var preview: Dictionary = cp.get_upcoming_notes("bass", 4.0)
	check("notes ahead stop where the outro begins", preview["until_cycle"] == 1.0 and preview["notes"].all(func(n: Dictionary) -> bool: return n["note"] == 45), str(preview))
	run_to.call(1.2)
	preview = cp.get_upcoming_notes("bass", 4.0)
	check("during the outro, they are the outro's up to the new state", preview["until_cycle"] == 2.0 and not preview["notes"].is_empty()
			and preview["notes"].all(func(n: Dictionary) -> bool: return n["note"] == 46) and cp.get_section() == "outro" and cp.get_state() == "calm", str(preview))
	run_to.call(2.2)
	preview = cp.get_upcoming_notes("lead", 3.0)
	var notes: Array = preview["notes"].map(func(n: Dictionary) -> int: return n["note"])
	check("notes ahead run from the intro into the body", notes.has(60) and notes.has(61) and notes.has(62) and notes.find(61) > notes.rfind(60), str(notes))
	run_to.call(4.5)
	var order := got.filter(func(g: Array) -> bool: return g[0] != "bar")
	var wanted := [["section", "calm", "body", 0.0], ["section", "calm", "outro", 1.0], ["state", "calm", "fight", 2.0], ["section", "fight", "intro", 2.0], ["section", "fight", "body", 4.0]]
	var right := order.size() == wanted.size()
	for i: int in mini(order.size(), wanted.size()):
		right = right and order[i].slice(0, 3) == wanted[i].slice(0, 3) and absf(order[i][3] - wanted[i][3]) < 0.02
	check("the game hears of each part when it sounds", right, str(order))
	var at_two := got.filter(func(g: Array) -> bool: return absf(g[g.size() - 1] - 2.0) < 0.02).map(func(g: Array) -> String: return g[0])
	check("at one position: state, section, bar", at_two == ["state", "section", "bar"], str(at_two))
	# Back into the same state during its outro: parts, but no change of state.
	got.clear()
	cp.set_state("calm")
	run_to.call(5.2)
	cp.set("state", "fight")
	run_to.call(9.0)
	check("a state entered anew says its parts and no state change", got.filter(func(g: Array) -> bool: return g[0] == "state").is_empty()
			and got.filter(func(g: Array) -> bool: return g[0] == "section").map(func(g: Array) -> String: return g[2]) == ["outro", "intro", "body"], str(got))
	# A long frame passes over an outro and an intro: every part is still reported, in order.
	got.clear()
	cp.set_state("calm")
	cp._process(0.0)
	cp.set_tempo(480.0)
	clock = cp.transport.cycle_to_absolute_frame(16.0)
	cp._process(0.0)
	cp._process(0.0)
	check("after a long frame none is lost", got.filter(func(g: Array) -> bool: return g[0] != "bar").map(func(g: Array) -> String: return g[2]) == ["outro", "calm", "body"], str(got.filter(func(g: Array) -> bool: return g[0] != "bar")))
	# Stopped during an outro: nothing is left over for the next run.
	cp.set_state("fight")
	run_to.call(cp.get_current_cycle() + 1.2)
	check("in an outro", cp.get_section() == "outro", cp.get_section())
	cp.stop()
	got.clear()
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	run_to.call(2.0)
	check("stop and play again start clean", cp.get_state() == "calm" and cp.get_section() == "body" and cp.get_pending_state() == ""
			and got.filter(func(g: Array) -> bool: return g[0] != "bar").size() == 1, str(got))
	cp.stop()
	cp.free()

# The signals and get_upcoming_notes() where an intro is left at its end.
func check_player_in_odd_meters(at: Node) -> void:
	for beats: int in [3, 7]:
		var wrong: Array[String] = []
		for beat: int in range(1, 4 * beats + 1):
			var cp := PlayerScript.new()
			at.add_child(cp)
			cp.set_process(false)
			assert(cp.load_source(odd(beats)).is_empty())
			cp.transport.frame_source = func() -> int: return clock
			cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
			cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
			var got: Array = []
			cp.section_changed.connect(func(state: String, section: String) -> void: got.append(state + " " + section))
			clock = 0
			cp.play()
			cp._music.latency_sec = 0.0
			var run_to := func(cycle: float) -> void:
				var target: int = cp.transport.cycle_to_absolute_frame(cycle)
				while clock < target:
					clock = mini(target, clock + 512)
					cp._process(0.0)
			var entry := float(beat) / beats
			run_to.call(maxf(0.0, entry - 0.7 / beats))
			cp.set_state("fight")
			run_to.call(entry + 1.0 - 0.7 / beats)
			cp.set_state("calm")
			var preview: Dictionary = cp.get_upcoming_notes("lead", 4.0)
			var late: Array = preview["notes"].filter(func(n: Dictionary) -> bool: return n["cycle"] > preview["until_cycle"] - 1.0e-6 or n["note"] != 60)
			run_to.call(entry + 2.5)
			if got != ["calm body", "fight intro", "fight outro", "calm body"] or not late.is_empty() or preview["until_cycle"] != (beat + beats) / float(beats):
				wrong.append("beat %d: %s, ahead to %s with %s" % [beat, got, preview["until_cycle"], late.slice(0, 2)])
			cp.stop()
			cp.free()
		check("%d/4: the game hears of no body, and no note ahead is past the boundary" % beats, wrong.is_empty(), "%d: %s" % [wrong.size(), "\n".join(wrong.slice(0, 3))])
