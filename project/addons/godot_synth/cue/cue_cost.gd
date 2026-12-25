class_name CueCost
extends RefCounted
## Estimates of what a parsed cue would cost to compile and query, computed
## from the AST without building any pattern. CueValidator runs it on a program
## that has no other errors and reports the E_LIMIT_* diagnostics; the limits
## themselves are CueValidator's constants.
## The piece counts are meant as upper bounds; the work figures are calibrated
## estimates, which the tests compare with counted steps.
##
## A pattern is summarised as a Dictionary:
##   e   onsets in one cycle
##   h   haps one query of a cycle returns: onsets and fragments of longer or
##       cut events. Whatever runs once per hap costs h, not e
##   q   haps a query of one instant returns (events sounding at once)
##   w   work to query one cycle
##   pw  work of a small query (one instant, or one scheduler window)
##   s   pattern objects compiling it builds
##   b   pattern objects applying its methods builds (again at every query
##       where that happens inside a patterned argument)
##   g   grid: the cycle is cut into g equal parts by constant steps and factors
##   c   extra factor from signal or game() values used as times, 1 if none
##   gv, gn  the written number that cuts time finest, and into how many parts
##   rv  the value that has the denominator r
##   u   how much denser the work of its busiest stretch is than the average
##   d   nesting depth, through lets
##   l   longest event in cycles (struct and segment query their source over it)
##   mn, mx  range of the numeric values (INF, -INF: no values)
##   r   largest denominator of a value (CONTINUOUS for signals and game())
##   lo  smallest non-zero magnitude (0: arbitrarily close to zero, INF: never
##       a non-zero number)
##   snd the values are sounds, which read as 0 where a number is expected
## A transform is summarised as {links: Array, d: int}; applying it folds the
## links over a pattern summary. Each rule mirrors the code it bounds in
## CueLib and CuePattern.

## Denominator a continuous value can reach (CueFrac.MAX_DENOMINATOR).
const CONTINUOUS: float = 1000000.0
## Bounds saturate here so that they cannot overflow.
const HUGE: float = 1e18
## A written number that cuts a cycle into this many parts is named in the
## resolution message.
const FINE_DECIMAL: float = 50.0
## Work of building one pattern object, in units of one hap passing one step.
const BUILD_COST: float = 1.0
## Methods that change values only: the argument is sampled once per hap.
const CONTROL_LIKE: Array[String] = [
	"s", "n", "note", "scale", "chord", "voiced", "transpose", "add", "gain", "velocity", "legato",
	"lpf", "hpf", "lpq", "attack", "decay", "sustain", "release", "pan", "glide", "detune", "vowel",
]

var diags: Array[Dictionary] = []
var _lets: Dictionary = {}
var _params: Dictionary = {}
var _built: float = 0.0
var _at: Dictionary = {}
var _failed: bool = false
## Cycles per second the work limit is applied at.
var _cps: float = 0.0
## state -> the cycles per second it can play at, where the states have tempos of their own.
var _state_cps: Dictionary = {}
## The fastest the music can go: what a stinger is costed at.
var _top_cps: float = 0.0
var _playing_figures: Dictionary = {}
## Set for a function that has no rule: a test fails on it.
var _unknown: Array[String] = []


## Diagnostics for `ast`, which must already be free of semantic errors.
static func check(ast: Dictionary) -> Array[Dictionary]:
	var run := CueCost.new()
	run._run(ast)
	return run.diags


## The figures the limits apply to, for measuring real cues: maxima over the
## program of {events, pieces, work, window_work, load, size, resolution,
## depth, players, max_cps (the fastest tempo, in cycles per second, at which
## the work per second stays inside its limit)}, and under "patterns" {events, pieces, work, window_work}
## of each "state x", "stinger y" and "fill i", and the "cps" it is costed at.
static func measure(ast: Dictionary) -> Dictionary:
	var run := CueCost.new()
	return run._run(ast)


## The names in `names` that have no cost rule. A function without one would be
## costed as nothing in particular, so the tests require this to be empty.
static func missing_rules(names: Array) -> Array[String]:
	var missing: Array[String] = []
	for name: String in names:
		var entry: Dictionary = CueLib.FUNCTIONS.get(name, {"max_args": 1, "kind": "method"})
		var run := CueCost.new()
		var args: Array = []
		var nodes: Array = []
		for i: int in range(maxi(1, int(entry.get("max_args", 1)))):
			var transform: bool = entry.has("arg_kinds") and not (entry["arg_kinds"] as Array).is_empty() \
					and entry["arg_kinds"][mini(i, entry["arg_kinds"].size() - 1)] == "transform"
			args.append({"links": [], "d": 1} if transform else run._number(1.0))
			nodes.append({"type": "number", "value": 1.0})
		var node := {"type": "call", "name": name, "args": nodes, "receiver": null}
		if entry.get("kind") == "method":
			run._apply({"name": name, "args": args, "at": node}, run._leaf())
		if entry.get("kind") != "method" or entry.get("also_method", false):
			run._construct(name, args if name != "game" else [run._leaf()], {"type": "call",
				"name": name, "args": [{"type": "string", "mini": {}}]})
		if not run._unknown.is_empty():
			missing.append(name)
	return missing


func _run(ast: Dictionary) -> Dictionary:
	var peak := {"events": 0.0, "pieces": 0.0, "work": 0.0, "window_work": 0.0, "load": 0.0,
		"size": 0.0, "resolution": 1.0, "depth": 0, "players": 0, "max_cps": INF}
	var items: Array = ast.get("items", [])
	var bpm := 120.0
	var beats := 4
	for item: Dictionary in items:
		if item["type"] == "param":
			_params[item["name"]] = item
		elif item["type"] == "tempo":
			bpm = float(item["bpm"])
			beats = int(item["beats"])
	for item: Dictionary in items:
		if item["type"] == "tempo_bind":
			# The bind drives the tempo: its upper end is what counts.
			bpm = maxf(float(item["lo"]), float(item["hi"]))
	_cps = maxf(bpm / 60.0 / _bar_beats(beats), CueValidator.MIN_CHARGED_CPS)
	_top_cps = _cps
	_tempos_of_states(items, bpm, _bar_beats(beats))
	var file_cps := _cps
	var fills := 0
	for item: Dictionary in items:
		if _failed:
			break
		_at = item
		_statement_numbers(item)
		_cps = file_cps
		match String(item["type"]):
			"chords":
				_chord_cost(item, "chords", peak)
			"tempo":
				if float(item["bpm"]) > CueValidator.MAX_BPM or int(item["beats"]) > CueValidator.MAX_BEATS:
					_report("E_LIMIT_TEMPO", "tempo is above %d bpm or %d beats per bar" % [
						CueValidator.MAX_BPM, CueValidator.MAX_BEATS])
			"tempo_bind":
				_check_bpm(maxf(float(item["lo"]), float(item["hi"])))
			"let":
				_lets[item["name"]] = _eval(item["expr"])
			"state":
				if item.has("tempo"):
					_check_bpm(float(item["tempo"]))
				_cps = _state_cps.get(item["name"], file_cps)
				if item.has("chords"):
					_chord_cost(item["chords"], "chords of " + String(item["name"]), peak)
				var layers: Array = []
				var nodes: Array = []
				# Every layer plays, heard or not.
				var lines: Array = (item["layers"] as Array).duplicate()
				for block: Dictionary in item.get("blocks", []):
					lines.append_array(block["lines"])
				for layer: Dictionary in lines:
					_at = layer
					layers.append(_pattern(_eval(layer)))
					nodes.append(layer)
				_at = item
				_playing("state " + String(item["name"]), _stack(layers), layers, nodes, peak)
				# An intro or an outro plays in place of the state's lines, so each is costed alone.
				for section: Dictionary in item.get("sections", []):
					if _failed:
						break
					var parts: Array = []
					for line: Dictionary in section["lines"]:
						_at = line
						parts.append(_pattern(_eval(line)))
					_at = section
					_playing("%s %s" % [section["kind"], item["name"]], _stack(parts), parts, section["lines"], peak)
			"stinger":
				var sum := _pattern(_eval(item["expr"]))
				_cps = _top_cps
				_playing("stinger " + String(item["name"]), sum, [sum], [item["expr"]], peak)
			"transition":
				if item["fill"] != null:
					var sum := _pattern(_eval(item["fill"]))
					_cps = _top_cps
					_playing("fill %d" % fills, sum, [sum], [item["fill"]], peak)
				fills += 1
	if not _failed:
		peak["players"] = _players(ast)
	peak["size"] = _built
	peak["patterns"] = _playing_figures
	return peak


func _check_bpm(bpm: float) -> void:
	if bpm > CueValidator.MAX_BPM:
		_report("E_LIMIT_TEMPO", "tempo is above %d bpm" % CueValidator.MAX_BPM)


# What each state can play at. One that can be left with a fade plays on under whatever comes
# after, and after that: set_state() reaches every state, so that is the fastest of the cue. Any
# other plays at its own tempo (or the file's), or one it can glide from, through other states too.
# Fills and stingers outlast switches, and are costed at the fastest. Nothing to work out where no
# state has a tempo of its own.
func _tempos_of_states(items: Array, file_bpm: float, beats: float) -> void:
	var names: Array = []
	var rules: Array = []
	var own := false
	for item: Dictionary in items:
		if item["type"] == "state":
			names.append(item["name"])
			own = own or item.has("tempo")
			var bpm := float(item.get("tempo", file_bpm))
			_state_cps[item["name"]] = maxf(bpm / 60.0 / beats, CueValidator.MIN_CHARGED_CPS)
			_top_cps = maxf(_top_cps, _state_cps[item["name"]])
		elif item["type"] == "transition":
			rules.append(item)
	if not own:
		_state_cps.clear()
		_top_cps = _cps
		return
	# Read off the rules and not off every pair of states, of which a hostile file has millions.
	var glides: Dictionary = {}   # state -> those that can start at its tempo
	var fades: Dictionary = {}   # state -> true: it can be left with a fade
	var written: Dictionary = {}   # "from to" -> a rule names the pair itself
	var any: Dictionary = {}   # to -> the first rule from "*"
	for rule: Dictionary in rules:
		if rule["from"] == "*":
			any.get_or_add(rule["to"], rule)
		elif not written.has(rule["from"] + " " + rule["to"]):
			written[rule["from"] + " " + rule["to"]] = true
			_link(glides, fades, rule["from"], rule["to"], rule)
	for to: String in any:
		for from: String in names:
			if not written.has(from + " " + to):
				_link(glides, fades, from, to, any[to])
	# From the fastest down, so that each state is raised once.
	var order := names.duplicate()
	order.sort_custom(func(a: String, b: String) -> bool: return _state_cps[a] > _state_cps[b])
	var seen: Dictionary = {}
	for first: String in order:
		if seen.has(first):
			continue
		var waiting: Array = [first]
		seen[first] = true
		while not waiting.is_empty():
			for other: String in glides.get(waiting.pop_back(), []):
				if not seen.has(other) and _state_cps.has(other):
					seen[other] = true
					_state_cps[other] = maxf(_state_cps[other], _state_cps[first])
					waiting.append(other)
	for name: String in fades:
		if _state_cps.has(name):
			_state_cps[name] = _top_cps


# What the rule for `from` -> `to` lets happen to the tempo of the two.
static func _link(glides: Dictionary, fades: Dictionary, from: String, to: String, rule: Dictionary) -> void:
	if from == to:
		return
	if _num_or(rule.get("fade")) > 0.0:
		fades[from] = true
	if _num_or(rule.get("glide")) > 0.0:
		glides.get_or_add(from, []).append(to)


static func _num_or(value: Variant) -> float:
	return 0.0 if value == null else float(value)


# A chord is looked up on the main thread, a cycle at a time: it is held to the same limits.
func _chord_cost(item: Dictionary, label: String, peak: Dictionary) -> void:
	_at = item["expr"]
	var sum := _pattern(_eval(item["expr"]))
	_playing(label, sum, [sum], [item["expr"]], peak)


static func _bar_beats(beats: int) -> float:
	return float(maxi(1, beats))


## A player is created for every instrument of every state, plus those of the
## transitions and stingers.
func _players(ast: Dictionary) -> int:
	var groups := CueScan.instruments(ast)
	var total := 0
	for group: String in groups:
		total += (groups[group] as PackedStringArray).size()
		if total > CueValidator.MAX_PLAYERS:
			_at = {}
			for item: Dictionary in ast.get("items", []):
				if item["type"] == "state" and item["name"] == group.get_slice("#", 0):
					_at = item
			var all := 0
			for other: String in groups:
				all += (groups[other] as PackedStringArray).size()
			_report("E_LIMIT_PLAYERS", "the cue needs %d players (one per instrument in each state and in each of its layers, plus transitions and stingers), limit %d" % [
				all, CueValidator.MAX_PLAYERS])
			break
	return total


## The numbers that sit in a statement rather than in an expression.
func _statement_numbers(item: Dictionary) -> void:
	var values: Array = []
	for key: String in ["lo", "hi", "default", "fade", "len", "glide", "tempo", "stop", "stutter", "into"]:
		if item.get(key) != null:
			values.append(float(item[key]))
	if item.get("quant") != null:
		values.append(float(item["quant"]["count"]))
	for section: Dictionary in item.get("sections", []):
		if absf(float(section["bars"])) > CueValidator.MAX_NUMBER:
			_at = section   # the line of its header, not the state's
			values.append(float(section["bars"]))
	for block: Dictionary in item.get("blocks", []):
		for key: String in ["threshold", "margin", "fade"]:
			if block.get(key) != null:
				values.append(float(block[key]))
	for value: float in values:
		if absf(value) > CueValidator.MAX_NUMBER:
			_report("E_LIMIT_NUMBER", "number is above %d" % CueValidator.MAX_NUMBER)


## Checks what plays at one time: a state's layers together, a stinger or a fill.
## `layers` and `nodes` are its parts, to name the heaviest one.
func _playing(label: String, sum: Dictionary, layers: Array, nodes: Array, peak: Dictionary) -> void:
	# The scheduler also handles every onset.
	var work: float = sum["w"] + sum["e"]
	var load: float = work * _cps + sum["pw"] * CueValidator.WINDOWS_PER_SECOND
	_playing_figures[label] = {"events": sum["e"], "pieces": sum["h"], "work": work, "window_work": sum["pw"], "cps": _cps}
	peak["events"] = maxf(peak["events"], sum["e"])
	peak["pieces"] = maxf(peak["pieces"], sum["h"])
	peak["work"] = maxf(peak["work"], work)
	peak["window_work"] = maxf(peak["window_work"], sum["pw"])
	peak["load"] = maxf(peak["load"], load)
	if work > 0.0:
		peak["max_cps"] = minf(peak["max_cps"],
			(CueValidator.MAX_WORK_PER_SECOND - sum["pw"] * CueValidator.WINDOWS_PER_SECOND) / work)
	peak["resolution"] = maxf(peak["resolution"], sum["g"] * sum["c"])
	peak["depth"] = maxi(peak["depth"], sum["d"])
	if sum["e"] > CueValidator.MAX_EVENTS_PER_CYCLE:
		_over("E_LIMIT_DENSITY", label, "events in one cycle", sum["e"],
			CueValidator.MAX_EVENTS_PER_CYCLE, layers, nodes, func(x: Dictionary) -> float: return x["e"])
	elif work > CueValidator.MAX_QUERY_WORK:
		_over("E_LIMIT_COMPLEXITY", label, "steps of work to query one cycle", work,
			CueValidator.MAX_QUERY_WORK, layers, nodes, func(x: Dictionary) -> float: return x["w"] + x["e"])
	elif load > CueValidator.MAX_WORK_PER_SECOND:
		var cps := _cps
		_over("E_LIMIT_COMPLEXITY", label, "steps of work per second at %s cycles per second" % String.num(cps, 2), load,
			CueValidator.MAX_WORK_PER_SECOND, layers, nodes,
			func(x: Dictionary) -> float: return (x["w"] + x["e"]) * cps + x["pw"] * CueValidator.WINDOWS_PER_SECOND)


func _over(code: String, label: String, what: String, figure: float, limit: int,
		layers: Array, nodes: Array, cost: Callable) -> void:
	var heaviest := 0
	for i: int in range(1, layers.size()):
		if cost.call(layers[i]) > cost.call(layers[heaviest]):
			heaviest = i
	_at = nodes[heaviest]
	_report(code, "%s: about %s %s, limit %d; heaviest layer: line %d, with about %s" % [label,
		_about(figure), what, limit, int(_at.get("line", 1)), _about(cost.call(layers[heaviest]))])


## Two significant digits, rounded up.
static func _about(value: float) -> String:
	if value >= HUGE:
		return "1e18 or more"
	var step := 1.0
	while value / step >= 100.0:
		step *= 10.0
	return str(int(ceilf(value / step) * step))


func _report(code: String, message: String) -> void:
	if _failed:
		return
	# The first limit is enough: every bound after it would be built on it.
	_failed = true
	diags.append({
		"code": code,
		"message": message,
		"line": maxi(1, int(_at.get("line", 1))),
		"col": maxi(1, int(_at.get("col", 1))),
		"severity": "error",
	})


## Applies the limits that hold for every pattern, playing or not.
func _checked(sum: Dictionary) -> Dictionary:
	for key: String in ["e", "h", "q", "w", "pw", "s", "b", "g", "c", "l"]:
		sum[key] = minf(sum[key], HUGE)
	if sum["d"] > CueValidator.MAX_DEPTH:
		_report("E_LIMIT_DEPTH", "nesting is deeper than %d levels" % CueValidator.MAX_DEPTH)
	elif sum["c"] > CONTINUOUS:
		_report("E_LIMIT_RESOLUTION", "two signal or game() time factors are nested; only one can keep time exact")
	elif sum["c"] > 1.0 and sum["g"] > CueValidator.MAX_SIGNAL_GRID:
		_report("E_LIMIT_RESOLUTION", "a signal or game() time factor over a cycle cut into about %s parts, limit %d%s" % [
			_about(sum["g"]), CueValidator.MAX_SIGNAL_GRID, _rounder(sum)])
	elif sum["g"] > CueValidator.MAX_TIME_RESOLUTION:
		_report("E_LIMIT_RESOLUTION", "a cycle is divided into about %s parts, limit %d%s" % [
			_about(sum["g"]), CueValidator.MAX_TIME_RESOLUTION, _rounder(sum)])
	elif sum["s"] > CueValidator.MAX_PATTERN_SIZE:
		_report("E_LIMIT_COMPLEXITY", "too large: more than %d pattern objects" % CueValidator.MAX_PATTERN_SIZE)
	return sum


## The decimal behind a fine grid, and a number near it that cuts in sixteenths.
static func _rounder(sum: Dictionary) -> String:
	if sum["gn"] < FINE_DECIMAL:
		return ""
	var value: float = sum["gv"]
	var near := signf(value) * maxf(roundf(absf(value) * 16.0) / 16.0, 0.015625)
	return "; %s alone cuts a cycle into %d parts, so use a rounder number such as %s" % [
		String.num(value), int(sum["gn"]), String.num(near)]


static func _finest(out: Dictionary, value: float, parts: float) -> void:
	if parts > out["gn"]:
		out["gv"] = value
		out["gn"] = parts


func _build(count: float) -> void:
	_built = minf(_built + count, HUGE)
	if _built > CueValidator.MAX_PATTERN_SIZE:
		_report("E_LIMIT_COMPLEXITY", "too large: more than %d pattern objects" % CueValidator.MAX_PATTERN_SIZE)


## Counts `count` objects built by a method, both in the file's total and in `out`.
func _add_objects(out: Dictionary, count: float) -> void:
	_build(count)
	out["s"] += count
	out["b"] += count


func _count(value: float, what: String) -> float:
	if value > CueValidator.MAX_REPEAT:
		_report("E_LIMIT_REPEAT", "%s is above %d" % [what, CueValidator.MAX_REPEAT])
		return float(CueValidator.MAX_REPEAT)
	return maxf(value, 0.0)


# Summaries.

static func _leaf(events: float = 1.0) -> Dictionary:
	var haps := minf(events, 1.0)
	return {"e": events, "h": haps, "q": haps, "w": 1.0, "pw": 1.0, "s": 1.0, "b": 0.0,
		"g": 1.0, "c": 1.0, "gv": 0.0, "gn": 0.0, "rv": 0.0, "u": 1.0, "d": 1, "l": 1.0, "mn": INF, "mx": -INF, "r": 1.0, "lo": INF, "snd": false}


func _number(value: float) -> Dictionary:
	var out := _leaf()
	if absf(value) > CueValidator.MAX_NUMBER:
		_report("E_LIMIT_NUMBER", "number is above %d" % CueValidator.MAX_NUMBER)
		return out
	out["mn"] = value
	out["mx"] = value
	out["r"] = _denominator(value)
	out["rv"] = value
	if value != 0.0:
		out["lo"] = absf(value)
	return out


## A signal: one hap per query and no events of its own.
static func _continuous(smallest: float, largest: float, closest: float) -> Dictionary:
	var out := _leaf()
	out["mn"] = smallest
	out["mx"] = largest
	out["lo"] = closest
	out["r"] = CONTINUOUS
	out["l"] = 0.0
	return out


## The largest magnitude among the values.
static func _magnitude(sum: Dictionary) -> float:
	return 0.0 if sum["mn"] > sum["mx"] else maxf(absf(sum["mn"]), absf(sum["mx"]))


static func _low(sum: Dictionary) -> float:
	return 0.0 if sum["mn"] > sum["mx"] else float(sum["mn"])


static func _high(sum: Dictionary) -> float:
	return 0.0 if sum["mn"] > sum["mx"] else float(sum["mx"])


## The value bounds of a pattern that may take any of `parts`' values.
static func _values(out: Dictionary, parts: Array) -> void:
	var sounds := not parts.is_empty()
	for part: Dictionary in parts:
		out["mn"] = minf(out["mn"], part["mn"])
		out["mx"] = maxf(out["mx"], part["mx"])
		out["lo"] = minf(out["lo"], part["lo"])
		if part["r"] > out["r"]:
			out["r"] = part["r"]
			out["rv"] = part["rv"]
		out["d"] = maxi(out["d"], part["d"] + 1)
		out["l"] = maxf(out["l"], part["l"])
		sounds = sounds and (part["snd"] or part["h"] == 0.0)
	out["snd"] = sounds


static func _lcm(a: float, b: float) -> float:
	if a >= 1e9 or b >= 1e9:
		return minf(maxf(a, b) if fmod(maxf(a, b), minf(a, b)) == 0.0 else a * b, HUGE)
	var x := int(maxf(a, 1.0))
	var y := int(maxf(b, 1.0))
	return float(x / CueFrac._gcd(x, y)) * float(y)


## Two grids in one pattern. A signal time already covers any constant grid it
## is compared with, so those do not multiply.
static func _join_grid(out: Dictionary, other: Dictionary) -> void:
	_finest(out, other["gv"], other["gn"])
	if out["c"] > 1.0 or other["c"] > 1.0:
		out["g"] = maxf(out["g"], other["g"])
		out["c"] = maxf(out["c"], other["c"])
	else:
		out["g"] = _lcm(out["g"], other["g"])


## Grids of parts side by side (layers, cat and sequence parts). Their times
## never meet, so a signal factor in one part is not held against the constant
## grid of another: each part has passed _checked on its own.
static func _beside_grid(out: Dictionary, part: Dictionary) -> void:
	if (out["c"] > 1.0) == (part["c"] > 1.0):
		_join_grid(out, part)
	elif part["c"] > 1.0:
		out["gv"] = part["gv"]
		out["gn"] = part["gn"]
		out["g"] = part["g"]
		out["c"] = part["c"]


## The haps of a small query beyond the first. A rule's constant covers one.
static func _extra(sum: Dictionary) -> float:
	return maxf(sum["q"] - 1.0, 0.0)


## A step applied to every hap one at a time, in a whole cycle and in a small query.
static func _per_hap(out: Dictionary, steps: float = 1.0) -> void:
	out["w"] += steps * out["h"]
	out["pw"] += steps * _extra(out)


func _stack(parts: Array) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	for part: Dictionary in parts:
		for key: String in ["e", "h", "q", "w", "pw", "s", "b"]:
			out[key] += part[key]
		out["u"] = maxf(out["u"], part["u"])
		_beside_grid(out, part)
	return _checked(out)


## One part per cycle.
func _alternate(parts: Array) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	for part: Dictionary in parts:
		for key: String in ["e", "h", "q"]:
			out[key] = maxf(out[key], part[key])
		out["w"] = maxf(out["w"], part["w"] + 2.0)
		out["pw"] = maxf(out["pw"], part["pw"] + 2.0)
		out["s"] += part["s"]
		out["b"] += part["b"]
		out["u"] = maxf(out["u"], part["u"])
		_beside_grid(out, part)
	# cat() moves every hap it returns to the cycle that was asked for.
	_per_hap(out)
	return _checked(out)


## Parts side by side in one cycle, which is cut into `slots`. A weighted
## sequence is a stack of compressed parts, so a small query asks all of them.
func _sequence(parts: Array, slots: float, weighted: bool = false) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	var widest := 0.0
	var densest := 0.0
	var total := 0.0
	for part: Dictionary in parts:
		for key: String in ["e", "h", "w", "s", "b"]:
			out[key] += part[key]
		out["w"] += 1.0
		out["q"] = maxf(out["q"], part["q"])
		widest = maxf(widest, part["pw"])
		densest = maxf(densest, part["w"] * part["u"])
		total += part["w"]
		_beside_grid(out, part)
	out["pw"] = widest + 2.0 + (3.0 * parts.size() if weighted else 0.0)
	# Each hap is moved and sped up into its slot: cat() then fast(), or
	# compress() in a weighted sequence.
	_per_hap(out, 2.0)
	if total > 0.0:
		out["u"] = maxf(1.0, minf(densest * parts.size() / total, HUGE))
	out["g"] *= maxf(slots, 1.0)
	if not weighted and not parts.is_empty():
		out["l"] /= parts.size()
	return _checked(out)


static func _is_transform(value: Dictionary) -> bool:
	return value.has("links")


func _pattern(value: Dictionary) -> Dictionary:
	return _leaf(0.0) if _is_transform(value) else value


# The pieces the methods are built from.

## How many cycles of its source one cycle of a sped-up pattern can reach into,
## for counting haps.
static func _cycles_touched(speed: float) -> float:
	if speed <= 0.0:
		return 1.0
	if speed == floorf(speed):
		return speed
	var inverse := 1.0 / speed
	if inverse == floorf(inverse):
		return 1.0
	return ceilf(speed) + 1.0


## A constant speed-up. `aligned` is false when the factor can be any value up
## to `speed`.
func _sped(sum: Dictionary, speed: float, aligned: bool = true) -> Dictionary:
	var out := sum.duplicate()
	var touched := _cycles_touched(speed) if aligned else ceilf(maxf(speed, 0.0)) + 1.0
	out["e"] *= maxf(speed, 1.0)
	out["h"] *= maxf(touched, 1.0)
	# Every hap's span is mapped back.
	out["w"] = out["w"] * maxf(speed, 1.0) + out["h"] + 2.0
	out["pw"] += _extra(out) + 2.0
	return out


## A shift in time: a cycle of the result straddles two cycles of the source.
static func _shifted(sum: Dictionary, whole_cycles: bool) -> Dictionary:
	var out := sum.duplicate()
	if not whole_cycles:
		out["h"] *= 2.0
	out["w"] += out["h"] + 2.0
	out["pw"] += _extra(out) + 2.0
	return out


## CuePattern.patternify_inner: the argument is queried, and for each of its
## haps a pattern is built (`objects` of them) and queried over that hap.
func _join(arg: Dictionary, inner: Dictionary, objects: float) -> Dictionary:
	var out := inner.duplicate()
	var haps := maxf(arg["h"], 1.0)
	var voices := maxf(arg["q"], 1.0)
	var each: float = objects * BUILD_COST + inner["pw"] + 1.0
	out["e"] = inner["e"] * voices
	# Patterns built from different values do not cut at the same places, so each
	# hap of the argument can cut a piece off at both of its ends.
	out["h"] = inner["h"] * voices + 2.0 * haps * maxf(inner["q"], 1.0)
	out["q"] = inner["q"] * voices
	out["w"] = arg["w"] + haps * each + inner["w"] * voices + out["h"]
	out["pw"] = arg["pw"] + voices * each
	out["s"] += arg["s"]
	out["d"] = maxi(out["d"], arg["d"] + 1)
	_join_grid(out, arg)
	return out


## CuePattern.app_left: the argument is sampled at one instant for each hap.
func _sample(out: Dictionary, arg: Dictionary) -> void:
	# Each hap the argument returns is also turned into a control, then merged.
	var each: float = arg["pw"] + 1.0 + _extra(arg)
	out["w"] += maxf(out["h"], 1.0) * each
	out["pw"] += maxf(out["q"], 1.0) * each
	out["s"] += arg["s"]
	_join_grid(out, arg)


## CuePattern.struct: the source is queried over the whole of each rhythm hap.
func _struct(sum: Dictionary, bools: Dictionary) -> Dictionary:
	var out := sum.duplicate()
	var voices: float = maxf(bools["q"], 1.0)
	var source_voices: float = maxf(sum["q"], 1.0)
	var haps: float = maxf(bools["h"], 1.0)
	out["e"] = bools["e"] * source_voices
	out["h"] = haps * source_voices + sum["h"] * voices
	out["q"] = source_voices * voices
	# The source is queried once per piece of the rhythm, each time over that
	# piece's whole event: a long event cut into many pieces is queried in full
	# for each. Each hap of the result is an intersection on top of that.
	out["w"] = bools["w"] + haps * (sum["pw"] + 1.0) \
			+ sum["w"] * maxf(voices * maxf(bools["l"], 1.0), haps * bools["l"]) + 2.0 * out["h"]
	# A small query repeats over one stretch of the cycle (per window, or per
	# hap that samples it), so it is charged the source's busiest stretch of
	# that length: the average times u, but never more than the whole source.
	var span: float = minf(maxf(bools["l"], 1.0), bools["l"] * sum["u"])
	out["pw"] = bools["pw"] + voices * (sum["pw"] + sum["w"] * span
			+ sum["h"] * minf(bools["l"], 1.0) + 1.0)
	out["s"] += bools["s"]
	out["l"] = bools["l"]
	_join_grid(out, bools)
	return out


## CuePattern.mask: the rhythm is queried over each source hap.
func _mask(sum: Dictionary, bools: Dictionary) -> Dictionary:
	var out := sum.duplicate()
	var voices: float = maxf(bools["q"], 1.0)
	var source_voices: float = maxf(sum["q"], 1.0)
	out["e"] = sum["e"] * voices
	out["h"] = sum["h"] * voices + bools["h"] * source_voices
	out["q"] = source_voices * voices
	out["w"] += bools["w"] * source_voices + maxf(sum["h"], 1.0) * (bools["pw"] + 1.0) + out["h"]
	out["pw"] += source_voices * (bools["pw"] + 1.0)
	out["s"] += bools["s"]
	_join_grid(out, bools)
	return out


## k pulses a cycle: what segment() and euclid() hand to struct.
func _pulses(haps: float, slots: float, work: float) -> Dictionary:
	var out := _leaf(haps)
	out["h"] = maxf(haps, 1.0)
	out["q"] = 1.0
	out["w"] = work
	out["pw"] = 3.0
	out["l"] = 0.0 if slots <= 0.0 else 1.0 / slots
	return out


func _euclid(sum: Dictionary, k: float, n: float) -> Dictionary:
	var onsets := minf(k, n)
	# seq() of n steps: one query per step, and each pulse is made, moved and
	# filtered.
	var bools := _pulses(onsets, n, n + 3.0 * onsets + 1.0)
	bools["g"] = maxf(n, 1.0)
	bools["s"] = 0.0
	return _struct(sum, bools)


## How many parts a constant factor a/b cuts time into: up to a * b.
static func _parts(value: float) -> float:
	var size := minf(absf(value), CueValidator.MAX_NUMBER)
	return _denominator(size) * maxf(ceilf(size), 1.0)


static func _denominator(value: float) -> float:
	return float(CueFrac.from_float(minf(absf(value), CueValidator.MAX_NUMBER)).den)


static func _numbers(node: Variant) -> Array[float]:
	var atoms: Array = []
	CueLib._collect_atoms(node, atoms)
	var out: Array[float] = []
	for atom: Dictionary in atoms:
		if String(atom["text"]).is_valid_float():
			out.append(String(atom["text"]).to_float())
	return out


## The constant numbers a method argument is written with: the number itself, or
## the atoms of a mini string. Empty for anything computed (a signal, a let).
static func _written(node: Dictionary) -> Array[float]:
	if node["type"] == "number":
		return [float(node["value"])]
	if node["type"] == "string":
		return _numbers(node["mini"])
	return []


## Applies a time factor or offset to the grid. `arg` is its summary, `node` its
## expression.
static func _cut(out: Dictionary, arg: Dictionary, node: Dictionary, shift: bool) -> void:
	var values := _written(node)
	if values.is_empty():
		if arg["r"] >= CONTINUOUS:
			out["c"] *= CONTINUOUS
		elif shift:
			_finest(out, arg["rv"], arg["r"])
			out["g"] = _lcm(out["g"], arg["r"])
		else:
			_finest(out, arg["rv"], arg["r"])
			out["g"] *= arg["r"] * maxf(ceilf(_magnitude(arg)), 1.0)
		return
	var all := 1.0
	for value: float in values:
		if value != 0.0:
			var parts := _denominator(value) if shift else _parts(value)
			_finest(out, value, parts)
			all = _lcm(all, parts)
	if shift:
		out["g"] = _lcm(out["g"], all)
	else:
		out["g"] *= all


# Expressions.

func _eval(node: Dictionary) -> Dictionary:
	if _failed:
		return _leaf(0.0)
	_at = node
	match String(node["type"]):
		"number":
			_build(1)
			return _checked(_number(float(node["value"])))
		"string":
			var out := _mini(node["mini"])
			_build(out["s"])
			return out
		"name":
			if _lets.has(node["name"]):
				# A let is compiled once and shared: using it builds nothing.
				var shared: Dictionary = (_lets[node["name"]] as Dictionary).duplicate()
				if not _is_transform(shared):
					shared["s"] = 0.0
				return shared
			return _call(node, node["name"], [], null)
		"call":
			var receiver: Variant = null
			if node["receiver"] != null:
				receiver = _eval(node["receiver"])
			var args: Array = []
			for arg: Dictionary in node["args"]:
				args.append(_eval(arg))
			return _call(node, node["name"], args, receiver)
	return _leaf(0.0)


func _call(node: Dictionary, name: String, args: Array, receiver: Variant) -> Dictionary:
	_at = node
	var entry: Dictionary = CueLib.FUNCTIONS[name]
	var link := {"name": name, "args": args, "at": node}
	var depth := 1
	for arg: Dictionary in args:
		depth = maxi(depth, int(arg["d"]) + 1)
	if receiver == null:
		if entry["kind"] == "method":
			return {"links": [link], "d": depth}
		return _construct(name, args, node)
	var target: Dictionary = receiver
	if not _is_transform(target):
		return _apply(link, target)
	var links: Array = (target["links"] as Array).duplicate()
	links.append(link)
	depth = maxi(depth, int(target["d"]) + 1)
	if depth > CueValidator.MAX_DEPTH:
		_report("E_LIMIT_DEPTH", "nesting is deeper than %d levels" % CueValidator.MAX_DEPTH)
		return {"links": [], "d": 1}
	return {"links": links, "d": depth}


func _construct(name: String, args: Array, node: Dictionary) -> Dictionary:
	_build(1)
	match name:
		"s", "n", "note":
			var sound := _as_sound(args[0])
			# Each hap of the argument becomes a control, at every level of
			# n(n(...)). The argument's own constant covers one hap.
			sound["w"] += maxf(sound["h"] - 1.0, 0.0)
			sound["pw"] += _extra(sound)
			return _checked(sound)
		"stack":
			return _stack(args)
		"cat":
			return _alternate(args)
		"seq":
			return _sequence(args, args.size())
		"silence":
			return _leaf(0.0)
		"sine", "saw", "tri", "square", "rand", "perlin":
			return _continuous(0.0, 1.0, 0.0)
		"irand", "run":
			var count: Dictionary = args[0]
			var constant := _is_constant(node, 0)
			var k := floorf(maxf(_high(count), 0.0))
			var out: Dictionary
			if name == "irand":
				out = _continuous(0.0, maxf(k - 1.0, 0.0), 1.0)
				out["r"] = 1.0
			else:
				k = _count(k, "run() length")
				_build(k)
				out = _leaf(k)
				out["h"] = k
				out["q"] = minf(k, 1.0)
				out["w"] = 3.0 * k + 1.0
				out["pw"] = 3.0
				out["g"] = maxf(k, 1.0)
				out["l"] = 1.0 / maxf(k, 1.0)
				out["s"] = k
				out["mn"] = 0.0
				out["mx"] = maxf(k - 1.0, 0.0)
				out["lo"] = 1.0
			out["d"] = count["d"] + 1
			# A patterned count builds its pattern anew for every hap of it.
			if not constant:
				out = _join(count, out, (k if name == "run" else 1.0) + 1.0)
				# A small count makes events as long as the whole cycle.
				out["l"] = maxf(out["l"], 1.0 if name == "run" else 0.0)
			return _checked(out)
		"game":
			return _game(node)
	_unknown.append(name)
	return _leaf(0.0)


func _game(node: Dictionary) -> Dictionary:
	var atoms: Array = []
	CueLib._collect_atoms(node["args"][0].get("mini"), atoms)
	var name := String(atoms[0]["text"]) if atoms.size() == 1 else String(node["args"][0].get("name", ""))
	var param: Dictionary = _params.get(name, {"lo": 0.0, "hi": 1.0})
	var low := float(param["lo"])
	var high := float(param["hi"])
	return _continuous(low, high, _closest(low, high))


## The smallest magnitude a value anywhere in [low, high] can have.
static func _closest(low: float, high: float) -> float:
	if low > 0.0 or high < 0.0:
		return minf(absf(low), absf(high))
	return 0.0


## s(), n() and note() give sounds, which read as 0 where a number is expected.
static func _as_sound(source: Dictionary) -> Dictionary:
	var out := source.duplicate()
	out["mn"] = INF
	out["mx"] = -INF
	out["r"] = 1.0
	out["lo"] = INF
	out["snd"] = true
	return out


# Methods.

## Fold of a transform summary over a pattern summary.
func _transformed(transform: Dictionary, sum: Dictionary) -> Dictionary:
	var out := sum
	for link: Dictionary in _pattern_links(transform):
		if _failed:
			break
		out = _apply(link, out)
	return out


static func _pattern_links(transform: Dictionary) -> Array:
	return transform["links"] if transform.has("links") else []


## True when the argument is one number, so CueLib applies it directly instead
## of querying it at run time.
static func _is_constant(node: Dictionary, index: int) -> bool:
	var arg: Dictionary = node["args"][index]
	if arg["type"] == "number":
		return true
	if arg["type"] != "string":
		return false
	var atoms: Array = []
	CueLib._collect_atoms(arg["mini"], atoms)
	return atoms.size() == 1 and String(atoms[0]["text"]).is_valid_float()


func _apply(link: Dictionary, sum: Dictionary) -> Dictionary:
	_at = link["at"]
	var name: String = link["name"]
	var args: Array = link["args"]
	var node: Dictionary = link["at"]
	var out := sum.duplicate()
	_add_objects(out, 1.0)
	out["w"] += 1.0
	out["pw"] += 1.0
	for arg: Dictionary in args:
		out["d"] = maxi(out["d"], int(arg["d"]))
	out["d"] += 1
	if out["d"] > CueValidator.MAX_DEPTH:
		return _checked(out)

	match name:
		"fast", "slow":
			var arg: Dictionary = args[0]
			var constant := _is_constant(node, 0)
			var written := not _written(node["args"][0]).is_empty()
			var speed := maxf(_high(arg), 0.0)
			if name == "slow":
				if arg["lo"] <= 0.0:
					_report("E_LIMIT_DENSITY", "slow() argument can come arbitrarily close to 0; give it a range that does not reach 0")
					return out
				speed = 0.0 if is_inf(arg["lo"]) else 1.0 / arg["lo"]
			speed = _count(speed, name + "() speed-up")
			# Events stretch by the inverse of the slowest speed.
			var stretch: float = _magnitude(arg)
			if name == "fast":
				stretch = CONTINUOUS if arg["lo"] <= 0.0 else (0.0 if is_inf(arg["lo"]) else 1.0 / arg["lo"])
			out = _sped(out, speed, constant)
			out["l"] *= stretch
			_cut(out, arg, node["args"][0], false)
			if not constant:
				out = _join(arg, out, 2.0)
		"early", "late":
			_count(_magnitude(args[0]), name + "() shift")
			var constant := _is_constant(node, 0)
			var shift := _high(args[0])
			out = _shifted(out, constant and shift == floorf(shift))
			_cut(out, args[0], node["args"][0], true)
			if not constant:
				out = _join(args[0], out, 2.0)
		"ply":
			var k := _count(floorf(_high(args[0])), "ply() count")
			_add_objects(out, 1.0)
			var haps: float = out["h"]
			out["h"] = minf(haps * k, (out["e"] + maxf(out["q"], 1.0)) * k + haps)
			out["e"] *= k
			out["w"] += haps * k + out["h"]
			# The loop over the k slices runs in full in every window.
			out["pw"] += maxf(out["q"], 1.0) * k
			out["g"] *= maxf(k, 1.0)
			# A patterned count may be 1 in places, which leaves events whole.
			if _is_constant(node, 0):
				out["l"] /= maxf(k, 1.0)
			else:
				out = _join(args[0], out, 1.0)
		"segment":
			var k := _count(maxf(_high(args[0]), 0.0), "segment() count")
			_add_objects(out, 3.0)
			# The longest slot belongs to the smallest count.
			var lowest: float = args[0]["lo"]
			var bools := _pulses(maxf(ceilf(k), 1.0) if k > 0.0 else 0.0, k, 2.0 * maxf(k, 1.0) + 2.0)
			bools["l"] = CONTINUOUS if lowest <= 0.0 else (0.0 if is_inf(lowest) else 1.0 / lowest)
			bools["g"] = _parts(k)
			bools["s"] = 0.0
			out = _struct(out, bools)
			if not _is_constant(node, 0):
				_cut(out, args[0], node["args"][0], false)
				out = _join(args[0], out, 4.0)
		"iter":
			var k := _count(floorf(_high(args[0])), "iter() count")
			# A shifted copy of the source for each of the k cycles.
			_add_objects(out, 2.0 * k)
			out = _shifted(out, k <= 1.0)
			# cat() moves every hap once more.
			_per_hap(out)
			out["g"] = _lcm(out["g"], maxf(k, 1.0))
			if not _is_constant(node, 0):
				out = _join(args[0], out, 2.0 * k + 1.0)
		"struct":
			out = _struct(out, args[0])
		"mask":
			out = _mask(out, args[0])
		"euclid", "euclidRot":
			var k := _count(floorf(maxf(_high(args[0]), 0.0)), "euclid() onsets")
			var n := _count(floorf(maxf(_high(args[1]), 0.0)), "euclid() steps")
			_add_objects(out, n + 2.0)
			out = _euclid(out, k, n)
			# Patterned arguments nest: the innermost builds the rhythm.
			var objects := n + 2.0
			for i: int in range(args.size() - 1, -1, -1):
				if node["args"][i]["type"] != "number":
					out = _join(args[i], out, objects)
					objects = 1.0
			if node["args"][1]["type"] != "number":
				# With few steps a pulse is as long as the whole cycle.
				out["l"] = maxf(out["l"], 1.0)
		"degrade":
			# A random draw for every hap.
			_per_hap(out)
		"rev":
			# The query is reflected, split at cycles, and every hap reflected back.
			_per_hap(out)
			out["w"] += 1.0
			out["pw"] += 2.0
		"palindrome":
			_add_objects(out, 2.0)
			# Every other cycle is a rev() of the source.
			_per_hap(out)
			out["w"] += 3.0
			out["pw"] += 3.0
		"degradeBy":
			_per_hap(out)
			if node["args"][0]["type"] != "number":
				out = _join(args[0], out, 1.0)
		"sometimes", "often", "rarely", "almostNever", "almostAlways", "superimpose", \
				"sometimesBy", "someCycles", "someCyclesBy", "every", "off":
			return _higher_order(link, out)
		"range":
			return _range(link, out)
		_:
			if not CONTROL_LIKE.has(name):
				_unknown.append(name)
			# scale() without an argument costs what the key written out would.
			var arg: Dictionary = _leaf() if args.is_empty() else args[0]
			_sample(out, arg)
			if name == "s" or name == "n" or name == "note":
				return _checked(_as_sound(out))
			if (name == "add" or name == "transpose") and not out["snd"]:
				out["mn"] = _low(out) + minf(_low(arg), 0.0)
				out["mx"] = _high(out) + maxf(_high(arg), 0.0)
				out["lo"] = 0.0
				out["r"] = maxf(out["r"], arg["r"])
	return _checked(out)


func _higher_order(link: Dictionary, out: Dictionary) -> Dictionary:
	var name: String = link["name"]
	var args: Array = link["args"]
	var node: Dictionary = link["at"]
	var transform: Dictionary = args[args.size() - 1]
	var source := out
	if name == "off":
		var shift: Dictionary = args[0]
		_count(_magnitude(shift), "off() shift")
		var written: bool = node["args"][0]["type"] == "number"
		source = _shifted(out, written and _high(shift) == floorf(_high(shift)))
		_cut(source, shift, node["args"][0], true)
		if not written:
			source = _join(shift, source, 2.0)
	var changed := _transformed(transform, source)
	if _failed:
		return out
	var result := out.duplicate()
	result["d"] = maxi(out["d"], int(changed["d"]) + 1)
	result["u"] = maxf(out["u"], changed["u"])
	_values(result, [out, changed])
	result["d"] = maxi(out["d"], int(changed["d"]) + 1)
	result["l"] = maxf(out["l"], changed["l"])
	_join_grid(result, changed)
	var alternates := name == "every" or name == "someCycles" or name == "someCyclesBy"
	for key: String in ["e", "h", "q", "w", "pw"]:
		result[key] = maxf(out[key], changed[key]) if alternates else out[key] + changed[key]
	result["w"] += 2.0
	result["pw"] += 2.0
	if name.begins_with("sometimes") or name in ["often", "rarely", "almostNever", "almostAlways"]:
		# Both halves draw for every hap before keeping it. A small query of
		# many voices is covered by the two source queries added above.
		result["w"] += result["h"]
	var transform_objects: float = maxf(changed["b"] - source["b"], 0.0)
	result["s"] += maxf(changed["s"] - source["s"], 0.0)
	result["b"] += transform_objects
	if name == "every":
		var k := _count(floorf(maxf(_high(args[0]), 0.0)), "every() cycle count")
		_add_objects(result, k)
		if not _is_constant(node, 0):
			result = _join(args[0], result, k + transform_objects + 2.0)
	elif (name == "sometimesBy" or name == "someCyclesBy") and node["args"][0]["type"] != "number":
		# The transform is applied anew for every hap of the probability.
		result = _join(args[0], result, transform_objects + 4.0)
	return _checked(result)


func _range(link: Dictionary, out: Dictionary) -> Dictionary:
	var low: Dictionary = link["args"][0]
	var high: Dictionary = link["args"][1]
	var node: Dictionary = link["at"]
	# Numbers are applied directly; anything else is sampled like a control.
	if node["args"][0]["type"] != "number" or node["args"][1]["type"] != "number":
		_sample(out, low)
		_sample(out, high)
	else:
		_per_hap(out)
	if out["snd"]:
		return _checked(out)
	# v * (hi - lo) + lo is linear in each of the three, so the ends bound it.
	var smallest := INF
	var largest := -INF
	for v: float in [_low(out), _high(out)]:
		for a: float in [_low(low), _high(low)]:
			for b: float in [_low(high), _high(high)]:
				var value := v * (b - a) + a
				smallest = minf(smallest, value)
				largest = maxf(largest, value)
	out["mn"] = smallest
	out["mx"] = largest
	out["r"] = maxf(out["r"], maxf(low["r"], high["r"]))
	out["lo"] = _closest(smallest, largest)
	return _checked(out)


# Mini-notation.

func _mini(node: Variant) -> Dictionary:
	if _failed or not (node is Dictionary):
		return _leaf(0.0)
	var mini: Dictionary = node
	match String(mini.get("type", "")):
		"atom":
			var text := String(mini["text"])
			if text.is_valid_float():
				return _number(text.to_float())
			return _leaf()
		"rest", "repeat_prev":
			return _leaf(0.0)
		"sub":
			var out := _mini(mini["item"])
			out["d"] += 1
			return _checked(out)
		"step":
			return _mini_step(mini)
		"seq":
			return _mini_seq(mini["steps"])
		"stack":
			return _stack((mini["items"] as Array).map(_mini))
		"choice":
			return _alternate((mini["items"] as Array).map(_mini))
		"cat":
			var rows: Array = []
			for item: Dictionary in mini["items"]:
				var steps: Array = item["steps"] if item.get("type") == "seq" else [item]
				var entries: Array = []
				var last := _leaf(0.0)
				for step: Dictionary in steps:
					if step.get("type") != "repeat_prev":
						last = _mini(step)
					for i: int in range(_copies(step)):
						entries.append(last)
					_bound_entries(entries.size())
					if _failed:
						return _leaf(0.0)
				rows.append(_alternate(entries))
			return _stack(rows)
	return _leaf(0.0)


func _copies(step: Dictionary) -> int:
	var copies := 1
	for mod: Dictionary in step.get("mods", []):
		if mod["op"] == "rep":
			copies = int(_count(float(mod["count"]), "replication '!'"))
	return copies


func _bound_entries(count: int) -> void:
	if count > CueValidator.MAX_PATTERN_SIZE:
		_report("E_LIMIT_COMPLEXITY", "too large: more than %d pattern objects" % CueValidator.MAX_PATTERN_SIZE)


func _mini_seq(steps: Array) -> Dictionary:
	var entries: Array = []
	var weights: Array[CueFrac] = []
	var last := _leaf(0.0)
	var last_weight := CueFrac.one()
	var weighted := false
	for step: Dictionary in steps:
		var copies := 1
		if step.get("type") != "repeat_prev":
			last = _mini(step)
			copies = _copies(step)
			last_weight = CueFrac.one()
			for mod: Dictionary in step.get("mods", []):
				if mod["op"] == "weight" and float(mod["value"]) <= CueValidator.MAX_REPEAT:
					last_weight = CueFrac.from_float(float(mod["value"]))
					weighted = weighted or not last_weight.eq(CueFrac.one())
				elif mod["op"] == "weight":
					_count(float(mod["value"]), "weight '@'")
		elif entries.is_empty():
			continue
		for i: int in range(copies):
			entries.append(last)
			weights.append(last_weight)
		_bound_entries(entries.size())
		if _failed:
			return _leaf(0.0)
	if entries.size() == 1:
		return entries[0]
	# Step boundaries are multiples of 1 / (total weight in units of 1 / lcm).
	var scale := 1
	for weight: CueFrac in weights:
		if scale <= CueValidator.MAX_TIME_RESOLUTION:
			scale = scale / CueFrac._gcd(scale, weight.den) * weight.den
	var total := 0.0
	for weight: CueFrac in weights:
		total += float(weight.num) * scale / weight.den
	return _sequence(entries, total, weighted)


func _mini_step(step: Dictionary) -> Dictionary:
	var out := _mini(step["term"]).duplicate()
	for mod: Dictionary in step["mods"]:
		if _failed:
			break
		match String(mod["op"]):
			"fast", "slow":
				out = _mini_factor(out, mod)
			"euclid":
				var k := _count(float(mod["k"]), "euclid onsets")
				var n := _count(float(mod["n"]), "euclid steps")
				out = _euclid(out, k, n)
				out["s"] += n
				out["d"] += 1
			"degrade":
				out["d"] += 1
				out["w"] += 1.0
				out["pw"] += 1.0
				_per_hap(out)
	return _checked(out)


func _mini_factor(source: Dictionary, mod: Dictionary) -> Dictionary:
	var sum := source.duplicate()
	var arg: Dictionary = mod["arg"]
	var values: Array[float] = []
	if arg["type"] == "number":
		values = [float(arg["value"])]
	else:
		values = _numbers(arg)
	var speed := 0.0
	var slowest := INF
	var cuts := 1.0
	for value: float in values:
		if absf(value) > CueValidator.MAX_NUMBER:
			_report("E_LIMIT_NUMBER", "number is above %d" % CueValidator.MAX_NUMBER)
			return sum
		if value <= 0.0:
			continue
		var factor: float = 1.0 / value if mod["op"] == "slow" else value
		speed = maxf(speed, factor)
		slowest = minf(slowest, factor)
		cuts = _lcm(cuts, _parts(value))
		_finest(sum, value, _parts(value))
	speed = _count(speed, "mini factor speed-up")
	var out := _sped(sum, speed)
	out["l"] *= 0.0 if is_inf(slowest) else 1.0 / slowest
	out["g"] *= cuts
	out["d"] += 1
	if arg["type"] != "number":
		# A <...> factor is queried like any patterned argument.
		var factors := _mini(arg)
		factors["g"] = 1.0
		out = _join(factors, out, 2.0)
		out["s"] += values.size()
	return out
