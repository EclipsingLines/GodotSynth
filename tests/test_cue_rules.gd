extends SceneTree
# The "when" rules of a cue: the language, the editor, the conductor against the documented rules
# and against a small model of them, the renderer, CuePlayer on a clock in hand and the dock.
# Run: bash tests/verify.sh --no-build tests/test_cue_rules.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const ReportScript = preload("res://addons/godot_synth/cue/cue_analysis_report.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const ControlsScript = preload("res://addons/godot_synth/cue/controls/cue_controls.gd")

const DEMO := "res://addons/godot_synth/cue/demo/rules_demo.cue"
const FRAMES := 1000   # per cycle

const CUE := """tempo 240
param d 0..1 = 0
param h 0..1 = 1
state explore:
  note("40*4").s("bass")
state combat hold 4:
  note("50*4").s("bass")
state last:
  note("60*4").s("bass")
when h < 0.2: * -> last
when d > 0.6 for 1: explore -> combat
when d < 0.3 for 4: combat -> explore
"""

var failures: Array[String] = []
var catalog: CueCatalog
var gbnf: GbnfScript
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
	gbnf = GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	test_language()
	test_diagnostics()
	test_hysteresis()
	test_priority_and_game()
	test_waiting()
	test_hold_and_sections()
	test_contradictions()
	test_windows()
	test_turning_off_and_edges()
	test_model()
	test_render()
	root.add_child.call_deferred(InTree.new(self))

# --- helpers --------------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func make(source: String = CUE) -> ConductorScript:
	var r: Dictionary = ParserScript.parse(source)
	if not r["ok"]:
		check("the test cue parses", false, str(r["diagnostics"]) + source)
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, SinkScript.new(), c2f, ScanScript.instruments(r["ast"]))
	conductor.log_limit = 0
	conductor.start()
	return conductor

func run(conductor: ConductorScript, to: float, step: float = 0.125) -> void:
	while conductor.get_scheduled_to() < to - 1.0e-9:
		var from := conductor.get_scheduled_to()
		conductor.process_window(from, minf(to, from + step))

# [[cycle, from, to], ...] of the switches so far.
func switches(conductor: ConductorScript) -> Array:
	return conductor.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "switch").map(
			func(e: Dictionary) -> Array: return [snappedf(e["cycle"], 0.001), e["from"], e["to"]])

func notes(conductor: ConductorScript) -> Array:
	var out: Array = (conductor.sink as SinkScript).events.filter(func(e: Dictionary) -> bool: return e["type"] == "note").map(
			func(e: Dictionary) -> String: return "%09d %d" % [e["on_frame"], e["note"]])
	out.sort()
	return out

func diagnose(source: String) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	if not r["ok"]:
		return r["diagnostics"]
	return ValidatorScript.validate(r["ast"], catalog.validator_catalog())

func codes(source: String) -> Array:
	return diagnose(source).map(func(d: Dictionary) -> String: return "%s %d" % [d["code"], d["line"]])

# --- the language ---------------------------------------------------------------------------

func test_language() -> void:
	var good := "param d = 0\nstate a hold 0.5: // c\n  s(\"pad\")\nstate b hold 2 :\n  s(\"pad\")\nwhen d>0.5:a->b\nwhen d < -0 for 1.5 : * -> a // c\n"
	var r: Dictionary = ParserScript.parse(good)
	check("rules and hold parse", r["ok"], str(r["diagnostics"]))
	check("the grammar accepts them", gbnf.accepts(good), str(gbnf.error_position()))
	var compiled: Dictionary = LibScript.compile(r["ast"], 0)
	check("they are compiled", compiled["holds"] == {"a": 0.5, "b": 2.0} and compiled["rules"].size() == 2
			and compiled["rules"][0]["for"] == 0.0 and compiled["rules"][1]["for"] == 1.5 and compiled["rules"][1]["from"] == "*"
			and compiled["rules"][1]["line"] == 7, str(compiled["rules"]))
	var words := "let when = s(\"hat\")\nlet for = s(\"kick\")\nparam hold = 0\nstate hold hold 1:\n  when\n  when.fast(2)\n  for\nstate when:\n  s(\"pad\").gain(game(\"hold\"))\nwhen hold > 0.5: when -> hold\n"
	check("when, for and hold are no reserved names", codes(words).is_empty() and gbnf.accepts(words), str(diagnose(words)))
	for bad: String in ["when d >= 0.5: a -> b", "when d > 0.5 and d < 1: a -> b", "when d > 0.5 a -> b", "when d > 0.5: a b",
			"when d = 1: a -> b", "when d > 0.5 for: a -> b", "  when d > 0.5: a -> b", "state c hold:", "state c hold2:"]:
		var source := "param d = 0\nstate a:\n  s(\"pad\")\n" + bad + "\n"
		var parsed: Dictionary = ParserScript.parse(source)
		check("refused: " + bad, not parsed["ok"] or bad.begins_with("  "), str(parsed["diagnostics"]))
		if not bad.begins_with("  "):
			check("the grammar refuses it too: " + bad, not gbnf.accepts(source))

# --- diagnostics ----------------------------------------------------------------------------

func test_diagnostics() -> void:
	var head := "param d = 0\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\n"
	var cases := {
		"when x > 0.5: a -> b": ["E_UNKNOWN_PARAM 6"],
		"when d > 0.5: c -> b": ["E_UNKNOWN_STATE 6"],
		"when d > 0.5: a -> c": ["E_UNKNOWN_STATE 6"],
		"when d > 0.5 for 0: a -> b": ["E_RANGE 6"],
		"when d > 0.5 for -1: a -> b": ["E_RANGE 6"],
		"when d > 1: a -> b": ["W_RULE_NEVER 6"],
		"when d < 0: a -> b": ["W_RULE_NEVER 6"],
		"when d > -1: a -> b": ["W_RULE_ALWAYS 6"],
		"when d < 2: a -> b": ["W_RULE_ALWAYS 6"],
		"when d > 0.5: a -> a": ["W_RULE_SELF 6"],
		"when d > 0.5: * -> b\nwhen d > 0.6 for 1: a -> b": ["W_RULE_NEVER 7"],
		"when d > 0.5: a -> b\nwhen d > 0.5: a -> b": ["W_RULE_NEVER 7"],
		"when d > 0.6 for 1: * -> b\nwhen d > 0.6: a -> b": [],
		"when d > 0.6: a -> b\nwhen d > 0.5: a -> b": [],
		"when d > 0.5: a -> b\nwhen d < 0.5: b -> a": ["W_RULE_FLAPS 7"],
		"when d > 0.3: a -> b\nwhen d < 0.8: b -> a": ["W_RULE_FLAPS 7"],
		"when d > 0.3: * -> b\nwhen d < 0.8: * -> a": [],
		"when d > 0.5: * -> b\nwhen d < 0.5: * -> a": ["W_RULE_FLAPS 7"],
		"when d > 0.6: a -> b\nwhen d < 0.3: b -> a": [],
		"when d > 0.5 for 1: a -> b\nwhen d < 0.5: b -> a": [],
	}
	for text: String in cases:
		check("diagnostics of " + text.c_escape(), codes(head + text + "\n") == cases[text], str(diagnose(head + text + "\n")))
	check("hold must be above 0", codes("state a hold 0:\n  s(\"pad\")\n") == ["E_RANGE 1"], str(codes("state a hold 0:\n  s(\"pad\")\n")))
	var many := head
	for i: int in ValidatorScript.MAX_RULES + 1:
		many += "when d > 0.5: a -> b\n"
	for i: int in 10:
		many += "when d > 0.5: a -> b\n"
	var found := codes(many)
	var compared := found.filter(func(code: String) -> bool: return code.begins_with("W_RULE_NEVER")).size()
	check("too many rules", found.has("E_LIMIT_RULES %d" % (6 + ValidatorScript.MAX_RULES)), str(found.slice(-3)))
	check("and no rule past the limit is compared", compared == ValidatorScript.MAX_RULES - 1, str(compared))
	var hints := {
		"  when d > 0.5: a -> b": "a rule goes at the top of the file",
		"\n    when d > 0.5: a -> b": "a rule goes at the top of the file",
		"state c:\n  when d < 0.5: a -> b": "a rule goes at the top of the file",
		"when d > 0.5 for 2 bars: a -> b": "as in for 2:",
		"when d > 0.5: a -> b on bar": "as in transition a -> b on bar",
		"when d > 0.5: * -> b fade 1": "as in transition * -> b on bar",
		"when d > 0.5: a -> b\tfade\t1": "as in transition a -> b on bar",
		"when d > 0.5: a -> b for 2": "as in when d > 0.5 for 2: a -> b",
		"when d > 0.5: a -> b hold 2": "as in state b hold 2:",
	}
	for text: String in hints:
		var said: Array = diagnose(head + text + "\n")
		check("hint for " + text.c_escape(), said.size() == 1 and said[0]["message"].contains(hints[text]), str(said))

	# A rule where it belongs, below a part that has no lines yet: the message is about that part.
	var unfinished := {
		"state c:": "expected '  '",
		"state c:\n  intro 2:": "needs at least one line",
		"state c:\n  s(\"pad\")\n  outro 1:": "needs at least one line",
		"state c:\n  layer x when d > 0.5:": "indented by four spaces",
	}
	for text: String in unfinished:
		var said: Array = diagnose(head + text + "\nwhen d > 0.5: a -> b\n")
		check("a rule at column 0 is not called indented after " + text.c_escape(), said.size() == 1
				and said[0]["message"].contains(unfinished[text]) and not said[0]["message"].contains("a rule goes"), str(said))

# --- the conductor --------------------------------------------------------------------------

func test_hysteresis() -> void:
	var c := make()
	run(c, 2.0)
	c.set_param("d", 0.6)
	run(c, 6.0)
	check("at the limit neither way counts", switches(c).is_empty(), str(switches(c)))
	c.set_param("d", 0.7)
	run(c, 6.5)
	c.set_param("d", 0.5)
	run(c, 7.0)
	c.set_param("d", 0.7)   # "for" starts again here
	run(c, 12.0)
	check("for wants the condition unbroken", switches(c) == [[8.0, "explore", "combat"]], str(switches(c)))
	c.set_param("d", 0.45)
	run(c, 20.0)
	check("between the limits nothing changes", c.get_state() == "combat")
	c.set_param("d", 0.1)
	run(c, 30.0)
	check("and back after 4 bars below", switches(c)[1] == [24.0, "combat", "explore"], str(switches(c)))
	var request: Array = c.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "request")
	check("the log names the rule", request[0]["when_line"] == 11 and request[1]["when_line"] == 12, str(request))
	c.start()
	run(c, 3.0)
	check("start() forgets everything", c.get_state() == "explore" and switches(c).is_empty())

func test_priority_and_game() -> void:
	var c := make()
	c.set_param("h", 0.1)
	c.set_param("d", 1.0)
	run(c, 10.0)
	check("the first rule wins, and stays", switches(c) == [[0.0, "explore", "last"]], str(switches(c)))
	c.set_state("explore")
	run(c, 13.0)
	check("after the game's switch the rules look again, a beat later at the soonest",
			switches(c).slice(1) == [[10.0, "last", "explore"], [11.0, "explore", "last"]], str(switches(c)))
	# The game's request waits for the bar; a rule that becomes due must not take it.
	c = make()
	run(c, 0.5)
	c.set_state("combat")
	c.set_param("h", 0.0)
	run(c, 0.75)
	check("a rule leaves the game's request alone", c.get_pending_state() == "combat" and not c.is_pending_by_rule(), c.get_pending_state())
	run(c, 3.0)
	check("it is carried out", switches(c) == [[1.0, "explore", "combat"]], str(switches(c)))
	run(c, 6.0)
	check("when its hold is over", switches(c) == [[1.0, "explore", "combat"], [5.0, "combat", "last"]], str(switches(c)))
	# The game asks for what a rule has waiting: it is the game's from then on.
	c = make()
	c = make(CUE + "transition explore -> last on 4 bars\n")
	run(c, 1.0)
	c.set_param("h", 0.0)
	run(c, 1.5)
	check("a rule's switch waits for the quant", c.get_pending_state() == "last" and c.is_pending_by_rule() and c.get_pending_cycle() == 4.0)
	c.set_state("last")
	c.set_param("h", 1.0)
	run(c, 5.0)
	check("asked for by the game too, it stays", switches(c) == [[4.0, "explore", "last"]], str(switches(c)))
	# Off: nothing switches, and what waits is dropped. On again: "for" counts from then.
	c = make(CUE + "transition explore -> combat on 4 bars\n")
	c.set_param("d", 1.0)
	run(c, 1.5)
	check("waiting", c.get_pending_state() == "combat")
	c.rules_enabled = false
	check("turned off, the waiting switch is dropped", c.get_pending_state() == "")
	run(c, 6.0)
	check("and nothing switches", switches(c).is_empty())
	c.rules_enabled = true
	run(c, 7.0)
	check("for counts from the turning on", c.get_pending_state() == "")
	run(c, 9.0)
	check("then it switches", switches(c) == [[8.0, "explore", "combat"]], str(switches(c)))

func test_waiting() -> void:
	var cue := CUE.replace("state combat hold 4:", "state combat:") + "transition explore -> combat on 4 bars\ntransition explore -> last on bar\n"
	var c := make(cue)
	c.set_param("d", 1.0)
	run(c, 1.5)
	c.set_param("d", 0.5)
	run(c, 6.0)
	check("a waiting switch is dropped when its condition stops", switches(c).is_empty() and c.get_pending_state() == "", str(switches(c)))
	c.set_param("d", 1.0)
	run(c, 7.5)
	c.set_param("h", 0.0)
	run(c, 9.0)
	check("a rule above replaces it", switches(c) == [[8.0, "explore", "last"]], str(switches(c)))

func test_hold_and_sections() -> void:
	var cue := """param d 0..1 = 0
state a:
  s("pad")
  outro 2:
    s("kick")
state b hold 2:
  intro 1:
    s("snare")
  s("kick")
when d > 0.5: a -> b
when d < 0.5: b -> a
"""
	var c := make(cue)
	run(c, 0.5)
	c.set_param("d", 1.0)
	run(c, 1.5)
	c.set_param("d", 0.0)   # during the outro
	run(c, 2.0)
	check("a rule does not disturb an outro", c.get_section() == "outro" and c.get_pending_state() == "b")
	run(c, 8.0)
	check("hold counts from where the state is entered, intro included", switches(c) == [[3.0, "a", "b"], [5.0, "b", "a"]], str(switches(c)))

func test_contradictions() -> void:
	for quant: String in ["bar", "now", "beat"]:
		var c := make("param d 0..1 = 0.5\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"kick\")\ntransition * -> a on %s\ntransition * -> b on %s\nwhen d > 0.3: a -> b\nwhen d < 0.8: b -> a\n" % [quant, quant])
		c.process_window(0.0, 8.0)
		var at: Array = switches(c).map(func(s: Array) -> float: return s[0])
		var gap := 1.0 if quant == "bar" else 0.25
		var even := at.size() == int(8.0 / gap)
		for i: int in range(1, at.size()):
			even = even and is_equal_approx(at[i] - at[i - 1], gap)
		check("two rules that both hold take turns, on " + quant, even, str(at.slice(0, 6)) + " %d" % at.size())

func test_turning_off_and_edges() -> void:
	var cue := "param d 0..1 = 0\nstate a:\n  s(\"pad\")\n  outro 2:\n    s(\"kick\")\nstate b:\n  s(\"kick\")\nwhen d > 0.5: a -> b\n"
	var c := make(cue)
	run(c, 0.5)
	c.set_param("d", 1.0)
	run(c, 1.5)
	c.rules_enabled = false
	check("turned off during an outro, the switch is finished", c.get_pending_state() == "b" and c.get_section() == "outro")
	run(c, 4.0)
	check("and happens", switches(c) == [[3.0, "a", "b"]], str(switches(c)))
	c = make()
	run(c, 0.5)
	c.set_state("combat")
	c.rules_enabled = false
	check("turning off leaves the game's request", c.get_pending_state() == "combat", c.get_pending_state())
	# A window that holds a switch and the end of the intro it leads into records both.
	c = make("state a:\n  s(\"pad\")\nstate b:\n  intro 1:\n    s(\"snare\")\n  s(\"kick\")\n")
	c.set_state("b")
	c.process_window(0.0, 4.0)
	var parts: Array = c.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "section").map(
			func(e: Dictionary) -> String: return "%s %s" % [e["state"], e["section"]])
	check("the body after a switch is recorded in the same window", parts.slice(1) == ["b intro", "b body"], str(parts))
	# start() forgets since when a condition has held.
	c = make()
	run(c, 5.0)
	c.set_param("d", 1.0)
	run(c, 5.5)
	c.start()
	c.set_param("d", 1.0)
	run(c, 3.0)
	check("after start() for counts from 0", switches(c) == [[1.0, "explore", "combat"]], str(switches(c)))
	# In 3/4, 2/3 + 1 is not 5/3 to the last bit.
	c = make("tempo 120 3/4\nparam d 0..1 = 0\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"kick\")\ntransition a -> b on now\nwhen d > 0.5 for 1: a -> b\n")
	c.process_window(0.0, 2.0 / 3.0)
	c.set_param("d", 1.0)
	c.process_window(2.0 / 3.0, 4.0)
	var at: Array = c.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "switch").map(func(e: Dictionary) -> float: return e["cycle"])
	check("a cue with rules puts its switches on the beat exactly", at == [5.0 / 3.0], var_to_str(at))
	# A bind glides over the whole window, however the rules cut it.
	c = make("param d 0..1 = 0\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\ntransition a -> b on beat\nwhen d > 0.5: a -> b\nbind pad.lpf <- d 400..4000\n")
	run(c, 0.5)
	c.set_param("d", 0.9)
	c.process_window(0.5, 3.0)
	var glides: Array = (c.sink as SinkScript).events.filter(func(e: Dictionary) -> bool: return e["type"] == "param" and e.get("ramp_frames", 0) > 0)
	check("a bind glides over the window", c.get_state() == "b" and not glides.is_empty()
			and glides.all(func(e: Dictionary) -> bool: return e["ramp_frames"] == 2500), str(glides))

# The same param changes and requests give the same switches and notes, however the time between
# them is cut into windows.
func test_windows() -> void:
	var cue := CUE + "transition explore -> combat on beat fade 1 fill s(\"snare*8\")\n"
	cue = cue.replace("state explore:\n", "state explore:\n  layer l when d > 0.5:\n    note(\"41*4\").s(\"lead\")\n")
	var steps := [[1.0, "d", 0.9], [9.0, "d", 0.1], [20.0, "h", 0.0], [23.0, "h", 1.0], [23.0, "d", 0.9]]
	var results: Array = []
	for step: float in [1.0 / 32.0, 0.3, 0.7001, 100.0]:
		var c := make(cue)
		for change: Array in steps:
			run(c, change[0], step)
			c.set_param(change[1], change[2])
		run(c, 40.0, step)
		results.append([switches(c), notes(c)])
	check("switches do not depend on the windows", results.all(func(r: Array) -> bool: return r[0] == results[0][0]),
			str(results.map(func(r: Array) -> Array: return r[0])))
	check("nor do the notes", results.all(func(r: Array) -> bool: return r[1] == results[0][1]),
			str(results.map(func(r: Array) -> int: return r[1].size())))
	check("and there are switches to compare", results[0][0].size() >= 3, str(results[0][0]))

# --- a model of the documented rules, over ticks --------------------------------------------

const TICK := 16   # per bar of 4 beats
const NAMES := ["a", "b", "c"]
const QUANTS := {"now": 1, "beat": 4, "bar": 16, "2 bars": 32}

func test_model() -> void:
	var wrong: Array[String] = []
	var total := 0
	for seed_value: int in 60:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value + 1
		var cue := "param p 0..1 = 0\nparam q 0..1 = 0\n"
		var holds := {}
		for name: String in NAMES:
			var hold: int = [0, 0, 8, 24][rng.randi_range(0, 3)]
			holds[name] = hold
			cue += "state %s%s:\n  s(\"pad\")\n" % [name, " hold %s" % (hold / float(TICK)) if hold > 0 else ""]
		var quants := {}
		for from: String in NAMES:
			for to: String in NAMES:
				var quant: String = QUANTS.keys()[rng.randi_range(0, 3)]
				quants[from + to] = QUANTS[quant]
				cue += "transition %s -> %s on %s\n" % [from, to, quant]
		var rules: Array = []
		for i: int in rng.randi_range(1, 6):
			var rule := {"param": ["p", "q"][rng.randi_range(0, 1)], "above": rng.randf() < 0.5, "wait": [0, 0, 4, 16, 40][rng.randi_range(0, 4)],
					"from": ["a", "b", "c", "*"][rng.randi_range(0, 3)], "to": NAMES[rng.randi_range(0, 2)]}
			rules.append(rule)
			cue += "when %s %s 0.5%s: %s -> %s\n" % [rule["param"], ">" if rule["above"] else "<",
					" for %s" % (rule["wait"] / float(TICK)) if rule["wait"] > 0 else "", rule["from"], rule["to"]]
		var c := make(cue)
		var params := {"p": 0.0, "q": 0.0}
		var since: Array = []
		since.resize(rules.size())
		since.fill(-1)
		var state := "a"
		var entry := 0
		var switched := false
		var pending := {}   # {to, at, rule}
		var expected: Array = []
		var tick := 0
		while tick < 1200:
			if rng.randf() < 0.3:
				var name: String = ["p", "q"][rng.randi_range(0, 1)]
				params[name] = [0.0, 0.5, 1.0][rng.randi_range(0, 2)]
				c.set_param(name, params[name])
			if rng.randf() < 0.04:
				var to: String = NAMES[rng.randi_range(0, 2)]
				c.set_state(to)
				if not pending.is_empty() and pending["rule"] >= 0 and pending["to"] == to:
					pending["rule"] = -1
				elif to == state:
					pending = {}
				else:
					pending = {"to": to, "at": ceili(tick / float(quants[state + to])) * quants[state + to], "rule": -1}
			# The next change comes after a while; the conductor gets there in windows of any length.
			var until := tick + rng.randi_range(1, 60)
			for now: int in range(tick, until):
				for i: int in rules.size():
					var rule: Dictionary = rules[i]
					var holding: bool = params[rule["param"]] > 0.5 if rule["above"] else params[rule["param"]] < 0.5
					since[i] = -1 if not holding else (now if since[i] < 0 else since[i])
				if pending.is_empty() or pending["rule"] >= 0:
					if not pending.is_empty() and since[pending["rule"]] < 0:
						pending = {}
					for i: int in rules.size():
						var rule: Dictionary = rules[i]
						if since[i] < 0 or not rule["from"] in ["*", state]:
							continue
						if now < maxi(maxi(since[i], entry) + rule["wait"], entry + maxi(holds[state], 4 if switched else 0)):
							continue
						if rule["to"] == state:
							pending = {}
						elif pending.is_empty() or pending["to"] != rule["to"]:
							var grid: int = quants[state + rule["to"]]
							pending = {"to": rule["to"], "at": ceili(now / float(grid)) * grid, "rule": i}
						else:
							pending["rule"] = i
						break
				if not pending.is_empty() and pending["at"] == now:
					expected.append([snappedf(now / float(TICK), 0.001), state, pending["to"]])
					state = pending["to"]
					entry = now
					switched = true
					pending = {}
			while tick < until:
				var next := mini(until, tick + rng.randi_range(1, 24))
				c.process_window(tick / float(TICK), next / float(TICK))
				tick = next
			if switches(c) != expected or c.get_state() != state or c.get_pending_state() != pending.get("to", ""):
				wrong.append("seed %d at %d: %s, expected %s\n%s" % [seed_value + 1, tick, switches(c).slice(-4), expected.slice(-4), cue])
				break
		total += expected.size()
	check("the conductor does what a model of the rules does", wrong.is_empty(), wrong[0] if not wrong.is_empty() else "")
	check("over many switches", total > 250, str(total))

# --- offline --------------------------------------------------------------------------------

func test_render() -> void:
	var source := FileAccess.get_file_as_string(DEMO)
	check("the demo cue is clean", source != "" and diagnose(source).is_empty(), str(diagnose(source)))
	var events := [{"at": 2.0, "set_param": "danger", "value": 0.9}, {"at": 8.0, "set_param": "danger", "value": 0.1},
			{"at": 16.0, "set_param": "health", "value": 0.1}]
	var result: Dictionary = RendererScript.render(source, {"duration_cycles": 24.0, "sample_rate": 8000, "events": events}, catalog)
	check("it renders", result["ok"], str(result["diagnostics"]))
	var states: Array = result["log"].filter(func(e: Dictionary) -> bool: return e["type"] == "switch").map(func(e: Dictionary) -> Array: return [e["cycle"], e["to"]])
	check("a list of param changes is enough to check the music", states == [[3.0, "combat"], [12.0, "explore"], [16.0, "last_stand"]], str(states))
	var report: Dictionary = ReportScript.build(result, {}, "demo")
	check("the report names the rule of each switch", report["transitions"].all(func(t: Dictionary) -> bool: return t.has("when_line"))
			and "\n".join(report["summary"]).contains("(bar, rule on line "), str(report["transitions"]))

# --- the editor, CuePlayer and the dock (all need the tree) ---------------------------------

class InTree extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.check_editor(self)
		test.check_player(self)
		test.check_dock(self)
		test.finish()

func check_editor(at: Node) -> void:
	var highlighter := HighlighterScript.new()
	var keywords := func(line: String) -> int:
		return highlighter.scan(line).filter(func(span: Array) -> bool: return span[1] == "keyword").size()
	check("rules and hold are highlighted", keywords.call("when d > 0.5 for 1: a -> b") == 2 and keywords.call("state a hold 4:") == 2
			and keywords.call("state hold:") == 1 and keywords.call("  when.fast(2)") == 0 and keywords.call("  hold") == 0)
	check("tabs and spaces, and names called like the words", keywords.call("when\td > 0.5 for  1: a -> b") == 2
			and keywords.call("state a  hold 4:") == 2 and keywords.call("state hold hold 2:") == 2
			and keywords.call("when for > -1: hold -> for") == 1 and keywords.call("when when > 0.5: when -> hold") == 1)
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
	var head := "param danger = 0\nstate calm:\n  s(\"pad\")\n"
	check("completion of a rule", "when " in offered.call(head + "wh¦") and offered.call(head + "when da¦") == ["danger"]
			and offered.call(head + "when danger > 0.5 ¦") == ["for "] and "calm" in offered.call(head + "when danger > 0.5: ¦")
			and "*" in offered.call(head + "when danger > 0.5: ¦") and offered.call(head + "when danger > 0.5: * -> ¦") == ["calm"],
			str(offered.call(head + "when danger > 0.5 ¦")))
	check("completion of hold", offered.call("state calm h¦") == ["hold "], str(offered.call("state calm h¦")))
	code.text = head + "when danger > 0.5 for 1: * -> calm\nstate b hold 2:\n  s(\"pad\")\n"
	check("hover help", completion.help(code, 3, 1).begins_with("when param") and completion.help(code, 3, 19).begins_with("for bars")
			and completion.help(code, 4, 9).begins_with("state name hold") and completion.help(code, 3, 6).contains("danger")
			and completion.help(code, 3, 31).begins_with("state calm"), completion.help(code, 3, 19))
	code.free()

func drive(cp: Node) -> void:
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)

func run_to(cp: Node, cycle: float) -> void:
	var target: int = cp.transport.cycle_to_absolute_frame(cycle)
	while clock < target:
		clock = mini(target, clock + 512)
		cp._process(0.0)

func check_player(at: Node) -> void:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.load_source(CUE)
	check("the player loads the cue", cp.is_loaded(), str(cp.diagnostics))
	drive(cp)
	var got: Array = []
	var voided: Array = [0]
	cp.state_changed.connect(func(from: String, to: String) -> void: got.append([from, to, roundf(cp.get_heard_cycle())]))
	cp.upcoming_notes_changed.connect(func() -> void: voided[0] += 1)
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	run_to(cp, 0.5)
	voided[0] = 0
	cp.set_param("d", 0.9)
	run_to(cp, 3.0)
	check("set_param alone switches the state", cp.get_state() == "combat" and got == [["explore", "combat", 2.0]], str(got))
	check("and voids the notes ahead", voided[0] > 0)
	cp.set_tempo(480.0)
	cp.set_param("d", 0.0)
	run_to(cp, 12.0)
	check("a tempo change moves no rule, counted in bars", got.size() == 2 and got[1] == ["combat", "explore", 8.0], str(got))
	cp.rules_enabled = false
	cp.set_param("d", 0.9)
	run_to(cp, 16.0)
	check("rules_enabled off", cp.get_state() == "explore")
	cp.stop()
	cp.rules_enabled = true
	got.clear()
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	run_to(cp, 0.1)
	check("play() again starts over", cp.get_state() == "explore" and got.is_empty(), str(got))
	cp.set_param("d", 0.9)
	run_to(cp, 2.5)
	check("and for counts afresh", got == [["explore", "combat", 2.0]], str(got))
	cp.load_source(CUE)
	drive(cp)
	cp.set("params/d", 0.9)   # before play()
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	run_to(cp, 2.0)
	check("a param set before play() counts from the start", cp.get_state() == "combat" and cp.conductor.rules_enabled, cp.get_state())
	cp.stop()
	cp.load_source(CUE + "transition explore -> combat on 4 bars\n")
	drive(cp)
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	run_to(cp, 0.5)
	voided[0] = 0
	cp.set_param("d", 0.9)
	run_to(cp, 2.0)
	check("a rule's request voids the notes ahead", voided[0] == 1 and cp.get_pending_state() == "combat" and cp.conductor.is_pending_by_rule(), str(voided))
	cp.set("state", "combat")
	check("writing the state takes over what a rule has waiting", not cp.conductor.is_pending_by_rule() and cp.get_pending_state() == "combat")
	voided[0] = 0
	cp.rules_enabled = true
	cp._process(0.0)
	check("writing rules_enabled unchanged says nothing", voided[0] == 0, str(voided))
	cp.stop()
	cp.free()
	cp = PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.rules_enabled = false
	cp.load_source(CUE)
	drive(cp)
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	cp.set_param("d", 0.9)
	run_to(cp, 3.0)
	check("rules_enabled set before a load holds", cp.get_state() == "explore" and not cp.conductor.rules_enabled, cp.get_state())
	cp.stop()
	cp.free()

# The Cue dock's sliders set params on the player it plays, and its buttons follow that player.
func check_dock(at: Node) -> void:
	var audition := AuditionScript.new()
	at.add_child(audition)
	var controls := ControlsScript.new()
	at.add_child(controls)
	controls.set_target(audition)
	audition.play(FileAccess.get_file_as_string(DEMO))
	check("the dock plays the demo", audition.is_active())
	if audition.is_active():
		var cp: Node = audition.player
		cp.set_process(false)
		drive(cp)
		clock = 0
		cp.play()
		cp._music.latency_sec = 0.0
		run_to(cp, 0.5)
		controls._on_param(0.9, "danger")
		run_to(cp, 3.5)
		controls.refresh()
		check("moving the danger slider switches, and the buttons show it", controls.state_buttons["combat"].button_pressed
				and not controls.state_buttons["explore"].button_pressed, audition.get_state())
	audition.stop()
	controls.free()
	audition.free()
