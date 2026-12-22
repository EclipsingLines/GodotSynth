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
	_test_cost_rules()
	_test_limit_sets()
	_test_estimates()
	_test_work()
	_test_messages()
	_test_headroom()
	_test_player()
	_test_tempo()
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
	# A cheap link: a hundred rev() calls are within the depth but not the work limit.
	var chain := func(n: int) -> String: return _state("s(\"hat\")" + ".degrade()".repeat(n))
	_limit("chain length", "E_LIMIT_DEPTH", chain.call(v.MAX_DEPTH - 10), chain.call(v.MAX_DEPTH))
	var lets := func(n: int) -> String:
		var text := "let v0 = s(\"hat\")\n"
		for i: int in range(1, n):
			text += "let v%d = v%d.degrade()\n" % [i, i - 1]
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
		head + "stinger x: s(\"hat*512\")\n", head + "stinger x: s(\"hat*513\")\n")
	# ply() loops over every slice in every window, so a large one is too slow
	# long before it is too dense.
	_limit("ply loop per window", "E_LIMIT_COMPLEXITY",
		_state("s(\"hat\").ply(64)"), _state("s(\"hat\").ply(400)"))
	_limit("slow by a range that cannot reach 0", "E_LIMIT_DENSITY",
		"param d 0..10 = 1\n" + _state("s(\"hat\").slow(game(\"d\").range(1, 4))"),
		"param d 0..10 = 1\n" + _state("s(\"hat\").slow(game(\"d\").range(0, 4))"))
	_limit("query work", "E_LIMIT_COMPLEXITY",
		_state("s(\"hat*100\").gain(sine)"), _state("s(\"hat*100\").gain(s(\"hat*100\").struct(\"1\"))"))
	var chain_at := func(bpm: int) -> String: return "tempo %d 1/4\n" % bpm + _state("s(\"hat*200\").rev().rev()")
	_limit("work per second", "E_LIMIT_COMPLEXITY", chain_at.call(240), chain_at.call(1000))
	# A slow cue is charged for the rate a game may speed it up to.
	_limit("work per second of a slow cue", "E_LIMIT_COMPLEXITY",
		"tempo 30\n" + _state("s(\"hat\").struct(\"1\")"), "tempo 30\n" + _state("s(\"hat*400\").struct(\"1\")"))
	var players := func(states: int) -> String:
		var text := "let x = s(\"hat kick lead arp\")\n"
		for i: int in range(states):
			text += "state s%d:\n  x\n" % i
		return text
	# A small count and many pieces: only what is built for each piece is heavy.
	_limit("objects built per piece", "E_LIMIT_COMPLEXITY",
		_state("s(\"hat\").iter(\"<2 3>*200\")"), _state("s(\"hat\").iter(\"<40 39>*200\")"))
	_limit("players", "E_LIMIT_PLAYERS", players.call(v.MAX_PLAYERS / 4), players.call(v.MAX_PLAYERS / 4 + 1))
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
	_limit("one signal time factor on a fine grid", "E_LIMIT_RESOLUTION",
		_state("s(\"hat*64\").fast(sine.range(1, 2))"), _state("s(\"hat\").slow(2000).fast(sine.range(1, 2))"))
	_limit("nested signal time factors", "E_LIMIT_RESOLUTION",
		_state("s(\"hat\").fast(sine.range(1, 2))"),
		_state("s(\"hat\").fast(sine.range(1, 2)).fast(tri.range(1, 2))"))
	_limit("slow by a signal that reaches 0", "E_LIMIT_DENSITY",
		_state("s(\"hat\").slow(sine.range(1, 4))"), _state("s(\"hat\").slow(sine)"))
	_limit("tempo", "E_LIMIT_TEMPO",
		"tempo %d %d/4\n" % [v.MAX_BPM, v.MAX_BEATS] + head, "tempo %d\n" % (v.MAX_BPM + 1) + head)


## Every method and constructor has its own cost rule.
func _test_cost_rules() -> void:
	var missing := CueCost.missing_rules(CueLib.FUNCTIONS.keys())
	check("every function has a cost rule", missing.is_empty(), str(missing))
	check("a function without a cost rule is found",
		Array(CueCost.missing_rules(["plyTwice"])) == ["plyTwice"])


## tests/fixtures/cue_limit_sets.gd: cues a musician would write, all accepted,
## and cues that would freeze a game, all rejected. Counts and verdicts only.
func _test_limit_sets() -> void:
	var sets := _limit_sets()
	var musical: Array = sets.get_script_constant_map()["MUSICAL"]
	var hostile: Array = sets.get_script_constant_map()["HOSTILE"]
	check("limit sets are large enough", musical.size() >= 60 and hostile.size() >= 60,
		"%d musical, %d hostile" % [musical.size(), hostile.size()])
	for case: Array in musical:
		var got := _first_error(sets.expand(case[1]))
		check("musical " + case[0], got == "ok", got)
	for case: Array in hostile:
		var got := _first_error(sets.expand(case[2])).get_slice(" ", 0)
		check("hostile " + case[0], got == case[1], "expected %s, got %s" % [case[1], got])


func _limit_sets() -> GDScript:
	var path := ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/cue_limit_sets.gd")
	var script := GDScript.new()
	script.source_code = FileAccess.get_file_as_string(path)
	script.reload()
	return script


## Cues whose pieces or work a count of onsets alone would miss: what each
## query really returns stays within the estimate.
func _test_estimates() -> void:
	var cases := {
		"segment over a dense source": "s(\"hat*64\").segment(1)",
		"struct over a dense source": "s(\"hat*64\").struct(\"1\").ply(3)",
		"mask with a dense rhythm": "s(\"hat\").mask(\"1*64\")",
		"euclid over a dense source": "s(\"hat*64\").euclid(1, 1)",
		"patterned speed": "s(\"hat*16\").fast(\"2 3\".fast(8).segment(1))",
		"patterned ply with two grids": "s(\"hat snare arp\").ply(\"<51 50>*109\")",
		"odd speed of a lopsided pattern": "cat(s(\"hat*32\"), silence).fast(1.5)",
		"shift of a lopsided pattern": "cat(s(\"hat*32\"), silence).late(0.5)",
		"nested every": "s(\"hat*16\").every(\"<2 3>*4\", iter(4)).sometimesBy(\"0.5 0.2\", ply(3))",
	}
	for name: String in cases:
		var source := _state(cases[name])
		var parsed := CueParser.parse(source)
		var estimate: float = CueCost.measure(parsed["ast"])["patterns"]["state a"]["pieces"]
		var pattern: CuePattern = CueLib.compile(parsed["ast"], 0)["states"]["a"]
		var most := 0
		for cycle: int in range(4):
			most = maxi(most, pattern.query_arc(CueFrac.make(cycle), CueFrac.make(cycle + 1)).size())
		check("pieces within the estimate: " + name, most <= estimate, "%d pieces, estimate %d" % [most, estimate])


## The estimate of work against the steps a query really takes, counted and
## never timed. Each cue is small enough to be accepted, and repeats something
## per hap, per piece or per level.
func _test_work() -> void:
	var cats := "let w0 = s(\"hat*64\")\n"
	for i: int in range(1, 25):
		cats += "let w%d = cat(w%d, w%d)\n" % [i, i - 1, i - 1]
	var seqs := "let w0 = s(\"hat*64\")\n"
	for i: int in range(1, 25):
		seqs += "let w%d = seq(w%d)\n" % [i, i - 1]
	var notes := "let w0 = n(\"0*64\")\n"
	for i: int in range(1, 25):
		notes += "let w%d = n(w%d)\n" % [i, i - 1]
	var cases := {
		"struct over a fragmented rhythm": _state("s(\"hat*24\").struct(\"1\".mask(\"1*96\"))"),
		"cat ladder": cats + _state("w24"),
		"seq ladder": seqs + _state("w24"),
		"n of n": notes + _state("w24.s(\"arp\")"),
		"degradeBy chain": _state("s(\"hat*64\")" + ".degradeBy(0)".repeat(24)),
		"mini degrade chain": _state("s(\"hat*64%s\")" % "?0".repeat(24)),
		"range chain": _state("s(\"hat*64\").gain(1)" + ".range(0, 1)".repeat(24)),
		"palindrome chain": _state("s(\"hat*64\")" + ".palindrome()".repeat(24)),
		"long pulses of a patterned euclid": _state("s(\"hat*24\").struct(\"1\".euclid(1, \"<1 64>\").mask(\"1*64\"))"),
		"long events of a patterned ply": _state("s(\"hat*200\").struct(\"1\".mask(\"1*64\").ply(\"<1 16>\"))"),
		"long events of a patterned run": _state("s(\"hat*200\").struct(run(\"<2 64>\").add(1).mask(\"1*64\"))"),
		"uneven source in a sampled struct": _state("s(\"hat*16 ~ ~ ~\").gain(s(\"hat*64 ~ ~ ~\").struct(\"1*4\"))"),
	}
	for name: String in cases:
		var parsed := CueParser.parse(cases[name])
		var figures: Dictionary = CueCost.measure(parsed["ast"])["patterns"]["state a"]
		CuePattern.count_work = true
		var pattern: CuePattern = CueLib.compile(parsed["ast"], 0)["states"]["a"]
		var over := CueFuzzer.small_query_work(pattern, figures)
		CuePattern.work_done = 0
		pattern.query_arc(CueFrac.zero(), CueFrac.one())
		var steps := CuePattern.work_done
		CuePattern.count_work = false
		check("work within the estimate: " + name,
			over == "" and steps > 0 and steps <= CueFuzzer.WORK_FACTOR * figures["work"] + CueFuzzer.WORK_SLACK,
			"%d steps in a cycle, estimate %d; %s" % [steps, figures["work"], over])


func _test_messages() -> void:
	var text := "state a:\n  s(\"kick\")\n  s(\"hat*600\")\n"
	var diagnostics := CueValidator.validate(CueParser.parse(text)["ast"], fuzzer.catalog.validator_catalog())
	var message: String = diagnostics[0]["message"] if diagnostics.size() == 1 else str(diagnostics)
	check("a limit message names the heaviest layer and the figure",
		diagnostics.size() == 1 and diagnostics[0]["line"] == 3 and message.contains("about 610 events")
		and message.contains("limit 512") and message.contains("line 3"), message)
	text = "param x 1..2 = 1\n" + _state("s(\"hat*16\").off(0.333, gain(0.5)).fast(game(\"x\"))")
	diagnostics = CueValidator.validate(CueParser.parse(text)["ast"], fuzzer.catalog.validator_catalog())
	message = diagnostics[0]["message"] if diagnostics.size() == 1 else str(diagnostics)
	check("a resolution message names the decimal and a rounder one",
		message.contains("0.333 alone") and message.contains("such as 0.3125"), message)
	text = text.replace("off(0.333, gain(0.5))", "late(\"0 0.021\".fast(8))")
	diagnostics = CueValidator.validate(CueParser.parse(text)["ast"], fuzzer.catalog.validator_catalog())
	message = diagnostics[0]["message"] if diagnostics.size() == 1 else str(diagnostics)
	check("a resolution message names a decimal inside a patterned argument",
		message.contains("0.021 alone"), message)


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
		# The work per second follows real time, so its margin is what is left
		# below a share of a debug build's real time: at least 1.4.
		check("headroom of the work per second " + path.get_file(),
			cost["load"] * 1.4 <= v.MAX_WORK_PER_SECOND, str(cost["load"]))
		check("headroom " + path.get_file(), source.length() * 4 <= v.MAX_SOURCE_LENGTH
			and cost["events"] * 4 <= v.MAX_EVENTS_PER_CYCLE and cost["work"] * 4 <= v.MAX_QUERY_WORK
			and cost["size"] * 4 <= v.MAX_PATTERN_SIZE and cost["resolution"] * 4 <= v.MAX_TIME_RESOLUTION
			and cost["players"] * 4 <= v.MAX_PLAYERS
			and cost["depth"] * 4 <= v.MAX_DEPTH, "length %d, %s" % [source.length(), cost])


## set_tempo() must not speed a heavy cue past the work limit.
func _test_tempo() -> void:
	var player := CuePlayer.new()
	player.load_source(_state("s(\"hat\")"))
	check("a light cue takes any tempo", player.set_tempo(CuePlayer.MAX_TEMPO_BPM))
	player.load_source("tempo 120 1/4\n" + _state("s(\"hat*400\").rev().rev()"))
	check("a heavy cue refuses a tempo past the work limit",
		player.is_loaded() and player.set_tempo(240.0) and not player.set_tempo(1000.0)
		and is_equal_approx(player.get_tempo(), 240.0), str(player.get_tempo()))
	player.free()


## A rejected cue must leave the player unloaded, with the diagnostic.
func _test_player() -> void:
	var player := CuePlayer.new()
	var diagnostics := player.load_source(_state("s(\"hat!1000000000\")"))
	check("player rejects a cue past a limit",
		not player.is_loaded() and diagnostics.size() == 1 and diagnostics[0]["code"] == "E_LIMIT_REPEAT",
		str(diagnostics))
	player.free()
