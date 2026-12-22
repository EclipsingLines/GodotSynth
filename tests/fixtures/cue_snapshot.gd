extends RefCounted
## Writes what the pattern engine returns as text, hap by hap, so that two
## versions of the engine can be compared. Used by tests/test_cue_snapshot.gd.
##
## A dump keeps everything: whole, part, value types, the key order of values and
## the order of the haps.

## Floats are rounded to this many steps per unit unless `exact` is set, so that
## a dump does not depend on the last bit of a platform's sin() and cos().
const FLOAT_STEPS := 1.0e9

## Writes floats bit for bit. Good for comparing two builds on one machine.
var exact := false


func value_text(v: Variant) -> String:
	match typeof(v):
		TYPE_NIL:
			return "~"
		TYPE_BOOL:
			return "T" if v else "F"
		TYPE_INT:
			return "i%d" % v
		TYPE_FLOAT:
			return _float_text(v)
		TYPE_STRING:
			return "s%d:%s" % [(v as String).length(), v]
		TYPE_DICTIONARY:
			var fields: PackedStringArray = []
			var d: Dictionary = v
			for key: Variant in d:
				fields.append("%s=%s" % [key, value_text(d[key])])
			return "{%s}" % ",".join(fields)
		_:
			return "?%d:%s" % [typeof(v), v]


func _float_text(f: float) -> String:
	if exact:
		var bytes := PackedByteArray()
		bytes.resize(8)
		bytes.encode_double(0, f)
		return "f" + bytes.hex_encode()
	if is_nan(f):
		return "nan"
	if absf(f) >= 1.0e9:
		return "big%s%d" % ["-" if f < 0.0 else "+", int(minf(absf(f), 1.0e18) / 1.0e6)]
	return "f%d" % roundi(f * FLOAT_STEPS)


static func _span_text(s: CueSpan) -> String:
	if s == null:
		return "~"
	return "%d/%d,%d/%d" % [s.begin.num, s.begin.den, s.end.num, s.end.den]


func query_text(pattern: CuePattern, b: CueFrac, e: CueFrac, controls: Dictionary) -> String:
	var lines: PackedStringArray = ["@%s..%s" % [b, e]]
	for h: CueHap in pattern.query_arc(b, e, controls):
		lines.append("%s %s %s" % [_span_text(h.whole), _span_text(h.part), value_text(h.value)])
	return "\n".join(lines) + "\n"


## Queries of `pattern` in equal windows of 1/`per_cycle`, from window `from` on.
func windows_text(pattern: CuePattern, per_cycle: int, from: int, count: int, controls: Dictionary) -> String:
	var out: PackedStringArray = []
	for i: int in range(from, from + count):
		out.append(query_text(pattern, CueFrac.make(i, per_cycle), CueFrac.make(i + 1, per_cycle), controls))
	return "".join(out)


## The playing patterns of a compiled cue, by label, and its pattern lets if asked
## for. A let that nothing plays is not held to CueValidator's limits.
static func patterns(compiled: Dictionary, with_lets: bool) -> Dictionary:
	var out: Dictionary = {}
	for name: String in compiled["states"]:
		out["state " + name] = compiled["states"][name]
	for name: String in compiled["stingers"]:
		out["stinger " + name] = compiled["stingers"][name]["pattern"]
	var transitions: Array = compiled["transitions"]
	for i: int in range(transitions.size()):
		if transitions[i]["fill"] != null:
			out["fill %d" % i] = transitions[i]["fill"]
	for name: String in compiled["lets"] if with_lets else {}:
		if compiled["lets"][name] is CuePattern:
			out["let " + name] = compiled["lets"][name]
	return out


## Game params: each at its default, lowest, highest or a value in between.
static func controls(compiled: Dictionary, which: String) -> Dictionary:
	if which == "none":
		return {}
	var params: Dictionary = {}
	for name: String in compiled["params"]:
		var p: Dictionary = compiled["params"][name]
		match which:
			"lo":
				params[name] = float(p["lo"])
			"hi":
				params[name] = float(p["hi"])
			"mid":
				params[name] = lerpf(float(p["lo"]), float(p["hi"]), 0.371)
			_:
				params[name] = float(p["default"])
	return {"params": params}


## A cue source compiled with `seed`, or {} when it does not parse or compile.
static func compile(source: String, seed: int, force_seed: bool) -> Dictionary:
	var parsed := CueParser.parse(source)
	if not bool(parsed.get("ok", false)):
		return {}
	var compiled := CueLib.compile(parsed["ast"], seed, force_seed)
	if not (compiled["errors"] as Array).is_empty():
		return {}
	return compiled
