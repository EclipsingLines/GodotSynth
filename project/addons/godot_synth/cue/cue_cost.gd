class_name CueCost
extends RefCounted
## Upper bounds on what a parsed cue would cost to compile and query, computed
## from the AST without building any pattern. CueValidator runs it on a program
## that has no other errors and reports the E_LIMIT_* diagnostics; the limits
## themselves are CueValidator's constants.
##
## A pattern is summarised as a Dictionary:
##   e  events in one cycle         q  events sounding at once
##   w  work to query one cycle     s  pattern objects compiling it builds
##   p  parts a cycle is cut into   d  nesting depth, through lets
##   l  longest event in cycles (struct and segment query their source over it)
##   v  largest numeric value       r  largest denominator of a value
##   lo smallest non-zero magnitude (0: arbitrarily close to zero, INF: always 0)
##   neg  whether a value can be negative
## A transform is summarised as {links: Array, d: int}; applying it folds the
## links over a pattern summary. Bounds are deliberately generous: they must
## never be below the real cost.

## Denominator a continuous value can reach (CueFrac.MAX_DENOMINATOR).
const CONTINUOUS: float = 1000000.0
## Bounds saturate here so that they cannot overflow.
const HUGE: float = 1e18

var diags: Array[Dictionary] = []
var _lets: Dictionary = {}
var _params: Dictionary = {}
var _built: float = 0.0
var _at: Dictionary = {}
var _failed: bool = false


## Diagnostics for `ast`, which must already be free of semantic errors.
static func check(ast: Dictionary) -> Array[Dictionary]:
	var run := CueCost.new()
	run._run(ast)
	return run.diags


## The figures the limits apply to, for measuring real cues:
## {events, work, size, resolution, depth} maxima over the program.
static func measure(ast: Dictionary) -> Dictionary:
	var run := CueCost.new()
	return run._run(ast)


func _run(ast: Dictionary) -> Dictionary:
	var peak := {"events": 0.0, "work": 0.0, "size": 0.0, "resolution": 1.0, "depth": 0}
	var items: Array = ast.get("items", [])
	for item: Dictionary in items:
		if item["type"] == "param":
			_params[item["name"]] = item
	for item: Dictionary in items:
		if _failed:
			break
		_at = item
		_statement_numbers(item)
		match String(item["type"]):
			"tempo":
				if float(item["bpm"]) > CueValidator.MAX_BPM or int(item["beats"]) > CueValidator.MAX_BEATS:
					_report("E_LIMIT_TEMPO", "tempo is above %d bpm or %d beats per bar" % [
						CueValidator.MAX_BPM, CueValidator.MAX_BEATS])
			"let":
				_lets[item["name"]] = _eval(item["expr"])
			"state":
				var layers: Array = []
				for layer: Dictionary in item["layers"]:
					_at = layer
					layers.append(_pattern(_eval(layer)))
				_at = item
				_playing(_stack(layers), peak)
			"stinger":
				_playing(_pattern(_eval(item["expr"])), peak)
			"transition":
				if item["fill"] != null:
					_playing(_pattern(_eval(item["fill"])), peak)
	peak["size"] = _built
	return peak


## The numbers that sit in a statement rather than in an expression.
func _statement_numbers(item: Dictionary) -> void:
	var values: Array = []
	for key: String in ["lo", "hi", "default", "fade", "len"]:
		if item.get(key) != null:
			values.append(float(item[key]))
	if item.get("quant") != null:
		values.append(float(item["quant"]["count"]))
	for value: float in values:
		if absf(value) > CueValidator.MAX_NUMBER:
			_report("E_LIMIT_NUMBER", "number is above %d" % CueValidator.MAX_NUMBER)


## Checks what plays at one time: a state's layers together, a stinger or a fill.
func _playing(sum: Dictionary, peak: Dictionary) -> void:
	peak["events"] = maxf(peak["events"], sum["e"])
	peak["work"] = maxf(peak["work"], sum["w"])
	peak["resolution"] = maxf(peak["resolution"], sum["p"])
	peak["depth"] = maxi(peak["depth"], sum["d"])
	if sum["e"] > CueValidator.MAX_EVENTS_PER_CYCLE:
		_report("E_LIMIT_DENSITY", "more than %d events in one cycle" % CueValidator.MAX_EVENTS_PER_CYCLE)
	elif sum["w"] > CueValidator.MAX_QUERY_WORK:
		_report("E_LIMIT_COMPLEXITY", "too expensive to query: more than %d steps for one cycle" % CueValidator.MAX_QUERY_WORK)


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
	for key: String in ["e", "q", "w", "s", "p", "l"]:
		sum[key] = minf(sum[key], HUGE)
	if sum["d"] > CueValidator.MAX_DEPTH:
		_report("E_LIMIT_DEPTH", "nesting is deeper than %d levels" % CueValidator.MAX_DEPTH)
	elif sum["p"] > CueValidator.MAX_TIME_RESOLUTION:
		_report("E_LIMIT_RESOLUTION", "a cycle is divided into more than %d parts" % CueValidator.MAX_TIME_RESOLUTION)
	elif sum["s"] > CueValidator.MAX_PATTERN_SIZE:
		_report("E_LIMIT_COMPLEXITY", "too large: more than %d pattern objects" % CueValidator.MAX_PATTERN_SIZE)
	return sum


func _build(count: float) -> void:
	_built = minf(_built + count, HUGE)
	if _built > CueValidator.MAX_PATTERN_SIZE:
		_report("E_LIMIT_COMPLEXITY", "too large: more than %d pattern objects" % CueValidator.MAX_PATTERN_SIZE)


func _count(value: float, what: String) -> float:
	if value > CueValidator.MAX_REPEAT:
		_report("E_LIMIT_REPEAT", "%s is above %d" % [what, CueValidator.MAX_REPEAT])
		return float(CueValidator.MAX_REPEAT)
	return value


# Summaries.

static func _leaf(events: float = 1.0) -> Dictionary:
	return {"e": events, "q": minf(events, 1.0), "w": 1.0, "s": 1.0, "p": 1.0, "d": 1,
		"v": 0.0, "r": 1.0, "lo": INF, "neg": false, "l": 1.0}


func _number(value: float) -> Dictionary:
	var out := _leaf()
	if absf(value) > CueValidator.MAX_NUMBER:
		_report("E_LIMIT_NUMBER", "number is above %d" % CueValidator.MAX_NUMBER)
		return out
	out["v"] = absf(value)
	out["neg"] = value < 0.0
	if value != 0.0:
		out["lo"] = absf(value)
		var exact := CueFrac.from_float(value)
		out["r"] = float(exact.den)
	return out


static func _continuous(largest: float, smallest: float, negative: bool) -> Dictionary:
	var out := _leaf()
	out["v"] = largest
	out["lo"] = smallest
	out["r"] = CONTINUOUS
	out["neg"] = negative
	# A signal has no events of its own.
	out["l"] = 0.0
	return out


## The value bounds of a pattern that may take any of `parts`' values.
static func _values(out: Dictionary, parts: Array) -> void:
	for part: Dictionary in parts:
		out["v"] = maxf(out["v"], part["v"])
		out["r"] = maxf(out["r"], part["r"])
		out["lo"] = minf(out["lo"], part["lo"])
		out["neg"] = out["neg"] or part["neg"]
		out["d"] = maxi(out["d"], part["d"] + 1)
		out["l"] = maxf(out["l"], part["l"])


func _stack(parts: Array) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	for part: Dictionary in parts:
		for key: String in ["e", "q", "w", "s"]:
			out[key] += part[key]
		out["p"] = maxf(out["p"], part["p"])
	return _checked(out)


## One part per cycle.
func _alternate(parts: Array) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	for part: Dictionary in parts:
		out["e"] = maxf(out["e"], part["e"])
		out["q"] = maxf(out["q"], part["q"])
		out["w"] = maxf(out["w"], part["w"] + 1.0)
		out["p"] = maxf(out["p"], part["p"])
		out["s"] += part["s"]
	return _checked(out)


## Parts side by side in one cycle, which is cut into `slots`.
func _sequence(parts: Array, slots: float) -> Dictionary:
	var out := _leaf(0.0)
	_values(out, parts)
	var finest := 1.0
	for part: Dictionary in parts:
		out["e"] += part["e"]
		out["w"] += part["w"]
		out["s"] += part["s"]
		out["q"] = maxf(out["q"], part["q"])
		finest = maxf(finest, part["p"])
	out["p"] = finest * maxf(slots, 1.0)
	return _checked(out)


static func _is_transform(value: Dictionary) -> bool:
	return value.has("links")


func _pattern(value: Dictionary) -> Dictionary:
	return _leaf(0.0) if _is_transform(value) else value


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
		return _construct(name, args)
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


func _construct(name: String, args: Array) -> Dictionary:
	_build(1)
	match name:
		"s", "n", "note":
			return _as_sound(args[0])
		"stack":
			return _stack(args)
		"cat":
			return _alternate(args)
		"seq":
			return _sequence(args, args.size())
		"silence":
			return _leaf(0.0)
		"sine", "saw", "tri", "square", "rand", "perlin":
			return _continuous(1.0, 0.0, false)
		"irand":
			var out := _continuous(args[0]["v"], 1.0, args[0]["neg"])
			out["r"] = 1.0
			out["d"] = args[0]["d"] + 1
			# A patterned count is queried first: one value per event of it.
			var count: Dictionary = args[0]
			out["e"] = maxf(count["e"], 1.0)
			out["q"] = maxf(count["q"], 1.0)
			out["w"] = count["w"] + out["e"]
			out["s"] = count["s"] + 1.0
			out["p"] = count["p"]
			out["l"] = count["l"]
			return _checked(out)
		"run":
			var k := _count(floorf(args[0]["v"]), "run() length")
			_build(k)
			# A patterned count builds one run per event of it, at each query.
			var count: Dictionary = args[0]
			var runs := maxf(count["e"], 1.0)
			var out := _leaf(k * maxf(count["q"], 1.0))
			out["q"] = maxf(count["q"], 1.0)
			out["w"] = count["w"] + runs * (k + 1.0)
			out["s"] = k + count["s"]
			out["p"] = maxf(k, 1.0) * count["p"]
			out["v"] = k
			out["lo"] = 1.0
			out["d"] = args[0]["d"] + 1
			return _checked(out)
		"game":
			return _game(_at)
	return _leaf(0.0)


func _game(node: Dictionary) -> Dictionary:
	var atoms: Array = []
	CueLib._collect_atoms(node["args"][0].get("mini"), atoms)
	var name := String(atoms[0]["text"]) if atoms.size() == 1 else String(node["args"][0].get("name", ""))
	var param: Dictionary = _params.get(name, {"lo": 0.0, "hi": 1.0})
	var low := float(param["lo"])
	var high := float(param["hi"])
	var smallest := 0.0
	if low > 0.0 or high < 0.0:
		smallest = minf(absf(low), absf(high))
	return _continuous(maxf(absf(low), absf(high)), smallest, low < 0.0)


## s(), n() and note() give sounds, which read as 0 where a number is expected.
static func _as_sound(source: Dictionary) -> Dictionary:
	var out := source.duplicate()
	out["v"] = 0.0
	out["r"] = 1.0
	out["lo"] = INF
	out["neg"] = false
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


## True when the argument is one number, so the method applies it directly
## instead of querying it at run time.
static func _is_constant(link: Dictionary, index: int) -> bool:
	var node: Dictionary = link["at"]["args"][index]
	if node["type"] == "number":
		return true
	if node["type"] != "string":
		return false
	var atoms: Array = []
	CueLib._collect_atoms(node["mini"], atoms)
	return atoms.size() == 1 and String(atoms[0]["text"]).is_valid_float()


## The extra cost of a method whose argument is queried as a pattern: the
## receiver is queried again for every event of the argument.
func _patterned(link: Dictionary, index: int, out: Dictionary, inner_work: float) -> void:
	var arg: Dictionary = link["args"][index]
	if _is_constant(link, index):
		return
	var slices := maxf(arg["e"], 1.0)
	out["e"] *= maxf(arg["q"], 1.0)
	out["q"] *= maxf(arg["q"], 1.0)
	out["w"] += arg["w"] + slices * (inner_work + 1.0)
	out["p"] *= arg["p"]
	out["s"] += arg["s"]


func _apply(link: Dictionary, sum: Dictionary) -> Dictionary:
	_at = link["at"]
	var name: String = link["name"]
	var args: Array = link["args"]
	var out := sum.duplicate()
	_build(1)
	out["s"] += 1.0
	out["w"] += 1.0
	for arg: Dictionary in args:
		out["d"] = maxi(out["d"], int(arg["d"]))
	out["d"] += 1
	if out["d"] > CueValidator.MAX_DEPTH:
		return _checked(out)

	match name:
		"fast", "slow":
			var arg: Dictionary = args[0]
			var speed: float = arg["v"]
			if name == "slow":
				if arg["lo"] <= 0.0:
					_report("E_LIMIT_DENSITY", "slow() argument can come arbitrarily close to 0; give it a range that does not reach 0")
					return out
				speed = 0.0 if is_inf(arg["lo"]) else 1.0 / arg["lo"]
			speed = _count(speed, name + "() speed-up")
			out["e"] *= maxf(speed, 1.0)
			out["w"] *= maxf(speed, 1.0)
			# Events stretch by the inverse of the slowest speed.
			var stretch: float = arg["v"]
			if name == "fast":
				stretch = CONTINUOUS if arg["lo"] <= 0.0 else (0.0 if is_inf(arg["lo"]) else 1.0 / arg["lo"])
			out["l"] *= stretch
			# A factor a/b cuts time into up to a * b parts.
			var parts: float = arg["r"] * (1.0 if arg["r"] >= CONTINUOUS else maxf(ceilf(arg["v"]), 1.0))
			out["p"] *= parts
			_patterned(link, 0, out, sum["w"])
		"early", "late":
			_count(args[0]["v"], name + "() shift")
			out["p"] *= args[0]["r"]
			_patterned(link, 0, out, sum["w"])
		"ply":
			var k := _count(floorf(args[0]["v"]), "ply() count")
			_build(k)
			out["e"] *= k
			out["w"] += sum["e"] * k
			out["p"] *= maxf(k, 1.0)
			_patterned(link, 0, out, sum["w"])
		"segment":
			var k := _count(args[0]["v"], "segment() count")
			_build(k)
			# The source is queried over each of the k slots, however long they are.
			var arg: Dictionary = args[0]
			var length: float = CONTINUOUS if arg["lo"] <= 0.0 else (0.0 if is_inf(arg["lo"]) else 1.0 / arg["lo"])
			out["e"] = k * maxf(sum["q"], 1.0)
			out["w"] = sum["w"] * maxf(k, 1.0) * maxf(length, 1.0) + k
			out["l"] = length
			out["p"] *= args[0]["r"] * maxf(ceilf(k), 1.0)
			_patterned(link, 0, out, out["w"])
		"iter":
			var k := _count(floorf(args[0]["v"]), "iter() count")
			_build(k)
			out["s"] += k
			out["p"] *= maxf(k, 1.0)
			_patterned(link, 0, out, sum["w"])
		"struct", "mask":
			var bools: Dictionary = args[0]
			# Each voice of the rhythm that covers an event's start repeats it.
			var voices: float = maxf(bools["q"], 1.0)
			out["e"] = bools["e"] * maxf(sum["q"], 1.0) if name == "struct" else sum["e"] * voices
			out["q"] = maxf(sum["q"], 1.0) * voices
			if name == "struct":
				# The source is queried over the whole of each event of the rhythm.
				out["w"] += bools["w"] + maxf(bools["e"], 1.0) * sum["w"] * maxf(bools["l"], 1.0)
				out["l"] = bools["l"]
			else:
				out["w"] += bools["w"] + maxf(sum["e"], 1.0) * bools["w"]
			out["p"] *= bools["p"]
			out["s"] += bools["s"]
		"euclid", "euclidRot":
			var k := _count(floorf(args[0]["v"]), "euclid() onsets")
			var n := _count(floorf(args[1]["v"]), "euclid() steps")
			_build(n)
			var onsets := minf(k, n)
			out["e"] = onsets * maxf(sum["q"], 1.0)
			out["w"] += n + maxf(onsets, 1.0) * sum["w"]
			out["l"] = 1.0
			out["s"] += n
			out["p"] *= maxf(n, 1.0)
			for i: int in range(args.size()):
				_patterned(link, i, out, out["w"])
		"degrade", "rev", "palindrome":
			pass
		"degradeBy":
			_patterned(link, 0, out, sum["w"])
		"sometimes", "often", "rarely", "almostNever", "almostAlways", "superimpose", \
				"sometimesBy", "someCycles", "someCyclesBy", "every", "off":
			return _higher_order(link, sum, out)
		"range":
			return _range(link, sum, out)
		_:
			# Controls, scale, transpose and add: the argument is sampled once per event.
			var arg: Dictionary = args[0]
			out["w"] += maxf(sum["e"], 1.0) * arg["w"]
			out["p"] = maxf(out["p"], arg["p"])
			out["s"] += arg["s"]
			if name == "s" or name == "n" or name == "note":
				return _checked(_as_sound(out))
			if name == "add" or name == "transpose":
				out["v"] += arg["v"]
				out["r"] = maxf(out["r"], arg["r"])
				out["lo"] = 0.0
				out["neg"] = true
	return _checked(out)


func _higher_order(link: Dictionary, sum: Dictionary, out: Dictionary) -> Dictionary:
	var name: String = link["name"]
	var args: Array = link["args"]
	var transform: Dictionary = args[args.size() - 1]
	var source := sum
	if name == "off":
		_count(args[0]["v"], "off() shift")
		source = sum.duplicate()
		source["p"] *= args[0]["r"]
	var changed := _transformed(transform, source)
	if _failed:
		return out
	out["d"] = maxi(out["d"], int(changed["d"]) + 1)
	out["p"] = maxf(out["p"], changed["p"])
	_values(out, [changed])
	out["l"] = maxf(sum["l"], changed["l"])
	var alternates := name == "every" or name == "someCycles" or name == "someCyclesBy"
	for key: String in ["e", "q", "w"]:
		out[key] = maxf(sum[key], changed[key]) if alternates else sum[key] + changed[key]
	out["w"] += 1.0
	out["s"] += maxf(changed["s"] - source["s"], 0.0)
	if name == "every":
		var k := _count(floorf(args[0]["v"]), "every() cycle count")
		_build(k)
		out["s"] += k
	if name == "every" or name == "off" or name == "sometimesBy" or name == "someCyclesBy":
		_patterned(link, 0, out, out["w"])
	return _checked(out)


func _range(link: Dictionary, sum: Dictionary, out: Dictionary) -> Dictionary:
	var low: Dictionary = link["args"][0]
	var high: Dictionary = link["args"][1]
	# A 0..1 source stays between the ends; anything wider extrapolates.
	out["v"] = sum["v"] * (low["v"] + high["v"]) + low["v"]
	if sum["v"] <= 1.0 and not sum["neg"]:
		out["v"] = maxf(low["v"], high["v"])
	out["neg"] = low["neg"] or high["neg"] or sum["neg"]
	# The values stay clear of 0 only between two ends of one sign, away from 0.
	out["lo"] = 0.0
	if not out["neg"] and sum["v"] <= 1.0 and low["v"] > 0.0 and high["v"] > 0.0:
		out["lo"] = minf(low["lo"], high["lo"])
	out["r"] = maxf(sum["r"], maxf(low["r"], high["r"]))
	for i: int in range(2):
		if not _is_constant(link, i):
			var arg: Dictionary = link["args"][i]
			out["w"] += maxf(sum["e"], 1.0) * arg["w"]
			out["s"] += arg["s"]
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
	for step: Dictionary in steps:
		var copies := 1
		if step.get("type") != "repeat_prev":
			last = _mini(step)
			copies = _copies(step)
			last_weight = CueFrac.one()
			for mod: Dictionary in step.get("mods", []):
				if mod["op"] == "weight" and float(mod["value"]) <= CueValidator.MAX_REPEAT:
					last_weight = CueFrac.from_float(float(mod["value"]))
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
	return _sequence(entries, total)


func _mini_step(step: Dictionary) -> Dictionary:
	var out := _mini(step["term"]).duplicate()
	for mod: Dictionary in step["mods"]:
		if _failed:
			break
		match String(mod["op"]):
			"fast", "slow":
				_mini_factor(out, mod)
			"euclid":
				var k := _count(float(mod["k"]), "euclid onsets")
				var n := _count(float(mod["n"]), "euclid steps")
				var onsets := minf(k, n)
				out["e"] = onsets * maxf(out["q"], 1.0)
				out["w"] = n + maxf(onsets, 1.0) * out["w"]
				out["s"] += n
				out["w"] *= maxf(out["l"], 1.0)
				out["l"] = 1.0
				out["p"] *= maxf(n, 1.0)
				out["d"] += 1
			"degrade":
				out["d"] += 1
	return _checked(out)


func _mini_factor(out: Dictionary, mod: Dictionary) -> void:
	var arg: Dictionary = mod["arg"]
	var atoms: Array = []
	if arg["type"] == "number":
		atoms = [_number(float(arg["value"]))]
	else:
		var found: Array = []
		CueLib._collect_atoms(arg, found)
		for atom: Dictionary in found:
			if String(atom["text"]).is_valid_float():
				atoms.append(_number(String(atom["text"]).to_float()))
	var speed := 0.0
	var slowest := INF
	var parts := 1.0
	for atom: Dictionary in atoms:
		if atom["v"] == 0.0:
			continue
		var factor: float = 1.0 / atom["v"] if mod["op"] == "slow" else atom["v"]
		speed = maxf(speed, factor)
		slowest = minf(slowest, factor)
		parts = maxf(parts, atom["r"] * maxf(ceilf(atom["v"]), 1.0))
	speed = _count(speed, "mini factor speed-up")
	out["e"] *= maxf(speed, 1.0)
	out["w"] *= maxf(speed, 1.0)
	out["l"] *= 0.0 if is_inf(slowest) else 1.0 / slowest
	out["p"] *= parts
	out["d"] += 1
	if arg["type"] != "number":
		# A <...> factor is queried like any patterned argument.
		out["w"] += atoms.size() + out["w"]
		out["s"] += atoms.size()
