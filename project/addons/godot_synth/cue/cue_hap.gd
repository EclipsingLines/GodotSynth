## An immutable happening: the whole event span, the fragment this query
## actually returns, and the event value.
##
## `whole` is null for continuous (signal) haps. A hap has an onset only when
## the fragment starts where the whole event starts; a fragment that crosses a
## query boundary shares the whole span but has no onset.
class_name CueHap extends RefCounted

var whole: CueSpan
var part: CueSpan
var value: Variant
## Where in the cue's text it comes from, as a PackedInt32Array of triples: line, column
## (both from 1) and length. null unless the cue was compiled with sources (CueLib.compile()).
var from: Variant

func _init(w: CueSpan, p: CueSpan, v: Variant, f: Variant = null) -> void:
	whole = w
	part = p
	value = v
	from = f

static func make(w: CueSpan, p: CueSpan, v: Variant, f: Variant = null) -> CueHap:
	return CueHap.new(w, p, v, f)

## The sources of a hap made of two: those of [param a] first. A source is listed once.
static func join_from(a: Variant, b: Variant) -> Variant:
	if a == null or b == null:
		return b if a == null else a
	var out: PackedInt32Array = (a as PackedInt32Array).duplicate()
	var more: PackedInt32Array = b
	for i in range(0, more.size(), 3):
		var known := false
		for k in range(0, out.size(), 3):
			known = known or (out[k] == more[i] and out[k + 1] == more[i + 1])
		if not known:
			out.append_array(more.slice(i, i + 3))
	return out

func has_onset() -> bool:
	return whole != null and whole.begin.eq(part.begin)

func whole_or_part() -> CueSpan:
	return whole if whole != null else part

func with_span(f: Callable) -> CueHap:
	var w: CueSpan = null
	if whole != null:
		w = f.call(whole)
	return CueHap.make(w, f.call(part), value, from)

func with_value(f: Callable) -> CueHap:
	return CueHap.make(whole, part, f.call(value), from)

func _to_string() -> String:
	var w := str(whole) if whole != null else "~"
	return "%s | %s %s" % [w, str(part), str(value)]
