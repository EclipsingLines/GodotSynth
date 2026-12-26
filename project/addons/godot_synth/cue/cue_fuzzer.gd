class_name CueFuzzer
extends RefCounted
## Grammar-driven fuzzer for the cue language; tools/cue_fuzz.gd is the CLI.
##
## Case `index` of seed `seed` is always the same text. There are four kinds:
## "grammar" (derivation from cue.gbnf, half of them with known names),
## "weighted" (a program skeleton filled with derivations, mostly valid),
## "program" (typed generator) and "mutation" (byte changes to the valid corpus).
##
## run_case() checks one source in this process. GDScript cannot catch its own
## errors, so they are read from an engine Logger; a hang or a crash can only be
## seen from outside, which is what the CLI's child processes are for.

const GRAMMAR_PATH: String = "res://addons/godot_synth/cue/cue.gbnf"
const CUE_DIR: String = "res://addons/godot_synth/cue/"
const QUERY_CYCLES: int = 8
const WINDOW_CYCLES: int = 2
const WINDOWS_PER_CYCLE: int = 32
## The windows check queries everything 64 times over, so it skips cues whose
## heaviest part has more events or query work than this.
const MAX_WINDOWED_EVENTS: int = 128
const MAX_WINDOWED_WORK: int = 500
## The steps really counted (CuePattern.work_done) may be this many times the
## estimate, plus the slack: a work unit is a time, and one hap passes a few
## pattern layers in it. Simple cues reach about 4.
const WORK_FACTOR: float = 6.0
const WORK_SLACK: float = 24.0
const KINDS: Array[String] = ["program", "program", "program", "program", "grammar", "weighted", "mutation", "mutation"]

const SIGNALS: Array[String] = ["sine", "saw", "tri", "square", "rand", "perlin"]
## Methods whose arguments decide, per queried span, when or which events happen.
const SPAN_ARG_METHODS: Array[String] = [
	"fast", "slow", "early", "late", "ply", "segment", "iter", "euclid", "euclidRot",
	"every", "off", "degradeBy", "sometimesBy", "someCyclesBy", "run", "irand",
]


## Collects script errors and push_error calls raised while cue scripts run.
class ErrorLog extends Logger:
	var messages: PackedStringArray = []
	var _mutex := Mutex.new()

	func _log_message(_message: String, _error: bool) -> void:
		pass

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == Logger.ERROR_TYPE_WARNING:
			return
		var text := rationale if rationale != "" else code
		var where := "%s %s:%d" % [function, file.get_file(), line]
		var from_cue := file.begins_with(CUE_DIR)
		for trace: ScriptBacktrace in script_backtraces:
			if trace.get_frame_count() > 0 and not from_cue:
				for i: int in range(trace.get_frame_count()):
					if trace.get_frame_file(i).begins_with(CUE_DIR):
						from_cue = true
						where = "%s %s:%d" % [trace.get_frame_function(i), trace.get_frame_file(i).get_file(), trace.get_frame_line(i)]
						break
		if not from_cue and error_type != Logger.ERROR_TYPE_SCRIPT:
			return
		_mutex.lock()
		if messages.size() < 8:
			messages.append(text + " | " + where)
		_mutex.unlock()

	func take() -> PackedStringArray:
		_mutex.lock()
		var out := messages
		messages = PackedStringArray()
		_mutex.unlock()
		return out


var catalog: CueCatalog
var log := ErrorLog.new()
## Time limit in milliseconds for querying one pattern's 8 cycles, 0 for none.
## Only the CLI sets it.
var budget_ms: int = 0
var _grammar: CueGbnf
var _validator_catalog: Dictionary
var _corpus: PackedStringArray = []
var _rng := RandomNumberGenerator.new()
var _lets: Array[String] = []
var _transform_lets: Array[String] = []
var _params: Array[String] = []
var _states: Array[String] = []
var _keyed: bool = false   # the program being made has a key in its file
var _chorded: bool = false # and chords


func _init(corpus_dir: String = "") -> void:
	catalog = CueCatalog.load_default()
	_validator_catalog = catalog.validator_catalog()
	_grammar = CueGbnf.load_grammar(FileAccess.get_file_as_string(GRAMMAR_PATH))
	var dir := corpus_dir
	if dir == "":
		dir = ProjectSettings.globalize_path("res://").path_join("../tests/cue_corpus/valid")
	var names := Array(DirAccess.get_files_at(dir))
	names.sort()
	for name: String in names:
		if name.ends_with(".cue"):
			_corpus.append(FileAccess.get_file_as_string(dir.path_join(name)))
	OS.add_logger(log)


func close() -> void:
	OS.remove_logger(log)


func get_grammar() -> CueGbnf:
	return _grammar


static func kind_of(index: int) -> String:
	return KINDS[index % KINDS.size()]


func case_source(seed: int, index: int) -> String:
	_rng.seed = hash("%d/%d" % [seed, index])
	match kind_of(index):
		"grammar":
			# Every other one with known names in place of random identifiers.
			var hook := _hook if _chance(0.5) else Callable()
			return _grammar.generate(_rng, _rng.randi_range(4, 24), "root", hook)
		"weighted":
			return _weighted()
		"mutation":
			return _mutate()
	return _program()


# Checks.

## Runs every check that applies to `source`. Returns
## {failure: "" or "<check>: <reason>", detail: String, valid: bool}.
## `must_parse` is set for text the grammar generated.
func run_case(source: String, must_parse: bool = false) -> Dictionary:
	log.take()
	var result := _checks(source, must_parse)
	CuePattern.count_work = false
	var errors := log.take()
	if not errors.is_empty():
		# A script error explains whatever else the case then got wrong.
		var check: String = result["stage"]
		result["failure"] = "%s: script error: %s" % [check, _normalise(errors[0])]
		result["detail"] = "\n".join(errors)
	return result


func _checks(source: String, must_parse: bool) -> Dictionary:
	var out := {"failure": "", "detail": "", "valid": false, "stage": "parse"}
	var parsed: Dictionary = CueParser.parse(source)
	var lines := source.replace("\r", "").split("\n")
	for d: Dictionary in parsed["diagnostics"]:
		if not _position_ok(d, lines):
			return _failed(out, "parse: diagnostic position outside the source", str(d))
	if not bool(parsed["ok"]):
		var first: Dictionary = parsed["diagnostics"][0]
		if must_parse and not String(first["code"]).begins_with("E_LIMIT"):
			return _failed(out, "grammar: generated text does not parse", str(first))
		return out
	var ast: Dictionary = parsed["ast"]
	out["stage"] = "validate"
	var diagnostics := CueValidator.validate(ast, _validator_catalog)
	var has_error := false
	for d: Dictionary in diagnostics:
		if not _position_ok(d, lines):
			return _failed(out, "validate: diagnostic position outside the source", str(d))
		has_error = has_error or String(d["severity"]) == "error"
	if has_error or not log.messages.is_empty():
		return out
	out["valid"] = true
	out["stage"] = "compile"
	CuePattern.count_work = true
	var compiled: Dictionary = CueLib.compile(ast, 0)
	if not (compiled["errors"] as Array).is_empty():
		var e: Dictionary = compiled["errors"][0]
		return _failed(out, "compile: valid program does not compile: " + _normalise(String(e["message"])), str(e))
	out["stage"] = "query"
	var playing := _playing_patterns(compiled)
	var estimates: Dictionary = CueCost.measure(ast)["patterns"]
	var params: Dictionary = {}
	for name: String in compiled["params"]:
		params[name] = float(compiled["params"][name]["default"])
	for label: String in playing:
		var pattern: CuePattern = playing[label]
		var started := Time.get_ticks_msec()
		var bound: float = estimates[label]["pieces"]
		var work: float = estimates[label]["work"]
		for cycle: int in range(QUERY_CYCLES):
			CuePattern.work_done = 0
			var haps := pattern.query_arc(CueFrac.make(cycle), CueFrac.make(cycle + 1), {"params": params})
			if CuePattern.work_done > WORK_FACTOR * work + WORK_SLACK:
				return _failed(out, "query: more work than estimated",
					"%s: %d steps in cycle %d, estimate %d" % [label, CuePattern.work_done, cycle, int(work)])
			# Onsets and fragments alike: whatever follows runs once for each.
			if haps.size() > bound:
				return _failed(out, "query: more pieces than estimated",
					"%s: %d pieces in cycle %d, estimate %d" % [label, haps.size(), cycle, int(bound)])
			var onsets: Array = haps.filter(func(h: CueHap) -> bool: return h.has_onset())
			# The limit the validator promised: an estimate below the real count fails here.
			if onsets.size() > CueValidator.MAX_EVENTS_PER_CYCLE:
				return _failed(out, "query: over the event budget", "%s: %d onsets in cycle %d" % [label, onsets.size(), cycle])
			if not log.messages.is_empty():
				return out
		var over := small_query_work(pattern, estimates[label], {"params": params})
		if over != "":
			return _failed(out, "query: more work than estimated", "%s: %s" % [label, over])
		if budget_ms > 0 and Time.get_ticks_msec() - started > budget_ms:
			return _failed(out, "query: over the time budget", "%s: %d ms" % [label, Time.get_ticks_msec() - started])
	out["stage"] = "conduct"
	_conduct(ast, compiled)
	if not log.messages.is_empty():
		return out
	out["stage"] = "windows"
	var cost := CueCost.measure(ast)
	if not _depends_on_span(ast) and cost["events"] <= MAX_WINDOWED_EVENTS and cost["work"] <= MAX_WINDOWED_WORK:
		for label: String in playing:
			var difference := _window_difference(playing[label], {"params": params})
			if difference != "":
				return _failed(out, "windows: small queries differ from one large query", "%s: %s" % [label, difference])
	return out


## Compares the steps of small queries with the estimate, for a pattern compiled
## while CuePattern.count_work was on: instants, and one cycle in as many windows
## as a scheduler asks for in a second. "" when both are inside it.
static func small_query_work(pattern: CuePattern, figures: Dictionary, controls: Dictionary = {}) -> String:
	var instant: float = figures["window_work"]
	for i: int in range(16):
		var at := CueFrac.make(i, 16)
		CuePattern.work_done = 0
		pattern.query_arc(at, at, controls)
		if CuePattern.work_done > WORK_FACTOR * instant + WORK_SLACK:
			return "%d steps at instant %s, estimate %d" % [CuePattern.work_done, at, int(instant)]
	var windows := CueValidator.WINDOWS_PER_SECOND
	var all: float = figures["work"] + windows * instant
	CuePattern.work_done = 0
	for i: int in range(windows):
		pattern.query_arc(CueFrac.make(i, windows), CueFrac.make(i + 1, windows), controls)
	if CuePattern.work_done > WORK_FACTOR * all + WORK_SLACK:
		return "%d steps in a cycle of windows, estimate %d" % [CuePattern.work_done, int(all)]
	return ""


func _failed(out: Dictionary, failure: String, detail: String) -> Dictionary:
	out["failure"] = failure
	out["detail"] = detail
	return out


static func _position_ok(d: Dictionary, lines: PackedStringArray) -> bool:
	var line := int(d.get("line", 0))
	var col := int(d.get("col", 0))
	# The parser appends a newline, so the position after the last line exists.
	if line < 1 or line > lines.size() + 1:
		return false
	var length := lines[line - 1].length() if line <= lines.size() else 0
	return col >= 1 and col <= length + 2


static func _normalise(message: String) -> String:
	var digits := RegEx.create_from_string("\\d+")
	var quoted := RegEx.create_from_string("'[^']*'")
	var text := message.get_slice(" | ", 0)
	var where := message.get_slice(" | ", 1).get_slice(":", 0) if message.contains(" | ") else ""
	return digits.sub(quoted.sub(text, "'_'", true), "N", true) + " @ " + where


func _playing_patterns(compiled: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var layers: Dictionary = compiled["layers"]
	for name: String in compiled["states"]:
		out["state " + name] = compiled["states"][name]
		# The estimates count the named layers with their state.
		if layers.has(name):
			var parts: Array[CuePattern] = [compiled["states"][name]]
			for layer: Dictionary in layers[name]:
				parts.append(layer["pattern"])
			out["state " + name] = CuePattern.stack(parts)
	var sections: Dictionary = compiled["sections"]
	for name: String in sections:
		for kind: String in sections[name]:
			out["%s %s" % [kind, name]] = sections[name][kind]["pattern"]
	for name: String in compiled["stingers"]:
		out["stinger " + name] = compiled["stingers"][name]["pattern"]
	var transitions: Array = compiled["transitions"]
	for i: int in range(transitions.size()):
		if transitions[i]["fill"] != null:
			out["fill %d" % i] = transitions[i]["fill"]
	return out


## Plays the cue through the conductor, switching states and firing stingers.
func _conduct(ast: Dictionary, compiled: Dictionary) -> void:
	var states: Array = compiled["states"].keys()
	if states.is_empty():
		return
	var conductor := CueConductor.new(compiled, catalog, CueSink.new(),
		func(c: float) -> int: return int(c * 96000.0), CueScan.instruments(ast))
	conductor.start()
	var stingers: Array = compiled["stingers"].keys()
	var params: Array = compiled["params"].keys()
	for i: int in range(QUERY_CYCLES * 4):
		if i % 6 == 2:
			conductor.set_state(String(states[(i / 6) % states.size()]))
		if i % 7 == 3 and not stingers.is_empty():
			conductor.stinger(String(stingers[(i / 7) % stingers.size()]))
		if i % 5 == 1 and not params.is_empty():
			var name := String(params[(i / 5) % params.size()])
			var p: Dictionary = compiled["params"][name]
			conductor.set_param(name, float(p["hi"]) if i % 2 == 0 else float(p["lo"]))
		conductor.process_window(i * 0.25, (i + 1) * 0.25)
		if not log.messages.is_empty():
			return


static func _onset_keys(haps: Array[CueHap], into: PackedStringArray) -> void:
	for h: CueHap in haps:
		into.append("%s %s %s" % [h.whole.begin, h.whole.end, var_to_str(h.value)])


## "" when WINDOW_CYCLES queried at once and in 1/32 slices give the same onsets.
func _window_difference(pattern: CuePattern, controls: Dictionary) -> String:
	var whole := PackedStringArray()
	_onset_keys(pattern.onsets_in(CueFrac.zero(), CueFrac.make(WINDOW_CYCLES), controls), whole)
	var sliced := PackedStringArray()
	for i: int in range(WINDOW_CYCLES * WINDOWS_PER_CYCLE):
		_onset_keys(pattern.onsets_in(CueFrac.make(i, WINDOWS_PER_CYCLE), CueFrac.make(i + 1, WINDOWS_PER_CYCLE), controls), sliced)
	whole.sort()
	sliced.sort()
	if whole == sliced:
		return ""
	for i: int in range(maxi(whole.size(), sliced.size())):
		var a := whole[i] if i < whole.size() else "(none)"
		var b := sliced[i] if i < sliced.size() else "(none)"
		if a != b:
			return "%d vs %d onsets; first difference: %s vs %s" % [whole.size(), sliced.size(), a, b]
	return ""


## True when a continuous signal feeds a time or randomness argument: the
## language samples it at the middle of the queried span, so the events depend
## on the window by design and the windows check does not apply.
static func _depends_on_span(ast: Dictionary) -> bool:
	var signal_lets: Dictionary = {}
	for item: Dictionary in ast.get("items", []):
		if item["type"] == "let" and _has_signal(item["expr"], signal_lets):
			signal_lets[item["name"]] = true
	return _find_span_signal(ast, signal_lets)


static func _find_span_signal(node: Variant, signal_lets: Dictionary) -> bool:
	if node is Array:
		for item: Variant in node:
			if _find_span_signal(item, signal_lets):
				return true
	elif node is Dictionary:
		var d: Dictionary = node
		if d.get("type") == "call" and SPAN_ARG_METHODS.has(d["name"]):
			for arg: Variant in d["args"]:
				if _has_signal(arg, signal_lets):
					return true
		for key: Variant in d:
			if str(key) != "mini" and _find_span_signal(d[key], signal_lets):
				return true
	return false


static func _has_signal(node: Variant, signal_lets: Dictionary) -> bool:
	if node is Array:
		for item: Variant in node:
			if _has_signal(item, signal_lets):
				return true
	elif node is Dictionary:
		var d: Dictionary = node
		var name := str(d.get("name", ""))
		if (d.get("type") == "name" or d.get("type") == "call") \
				and (SIGNALS.has(name) or name == "irand" or signal_lets.has(name)):
			return true
		for key: Variant in d:
			if str(key) != "mini" and _has_signal(d[key], signal_lets):
				return true
	return false


# Minimising.

## Shrinks `source` by deleting lines and then tokens while `still_fails` holds.
static func minimise(source: String, still_fails: Callable, max_trials: int = 1500) -> String:
	var trials := [max_trials]
	var lines: Array = Array(source.split("\n"))
	lines = _reduce(lines, "\n", still_fails, trials)
	var text := "\n".join(PackedStringArray(lines))
	var token := RegEx.create_from_string("[A-Za-z_][A-Za-z0-9_]*|[0-9]+(\\.[0-9]+)?|\\.\\.|[ ]+|(?s).")
	var tokens: Array = []
	for found: RegExMatch in token.search_all(text):
		tokens.append(found.get_string())
	tokens = _reduce(tokens, "", still_fails, trials)
	return "".join(PackedStringArray(tokens))


static func _reduce(parts: Array, joiner: String, still_fails: Callable, trials: Array) -> Array:
	var chunk := maxi(1, parts.size() / 2)
	while true:
		var removed := false
		var at := 0
		while at < parts.size() and int(trials[0]) > 0:
			var candidate := parts.slice(0, at) + parts.slice(at + chunk)
			trials[0] = int(trials[0]) - 1
			if still_fails.call(joiner.join(PackedStringArray(candidate))):
				parts = candidate
				removed = true
			else:
				at += chunk
		if int(trials[0]) <= 0 or (chunk == 1 and not removed):
			return parts
		chunk = maxi(1, chunk / 2)
	return parts


# Generators.

func _pick(items: Array) -> String:
	return String(items[_rng.randi_range(0, items.size() - 1)])


func _chance(p: float) -> bool:
	return _rng.randf() < p


## The grammar derivation steered towards what the validator accepts: the program
## skeleton uses declared names, and every mini string, number and space in it is
## drawn from cue.gbnf with known instruments and functions in place of ident.
func _weighted() -> String:
	var out := ""
	if _chance(0.3):
		out += _derive("blank")
	if _chance(0.3):
		out += "tempo %d\n" % _rng.randi_range(40, 200)
	if _chance(0.2):
		out += "seed %s\n" % _derive("int")
	_keyed = _chance(0.3)
	_chorded = false
	if _keyed:
		out += "key%s%s%s\n" % [_derive("sp1"), _atom("scale"), _derive("sp")]
	if _chance(0.15 if _keyed else 0.0):
		_chorded = true
		out += "chords%s\"%s\"\n" % [_derive("sp1"), _chords()]
	var params := _chance(0.3)
	if params:
		out += "param p0%s=%s0\n" % [_derive("sp"), _derive("sp")]
	var states: Array[String] = []
	for i: int in range(_rng.randi_range(1, 3)):
		states.append("st%d" % i)
	for state: String in states:
		var hold: String = "" if not _chance(0.2) else "%shold%s%d" % [_derive("sp1"), _derive("sp1"), _rng.randi_range(1, 3)]
		if _chance(0.15):
			var own := "%stempo%s%d" % [_derive("sp1"), _derive("sp1"), _rng.randi_range(40, 200)]
			hold = own + hold if _chance(0.5) else hold + own
		out += "state %s%s%s:%s\n" % [state, hold, _derive("sp"), _derive("sp")]
		if _chance(0.2):
			out += "  key%s%s%s\n" % [_derive("sp1"), _atom("scale"), _derive("sp")]
		if _chance(0.15 if _keyed else 0.0):
			out += "  chords%s\"%s\"%s\n" % [_derive("sp1"), _chords(), _derive("sp")]
		for layer: int in range(_rng.randi_range(1, 3)):
			out += "  " + _weighted_expr(1) + _derive("sp") + "\n"
		if params and _chance(0.3):
			out += "  layer l0%swhen%sp0%s%s%s0.5%s:%s\n" % [_derive("sp1"), _derive("sp1"), _derive("sp"),
				_pick([">", "<"]), _derive("sp"), _derive("sp"), _derive("sp")]
			out += "    " + _weighted_expr(1) + _derive("sp") + "\n"
		for kind: String in ["intro", "outro"]:
			if _chance(0.2):
				out += "  %s%s%d%s:%s\n" % [kind, _derive("sp1"), _rng.randi_range(1, 2), _derive("sp"), _derive("sp")]
				out += "    " + _weighted_expr(1) + _derive("sp") + "\n"
	if _chance(0.3):
		var glide: String = "" if not _chance(0.2) else " tempo %d" % _rng.randi_range(0, 2)
		var tail: String = _pick(["", " sync", " skip outro", " sync skip outro"])
		if _chance(0.15):
			tail += "%sstop%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["0.5", "1", "2"])]
		elif _chance(0.15):
			tail += "%sstutter%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["0.5", "1", "2"])]
			if _chance(0.5):
				tail += "%sinto%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["2", "8", "64"])]
		out += "transition %s%s->%s%s on %s%s%s%s\n" % [_pick(states + ["*"]), _derive("sp"), _derive("sp"),
			_pick(states), _derive("quant"), "" if "stop" in tail else " fade %d" % _rng.randi_range(0, 2), glide, tail]
	for i: int in range(_rng.randi_range(1, 2) if params and _chance(0.3) else 0):
		var waits: String = "" if _chance(0.5) else "%sfor%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["1", "0.5", "2"])]
		out += "when%sp0%s%s%s0.5%s%s:%s%s%s->%s%s%s\n" % [_derive("sp1"), _derive("sp"), _pick([">", "<"]),
			_derive("sp"), waits, _derive("sp"), _derive("sp"), _pick(states + ["*"]), _derive("sp"), _derive("sp"),
			_pick(states), _derive("sp")]
	if states.size() > 1 and _chance(0.3):
		out += "after%s%s%s:%s%s%s->%s%s%s\n" % [_derive("sp1"), _pick(["1", "0.5", "2"]), _derive("sp"), _derive("sp"),
			states[0], _derive("sp"), _derive("sp"), states[1] + ("" if _chance(0.5) else " @ 2 | " + states[-1]), _derive("sp")]
	if _chance(0.3):
		out += "stinger hit on %s: %s\n" % [_derive("quant"), _weighted_expr(1)]
	if _chance(0.2):
		out += "duck%s%s%sby%s%s" % [_derive("sp1"), _pick(["*", "pad", "bass"]), _derive("sp1"), _derive("sp1"), _pick(["kick", "hat", "marker"])]
		if _chance(0.5):
			out += "%sto%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["0", "0.4", "1"])]
		if _chance(0.5):
			out += "%sover%s%s" % [_derive("sp1"), _derive("sp1"), _pick(["0.25", "2"])]
		out += _derive("sp") + "\n"
	if params and _chance(0.5):
		out += "bind pad.lpf <- p0\n"
	if params and _chance(0.2):
		out += "bind tempo%s<-%sp0%s%d..%d\n" % [_derive("sp"), _derive("sp"), _derive("sp1"), _rng.randi_range(40, 200), _rng.randi_range(40, 200)]
	return out


func _derive(rule: String) -> String:
	return _grammar.generate(_rng, _rng.randi_range(3, 7), rule, _hook)


## Mini notation from the grammar, its atoms replaced by ones of the right type.
func _derive_mini(kind: String) -> String:
	var atoms := func(rule: String) -> Variant:
		if rule == "matom":
			return _atom(kind)
		return null
	return _grammar.generate(_rng, _rng.randi_range(3, 7), "mini", atoms)


func _weighted_expr(depth: int) -> String:
	var out := "s(\"%s\")" % _derive_mini("s")
	if _chance(0.3):
		out = "n(\"%s\").scale(%s).s(\"%s\")" % [_derive_mini("num"), _scale_arg(), _instrument()]
	while _chance(0.5):
		var link := _pick(["rev()", "degrade()", "palindrome()", "fast(%s)", "slow(%s)", "gain(%s)", "every(%s, rev())",
			"off(%s, fast(2))", "sometimes(%s)", "struct(\"%s\")", "ply(%s)", "segment(%s)", "early(%s)"])
		if link.begins_with("struct"):
			link = link % _derive_mini("bool")
		elif link.begins_with("sometimes"):
			link = link % "degrade"
		elif link.contains("%s"):
			link = link % ("\"%s\"" % _derive_mini("num") if _chance(0.3) else str(_rng.randi_range(1, 4)))
		# A continuation line now and then, as the grammar allows.
		out += ("\n" + _derive("sp1") if _chance(0.15) else "") + "." + link
	if depth > 0 and _chance(0.15):
		return "%s(%s,%s%s)" % [_pick(["stack", "cat", "seq"]), out, _derive("ws"), _weighted_expr(depth - 1)]
	return out


## Overrides for the grammar derivation: known names where the grammar says ident.
func _hook(rule: String) -> Variant:
	match rule:
		"ident":
			if _chance(0.5):
				return _pick(CueLib.FUNCTIONS.keys())
			return _pick(["a", "b", "calm", "danger", "bass", "gain", "lpf"])
		"mname":
			if _chance(0.8):
				return _pick(Array(catalog.instrument_names()) + ["c4", "eb3", "minor", "major", "danger"])
	return null


## A typed program: mostly valid, with a tail of odd kinds and extreme numbers.
func _program() -> String:
	_lets = []
	_transform_lets = []
	_params = []
	_states = []
	var lines := PackedStringArray()
	if _chance(0.3):
		lines.append("tempo " + (_extreme() if _chance(0.03) else str(_rng.randi_range(40, 200))) + (" 3/4" if _chance(0.2) else ""))
	if _chance(0.2):
		lines.append("seed %d" % _rng.randi_range(0, 1000))
	for i: int in range(_rng.randi_range(0, 2)):
		var name := "p%d" % i
		if _chance(0.05):
			lines.append("param %s 0..%s = 0" % [name, _extreme().trim_prefix("-")])
		else:
			lines.append("param %s %s = %s" % [name, _pick(["0..1", "0..4", "1..8", "-2..2"]), _pick(["1", "0.5", "1.5"])])
		_params.append(name)
	_keyed = _chance(0.3)
	_chorded = false
	if _keyed:
		lines.append("key " + _atom("scale"))
	if _keyed:
		# Without a draw from _rng, so that the cases stay the ones they were.
		lines.append("tuning " + ["just", "pythagorean D", "meantone", "equal 31"][lines.size() % 4])
	if _chance(0.15 if _keyed else 0.0):
		_chorded = true
		lines.append("chords \"%s\"" % _chords())
	for i: int in range(_rng.randi_range(0, 3)):
		var name := "v%d" % i
		if _chance(0.25):
			lines.append("let %s = %s" % [name, _transform(2)])
			_transform_lets.append(name)
		else:
			lines.append("let %s = %s" % [name, _pattern(2)])
			_lets.append(name)
	if _chance(0.03):
		lines.append_array(_let_ladder())
	for i: int in range(_rng.randi_range(1, 3)):
		_states.append("st%d" % i)
	# The tempo has one owner: a program with a bound tempo mostly has no tempos on its states.
	var bound := not _params.is_empty() and _chance(0.1)
	for state: String in _states:
		var clauses: String = " hold " + _pick(["1", "2", "0.25"]) if _chance(0.15) else ""
		if _chance(0.02 if bound else 0.15):
			clauses += " tempo " + (_extreme().trim_prefix("-") if _chance(0.03) else str(_rng.randi_range(40, 200)))
		lines.append("state %s%s:" % [state, clauses])
		if _chance(0.2):
			lines.append("  key " + _atom("scale"))
		if _chance(0.15 if _keyed else 0.0):
			lines.append("  chords \"%s\"" % _chords())
		for layer: int in range(_rng.randi_range(1, 3)):
			lines.append("  " + _pattern(3))
		if _chance(0.04):
			lines.append("  " + _cut_up())
		for kind: String in ["intro", "outro"]:
			if _chance(0.15):
				lines.append(_section_header(kind))
				for line: int in range(_rng.randi_range(1, 2)):
					lines.append("    " + _pattern(2))
		if not _params.is_empty():
			for block: int in range(_rng.randi_range(0, 2) if _chance(0.3) else 0):
				lines.append(_layer_header(block))
				for layer: int in range(_rng.randi_range(1, 2)):
					lines.append("    " + _pattern(2))
	for i: int in range(_rng.randi_range(0, 2)):
		var line := "transition %s -> %s" % [_pick(_states + ["*"]), _pick(_states)]
		if _chance(0.6):
			line += " on " + _pick(["now", "beat", "bar", "2 bars", "3 beats"])
		if _chance(0.6):
			line += " fade " + _pick(["0", "0.5", "1", "2"])
		if _chance(0.02 if bound else 0.2):
			line += " tempo " + (_extreme().trim_prefix("-") if _chance(0.05) else _pick(["0", "0.5", "1", "4"]))
		if _chance(0.3):
			line += " sync"
		if _chance(0.2):
			line += " skip outro"
		if _chance(0.15) and not " fade " in line:
			line += " stop " + _pick(["0.25", "0.5", "1", "4"])
		if _chance(0.15) and not " stop " in line:
			line += " stutter " + _pick(["0.25", "0.5", "1", "4"]) + _pick(["", " into 2", " into 8", " into 64"])
		if _chance(0.4):
			line += " fill " + _pattern(1)
		lines.append(line)
	if not _params.is_empty():
		for i: int in range(_rng.randi_range(0, 3) if _chance(0.3) else 0):
			var line := "when %s %s %s" % [_pick(_params), _pick([">", "<"]),
				_extreme() if _chance(0.03) else _pick(["0", "0.5", "1", "-1"])]
			if _chance(0.5):
				line += " for " + (_extreme() if _chance(0.05) else _pick(["0.25", "1", "4"]))
			lines.append("%s: %s -> %s" % [line, _pick(_states + ["*"]), _pick(_states)])
	for i: int in range(_rng.randi_range(1, 2) if _states.size() > 1 and _chance(0.2) else 0):
		# Mostly a state each and never into itself: most programs have to stay valid.
		var from := _states[i]
		var others := _states.filter(func(state: String) -> bool: return state != from)
		var to := _pick(others)
		if _chance(0.5):
			to += "@%s | %s" % [_extreme().trim_prefix("-") if _chance(0.05) else _pick(["0.5", "1", "3"]), _pick(others)]
		lines.append("after %s: %s -> %s" % [_extreme() if _chance(0.03) else _pick(["0.25", "1", "1.5", "4"]), from, to])
	for i: int in range(_rng.randi_range(0, 2)):
		var line := "stinger sg%d" % i
		if _chance(0.4):
			line += " on " + _pick(["now", "beat", "bar", "2 bars"])
		if _chance(0.4):
			line += " len " + _pick(["0", "0.5", "1", "2"])
		lines.append(line + ": " + _pattern(2))
	if _chance(0.15):
		var line := "duck %s by %s" % [_pick(["*", "pad", "bass"]), _pick(["kick", "hat", "marker"])]
		if _chance(0.5):
			line += " to " + (_extreme() if _chance(0.05) else _pick(["0", "0.4", "1"]))
		if _chance(0.5):
			line += " over " + (_extreme() if _chance(0.05) else _pick(["0.001", "0.25", "4"]))
		lines.append(line)
	if not _params.is_empty() and _chance(0.2):
		lines.append("bind %s.%s <- %s" % [_pick(["pad", "bass", "kick"]), _pick(["lpf", "gain", "lpq"]), _pick(_params)])
	if bound:
		lines.append("bind tempo <- %s %d..%d" % [_pick(_params), _rng.randi_range(40, 200), _rng.randi_range(40, 200)])
	return "\n".join(lines) + "\n"


func _section_header(kind: String) -> String:
	return "  %s %s:" % [kind, _extreme().trim_prefix("-") if _chance(0.03) else _pick(["1", "1", "2", "4"])]


func _layer_header(index: int) -> String:
	var line := "  layer l%d when %s %s %s" % [index, _pick(_params), _pick([">", "<"]),
		_extreme() if _chance(0.03) else _pick(["0", "0.5", "1", "-1"])]
	if _chance(0.3):
		line += " margin " + _pick(["0", "0.1", "1"])
	if _chance(0.6):
		line += " fade " + (_extreme().trim_prefix("-") if _chance(0.05) else _pick(["0", "0.25", "1", "4"]))
	return line + ":"


## Long events cut into many pieces, and links that run once for each.
func _cut_up() -> String:
	var dense := "s(\"hat*%s\")" % _pick(["4", "16", "40", "200"])
	var pieces := "\"1\".mask(\"1*%s\")" % _pick(["4", "64", "200", "650"])
	var link: String = _pick(["", ".degrade()", ".rev()", ".palindrome()", ".ply(4)", ".gain(sine)"])
	return _pick(["%s.struct(%s)%s" % [dense, pieces, link], "%s.mask(%s)%s" % [dense, pieces, link],
		"s(\"hat\").struct(%s).gain(%s.struct(\"1*4\"))%s" % [pieces, dense, link]])


## Lets that each use the one before twice: small text, exponential meaning.
func _let_ladder() -> PackedStringArray:
	var out := PackedStringArray()
	var transforms := _chance(0.3)
	var dense: String = _pick(["hat hat", "hat hat", "hat*64", "hat*500"])
	out.append("let w0 = " + ("rev()" if transforms else "s(\"%s\")" % dense))
	for i: int in range(1, _rng.randi_range(3, 30)):
		if transforms:
			out.append("let w%d = %s" % [i, _pick(["superimpose(w%d)", "sometimes(w%d)", "every(1, w%d)"]) % (i - 1)])
		else:
			out.append("let w%d = %s" % [i, _pick(["stack(w%d, w%d)", "seq(w%d, w%d)", "cat(w%d, w%d)"]) % [i - 1, i - 1]])
	if transforms:
		_transform_lets.append("w%d" % (out.size() - 1))
	else:
		_lets.append("w%d" % (out.size() - 1))
	return out


func _extreme() -> String:
	return _pick(["0", "-1", "64", "1000", "100000", "1000000", "1000000000", "0.001", "0.000001",
		"0.333333", "0.142857", "99999999999999999999", "-1000000", "2147483648", "1000000000000000"])


func _number() -> String:
	if _chance(0.02):
		return _extreme()
	return _pick(["1", "2", "3", "4", "8", "0.5", "0.25", "1.5", "0.125", "-1", "0", "7", "16"])


# The argument of scale(): none now and then, which needs a key.
func _scale_arg() -> String:
	return "" if _chance(0.2 if _keyed else 0.0) else "\"%s\"" % _atom("scale")


func _chords() -> String:
	if _chance(0.04):
		return _pick(["0,4", "1.5", "c", "0*999999999", "[0 0 0 0]*300", "0:1", "4:dom9", "1.5:7", "0:7:9", "~:7"])
	var plain: String = _pick(["0", "<0 5 3 4>", "0 4", "[0 3] <4 -1>", "<0 ~ 4>", "0*2 3", "<0 1>/2", "0?", "0|4"])
	if _chance(0.6):
		return plain
	var colours := CueTheory.chord_colour_names()
	return _pick(["0:%s", "<0 5:%s>", "-1:%s 4", "[0:%s 3] 4", "0:%s*2", "0:%s?", "0|4:%s", "<0:%s!2 4@2>"]) \
			% colours[_rng.randi_range(0, colours.size() - 1)]


func _instrument() -> String:
	return _pick(["arp", "bass", "hat", "kick", "lead", "pad", "snare"])


func _atom(kind: String) -> String:
	match kind:
		"s":
			return _instrument() + (":%d" % _rng.randi_range(0, 3) if _chance(0.1) else "")
		"note":
			return _pick(["c4", "eb3", "f#5", "a", "bb2", "60", "48"])
		"bool":
			return _pick(["1", "0", "t", "f", "x"])
		"scale":
			return _pick(["C", "D4", "Bb2", "f#"]) + ":" + _pick(CueValidator._Run.SCALES)
	return _number()


func _mini(kind: String, depth: int) -> String:
	var steps := PackedStringArray()
	for i: int in range(_rng.randi_range(1, 4)):
		var step := ""
		if depth > 0 and _chance(0.15):
			step = "[%s]" % _mini(kind, depth - 1)
		elif depth > 0 and _chance(0.12):
			step = "<%s>" % _mini(kind, depth - 1)
		elif _chance(0.1):
			step = "~"
		else:
			step = _atom(kind)
		while _chance(0.12):
			var count := _extreme().trim_prefix("-") if _chance(0.03) else str(_rng.randi_range(1, 4))
			match _rng.randi_range(0, 6):
				0:
					step += "*" + count
				1:
					step += "/" + count
				2:
					step += "!" + (count.get_slice(".", 0) if _chance(0.7) else "")
				3:
					step += "@" + count
				4:
					step += "?" + ("0.3" if _chance(0.5) else "")
				5:
					step += "*<%s %d>" % [count, _rng.randi_range(1, 3)]
				6:
					step += "(%d,%s)" % [_rng.randi_range(0, 8), count.get_slice(".", 0) if _chance(0.2) else "8"]
		steps.append(step)
		if _chance(0.05):
			steps.append("!")
	var out := " ".join(steps)
	if depth > 0 and _chance(0.1):
		out += (", " if _chance(0.5) else " | ") + _mini(kind, depth - 1)
	return out


## A numeric argument: mostly a literal, sometimes any of the other forms.
func _numeric(depth: int) -> String:
	if depth <= 0 or _chance(0.6):
		return _number()
	match _rng.randi_range(0, 6):
		6:
			var voices := PackedStringArray()
			for i: int in range(_rng.randi_range(2, 12)):
				voices.append(_pick(SIGNALS))
			return "stack(%s)" % ", ".join(voices)
		0:
			return "\"%s\"" % _mini("num", 1)
		1:
			return "%s.range(%s, %s)" % [_pick(SIGNALS), _number(), _number()]
		2:
			if not _params.is_empty():
				return "game(\"%s\")" % _pick(_params)
			return _number()
		3:
			return "irand(%s)" % _number()
		4:
			return _pattern(depth - 1) if _chance(0.3) else "\"<1 2>\""
	return _pick(SIGNALS)


func _source(depth: int) -> String:
	if not _lets.is_empty() and _chance(0.2):
		return _pick(_lets)
	var top := 9 if depth > 0 else 3
	match _rng.randi_range(0, top):
		0:
			return "s(\"%s\")" % _mini("s", 2)
		1:
			return "n(\"%s\").scale(%s).s(\"%s\")" % [_mini("num", 1), _scale_arg(), _instrument()]
		2:
			return "note(\"%s\").s(\"%s\")" % [_mini("note", 1), _instrument()]
		3:
			return "s(\"%s\").gain(%s)" % [_mini("s", 1), _numeric(0)]
		4:
			var parts := PackedStringArray()
			for i: int in range(_rng.randi_range(1, 3)):
				parts.append(_pattern(depth - 1))
			return "%s(%s)" % [_pick(["stack", "cat", "seq"]), ", ".join(parts)]
		5:
			return "n(run(%s)).scale(\"C:major\").s(\"lead\")" % _numeric(depth - 1)
		6:
			return "%s.range(%s, %s).segment(%s).s(\"%s\")" % [_pick(SIGNALS), _number(), _number(), _numeric(1), _instrument()]
		7:
			return "n(irand(%s).segment(%s)).scale(\"%s\").s(\"arp\")" % [_numeric(1), _number(), _atom("scale")]
		8:
			return "silence" if _chance(0.3) else "s(\"%s\")" % _mini("s", 2)
		9:
			return _numeric(depth - 1) if _chance(0.3) else "s(\"%s\")" % _mini("s", 1)
	return "silence"


func _call(depth: int) -> String:
	match _rng.randi_range(0, 14):
		0:
			return "%s(%s)" % [_pick(["fast", "slow"]), _numeric(depth)]
		1:
			return "%s(%s)" % [_pick(["early", "late", "ply", "iter", "segment"]), _numeric(depth)]
		2:
			return _pick(["rev()", "palindrome()", "degrade()"])
		3:
			return "%s(\"%s\")" % [_pick(["struct", "mask"]), _mini("bool", 1)]
		4:
			return "euclid(%s, %s)" % [_numeric(depth), _pick(["8", "16", _numeric(depth)])]
		5:
			return "euclidRot(%s, %s, %s)" % [_numeric(depth), "8", _numeric(depth)]
		6:
			return "degradeBy(%s)" % _numeric(depth)
		7:
			return "%s(%s, %s)" % [_pick(["sometimesBy", "someCyclesBy"]), _numeric(depth), _transform(depth - 1)]
		8:
			return "%s(%s)" % [_pick(["sometimes", "often", "rarely", "almostNever", "almostAlways", "someCycles", "superimpose"]), _transform(depth - 1)]
		9:
			return "%s(%s, %s)" % [_pick(["every", "off"]), _numeric(depth), _transform(depth - 1)]
		10:
			return "%s(%s)" % [_pick(["add", "transpose"]), _numeric(depth)]
		11:
			return "%s(%s)" % [_pick(["gain", "velocity", "legato", "gain", "n", "note"]), _numeric(depth)]
		12:
			return "range(%s, %s)" % [_numeric(depth), _numeric(depth)]
		13:
			# Mostly where it is valid: in a program with a key, and chords if it names none.
			if _keyed or _chance(0.02):
				var own := _chorded and _chance(0.7)
				return "%s(%s)" % [_pick(["chord", "voiced"]), "" if own else "\"%s\"" % _chords()]
	return "%s(%s)" % [_pick(["gain", "velocity", "legato"]), _numeric(depth)]


func _transform(depth: int) -> String:
	if not _transform_lets.is_empty() and _chance(0.3):
		return _pick(_transform_lets)
	if depth <= 0:
		return _pick(["rev", "degrade", "fast(2)", "slow(2)"])
	var out := _call(depth)
	while _chance(0.2):
		out += "." + _call(depth - 1)
	return out


## A dense source cut into fragments by long events, then links that run once
## for each fragment.
func _fragmented(depth: int) -> String:
	var out := "s(\"%s*%d\")" % [_instrument(), _rng.randi_range(8, 400)]
	for i: int in range(_rng.randi_range(1, 2)):
		out += "." + _pick(["segment(1)", "struct(\"1\")", "segment(2)", "struct(\"1 1\")", "euclid(1, 1)",
			"mask(\"1*%d\")" % _rng.randi_range(2, 400)])
	for i: int in range(_rng.randi_range(1, 3)):
		out += "." + _pick(["ply(%d)" % _rng.randi_range(2, 500), "gain(%s)" % _numeric(depth),
			"rev()", "iter(%d)" % _rng.randi_range(2, 32), "late(0.1)", "degrade()", "mask(\"<1 0>*4\")",
			"every(%s, %s)" % [_patterned_count(), _transform(depth - 1)]])
	return out


## A large count that is itself a pattern, so it is built at every query.
func _patterned_count() -> String:
	var high := _rng.randi_range(2, 1024)
	return _pick(["\"<%d %d>\"" % [high, high - 1], "\"<%d %d>*%d\"" % [high, high - 1, _rng.randi_range(2, 300)],
		"\"%d %d\".fast(%d).segment(1)" % [high, high - 1, _rng.randi_range(2, 400)]])


func _built_at_query_time(depth: int) -> String:
	var out := "s(\"%s\")" % _mini("s", 1)
	var count := _patterned_count()
	match _rng.randi_range(0, 3):
		0:
			return out + ".iter(%s)" % count
		1:
			return out + ".sometimesBy(\"0.5 0.4\".fast(%d).segment(1), iter(%d))" % [
				_rng.randi_range(2, 400), _rng.randi_range(2, 1000)]
		2:
			return out + ".every(%s, %s)" % [count, _transform(depth - 1)]
	return out + ".ply(%s)" % count


func _pattern(depth: int) -> String:
	if depth >= 2 and _chance(0.02):
		return _fragmented(depth) if _chance(0.6) else _built_at_query_time(depth)
	var out := _source(depth)
	if depth <= 0:
		return out
	var chain := 0
	while _chance(0.45) and chain < 6:
		out += ".%s" % _call(depth - 1)
		chain += 1
	if _chance(0.004):
		# A long chain, or deeply nested parentheses or brackets.
		var n := _rng.randi_range(20, 2000)
		match _rng.randi_range(0, 2):
			0:
				out += ".rev()".repeat(n)
			1:
				out = "(".repeat(n) + out + ")".repeat(n)
			2:
				out = "s(\"%shat%s\")" % ["[".repeat(n), "]".repeat(n)]
	return out


## A corpus file with a few byte-level changes. Bytes map to one character each;
## NUL is left out because a Godot String cannot hold it.
func _mutate() -> String:
	var text := _corpus[_rng.randi_range(0, _corpus.size() - 1)]
	var bytes := text.to_utf8_buffer()
	for i: int in range(_rng.randi_range(1, 8)):
		if bytes.is_empty():
			break
		var at := _rng.randi_range(0, bytes.size() - 1)
		match _rng.randi_range(0, 6):
			0:
				bytes[at] = _rng.randi_range(1, 255)
			1:
				bytes.remove_at(at)
			2:
				bytes.insert(at, _rng.randi_range(1, 255))
			3:
				var structural := "()[]<>\"*!/?@.,:|~-= \n0123456789"
				bytes.insert(at, structural.unicode_at(_rng.randi_range(0, structural.length() - 1)))
			4:
				bytes[at] = 48 + _rng.randi_range(0, 9)
			5:
				var piece := bytes.slice(at, at + _rng.randi_range(1, 40))
				for j: int in range(_rng.randi_range(1, 6)):
					var into := _rng.randi_range(0, bytes.size())
					bytes = bytes.slice(0, into) + piece + bytes.slice(into)
			6:
				bytes = bytes.slice(0, at)
	var out := PackedStringArray()
	for b: int in bytes:
		if b != 0:
			out.append(String.chr(b))
	return "".join(out)
