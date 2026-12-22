extends SceneTree
# A fixed-seed slice of the cue fuzzer, its regression cases and one test per
# safety limit. Every pass criterion is a count, never a time, and nothing here
# starts a child process; tools/cue_fuzz.gd is the long run that also finds hangs.
# Run: bash tests/verify.sh --no-build tests/test_cue_fuzz.gd
# Exits with code 0 when every check passes, 1 otherwise.

const SEED := 20260101
const CASES := 320

var failures: Array[String] = []
var fuzzer: CueFuzzer


func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)


func _initialize() -> void:
	fuzzer = CueFuzzer.new()
	_test_generator()
	_test_slice()
	_test_regressions()
	_test_minimise()
	_test_limits()
	_test_headroom()
	_test_player()
	fuzzer.close()
	quit(0 if failures.is_empty() else 1)


func _test_generator() -> void:
	var grammar := fuzzer.get_grammar()
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	var rejected := ""
	for i: int in range(40):
		var text := grammar.generate(rng, rng.randi_range(2, 14))
		if not grammar.accepts(text):
			rejected = text
			break
	check("generate stays in the grammar", rejected == "", JSON.stringify(rejected))
	var shallow := grammar.generate(rng, 0)
	check("generate ends at depth 0", grammar.accepts(shallow), JSON.stringify(shallow))
	rng.seed = 7
	var first := grammar.generate(rng, 12)
	rng.seed = 7
	check("generate is repeatable", grammar.generate(rng, 12) == first)
	var left := CueGbnf.load_grammar("root ::= root \"a\" | \"b\"\n")
	check("generate ends on left recursion", left.accepts(left.generate(rng, 5)))


func _test_slice() -> void:
	var valid := {}
	var total := {}
	var failed: Array[String] = []
	for index: int in range(CASES):
		var kind := CueFuzzer.kind_of(index)
		var source := fuzzer.case_source(SEED, index)
		var result := fuzzer.run_case(source, kind == "grammar")
		total[kind] = int(total.get(kind, 0)) + 1
		valid[kind] = int(valid.get(kind, 0)) + (1 if result["valid"] else 0)
		if result["failure"] != "":
			failed.append("case %d: %s %s" % [index, result["failure"], result["detail"]])
	print("valid per kind: %s of %s" % [valid, total])
	check("fuzz slice has no failures", failed.is_empty(), "\n".join(failed.slice(0, 5)))
	check("typed programs are often valid", int(valid["program"]) * 3 >= int(total["program"]), str(valid))
	check("weighted derivations are often valid", int(valid["weighted"]) * 4 >= int(total["weighted"]), str(valid))


## tests/cue_corpus/fuzz: each case names its expected result on the first line.
## The files end in .case, not .cue, so that the corpus counts of other tests
## stay what they are.
func _test_regressions() -> void:
	var dir := ProjectSettings.globalize_path("res://").path_join("../tests/cue_corpus/fuzz")
	var names := Array(DirAccess.get_files_at(dir))
	names.sort()
	check("regression cases found", names.size() >= 13, str(names.size()))
	for name: String in names:
		var source := FileAccess.get_file_as_string(dir.path_join(name))
		var expected := source.get_slice("\n", 0).trim_prefix("// expect: ").strip_edges()
		var result := fuzzer.run_case(source)
		var got := _first_error(source)
		check("regression " + name, got == expected and result["failure"] == "",
			"expected %s, got %s %s" % [expected, got, result["failure"]])


func _test_minimise() -> void:
	var still_fails := func(text: String) -> bool: return text.contains("late(9)")
	var small := CueFuzzer.minimise("state a:\n  s(\"hat\").rev().late(9)\n  s(\"kick\")\n", still_fails)
	check("minimise keeps only what fails", small == "late(9)", JSON.stringify(small))


## "ok", or "CODE line:col" of the first error.
func _first_error(source: String) -> String:
	var parsed := CueParser.parse(source)
	var diagnostics: Array = parsed["diagnostics"]
	if parsed["ok"]:
		diagnostics = CueValidator.validate(parsed["ast"], fuzzer.catalog.validator_catalog())
	for d: Dictionary in diagnostics:
		if d["severity"] == "error":
			return "%s %d:%d" % [d["code"], d["line"], d["col"]]
	return "ok"


func _code(source: String) -> String:
	return _first_error(source).get_slice(" ", 0)


func _state(expr: String) -> String:
	return "state a:\n  %s\n" % expr


## `within` must be accepted and `past` rejected with `code`.
func _limit(name: String, code: String, within: String, past: String) -> void:
	var accepted := _code(within)
	var rejected := _code(past)
	check("limit " + name, accepted == "ok" and rejected == code,
		"within: %s, past: %s" % [accepted, rejected])


func _test_limits() -> void:
	var v := CueValidator
	var head := _state("s(\"hat\")")
	_limit("source length", "E_LIMIT_SOURCE",
		head + "/".repeat(v.MAX_SOURCE_LENGTH - head.length()),
		head + "/".repeat(v.MAX_SOURCE_LENGTH - head.length() + 1))

	var wrap := func(n: int) -> String: return _state("(".repeat(n) + "s(\"hat\")" + ")".repeat(n))
	# The call and its string argument are the last two levels.
	_limit("expression nesting", "E_LIMIT_DEPTH", wrap.call(v.MAX_NESTING - 2), wrap.call(v.MAX_NESTING - 1))
	var brackets := func(n: int) -> String: return _state("s(\"%shat%s\")" % ["[".repeat(n), "]".repeat(n)])
	_limit("bracket nesting", "E_LIMIT_DEPTH", brackets.call(v.MAX_NESTING), brackets.call(v.MAX_NESTING + 1))
	var chain := func(n: int) -> String: return _state("s(\"hat\")" + ".rev()".repeat(n))
	_limit("chain length", "E_LIMIT_DEPTH", chain.call(v.MAX_DEPTH - 10), chain.call(v.MAX_DEPTH))
	var lets := func(n: int) -> String:
		var text := "let v0 = s(\"hat\")\n"
		for i: int in range(1, n):
			text += "let v%d = v%d.rev()\n" % [i, i - 1]
		return text + _state("v%d" % (n - 1))
	_limit("depth through lets", "E_LIMIT_DEPTH", lets.call(v.MAX_DEPTH - 10), lets.call(v.MAX_DEPTH + 1))

	_limit("repeat count", "E_LIMIT_REPEAT",
		_state("s(\"hat\").iter(%d)" % v.MAX_REPEAT), _state("s(\"hat\").iter(%d)" % (v.MAX_REPEAT + 1)))
	_limit("number size", "E_LIMIT_NUMBER",
		_state("s(\"hat\").gain(%d)" % v.MAX_NUMBER), _state("s(\"hat\").gain(%d)" % (v.MAX_NUMBER + 1)))
	_limit("statement number size", "E_LIMIT_NUMBER",
		head + "transition a -> a fade %d\n" % v.MAX_NUMBER,
		head + "transition a -> a fade %d0\n" % v.MAX_NUMBER)
	_limit("events per cycle", "E_LIMIT_DENSITY",
		_state("s(\"hat*%d\")" % v.MAX_EVENTS_PER_CYCLE), _state("s(\"hat*%d\")" % (v.MAX_EVENTS_PER_CYCLE + 1)))
	_limit("events across layers", "E_LIMIT_DENSITY",
		"state a:\n  s(\"hat*256\")\n  s(\"hat*256\")\n", "state a:\n  s(\"hat*256\")\n  s(\"hat*257\")\n")
	var voices := "stack(%s)" % ", ".join(["sine", "sine", "sine", "sine", "sine", "sine", "sine", "sine"])
	_limit("events through a polyphonic mask", "E_LIMIT_DENSITY",
		_state("s(\"hat*64\").mask(%s)" % voices), _state("s(\"hat*65\").mask(%s)" % voices))
	_limit("events of a stinger", "E_LIMIT_DENSITY",
		head + "stinger x: s(\"hat\").ply(512)\n", head + "stinger x: s(\"hat\").ply(513)\n")
	_limit("query work", "E_LIMIT_COMPLEXITY",
		_state("s(\"hat*100\").gain(sine)"), _state("s(\"hat*100\").gain(s(\"hat*100\").gain(sine))"))
	_limit("long events", "E_LIMIT_COMPLEXITY",
		_state("s(\"hat\").segment(0.01)"), _state("s(\"hat\").segment(0.0001)"))
	var ladder := func(n: int) -> String:
		var text := "let v0 = s(\"hat!1000\")\n"
		for i: int in range(1, n):
			text += "let v%d = s(\"hat!1000\")\n" % i
		return text + head
	_limit("objects built", "E_LIMIT_COMPLEXITY", ladder.call(19), ladder.call(21))
	_limit("time resolution", "E_LIMIT_RESOLUTION",
		_state("s(\"hat\").slow(%d)" % 5000), _state("s(\"hat\").slow(%d)" % 40000000))
	_limit("slow by a signal that reaches 0", "E_LIMIT_DENSITY",
		_state("s(\"hat\").slow(sine.range(1, 4))"), _state("s(\"hat\").slow(sine)"))
	_limit("tempo", "E_LIMIT_TEMPO",
		"tempo %d %d/4\n" % [v.MAX_BPM, v.MAX_BEATS] + head, "tempo %d\n" % (v.MAX_BPM + 1) + head)


## Every real cue stays at least a factor of 4 inside the limits.
func _test_headroom() -> void:
	var dir := ProjectSettings.globalize_path("res://").path_join("../tests/cue_corpus/valid")
	var files: Array[String] = ["res://addons/godot_synth/cue/demo/forest_demo.cue"]
	for name: String in DirAccess.get_files_at(dir):
		files.append(dir.path_join(name))
	var v := CueValidator
	for path: String in files:
		var source := FileAccess.get_file_as_string(path)
		var parsed := CueParser.parse(source)
		# The corpus files are written for the fixture catalog, so only the
		# limits are looked at here.
		var cost := CueCost.measure(parsed["ast"])
		check("headroom " + path.get_file(), source.length() * 4 <= v.MAX_SOURCE_LENGTH
			and cost["events"] * 4 <= v.MAX_EVENTS_PER_CYCLE and cost["work"] * 4 <= v.MAX_QUERY_WORK
			and cost["size"] * 4 <= v.MAX_PATTERN_SIZE and cost["resolution"] * 4 <= v.MAX_TIME_RESOLUTION
			and cost["depth"] * 4 <= v.MAX_DEPTH, "length %d, %s" % [source.length(), cost])


## A rejected cue must leave the player unloaded, with the diagnostic.
func _test_player() -> void:
	var player := CuePlayer.new()
	var diagnostics := player.load_source(_state("s(\"hat!1000000000\")"))
	check("player rejects a cue past a limit",
		not player.is_loaded() and diagnostics.size() == 1 and diagnostics[0]["code"] == "E_LIMIT_REPEAT",
		str(diagnostics))
	player.free()
