## A cue pattern: a function from a query state to the haps active in its span.
##
## Following Strudel's query model, a pattern can be queried for any window and
## returns fragments that are consistent across window boundaries. The classic
## constructors and time transforms live here; ops and signals build on them.
## A compiled pattern keeps some results (see cached()): query it from one thread only.
class_name CuePattern extends RefCounted

var query: Callable

## Set when every query of an instant returns exactly one hap with the value
## `constant`, so that app_left() can use it without querying.
var is_constant := false
var constant: Variant = null

## What cached() needs to know, false until a constructor can promise it.
## `time_only`: what a query returns depends on its span and nothing else, so no
## game param is read.
## `sliceable`: also, for any span W inside a span C, query(W) is query(C) with
## each part clipped to W and the haps outside W dropped, in the same order. A
## signal is not: it is valued at the middle of whatever span is asked for.
var time_only := false
var sliceable := false
## Roughly how many parts this pattern cuts a cycle into, counting every step
## and factor. Fraction math is int64: a fine enough cut with a fine window
## overflows it, and then only the same query gives the same answer. cached()
## therefore leaves such patterns and windows alone.
var grid := 1

## cached() computes a cycle in this many equal parts, one at a time. The player
## asks once per frame, so a part must not cost much more than one frame's window:
## a dense pattern gets short parts, a sparse one long parts.
const CACHE_PARTS_MIN := 4
const CACHE_PARTS_MAX := 64
## A part with more haps than this makes the next parts half as long, one with
## fewer than a quarter of it twice as long, so that no frame fills much.
const CACHE_PART_HAPS := 8
const CACHE_SLOTS := 4
## Finest grid and finest window that cached() answers for.
const CACHE_MAX_GRID := 1024
const CACHE_MAX_DEN := 1_000_000
## grid saturates here.
const GRID_CAP := 1 << 30

## For tests and the fuzzer: while `count_work` is on, every pattern built adds
## one to `work_done` per query, and one per hap the query returns. Those are the
## steps CueCost's work figures bound. It costs a playing cue nothing.
static var count_work := false
static var work_done := 0

func _init(q: Callable = Callable()) -> void:
	query = q
	if count_work:
		query = func(state: Dictionary) -> Array[CueHap]:
			var out: Array[CueHap] = q.call(state)
			work_done += 1 + out.size()
			return out

# Entry points.

func query_arc(b: CueFrac, e: CueFrac, controls: Dictionary = {}) -> Array[CueHap]:
	# Every query returns an array of its own, so there is nothing to copy.
	return query.call(make_state(CueSpan.new(b, e), controls))

func onsets_in(b: CueFrac, e: CueFrac, controls: Dictionary = {}) -> Array[CueHap]:
	var out: Array[CueHap] = []
	for h in query_arc(b, e, controls):
		if h.has_onset():
			out.append(h)
	return out

static func make_state(span: CueSpan, controls: Dictionary) -> Dictionary:
	return {"span": span, "controls": controls}

# Constructors.

## [param from] is where the value is written, see CueHap.from.
static func pure(v: Variant, from: Variant = null) -> CuePattern:
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		var span: CueSpan = state["span"]
		if span.is_one_cycle():
			var c := span.begin.cycle()
			out.append(CueHap.new(CueSpan.new(CueFrac.new(c), CueFrac.new(c + 1)), span, v, from))
			return out
		for sub in span.span_cycles():
			out.append(CueHap.new(CueSpan.new(sub.begin.sam(), sub.begin.next_sam()), sub, v, from))
		return out
	var pattern := CuePattern.new(q)
	pattern.is_constant = true
	pattern.constant = v
	pattern.time_only = true
	pattern.sliceable = true
	return pattern

static func silence() -> CuePattern:
	var q := func(_state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		return out
	var pattern := CuePattern.new(q)
	pattern.time_only = true
	pattern.sliceable = true
	return pattern

# Marks `out` with what it keeps from the patterns it is built of.
static func _keeping(out: CuePattern, parts: Array[CuePattern]) -> CuePattern:
	out.time_only = true
	out.sliceable = true
	for p: CuePattern in parts:
		out.time_only = out.time_only and p.time_only
		out.sliceable = out.sliceable and p.sliceable
		out.grid = _lcm(out.grid, p.grid)
	return out

static func _lcm(a: int, b: int) -> int:
	return _times(a, b / CueFrac._gcd(a, b))

static func _times(a: int, b: int) -> int:
	a = absi(a)
	b = absi(b)
	if a >= GRID_CAP or b >= GRID_CAP:
		return GRID_CAP
	return mini(a * b, GRID_CAP)

static func _can_cache(p: CuePattern) -> bool:
	# count_work measures the work the pattern itself does.
	return p.sliceable and p.grid <= CACHE_MAX_GRID and not count_work

## `p`, answering small queries from the last parts of a cycle it computed. The
## player asks for many windows in each, and most of the cost of a query does not
## depend on how wide it is. Returns `p` itself unless it is sliceable and its
## grid is coarse enough.
## It keeps CACHE_SLOTS parts, so its memory is bounded, and a pattern played at
## two offsets, as off() does, finds the parts of both.
static func cached(p: CuePattern) -> CuePattern:
	if not _can_cache(p):
		return p
	var inner := p.query
	var part_of: Array[int] = []
	var haps_of: Array = []
	var next: Array[int] = [0]
	var parts_of: Array[int] = [CACHE_PARTS_MAX]
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var b := span.begin
		var e := span.end
		var parts := parts_of[0]
		var k := _floor_div(b.num * parts, b.den)
		# Instants, spans that leave the part and very fine spans are queried directly.
		if b.den > CACHE_MAX_DEN or e.den > CACHE_MAX_DEN or not b.lt(e) or e.num * parts > (k + 1) * e.den:
			return inner.call(state)
		var resized := false
		var slot := part_of.find(k)
		if slot < 0:
			slot = next[0]
			next[0] = (slot + 1) % CACHE_SLOTS
			if slot == part_of.size():
				part_of.append(k)
				haps_of.append(null)
			var whole_part := CueSpan.new(CueFrac.new(k, parts), CueFrac.new(k + 1, parts))
			haps_of[slot] = inner.call(make_state(whole_part, state["controls"]))
			part_of[slot] = k
			var count: int = haps_of[slot].size()
			var wanted := parts
			if count > CACHE_PART_HAPS:
				wanted = mini(parts * 2, CACHE_PARTS_MAX)
			elif count * 4 < CACHE_PART_HAPS:
				wanted = maxi(parts / 2, CACHE_PARTS_MIN)
			if wanted != parts:
				parts_of[0] = wanted
				resized = true
		var out: Array[CueHap] = []
		for h: CueHap in haps_of[slot]:
			var part := h.part
			# Outside the window, or only touching it.
			if part.begin.num * e.den >= e.num * part.begin.den or part.end.num * b.den <= b.num * part.end.den:
				continue
			var from := part.begin if part.begin.num * b.den >= b.num * part.begin.den else b
			var to := part.end if part.end.num * e.den <= e.num * part.end.den else e
			var v: Variant = h.value
			# A caller owns the values it gets, as it does without the cache.
			if typeof(v) == TYPE_DICTIONARY:
				v = (v as Dictionary).duplicate()
			out.append(CueHap.new(h.whole, CueSpan.new(from, to), v, h.from))
		# The kept parts have the old length.
		if resized:
			part_of.clear()
			haps_of.clear()
			next[0] = 0
		return out
	return _keeping(CuePattern.new(q), [p])

static func seq(pats: Array[CuePattern]) -> CuePattern:
	var n := pats.size()
	if n == 0:
		return silence()
	if n == 1:
		return pats[0]
	# cat(pats).fast(n) written as one query: every time is then mapped once
	# instead of twice. A time t of step cycle k is (t + shift) / n here, with
	# shift = k - floor(k / n).
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var b := span.begin
		var e := span.end
		var mapped := CueSpan.new(CueFrac.new(b.num * n, b.den), CueFrac.new(e.num * n, e.den))
		var out: Array[CueHap] = []
		for sub: CueSpan in mapped.span_cycles():
			var k := sub.begin.cycle()
			var shift := k - _floor_div(k, n)
			var sub_span := sub
			if shift != 0:
				sub_span = CueSpan.new(
					CueFrac.new(sub.begin.num - shift * sub.begin.den, sub.begin.den),
					CueFrac.new(sub.end.num - shift * sub.end.den, sub.end.den))
			for h: CueHap in pats[posmod(k, n)].query.call(make_state(sub_span, state["controls"])):
				var pb := h.part.begin
				var pe := h.part.end
				var part := CueSpan.new(
					CueFrac.new(pb.num + shift * pb.den, pb.den * n),
					CueFrac.new(pe.num + shift * pe.den, pe.den * n))
				var whole := h.whole
				if whole != null:
					var wb := part.begin
					if whole.begin.num != pb.num or whole.begin.den != pb.den:
						wb = CueFrac.new(whole.begin.num + shift * whole.begin.den, whole.begin.den * n)
					var we := part.end
					if whole.end.num != pe.num or whole.end.den != pe.den:
						we = CueFrac.new(whole.end.num + shift * whole.end.den, whole.end.den * n)
					whole = CueSpan.new(wb, we)
				out.append(CueHap.new(whole, part, h.value, h.from))
		return out
	var out_pattern := _keeping(CuePattern.new(q), pats)
	out_pattern.grid = _times(out_pattern.grid, n)
	return out_pattern

static func cat(pats: Array[CuePattern]) -> CuePattern:
	var n := pats.size()
	if n == 0:
		return silence()
	if n == 1:
		return pats[0]
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var c := span.begin.cycle()
		var i := posmod(c, n)
		var shift := c - _floor_div(c, n)
		# The first n cycles map onto themselves: nothing to move.
		if shift == 0:
			return pats[i].query.call(state)
		var back := CueFrac.new(-shift)
		var sub_span := CueSpan.new(span.begin.add(back), span.end.add(back))
		var sub: Array[CueHap] = pats[i].query.call(make_state(sub_span, state["controls"]))
		return _shifted_haps(sub, CueFrac.new(shift))
	return _keeping(CuePattern.new(q).split_queries(), pats)

static func timecat(weighted: Array) -> CuePattern:
	var total := CueFrac.zero()
	for entry in weighted:
		total = total.add(to_frac(entry[0]))
	if total.is_zero():
		return silence()
	var pos := CueFrac.zero()
	var pats: Array[CuePattern] = []
	for entry in weighted:
		var w := to_frac(entry[0])
		var p: CuePattern = entry[1]
		pats.append(p.compress(pos.div(total), pos.add(w).div(total)))
		pos = pos.add(w)
	return stack(pats)

static func stack(pats: Array[CuePattern]) -> CuePattern:
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for p in pats:
			out.append_array(p.query.call(state))
		return out
	return _keeping(CuePattern.new(q), pats)

static func to_frac(v: Variant) -> CueFrac:
	if v is CueFrac:
		return v
	if v is int:
		return CueFrac.make(v)
	if v is float:
		return CueFrac.from_float(v)
	return CueFrac.zero()

# A hap value read as a number. Pattern values can be sounds (dictionaries),
# which have no numeric reading and count as 0.
static func to_number(v: Variant) -> float:
	match typeof(v):
		TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return float(v)
		_:
			return 0.0

static func truthy(v: Variant) -> bool:
	match typeof(v):
		TYPE_BOOL:
			return bool(v)
		TYPE_INT, TYPE_FLOAT:
			return v != 0
		TYPE_STRING:
			return not (v in ["", "0", "f", "false"])
		TYPE_NIL:
			return false
		_:
			return true

static func make_signal(f: Callable) -> CuePattern:
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var out: Array[CueHap] = []
		out.append(CueHap.make(null, span, f.call(span.midpoint())))
		return out
	var pattern := CuePattern.new(q)
	pattern.time_only = true
	return pattern

# One pattern per cycle, with no cycle offsetting (Strudel's slowcatPrime).
static func slowcat_prime(pats: Array[CuePattern]) -> CuePattern:
	var n := pats.size()
	if n == 0:
		return silence()
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var c := span.begin.cycle()
		var i := posmod(c, n)
		var out: Array[CueHap] = []
		out.append_array(pats[i].query.call(make_state(span, state["controls"])))
		return out
	return _keeping(CuePattern.new(q).split_queries(), pats)

# Bjorklund's Euclidean rhythm, returning one 1/0 bit per step.
static func bjorklund(k: int, n: int) -> Array[int]:
	var out: Array[int] = []
	if n <= 0:
		return out
	k = clampi(k, 0, n)
	var ons := k
	var offs := n - k
	var x: Array = []
	for i in ons:
		x.append([1])
	var y: Array = []
	for i in offs:
		y.append([0])
	var a := ons
	var b := offs
	while mini(a, b) > 1:
		if a > b:
			var left: Array = x.slice(0, b)
			var rest: Array = x.slice(b)
			var new_x: Array = []
			for i in b:
				var group: Array = left[i].duplicate()
				group.append_array(y[i])
				new_x.append(group)
			y = rest
			x = new_x
			var old_a := a
			a = b
			b = old_a - b
		else:
			var left: Array = y.slice(0, a)
			var rest: Array = y.slice(a)
			var new_x: Array = []
			for i in a:
				var group: Array = x[i].duplicate()
				group.append_array(left[i])
				new_x.append(group)
			y = rest
			x = new_x
			b = b - a
	var flat: Array[int] = []
	for group in x:
		for bit in group:
			flat.append(int(bit))
	for group in y:
		for bit in group:
			flat.append(int(bit))
	return flat

static func euclid_bools(k: int, n: int, rot: int = 0) -> CuePattern:
	var bits := bjorklund(k, n)
	if bits.is_empty():
		return silence()
	var r := posmod(rot, n)
	var rotated: Array[int] = []
	rotated.append_array(bits.slice(r))
	rotated.append_array(bits.slice(0, r))
	var pats: Array[CuePattern] = []
	for bit in rotated:
		if bit == 1:
			pats.append(pure(true))
		else:
			pats.append(silence())
	return seq(pats)

# Strudel's innerJoin for function arguments: query each arg hap's pattern over
# that hap's part, so patterned factors apply over their own slice of time.
static func patternify_inner(arg: CuePattern, fn: Callable) -> CuePattern:
	var arg_query := arg.query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for ho: CueHap in arg_query.call(state):
			var inner: CuePattern = fn.call(ho.value)
			if inner == null:
				continue
			for hi: CueHap in inner.query.call(make_state(ho.part, state["controls"])):
				var p = hi.part.intersection(ho.part)
				if p != null:
					# The factor's own words only where nothing else says where the event is from.
					out.append(CueHap.make(hi.whole, p, hi.value, ho.from if hi.from == null else hi.from))
		return out
	return CuePattern.new(q)

# Strudel's appLeft: structure from `left`, `right` queried over each left hap's
# whole. Used by struct and segment, not by the control join app_left.
static func _app_left_whole(left: CuePattern, right: CuePattern, fn: Callable) -> CuePattern:
	var left_query := left.query
	var right_query := right.query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for hl: CueHap in left_query.call(state):
			for hr: CueHap in right_query.call(make_state(hl.whole_or_part(), state["controls"])):
				var part = hl.part.intersection(hr.part)
				if part != null:
					out.append(CueHap.make(hl.whole, part, fn.call(hl.value, hr.value), CueHap.join_from(hl.from, hr.from)))
		return out
	var out_pattern := CuePattern.new(q)
	out_pattern.time_only = left.time_only and right.time_only
	out_pattern.sliceable = left.sliceable and right.time_only
	out_pattern.grid = _lcm(left.grid, right.grid)
	return out_pattern

# Combinators.

func fmap(f: Callable) -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(state):
			out.append(CueHap.new(h.whole, h.part, f.call(h.value), h.from))
		return out
	return _keeping(CuePattern.new(q), [self])

func filter_values(f: Callable) -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h in inner.call(state):
			if f.call(h.value):
				out.append(h)
		return out
	return _keeping(CuePattern.new(q), [self])

func with_query_span(f: Callable) -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = f.call(state["span"])
		var out: Array[CueHap] = []
		out.append_array(inner.call(make_state(span, state["controls"])))
		return out
	return CuePattern.new(q)

func with_query_time(f: Callable) -> CuePattern:
	return with_query_span(func(s: CueSpan) -> CueSpan: return s.with_time(f))

func with_hap_span(f: Callable) -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h in inner.call(state):
			out.append(h.with_span(f))
		return out
	return CuePattern.new(q)

func with_hap_time(f: Callable) -> CuePattern:
	return with_hap_span(func(s: CueSpan) -> CueSpan: return s.with_time(f))

func split_queries() -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		if span.is_one_cycle():
			return inner.call(state)
		var out: Array[CueHap] = []
		for sub in span.span_cycles():
			out.append_array(inner.call(make_state(sub, state["controls"])))
		return out
	return _keeping(CuePattern.new(q), [self])

func compress(b: CueFrac, e: CueFrac) -> CuePattern:
	if b.gt(e) or b.gt(CueFrac.one()) or e.gt(CueFrac.one()):
		return silence()
	if b.lt(CueFrac.zero()) or e.lt(CueFrac.zero()):
		return silence()
	if b.eq(e):
		return silence()
	return fast_gap(CueFrac.one().div(e.sub(b))).late(b)

func fast_gap(factor: CueFrac) -> CuePattern:
	if factor.le(CueFrac.zero()):
		return silence()
	factor = factor.max(CueFrac.one())
	# Written as one query with no helper lambdas: every step of a sequence with
	# weights goes through here.
	var inner := query
	var shrink := CueFrac.one().div(factor)
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		var span: CueSpan = state["span"]
		var c := span.begin.cycle()
		var cycle := CueFrac.new(c)
		var one := CueFrac.new(1)
		var bpos := span.begin.sub(cycle).mul(factor).min(one)
		# The query falls in the gap after the compressed portion.
		if bpos.ge(one):
			return out
		var epos := span.end.sub(cycle).mul(factor).min(one)
		var mapped := CueSpan.new(cycle.add(bpos), cycle.add(epos))
		for hap: CueHap in inner.call(make_state(mapped, state["controls"])):
			var b := hap.part.begin
			var e := hap.part.end
			var base := b.sam()
			var new_part := CueSpan.new(
				base.add(b.sub(base).mul(shrink).min(one)),
				base.add(e.sub(base).mul(shrink).min(one)))
			var new_whole: CueSpan = null
			var whole := hap.whole
			if whole != null:
				# Usually the event is not cut, and whole and part end alike.
				var wb := new_part.begin
				if whole.begin.num != b.num or whole.begin.den != b.den:
					wb = new_part.begin.sub(b.sub(whole.begin).mul(shrink))
				var we := new_part.end
				if whole.end.num != e.num or whole.end.den != e.den:
					we = new_part.end.add(whole.end.sub(e).mul(shrink))
				new_whole = CueSpan.new(wb, we)
			out.append(CueHap.new(new_whole, new_part, hap.value, hap.from))
		return out
	var pattern := _keeping(CuePattern.new(q).split_queries(), [self])
	pattern.grid = _times(grid, _times(factor.num, factor.den))
	return pattern

# fast() and early() map times themselves rather than through with_query_time()
# and with_hap_time(), which call two or three lambdas for every time value.

func fast(k: CueFrac) -> CuePattern:
	if k.le(CueFrac.zero()):
		return silence()
	if k.num == 1 and k.den == 1:
		return self
	var inner := query
	var shrink := CueFrac.one().div(k)
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var mapped := CueSpan.new(span.begin.mul(k), span.end.mul(k))
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(make_state(mapped, state["controls"])):
			var part := CueSpan.new(h.part.begin.mul(shrink), h.part.end.mul(shrink))
			var whole := h.whole
			if whole != null:
				var b := part.begin
				if whole.begin.num != h.part.begin.num or whole.begin.den != h.part.begin.den:
					b = whole.begin.mul(shrink)
				var e := part.end
				if whole.end.num != h.part.end.num or whole.end.den != h.part.end.den:
					e = whole.end.mul(shrink)
				whole = CueSpan.new(b, e)
			out.append(CueHap.new(whole, part, h.value, h.from))
		return out
	var pattern := _keeping(CuePattern.new(q), [self])
	pattern.grid = _times(grid, _times(k.num, k.den))
	return pattern

func slow(k: CueFrac) -> CuePattern:
	if k.is_zero():
		return silence()
	return fast(CueFrac.one().div(k))

func early(c: CueFrac) -> CuePattern:
	if c.num == 0:
		return self
	var inner := query
	var back := c.neg()
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		var mapped := CueSpan.new(span.begin.add(c), span.end.add(c))
		return _shifted_haps(inner.call(make_state(mapped, state["controls"])), back)
	var pattern := _keeping(CuePattern.new(q), [self])
	pattern.grid = _lcm(grid, c.den)
	return pattern

# The haps moved by `by`.
static func _shifted_haps(haps: Array[CueHap], by: CueFrac) -> Array[CueHap]:
	var out: Array[CueHap] = []
	for h: CueHap in haps:
		var part := CueSpan.new(h.part.begin.add(by), h.part.end.add(by))
		var whole := h.whole
		if whole != null:
			var b := part.begin
			if whole.begin.num != h.part.begin.num or whole.begin.den != h.part.begin.den:
				b = whole.begin.add(by)
			var e := part.end
			if whole.end.num != h.part.end.num or whole.end.den != h.part.end.den:
				e = whole.end.add(by)
			whole = CueSpan.new(b, e)
		out.append(CueHap.new(whole, part, h.value, h.from))
	return out

func late(c: CueFrac) -> CuePattern:
	return early(c.neg())

# Reflect every hap within its cycle. A zero-width query at the very start of a
# cycle reflects onto the next cycle's start: a known limitation when rev is
# used on a patterned argument sampled exactly on a cycle boundary.
func rev() -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var span: CueSpan = state["span"]
		# A time t in cycle c reflects to (2c + 1) - t.
		var pivot := CueFrac.new(2 * span.begin.cycle() + 1)
		var mirrored := CueSpan.new(pivot.sub(span.end), pivot.sub(span.begin))
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(make_state(mirrored, state["controls"])):
			var whole := h.whole
			if whole != null:
				whole = CueSpan.new(pivot.sub(whole.end), pivot.sub(whole.begin))
			out.append(CueHap.new(whole, CueSpan.new(pivot.sub(h.part.end), pivot.sub(h.part.begin)), h.value, h.from))
		return out
	return _keeping(CuePattern.new(q).split_queries(), [self])

func struct(bools: CuePattern) -> CuePattern:
	return _app_left_whole(bools.filter_values(truthy), self, func(_b: Variant, v: Variant) -> Variant: return v)

func mask(bools: CuePattern) -> CuePattern:
	var inner := query
	var bool_query := bools.query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(state):
			for b: CueHap in bool_query.call(make_state(h.part, state["controls"])):
				if truthy(b.value):
					var p = h.part.intersection(b.part)
					if p != null:
						out.append(CueHap.make(h.whole, p, h.value, h.from))
		return out
	return _keeping(CuePattern.new(q), [self, bools])

func segment(k: CueFrac) -> CuePattern:
	return struct(pure(true).fast(k))

func range(lo: float, hi: float) -> CuePattern:
	return fmap(func(v: Variant) -> Variant:
		if v is Dictionary:
			return v
		return to_number(v) * (hi - lo) + lo)

func range_pat(lo: CuePattern, hi: CuePattern) -> CuePattern:
	return app_left(lo, func(v: Variant, l: Variant) -> Variant:
		return {"v": v, "lo": l}).app_left(hi, func(d: Variant, h: Variant) -> Variant:
			if d["v"] is Dictionary:
				return d["v"]
			var low := to_number(d["lo"])
			return to_number(d["v"]) * (to_number(h) - low) + low)

# The control join: structure and parts come from the receiver, and the argument
# is sampled at each receiver hap's whole begin (part begin for a signal), never
# over a span. A silent argument or a null fn result drops the hap.
func app_left(arg: CuePattern, fn: Callable) -> CuePattern:
	# A game param keeps this pattern out of the cache, but not what it is
	# applied to.
	var source := self if arg.time_only else cached(self)
	var inner := source.query
	var arg_query := arg.query
	var constant_arg := arg.is_constant
	var constant_value: Variant = arg.constant
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(state):
			var v: Variant
			var from: Variant = h.from
			# A number, a sound name or a scale is the same at every instant:
			# querying it would build a span, a state and a hap for each event.
			if constant_arg:
				v = fn.call(h.value, constant_value)
			else:
				var t: CueFrac = h.part.begin
				if h.whole != null:
					t = h.whole.begin
				var hits: Array[CueHap] = arg_query.call(make_state(CueSpan.new(t, t), state["controls"]))
				if hits.is_empty():
					continue
				v = fn.call(h.value, hits[0].value)
				if hits[0].from != null:
					from = CueHap.join_from(from, hits[0].from)
			if typeof(v) == TYPE_NIL:
				continue
			out.append(CueHap.new(h.whole, h.part, v, from))
		return out
	var pattern := CuePattern.new(q)
	pattern.time_only = time_only and arg.time_only
	pattern.sliceable = sliceable and arg.time_only
	pattern.grid = grid
	return pattern

func ply(k: int) -> CuePattern:
	if k <= 0:
		return silence()
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(state):
			if h.whole == null:
				out.append(h)
				continue
			var d: CueFrac = h.whole.duration().div(CueFrac.make(k))
			for i in k:
				var w := CueSpan.make(h.whole.begin.add(d.mul(CueFrac.make(i))), h.whole.begin.add(d.mul(CueFrac.make(i + 1))))
				var p = w.intersection(h.part)
				if p != null:
					out.append(CueHap.make(w, p, h.value, h.from))
		return out
	var pattern := _keeping(CuePattern.new(q), [self])
	pattern.grid = _times(grid, k)
	return pattern

# Replicate the pattern k times within each cycle, each copy early by i/k, then
# pick one copy per cycle (cat's own offsetting is part of Strudel's iter).
func iter(k: int) -> CuePattern:
	if k <= 0:
		return self
	var pats: Array[CuePattern] = []
	for i in k:
		pats.append(early(CueFrac.make(i, k)))
	return cat(pats)

func palindrome() -> CuePattern:
	return slowcat_prime([self, rev()])

func euclid(k: int, n: int, rot: int = 0) -> CuePattern:
	return struct(euclid_bools(k, n, rot))

# Seeded degradation: the draw is keyed on the hap's whole begin, so fragments
# of one hap always get the same decision and window splitting cannot change it.
func degrade_by(p: float, seed: int, site: int, invert: bool = false) -> CuePattern:
	var inner := query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		for h: CueHap in inner.call(state):
			var t: CueFrac = h.part.begin
			if h.whole != null:
				t = h.whole.begin
			var r := CueSignals.hash01(seed, site, t)
			var keep := ((1.0 - r) >= p) if invert else (r >= p)
			if keep:
				out.append(h)
		return out
	return _keeping(CuePattern.new(q), [self])

static func _floor_div(n: int, d: int) -> int:
	var q := n / d
	if n % d != 0 and n < 0:
		q -= 1
	return q
