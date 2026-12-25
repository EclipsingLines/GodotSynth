extends SceneTree
# The "after" rules of a cue, which leave a state by themselves once it has played some bars: the
# language, the editor, the conductor against the documented rules and against a small model of
# them, saving and resuming, the renderer and CuePlayer on a clock in hand.
# Run: bash tests/verify.sh --no-build tests/test_cue_after.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const ResumeScript = preload("res://addons/godot_synth/cue/cue_resume.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const TimelineScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const FRAMES := 10000   # per cycle, enough for a "stop" to be heard

const HEAD := "tempo 240\nparam d 0..1 = 0\n"
const STATES := """state explore:
  note("40*4").s("bass")
state explore_b:
  note("45*4").s("bass")
state bridge:
  note("50*4").s("bass")
"""
const CUE := HEAD + STATES + """after 8: explore -> explore_b
after 8: explore_b -> explore | bridge@2
after 4: bridge -> explore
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
	test_times()
	test_sections_and_hold()
	test_gestures()
	test_alternatives()
	test_with_when_and_game()
	test_rules_off()
	test_windows()
	test_prediction()
	test_resume()
	test_model()
	test_render()
	root.add_child.call_deferred(InTree.new(self))

# A script error leaves the tree running: end it then.
var _wall := 0.0

func _process(delta: float) -> bool:
	_wall += delta
	if _wall > 300.0:
		check("test finished in time", false, "timeout")
		quit(1)
		return true
	return false

# --- helpers --------------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func compile(source: String, seed_value: int = 0) -> Dictionary:
	var r: Dictionary = ParserScript.parse(source)
	if not r["ok"]:
		check("the test cue parses", false, str(r["diagnostics"]) + source)
	return {"compiled": LibScript.compile(r["ast"], seed_value), "scan": ScanScript.instruments(r["ast"])}

func bare(source: String, seed_value: int = 0) -> ConductorScript:
	var made := compile(source, seed_value)
	var conductor := ConductorScript.new(made["compiled"], catalog, SinkScript.new(), c2f, made["scan"])
	conductor.log_limit = 0
	return conductor

func make(source: String = CUE, seed_value: int = 0) -> ConductorScript:
	var conductor := bare(source, seed_value)
	conductor.start()
	return conductor

func run(conductor: ConductorScript, to: float, step: float = 0.125) -> void:
	while conductor.get_scheduled_to() < to - 1.0e-9:
		var from := conductor.get_scheduled_to()
		conductor.process_window(from, minf(to, from + step))

func entries(conductor: ConductorScript, type: String) -> Array:
	return conductor.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == type)

# [[cycle, from, to], ...] of the switches so far.
func switches(conductor: ConductorScript) -> Array:
	return entries(conductor, "switch").map(func(e: Dictionary) -> Array: return [snappedf(e["cycle"], 0.001), e["from"], e["to"]])

func times(conductor: ConductorScript) -> Array:
	return switches(conductor).map(func(s: Array) -> float: return s[0])

func events(conductor: ConductorScript) -> Array:
	var out: Array = (conductor.sink as SinkScript).events.map(func(e: Dictionary) -> String: return var_to_str(e))
	out.sort()
	return out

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

# Two states that take turns: "a" with `rest` after its header, "b" after it.
func pair(after: String, rest: String = "", transition: String = "", a_header: String = "state a:", tempo: String = "tempo 240") -> String:
	return "%s\n%s\n  note(\"40*4\").s(\"bass\")\n%sstate b:\n  note(\"50*4\").s(\"bass\")\n%s\n%s\n" % [tempo, a_header, rest, transition, after]

# --- the language ---------------------------------------------------------------------------

func test_language() -> void:
	var good := "state a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\nstate c:\n  s(\"pad\")\nafter 8:a->b|c@2 // c\nafter 1.5 : b -> a @ 0.25 | c\nafter 4: c -> a\n"
	var r: Dictionary = ParserScript.parse(good)
	check("after parses", r["ok"], str(r["diagnostics"]))
	check("the grammar accepts it", gbnf.accepts(good), str(gbnf.error_position()))
	check("and it is clean", codes(good).is_empty(), str(diagnose(good)))
	var rules: Array = LibScript.compile(r["ast"], 0)["rules"]
	check("it is compiled", rules.size() == 3 and rules[0]["after"] == 8.0 and rules[0]["from"] == "a" and rules[0]["line"] == 7
			and rules[0]["targets"] == [{"to": "b", "weight": 1.0}, {"to": "c", "weight": 2.0}]
			and rules[1]["after"] == 1.5 and rules[1]["targets"][0]["weight"] == 0.25, str(rules))
	var words := "let after = s(\"hat\")\nparam p = 0\nstate after:\n  after\n  after.fast(2)\nstate b:\n  s(\"pad\").gain(game(\"p\"))\nafter 2: after -> b\nafter 2: b -> after\n"
	check("after is no reserved name", codes(words).is_empty() and gbnf.accepts(words), str(diagnose(words)))
	var head := "state a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\n"
	var three := head + "state c:\n  s(\"pad\")\nstate d:\n  s(\"pad\")\nafter 1: a -> b | c@2 | d\n"
	check("more than two alternatives", codes(three).is_empty() and gbnf.accepts(three), str(diagnose(three)))
	for bad: String in ["after: a -> b", "after 8 a -> b", "after 8: a b", "after 8 bars: a -> b", "after 8: a -> b,c",
			"after 8: a -> b |", "after 8: a -> b @", "after 8: a -> b on bar", "after 8: a | b -> a", "after x: a -> b",
			"after 8: a -> *"]:
		var source := head + bad + "\n"
		check("refused: " + bad, not ParserScript.parse(source)["ok"])
		check("the grammar refuses it too: " + bad, not gbnf.accepts(source))
	for bad: String in ["after 8: * -> b"]:
		var source := head + bad + "\n"
		check("refused by the validator and the grammar: " + bad, codes(source) == ["E_AFTER_FROM 5"] and not gbnf.accepts(source), str(codes(source)))
	var said: Array = diagnose(head + "after 8: * -> b\n")
	check("and it says why", not said.is_empty() and said[0]["message"].contains("where one state was entered"), str(said))

func test_diagnostics() -> void:
	var head := "state a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\nstate c:\n  s(\"pad\")\n"
	var cases := {
		"after 0: a -> b": ["E_RANGE 7"],
		"after -2: a -> b": ["E_RANGE 7"],
		"after 2: x -> b": ["E_UNKNOWN_STATE 7"],
		"after 2: a -> x": ["E_UNKNOWN_STATE 7"],
		"after 2: a -> b | x": ["E_UNKNOWN_STATE 7"],
		"after 2: a -> a": ["E_AFTER_SELF 7"],
		"after 2: a -> b | a": ["E_AFTER_SELF 7"],
		"after 2: a -> b@0": ["E_RANGE 7"],
		"after 2: a -> b@-1": ["E_RANGE 7"],
		"after 2: a -> b@2000000": ["E_RANGE 7"],
		"after 2: a -> b\nafter 4: a -> c": ["W_RULE_NEVER 8"],
		"after 2: a -> b\nafter 2: a -> c": ["W_RULE_NEVER 8"],
		"after 4: a -> b\nafter 2: a -> c": [],
		"after 2: a -> b\nafter 2: b -> a": [],
		"transition a -> b stutter 2\nafter 1: a -> b": ["W_AFTER_CUT 8"],
		"transition a -> b stop 2\nafter 2: a -> b": [],
		"transition a -> b stutter 2\nafter 1.5: a -> b": [],
		"transition a -> b on 4 bars stop 2\nafter 1: a -> b": [],
	}
	for text: String in cases:
		check("diagnostics of " + text.c_escape(), codes(head + text + "\n") == cases[text], str(diagnose(head + text + "\n")))
	var held := "state a hold 2:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\ntransition a -> b stutter 2\nafter 1: a -> b\n"
	check("hold gives a stutter its time", codes(held).is_empty(), str(diagnose(held)))
	# In 3/4 a beat is a third of a bar: after 0.5 on beat is at 2/3, after 1 on 6 beats at 2.
	var waltz := "tempo 120 3/4\nstate a:\n  s(\"pad\")\nstate b:\n  s(\"pad\")\n"
	check("W_AFTER_CUT in 3/4: a stutter that fits", codes(waltz + "transition a -> b on 6 beats stutter 2\nafter 1: a -> b\n").is_empty())
	check("and one that does not", codes(waltz + "transition a -> b on beat stutter 0.75\nafter 0.5: a -> b\n") == ["W_AFTER_CUT 7"],
			str(codes(waltz + "transition a -> b on beat stutter 0.75\nafter 0.5: a -> b\n")))
	var many := head
	for i: int in ValidatorScript.MAX_ALTERNATIVES + 1:
		many += "state s%d:\n  s(\"pad\")\n" % i
	many += "after 2: a -> " + " | ".join(range(ValidatorScript.MAX_ALTERNATIVES + 1).map(func(i: int) -> String: return "s%d" % i)) + "\n"
	check("too many alternatives", codes(many).size() == 1 and codes(many)[0].begins_with("E_LIMIT_ALTERNATIVES"), str(codes(many)))
	many = "param p = 0\n" + head
	for i: int in ValidatorScript.MAX_RULES:
		many += "when p > 0.5: a -> b\n"
	many += "after 2: b -> a\n"
	check("after counts as a rule", codes(many).has("E_LIMIT_RULES %d" % (8 + ValidatorScript.MAX_RULES)), str(codes(many).slice(-3)))
	for text: String in ["  after 2: a -> b", "state d:\n  after 2: a -> b"]:
		var said: Array = diagnose(head + text + "\n")
		check("hint for " + text.c_escape(), said.size() == 1 and said[0]["message"].contains("a rule goes at the top of the file"), str(said))
	var hints := {
		"after 2 bars: a -> b": "as in after 8:",
		"after 2: a -> b fade 1": "as in transition a -> b on bar",
		"after 2: a -> b, c": "separated by |",
	}
	for text: String in hints:
		var said: Array = diagnose(head + text + "\n")
		check("hint for " + text, said.size() == 1 and said[0]["message"].contains(hints[text]), str(said))

# --- the conductor --------------------------------------------------------------------------

func test_times() -> void:
	var c := make(pair("after 8: a -> b\nafter 2: b -> a"))
	run(c, 25.0)
	check("leaves exactly after its bars, again and again", switches(c) == [[8.0, "a", "b"], [10.0, "b", "a"], [18.0, "a", "b"], [20.0, "b", "a"]], str(switches(c)))
	var request: Array = entries(c, "request")
	check("the log names the rule", request[0]["when_line"] == 7 and request[1]["when_line"] == 8, str(request.slice(0, 2)))
	for quant: Array in [["bar", 2.0], ["now", 1.5], ["beat", 1.5], ["4 bars", 4.0]]:
		c = make(pair("after 1.5: a -> b", "", "transition a -> b on " + quant[0]))
		run(c, 6.0)
		check("1.5 bars on " + quant[0], times(c) == [quant[1]], str(switches(c)))
	c = make(pair("after 1: a -> b\nafter 1: b -> a", "", "transition * -> a on now\ntransition * -> b on now", "state a:", "tempo 120 3/4"))
	c.process_window(0.0, 2.0 / 3.0)
	c.set_state("b")
	run(c, 6.0, 0.4)
	var at: Array = entries(c, "switch").map(func(e: Dictionary) -> float: return e["cycle"])
	check("3/4: exactly on the beat", at == [2.0 / 3.0, 5.0 / 3.0, 8.0 / 3.0, 11.0 / 3.0, 14.0 / 3.0, 17.0 / 3.0], var_to_str(at))
	c = make(pair("after 0.001: a -> b\nafter 0.001: b -> a", "", "transition * -> a on now\ntransition * -> b on now"))
	run(c, 2.0)
	check("no endless switching at one place: a beat apart", str(times(c)) == str([0.001, 0.251, 0.501, 0.751, 1.001, 1.251, 1.501, 1.751]), str(times(c)))
	c = make(pair("after 4: a -> b\nafter 4: b -> a", "", "transition a -> b fade 2\ntransition b -> a sync"))
	run(c, 13.0)
	check("with fade and sync", times(c) == [4.0, 8.0, 12.0] and entries(c, "switch")[0]["fade"] == 2.0 and entries(c, "switch")[1]["sync"], str(switches(c)))
	# Tempo changes between states move nothing: the time is counted in bars.
	var made := compile(pair("after 3: a -> b\nafter 2: b -> a", "", "transition a -> b tempo 1", "state a tempo 60:").replace("state b:", "state b tempo 200:"))
	var segments: Array = []
	var conductor := ConductorScript.new(made["compiled"], catalog, SinkScript.new(), c2f, made["scan"])
	conductor.log_limit = 0
	conductor.set_cps_at = func(at_c: float, cps: float) -> void: segments.append([at_c, cps])
	conductor.cps_at = func(_at: float) -> float: return 1.0
	conductor.start()
	run(conductor, 9.0)
	check("with state tempos", times(conductor) == [3.0, 5.0, 8.0] and segments.size() > 2, str(switches(conductor)))
	# A cue whose rule never fires gives the events of the cue without it.
	var plain := make(pair("", "", "transition a -> b fade 1 fill s(\"snare*4\")"))
	var armed := make(pair("after 100: a -> b", "", "transition a -> b fade 1 fill s(\"snare*4\")"))
	for conductor_of: ConductorScript in [plain, armed]:
		run(conductor_of, 2.5)
		conductor_of.set_state("b")
		run(conductor_of, 6.0)
	check("a rule that is not due changes nothing", events(plain) == events(armed) and events(plain).size() > 20)

func test_sections_and_hold() -> void:
	var c := make(pair("after 4: a -> b\nafter 4: b -> a", "  intro 2:\n    s(\"snare\")\n"))
	run(c, 9.0)
	check("counts from where the state was entered, its intro included", times(c) == [4.0, 8.0], str(switches(c)))
	c = make(pair("after 4: a -> b", "  outro 2:\n    s(\"kick\")\n"))
	run(c, 4.5)
	check("the outro begins when the time is up", c.get_section() == "outro" and c.get_pending_cycle() == 6.0, c.get_section())
	run(c, 7.0)
	check("and the switch follows it", switches(c) == [[6.0, "a", "b"]], str(switches(c)))
	c = make(pair("after 2: a -> b\nafter 2: b -> a", "", "", "state a hold 3:"))
	run(c, 9.0)
	check("hold holds: the later of both", times(c) == [3.0, 5.0, 8.0], str(switches(c)))
	c = make(pair("after 5: a -> b", "", "", "state a hold 3:"))
	run(c, 9.0)
	check("and a longer after waits for itself", times(c) == [5.0], str(switches(c)))

func test_gestures() -> void:
	for kind: String in ["stop", "stutter"]:
		var log_type := "wind" if kind == "stop" else "stutter"
		# [after, the gesture's bars, a's header, transition quant, start, switch]
		for case: Array in [[8, 2, "state a:", "bar", 6.0, 8.0], [2, 2, "state a:", "bar", 0.0, 2.0], [1.5, 1, "state a:", "bar", 1.0, 2.0],
				[8, 2, "state a hold 9:", "bar", 7.0, 9.0], [4, 0.5, "state a:", "now", 3.5, 4.0]]:
			var cue := pair("after %s: a -> b\nafter %s: b -> a" % [case[0], case[0]], "",
					"transition * -> a on %s %s %s\ntransition * -> b on %s %s %s" % [case[3], kind, case[1], case[3], kind, case[1]], case[2])
			for step: float in [0.125, 0.7, 100.0]:
				var c := make(cue)
				run(c, 2.0 * float(case[5]) + 1.0, step)
				var found: Array = entries(c, log_type)
				var whole: bool = found.size() > 0 and is_equal_approx(found[0]["cycle"], case[4]) and is_equal_approx(found[0]["until"], case[5])
				check("%s %s before after %s, windows of %s, is complete" % [kind, case[1], case[0], step], whole and times(c)[0] == case[5],
						str(found.slice(0, 2)) + str(switches(c).slice(0, 2)))
		# The state that is entered has a gesture as long as its whole time.
		var cue := pair("after 2: a -> b\nafter 2: b -> a", "", "transition * -> a %s 2\ntransition * -> b %s 2" % [kind, kind])
		var c := make(cue)
		run(c, 7.0)
		var starts: Array = entries(c, log_type).map(func(e: Dictionary) -> float: return e["cycle"])
		check(kind + " from the entry on, state after state", starts == [0.0, 2.0, 4.0, 6.0], str(starts))
		# Longer than the time: cut short, and the switch stays where it was.
		c = make(pair("after 1: a -> b", "", "transition a -> b %s 2" % kind))
		run(c, 3.0)
		check(kind + " longer than the time is cut short", times(c) == [1.0] and entries(c, log_type).size() == 1
				and entries(c, log_type)[0]["cycle"] == 0.0, str(entries(c, log_type)))
		# Through a transition "from any state" after a switch the game asked for.
		c = make(pair("after 2: b -> a", "", "transition b -> a %s 1" % kind))
		run(c, 0.5)
		c.set_state("b")
		run(c, 5.0)
		check(kind + " in a state the game switched to", times(c) == [1.0, 3.0] and entries(c, log_type).size() == 1
				and entries(c, log_type)[0]["cycle"] == 2.0, str(entries(c, log_type)) + str(switches(c)))
	# An outro comes first: nothing has to be known early. "skip outro": it does.
	var outro := "  outro 2:\n    s(\"kick\")\n"
	var early := make(pair("after 4: a -> b", outro, "transition a -> b stutter 1"))
	run(early, 7.0)
	check("with an outro the switch is asked for when the time is up", entries(early, "request")[0]["cycle"] == 4.0, str(entries(early, "request")))
	early = make(pair("after 4: a -> b", outro, "transition a -> b skip outro stutter 1"))
	run(early, 7.0)
	check("skip outro: the stutter is complete", times(early) == [4.0] and entries(early, "stutter")[0]["cycle"] == 3.0, str(entries(early, "stutter")))
	# With an outro the gesture runs over its end, as for set_state().
	var c := make(pair("after 4: a -> b", "  outro 2:\n    s(\"kick\")\n", "transition a -> b stutter 1"))
	run(c, 7.0)
	check("a stutter at the end of the outro", times(c) == [6.0] and entries(c, "stutter")[0]["cycle"] == 5.0, str(entries(c, "stutter")))

func test_alternatives() -> void:
	var cue := pair("", "").replace("state b:", "state b:\n  s(\"pad\")\nstate c:") + "after 1: a -> b | c@3\nafter 1: b -> a\nafter 1: c -> a\n"
	var taken := func(seed_value: int, step: float) -> Array:
		var c := make(cue, seed_value)
		run(c, 800.0, step)
		return switches(c).filter(func(s: Array) -> bool: return s[1] == "a").map(func(s: Array) -> String: return s[2])
	var first: Array = taken.call(5, 1.0)
	var share := float(first.count("c")) / first.size()
	check("weights are roughly right over many visits", first.size() == 400 and share > 0.68 and share < 0.82, "%d %f" % [first.size(), share])
	check("the same seed takes the same way, whatever the windows", taken.call(5, 0.3) == first)
	check("another seed another", taken.call(6, 1.0) != first)
	check("visits differ", first.slice(0, 20).has("b") and first.slice(0, 20).has("c"), str(first.slice(0, 20)))
	var c := make(cue, 5)
	run(c, 100.0)
	c.start()
	run(c, 100.0)
	check("start() counts visits anew", switches(c).map(func(s: Array) -> String: return s[2]).filter(func(s: String) -> bool: return s != "a") == first.slice(0, 50))

func test_with_when_and_game() -> void:
	var when_first := HEAD + STATES + "when d > 0.5: explore -> bridge\nafter 4: explore -> explore_b\n"
	var after_first := HEAD + STATES + "after 4: explore -> explore_b\nwhen d > 0.5: explore -> bridge\n"
	var c := make(when_first)
	run(c, 2.0)
	c.set_param("d", 1.0)
	run(c, 9.0)
	check("a when rule moves the music before the time is up, and the timer is gone", switches(c) == [[2.0, "explore", "bridge"]], str(switches(c)))
	c = make(when_first + "transition explore -> bridge on 8 bars\n")
	run(c, 3.5)
	c.set_param("d", 1.0)
	run(c, 9.0)
	check("first in the file wins: when above", switches(c) == [[8.0, "explore", "bridge"]], str(switches(c)))
	c = make(after_first + "transition explore -> explore_b on 8 bars\n")
	run(c, 5.0)
	check("waiting for its quant", c.get_pending_state() == "explore_b" and c.is_pending_by_rule())
	c.set_param("d", 1.0)
	run(c, 9.0)
	check("first in the file wins: after above", switches(c) == [[8.0, "explore", "explore_b"]], str(switches(c)))
	c = make(after_first)
	run(c, 2.0)
	c.set_param("d", 1.0)
	run(c, 9.0)
	check("an after that is not due blocks nothing", switches(c) == [[2.0, "explore", "bridge"]], str(switches(c)))
	c = make()
	run(c, 2.0)
	c.set_state("bridge")
	run(c, 11.0)
	check("a request from the game before: the timer is gone, the new state's runs", switches(c) == [[2.0, "explore", "bridge"], [6.0, "bridge", "explore"]], str(switches(c)))
	c = make(CUE + "transition explore -> bridge on 16 bars\n")
	run(c, 2.0)
	c.set_state("bridge")
	run(c, 17.0)
	check("a waiting request of the game is left alone past the time", switches(c) == [[16.0, "explore", "bridge"]], str(switches(c)))
	c = make(CUE + "transition explore -> explore_b on 16 bars\n")
	run(c, 9.0)
	c.set_state("explore")
	check("asking for the state drops what after has waiting", c.get_pending_state() == "")
	run(c, 10.0)
	check("and it asks again, as a when rule does", c.get_pending_state() == "explore_b" and c.is_pending_by_rule())
	c.set_state("explore_b")
	check("asked for by the game too, it is the game's", not c.is_pending_by_rule())
	# During a stutter that after began, a request only changes where it leads.
	c = make(CUE + "transition explore -> explore_b stutter 2\n")
	run(c, 7.0)
	c.set_state("bridge")
	run(c, 9.0)
	check("a request during the gesture changes only where it leads", switches(c) == [[8.0, "explore", "bridge"]], str(switches(c)))

func test_rules_off() -> void:
	var c := make()
	c.rules_enabled = false
	run(c, 40.0)
	check("off: nothing leaves", switches(c).is_empty())
	c.rules_enabled = true
	run(c, 47.9)
	check("on again: the time counts from then", switches(c).is_empty(), str(switches(c)))
	run(c, 49.0)
	check("and one switch comes, not a pile", switches(c) == [[48.0, "explore", "explore_b"]], str(switches(c)))
	c = make(CUE + "transition explore -> explore_b on 16 bars\n")
	run(c, 9.0)
	c.rules_enabled = false
	check("turned off, the waiting switch is dropped", c.get_pending_state() == "")

func test_windows() -> void:
	var cue := HEAD + STATES.replace("state explore:\n", "state explore:\n  layer l when d > 0.5:\n    note(\"41*4\").s(\"lead\")\n") + """  intro 1:
    s("snare*4")
  outro 1:
    s("kick*4")
after 3: explore -> explore_b | bridge
after 2: explore_b -> explore | bridge
after 1.5: bridge -> explore
when d > 0.6 for 1: explore_b -> bridge
transition explore -> explore_b fade 1 fill s("snare*8")
transition explore_b -> explore on beat stop 1
transition bridge -> explore stutter 1.5
"""
	var steps := [[5.0, "d", 0.9], [13.0, "d", 0.1], [20.0, "d", 0.9]]
	var results: Array = []
	for step: float in [1.0 / 32.0, 0.3, 0.7001, 2.5, 100.0]:
		var c := make(cue, 3)
		for change: Array in steps:
			run(c, change[0], step)
			c.set_param(change[1], change[2])
		run(c, 40.0, step)
		results.append([switches(c), notes(c)])
	check("switches do not depend on the windows", results.all(func(r: Array) -> bool: return r[0] == results[0][0]),
			str(results.map(func(r: Array) -> Array: return r[0])))
	check("nor do the notes", results.all(func(r: Array) -> bool: return r[1] == results[0][1]),
			str(results.map(func(r: Array) -> int: return r[1].size())))
	check("and there are switches to compare", results[0][0].size() >= 8, str(results[0][0]))

# The notes ahead are promised only as far as they will sound like that.
func test_prediction() -> void:
	for kind: String in ["stop", "stutter"]:
		var c := make(pair("after 4: a -> b", "", "transition a -> b on 4 bars %s 1" % kind))
		run(c, 2.5)
		check("notes ahead end where the %s of an after begins" % kind, c.get_prediction_limit() == 3.0, str(c.get_prediction_limit()))
	var three := pair("", "").replace("state b:", "state b:\n  s(\"pad\")\nstate c:") + "param d 0..1 = 0\n"
	var above := make(three + "transition a -> c on 16 bars\nafter 4: a -> b\nwhen d > 0.5: a -> c\n")
	run(above, 0.5)
	above.set_param("d", 1.0)
	run(above, 2.0)
	check("an after above a waiting when rule takes over sooner", above.get_pending_state() == "c" and above.get_prediction_limit() == 4.0,
			str(above.get_prediction_limit()))
	run(above, 5.0)
	check("and does", switches(above) == [[4.0, "a", "b"]], str(switches(above)))
	var below := make(three + "transition a -> c on 16 bars\nwhen d > 0.5: a -> c\nafter 4: a -> b\n")
	run(below, 0.5)
	below.set_param("d", 1.0)
	run(below, 2.0)
	check("one below does not", below.get_prediction_limit() == 16.0, str(below.get_prediction_limit()))
	var blocked := make(three + "when d > 0.5: a -> a\nafter 4: a -> b\n")
	run(blocked, 0.5)
	blocked.set_param("d", 1.0)
	run(blocked, 6.0)
	check("a blocked after that is past limits nothing", blocked.get_prediction_limit() == -1.0, str(blocked.get_prediction_limit()))
	var game := make(three + "transition a -> c on 16 bars\nafter 4: a -> b\n")
	run(game, 2.0)
	game.set_state("c")
	check("nor past a request of the game", game.get_prediction_limit() == 16.0, str(game.get_prediction_limit()))

# --- saving and resuming --------------------------------------------------------------------

func test_resume() -> void:
	var cue := HEAD + STATES + "after 4: explore -> explore_b | bridge\nafter 4: explore_b -> explore | bridge\nafter 4: bridge -> explore | explore_b\ntransition bridge -> explore stutter 1\n"
	var whole := make(cue, 11)
	run(whole, 80.0)
	var wrong: Array[String] = []
	# Saved in the middle of bars, at bar lines, just before a switch and during a stutter.
	for heard: float in [0.5, 3.9, 4.0, 9.25, 15.99, 23.5, 30.0, 41.0, 55.5]:
		var c := make(cue, 11)
		run(c, heard + 0.25)   # scheduled ahead of what is heard, as in a game
		var data := ResumeScript.describe(c, cue, heard, 240.0, "")
		data = JSON.parse_string(JSON.stringify(data))
		var made := compile(cue, 11)
		var from: Dictionary = ResumeScript.read(data, made["compiled"], cue)
		if from.has("error"):
			wrong.append("%s: %s" % [heard, from["error"]])
			continue
		var again := bare(cue, 11)
		again.start_at(from)
		again.process_window(float(from["at"]), float(from["at"]))
		var at: float = from["at"]
		while at < 80.0:
			again.process_window(at, at + 0.5)
			at += 0.5
		var expected: Array = switches(whole).filter(func(s: Array) -> bool: return s[0] > heard)
		var got: Array = switches(again).filter(func(s: Array) -> bool: return s[0] > heard)
		if got != expected:
			wrong.append("%s: %s, expected %s (%s)" % [heard, got.slice(0, 3), expected.slice(0, 3), data])
	check("a resumed cue leaves at the same bar for the same alternative", wrong.is_empty(), "\n".join(wrong))
	var made := compile(cue)
	for bad: Dictionary in [{"visit": -1}, {"visit": 1.5}, {"visit": "1"}, {"timer": 100.0}, {"timer": -1}]:
		check("refused data %s" % bad, ResumeScript.read(bad, made["compiled"], cue).has("error"))
	var by_hand := bare(cue)
	by_hand.start_at(ResumeScript.read({"state": "explore", "bar": 2}, made["compiled"], cue))
	by_hand.process_window(2.0, 5.0)
	check("data by hand: as if it had played that long", times(by_hand) == [4.0], str(switches(by_hand)))
	# Rules turned on in the state: the saved position keeps from when the time counts.
	var c := make(cue)
	c.rules_enabled = false
	run(c, 6.0)
	c.rules_enabled = true
	run(c, 8.0)
	var data := ResumeScript.describe(c, cue, 8.0, 240.0, "")
	var again := bare(cue)
	again.start_at(ResumeScript.read(data, made["compiled"], cue))
	again.process_window(8.0, 11.0)
	check("the time from turning the rules on is saved", data.get("timer") == 6.0 and times(again) == [10.0], str(data) + str(switches(again)))
	# Rules turned on and saved in the same moment: the time is past the position.
	c = make(cue)
	c.rules_enabled = false
	run(c, 10.6)
	c.rules_enabled = true
	data = ResumeScript.describe(c, cue, 10.5, 240.0, "")
	var read: Dictionary = ResumeScript.read(data, made["compiled"], cue)
	again = bare(cue)
	if not read.has("error"):
		again.start_at(read)
		again.process_window(float(read["at"]), 16.0)
	check("rules turned on in what is not yet heard", data.get("timer") == 10.6 and times(again) == [15.0], str(data) + str(read.get("error")) + str(switches(again)))
	# Saved before a switch that is scheduled, with the one after it waiting already, and during a
	# gesture down to its last slice, with a rule that falls due before the switch.
	for kind: String in ["", "stop 1", "stutter 1"]:
		var chain := HEAD + STATES + "transition explore_b -> bridge %s\nafter 2: explore -> explore_b\nafter 1: explore_b -> bridge\nafter 4: bridge -> explore\n" % kind
		var whole_c := make(chain)
		run(whole_c, 12.0)
		var lost: Array[String] = []
		for case: Array in [[1.97, 2.1], [1.0, 2.5], [2.9, 3.1], [2.97, 3.0]]:
			var saved := make(chain)
			run(saved, case[1])
			var position := ResumeScript.describe(saved, chain, case[0], 240.0, "")
			var resumed := bare(chain)
			resumed.start_at(ResumeScript.read(position, compile(chain)["compiled"], chain))
			resumed.process_window(resumed.get_scheduled_to(), 12.0)
			var expected: Array = switches(whole_c).filter(func(s: Array) -> bool: return s[0] > case[0])
			var got: Array = switches(resumed).filter(func(s: Array) -> bool: return s[0] > case[0])
			if got != expected:
				lost.append("%s: %s, expected %s (%s)" % [case, got, expected, position])
		check("no state is skipped, saved within the lookahead %s" % kind, lost.is_empty(), "\n".join(lost))
	var tail := HEAD + STATES + "param q 0..1 = 0\ntransition explore -> explore_b stutter 2\nwhen q > 0.5: explore -> bridge\nafter 4: explore -> explore_b\n"
	var last_slice := make(tail)
	run(last_slice, 3.9)
	data = ResumeScript.describe(last_slice, tail, 3.9, 240.0, "")
	var resumed_tail := bare(tail)
	resumed_tail.start_at(ResumeScript.read(data, compile(tail)["compiled"], tail))
	resumed_tail.set_param("q", 1.0)
	resumed_tail.process_window(3.0, 4.5)
	check("saved in the last slice of a stutter, the switch stays decided", switches(resumed_tail) == [[4.0, "explore", "explore_b"]], str(data) + str(switches(resumed_tail)))
	# What the game asked for last is saved, though an earlier switch is scheduled and not yet heard.
	# [first request (on bar 2), second request, heard, scheduled to]
	for after: String in ["", "after 2: explore -> explore_b\nafter 1: explore_b -> bridge\n"]:
		var asked := HEAD + STATES + after
		var lost: Array[String] = []
		for case: Array in [["explore_b", "bridge", 1.97, 2.1], ["explore_b", "bridge", 1.5, 4.0],
				["explore_b", "explore", 1.97, 2.1], ["bridge", "explore_b", 1.97, 2.1]]:
			for carried_out: bool in [false, true]:
				var live := make(asked)
				run(live, 1.125)
				live.set_state(case[0])
				run(live, case[3])
				live.set_state(case[1])
				if carried_out:
					run(live, case[3] + 2.0)
				var position := ResumeScript.describe(live, asked, case[2], 240.0, "")
				run(live, 20.0)
				var resumed := bare(asked)
				resumed.start_at(ResumeScript.read(position, compile(asked)["compiled"], asked))
				resumed.process_window(resumed.get_scheduled_to(), 20.0)
				if resumed.get_state() != live.get_state():
					lost.append("%s %s: %s, expected %s (%s)" % [case, carried_out, resumed.get_state(), live.get_state(), position])
		check("a request of the game is not lost%s" % (", with after" if after != "" else ""), lost.is_empty(), "\n".join(lost))
	# Asking for the state a rule has scheduled makes it the game's.
	var ruled := HEAD + STATES + "after 2: explore -> explore_b\nafter 1: explore_b -> bridge\n"
	var claimed := make(ruled)
	run(claimed, 3.5)
	claimed.set_state("bridge")
	check("asked for where the music is scheduled", ResumeScript.describe(claimed, ruled, 1.5, 240.0, "").get("to") == "bridge",
			str(ResumeScript.describe(claimed, ruled, 1.5, 240.0, "")))
	# Saved after a "stop" has begun: the switch is decided.
	var winding := tail.replace("stutter 2", "stop 2")
	var wound := make(winding)
	run(wound, 3.0)
	data = ResumeScript.describe(wound, winding, 3.0, 240.0, "")
	check("saved after a stop has begun, the switch is kept", data.get("to") == "explore_b", str(data))
	var plain := make(HEAD + STATES)
	run(plain, 2.0)
	plain.set_state("bridge")
	run(plain, 4.0)
	data = ResumeScript.describe(plain, HEAD + STATES, 4.0, 240.0, "")
	check("a cue without after saves what it did", not data.has("visit") and not data.has("timer"), str(data))

# --- a model of the documented rules, over ticks --------------------------------------------

const TICK := 16   # per bar of 4 beats
const NAMES := ["a", "b", "c"]
const QUANTS := {"now": 1, "beat": 4, "bar": 16, "2 bars": 32}

func test_model() -> void:
	var wrong: Array[String] = []
	var total := 0
	var by_after := 0
	for seed_value: int in 80:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value + 1
		var cue := "param p 0..1 = 0\n"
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
		var afters := 0
		for i: int in rng.randi_range(1, 6):
			if rng.randf() < 0.6:
				var from: String = NAMES[rng.randi_range(0, 2)]
				var targets: Array = NAMES.filter(func(n: String) -> bool: return n != from)
				if rng.randf() < 0.4:
					targets = [targets[rng.randi_range(0, 1)]]
				var time: int = [1, 3, 8, 16, 24, 40][rng.randi_range(0, 5)]
				rules.append({"after": time, "from": from, "targets": targets, "site": afters})
				afters += 1
				cue += "after %s: %s -> %s\n" % [time / float(TICK), from, " | ".join(targets)]
			else:
				var rule := {"above": rng.randf() < 0.5, "wait": [0, 0, 4, 16][rng.randi_range(0, 3)],
						"from": ["a", "b", "c", "*"][rng.randi_range(0, 3)], "to": NAMES[rng.randi_range(0, 2)]}
				rules.append(rule)
				cue += "when p %s 0.5%s: %s -> %s\n" % [">" if rule["above"] else "<",
						" for %s" % (rule["wait"] / float(TICK)) if rule["wait"] > 0 else "", rule["from"], rule["to"]]
		var c := make(cue, seed_value)
		var p := 0.0
		var since: Array = []
		since.resize(rules.size())
		since.fill(-1)
		var state := "a"
		var entry := 0
		var visit := 0
		var pending := {}   # {to, at, rule}
		var expected: Array = []
		var tick := 0
		while tick < 1200:
			if rng.randf() < 0.3:
				p = [0.0, 0.5, 1.0][rng.randi_range(0, 2)]
				c.set_param("p", p)
			if rng.randf() < 0.04:
				var to: String = NAMES[rng.randi_range(0, 2)]
				c.set_state(to)
				if not pending.is_empty() and pending["rule"] >= 0 and pending["to"] == to:
					pending["rule"] = -1
				elif to == state:
					pending = {}
				else:
					pending = {"to": to, "at": ceili(tick / float(quants[state + to])) * quants[state + to], "rule": -1}
			var until := tick + rng.randi_range(1, 60)
			for now: int in range(tick, until):
				for i: int in rules.size():
					if rules[i].has("after"):
						since[i] = 0
						continue
					var holding: bool = p > 0.5 if rules[i]["above"] else p < 0.5
					since[i] = -1 if not holding else (now if since[i] < 0 else since[i])
				if pending.is_empty() or pending["rule"] >= 0:
					if not pending.is_empty() and since[pending["rule"]] < 0:
						pending = {}
					for i: int in rules.size():
						var rule: Dictionary = rules[i]
						if since[i] < 0 or not rule["from"] in ["*", state]:
							continue
						var due: int = entry + rule["after"] if rule.has("after") else maxi(since[i], entry) + rule["wait"]
						if now < maxi(due, entry + maxi(holds[state], 4 if visit > 0 else 0)):
							continue
						var to: String
						if rule.has("after"):
							var targets: Array = rule["targets"]
							var r := CueSignals.hash01(seed_value, ConductorScript.AFTER_SITES + rule["site"], CueFrac.make(visit))
							to = targets[mini(int(r * targets.size()), targets.size() - 1)]
						else:
							to = rule["to"]
						if to == state:
							pending = {}
						elif pending.is_empty() or pending["to"] != to:
							var grid: int = quants[state + to]
							pending = {"to": to, "at": ceili(now / float(grid)) * grid, "rule": i}
						else:
							pending["rule"] = i
						break
				if not pending.is_empty() and pending["at"] == now:
					expected.append([snappedf(now / float(TICK), 0.001), state, pending["to"]])
					if pending["rule"] >= 0 and rules[pending["rule"]].has("after"):
						by_after += 1
					state = pending["to"]
					entry = now
					visit += 1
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
	check("over many switches", total > 500 and by_after > 200, "%d, %d by after" % [total, by_after])

# --- offline --------------------------------------------------------------------------------

func test_render() -> void:
	var result: Dictionary = RendererScript.render("seed 7\n" + CUE,
			{"duration_cycles": 40.0, "sample_rate": 8000, "events": [{"at": 9.0, "set_state": "bridge"}]}, catalog)
	check("it renders", result["ok"], str(result["diagnostics"]))
	var c := make(CUE, 7)
	run(c, 9.0)
	c.set_state("bridge")
	run(c, 40.0)
	var rendered: Array = result["log"].filter(func(e: Dictionary) -> bool: return e["type"] == "switch").map(
			func(e: Dictionary) -> Array: return [snappedf(e["cycle"], 0.001), e["from"], e["to"]])
	var model: Dictionary = TimelineScript.build(result, {})
	check("the timeline shows the switches as the rules' own", model["switches"].size() == rendered.size()
			and model["requests"].any(func(r: Dictionary) -> bool: return r["by_rule"]), str(model["switches"]))
	check("cue_render takes the way the conductor takes", rendered == switches(c) and rendered.size() >= 4, str(rendered) + str(switches(c)))

# --- the editor and CuePlayer (both need the tree) ------------------------------------------

class InTree extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.check_editor(self)
		test.check_player(self)
		test.finish()

func check_editor(at: Node) -> void:
	var highlighter := HighlighterScript.new()
	var keywords := func(line: String) -> int:
		return highlighter.scan(line).filter(func(span: Array) -> bool: return span[1] == "keyword").size()
	check("after is highlighted where it is the word", keywords.call("after 8: a -> b | c@2") == 1 and keywords.call("  after.fast(2)") == 0
			and keywords.call("state after:") == 1, str(highlighter.scan("after 8: a -> b")))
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
	var head := "state calm:\n  s(\"pad\")\nstate fight:\n  s(\"pad\")\n"
	check("completion of after", "after " in offered.call(head + "af¦") and "calm" in offered.call(head + "after 8: ¦")
			and "fight" in offered.call(head + "after 8: calm -> ¦") and "fight" in offered.call(head + "after 8: calm -> calm | ¦")
			and not "*" in offered.call(head + "after 8: ¦"), str(offered.call(head + "after 8: calm -> calm | ¦")))
	code.text = head + "after 8: calm -> fight\n"
	check("hover help", completion.help(code, 4, 1).begins_with("after bars") and completion.help(code, 4, 19).begins_with("state fight"),
			completion.help(code, 4, 1))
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

func start(cp: Node, data: Dictionary = {}) -> void:
	clock = 0
	if data.is_empty():
		cp.play()
	else:
		cp.play_from(data)
	cp._music.latency_sec = 0.0

func check_player(at: Node) -> void:
	var cue := "seed 3\n" + HEAD + STATES + "after 2: explore -> explore_b | bridge\nafter 2: explore_b -> explore | bridge\nafter 2: bridge -> explore | explore_b\n"
	var offline := make(cue, 3)
	run(offline, 30.0)
	var expected: Array = switches(offline).map(func(s: Array) -> Array: return [s[1], s[2], s[0]])
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.load_source(cue)
	check("the player loads the cue", cp.is_loaded(), str(cp.diagnostics))
	drive(cp)
	var got: Array = []
	cp.state_changed.connect(func(from: String, to: String) -> void: got.append([from, to, roundf(cp.get_heard_cycle())]))
	start(cp)
	run_to(cp, 1.0)
	var upcoming: Dictionary = cp.get_upcoming_notes("bass", 4.0)
	check("notes ahead end where after will switch", is_equal_approx(upcoming["until_cycle"], 2.0), str(upcoming["until_cycle"]))
	run_to(cp, 13.0)
	check("the live player takes the way of the offline conductor", got == expected.filter(func(s: Array) -> bool: return s[2] <= 12.0),
			str(got) + str(expected))
	var data: Dictionary = cp.get_position_data()
	got.clear()
	start(cp, data)
	run_to(cp, 29.0)
	check("play_from() goes on the same way", got == expected.filter(func(s: Array) -> bool: return s[2] > 13.0 and s[2] <= 28.0),
			str(got) + str(expected) + str(data))
	# A new version of the running cue: the same state leaves at the same bar, for the same one.
	cp.stop()
	start(cp)
	run_to(cp, 8.5)
	got.clear()
	var newer := cue.replace("note(\"45*4\")", "note(\"46*4\")")
	cp.reload_source(newer)
	run_to(cp, 29.0)
	check("a reload keeps the time and the way", got.map(func(s: Array) -> String: return s[1])
			== expected.filter(func(s: Array) -> bool: return s[2] > 8.5 and s[2] <= 28.0).map(func(s: Array) -> String: return s[1])
			and got.size() > 5, str(got) + str(expected))
	# A reload keeps from when the time counts where the rules were turned on in the state.
	cp.stop()
	var slow := "tempo 240\n" + STATES + "after 4: explore -> explore_b\n"
	cp.load_source(slow)
	drive(cp)
	cp.rules_enabled = false
	got.clear()
	start(cp)
	run_to(cp, 10.0)
	cp.rules_enabled = true
	run_to(cp, 11.0)
	cp.reload_source(slow.replace("\"45*4\"", "\"46*4\""))
	run_to(cp, 17.0)
	check("a reload keeps the time from turning the rules on", got.size() == 1 and got[0][2] == 15.0, str(got))
	# A request of the game within the lookahead or after prebuffer() is saved, with and without after.
	var states := "tempo 120\n" + STATES
	for after: String in ["", "after 16: explore_b -> explore\n"]:
		for case: Array in [[1.97, 0.0, "bridge"], [1.5, 5.0, "bridge"], [1.97, 0.0, "explore"]]:
			cp.stop()
			cp.load_source(states + after)
			drive(cp)
			start(cp)
			run_to(cp, 1.0)
			cp.set_state("explore_b")
			run_to(cp, case[0])
			if case[1] > 0.0:
				cp.prebuffer(case[1])
			cp.set_state(case[2])
			var asked: Dictionary = cp.get_position_data()
			cp.stop()
			start(cp, asked)
			run_to(cp, 8.0)
			check("play_from() ends where the game asked, %s%s" % [case, " with after" if after != "" else ""], cp.get_state() == case[2],
					cp.get_state() + str(asked))
	# Saved through the player within its lookahead and after prebuffer(), with a stutter: what is
	# heard next is the same.
	var chain := "tempo 120\n" + STATES + "transition explore_b -> bridge stutter 1\nafter 2: explore -> explore_b\nafter 1: explore_b -> bridge\n"
	for ahead: float in [0.0, 5.0]:
		cp.stop()
		cp.load_source(chain)
		drive(cp)
		start(cp)
		run_to(cp, 1.0 if ahead > 0.0 else 1.97)
		if ahead > 0.0:
			cp.prebuffer(ahead)
		var saved: Dictionary = cp.get_position_data()
		cp.stop()
		got.clear()
		start(cp, saved)
		run_to(cp, 5.0)
		check("play_from() skips no state, %s ahead" % ahead, got.map(func(s: Array) -> String: return s[1]) == ["explore_b", "bridge"],
				str(got) + str(saved))
	cp.stop()
	cp.free()
