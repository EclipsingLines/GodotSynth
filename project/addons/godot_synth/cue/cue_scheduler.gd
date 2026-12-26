class_name CueScheduler
extends RefCounted
## Turns pattern sources into frame-stamped note events, one lookahead window at a time.

var catalog: CueCatalog
var sink: CueSink
var cycle_to_frame: Callable          # float cycle -> int frame (relative to cycle 0)
## Passed to every pattern query, e.g. {"params": {"danger": 0.5}}. For chord(), "t0" is set to
## where the source queried counts from and "count" to what [method set_count] gave it, [] without;
## "chord" is a Callable(cycle) as [method CueConductor.chord_at], for stingers.
var controls: Dictionary = {}
## game() notes under "read" the params it read, when that dictionary is there.
## Called as (entries, to_c) with each window process_window() has handed to the sink: the entries
## of collect(), which the caller may keep. For [CueMusicClock].
var on_window: Callable = Callable()
## Called as (entries) with those of each window, for the conductor's "duck".
var on_hits: Callable = Callable()
## Groups of layers that are off: {group: cycle}. A note of such a group that starts at or after
## the cycle is muted: its entry says "muted", and it goes to [method CueSink.muted_note], or
## nowhere if its instrument has the role "drums".
var audible_until: Dictionary = {}
## Leaves out a source whose part of a window is so short that both ends are the same position to the
## pattern: a query of one instant gives the note on it, which the next window gives again. Set for
## cues with intros, outros or "when" rules.
var skip_empty_spans: bool = false

## How far back hold_over() looks for notes that are still sounding, in cycles.
const HELD_LOOKBACK := 16
## What is left of such a note has to be at least this long, in cycles: an eighth of a bar.
const HELD_LEAST := 0.125
## And at most this many notes are looked at for one source. A dense cue takes a moment here.
const HELD_WORK := 4096
## Positions of a stutter's repeats that differ by less than this are the same, in cycles.
const EPS := 1.0e-9

var _held: Array[Dictionary] = []   # entries of hold_over(), for the next window
var _sources: Array[Dictionary] = []
var _warned: Dictionary = {}

func _init(p_catalog: CueCatalog, p_sink: CueSink, p_cycle_to_frame: Callable) -> void:
	catalog = p_catalog
	sink = p_sink
	cycle_to_frame = p_cycle_to_frame

## Adds a source. An existing source with the same id is replaced (removed, the new one appended).
func add_source(id: String, group: String, pattern: CuePattern, t0: float, start: float, end: float = INF) -> void:
	remove_source(id)
	_sources.append({"id": id, "group": group, "pattern": pattern, "t0": t0, "start": start, "end": end})

## For an outro or a fill, which start after their state's chords began to count: the chords count
## from [param intro_from], and again from [param origin].
func set_count(id: String, intro_from: float, origin: float) -> void:
	for src in _sources:
		if src["id"] == id:
			src["count"] = [intro_from, origin]
			return

func has_source(id: String) -> bool:
	for src in _sources:
		if src["id"] == id:
			return true
	return false

func get_source(id: String) -> Dictionary:
	for src in _sources:
		if src["id"] == id:
			return src.duplicate()
	return {}

func set_source_end(id: String, end: float) -> void:
	for src in _sources:
		if src["id"] == id:
			src["end"] = end
			return

## A wind-down, as of a tape that is switched off: from the cycle [param at] on the source plays
## at a speed that falls evenly to nothing over [param length] cycles. Half of the music of that
## span is heard, stretched over all of it; the rest is left out. Notes before [param at] keep
## their place.
func wind_source(id: String, at: float, length: float) -> void:
	for src in _sources:
		if src["id"] == id:
			src["wind"] = Vector2(at, length)
			return

## Where the cycle [param c] of a source that winds down is heard. Past the half of the span, its end.
static func wound(c: float, wind: Vector2) -> float:
	var x := (c - wind.x) / wind.y
	if x <= 0.0:
		return c
	return wind.x + wind.y * (1.0 - sqrt(maxf(0.0, 1.0 - 2.0 * x)))

## A stutter: from the cycle [param at] to [param until] the source plays the notes that start in
## [at, at + slice) over and over, each no longer than to the end of its slice, and nothing else of
## that span. The slice is asked of the pattern once, as the windows reach it, and kept: with the
## params as they are when the first window reaches [param at], so that every repeat is the same.
## A stutter that runs on there ends at [param at].
func stutter_source(id: String, at: float, slice: float, until: float) -> void:
	end_stutter(id, at)
	for src in _sources:
		if src["id"] == id:
			var all: Array = src.get("stutters", [])
			all.append({"at": at, "slice": slice, "until": until})
			src["stutters"] = all
			return

## Nothing of the source is repeated from the cycle [param at] on.
func end_stutter(id: String, at: float) -> void:
	for src in _sources:
		if src["id"] == id and src.has("stutters"):
			var kept: Array = []
			for stutter: Dictionary in src["stutters"]:
				if float(stutter["at"]) < at - EPS:
					stutter["until"] = minf(float(stutter["until"]), at)
					kept.append(stutter)
			src["stutters"] = kept

## Ends the source at [param end], unless it ends earlier as it is.
func limit_source(id: String, end: float) -> void:
	for src in _sources:
		if src["id"] == id:
			src["end"] = minf(float(src["end"]), end)
			return

func remove_source(id: String) -> void:
	for i in range(_sources.size() - 1, -1, -1):
		if _sources[i]["id"] == id:
			_sources.remove_at(i)

func get_sources() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for src in _sources:
		out.append(src.duplicate())
	return out

## The onsets of every source in [from_c, to_c), in the order they are emitted: {on: cycle, si, hi,
## hap, src, muted}, and "off" where the note does not end with its hap. It changes nothing: the
## same sources and controls give the same entries again.
func collect(from_c: float, to_c: float) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for si in _sources.size():
		var src: Dictionary = _sources[si]
		var stutters: Array = src.get("stutters", [])
		if stutters.is_empty():
			_collect_plain(entries, si, src, from_c, to_c, false)
			continue
		# Between the stutters the source plays as ever.
		var at := from_c
		for stutter: Dictionary in stutters:
			_collect_plain(entries, si, src, at, minf(to_c, float(stutter["at"])), true)
			_collect_repeats(entries, si, src, stutter, from_c, to_c)
			at = maxf(at, float(stutter["until"]))
		_collect_plain(entries, si, src, at, to_c, true)
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["on"] != b["on"]:
			return a["on"] < b["on"]
		if a["si"] != b["si"]:
			return a["si"] < b["si"]
		return a["hi"] < b["hi"])
	return entries

# The source's own notes of [from_c, to_c). [param piece]: a part of a window, whose ends may be
# the same position to the pattern, which would give the note on it twice.
func _collect_plain(entries: Array[Dictionary], si: int, src: Dictionary, from_c: float, to_c: float, piece: bool) -> void:
	var b := maxf(from_c, float(src["start"]))
	var e := minf(to_c, float(src["end"]))
	if e <= b:
		return
	var pattern: CuePattern = src["pattern"]
	var begin := CueFrac.from_float(b - float(src["t0"]))
	var stop := CueFrac.from_float(e - float(src["t0"]))
	if (skip_empty_spans or piece) and not begin.lt(stop):
		return
	controls["t0"] = float(src["t0"])
	controls["count"] = src.get("count", [])
	var haps := pattern.onsets_in(begin, stop, controls)
	var until: float = audible_until.get(src["group"], INF)
	for hi in haps.size():
		var hap: CueHap = haps[hi]
		var on: float = float(src["t0"]) + hap.whole.begin.to_float()
		var entry := {"on": on, "si": si, "hi": hi, "hap": hap, "src": src, "muted": on >= until}
		if src.has("wind"):
			var wind: Vector2 = src["wind"]
			# Half way through the span the tape stands still.
			if on - wind.x >= wind.y * 0.5 - 1.0e-9:
				continue
			var legato := _legato_of(hap)
			entry["on"] = wound(on, wind)
			entry["off"] = wound(on + (hap.whole.end.to_float() - hap.whole.begin.to_float()) * legato, wind)
		entries.append(entry)

# Keeps what the stutters that have begun by [param to_c] hold of their slices up to there.
func _keep_slices(to_c: float) -> void:
	for src in _sources:
		for stutter: Dictionary in src.get("stutters", []):
			var at: float = stutter["at"]
			if to_c <= at + EPS:
				continue
			if not stutter.has("params"):
				# It begins now: what it repeats is the slice as the params are now.
				stutter["params"] = (controls.get("params", {}) as Dictionary).duplicate()
				stutter["haps"] = []
				stutter["done"] = maxf(at, float(src["start"]))
			var upto := minf(to_c, minf(at + float(stutter["slice"]), float(src["end"])))
			if upto > float(stutter["done"]):
				(stutter["haps"] as Array).append_array(_slice_haps(src, stutter["done"], upto, stutter["params"]))
				stutter["done"] = upto

# The notes of a source that start in [from_c, to_c), asked with [param params].
func _slice_haps(src: Dictionary, from_c: float, to_c: float, params: Variant) -> Array:
	var t0: float = src["t0"]
	var begin := CueFrac.from_float(from_c - t0)
	var stop := CueFrac.from_float(to_c - t0)
	if not begin.lt(stop):
		return []
	controls["t0"] = t0
	controls["count"] = src.get("count", [])
	var live: Variant = controls.get("params")
	controls["params"] = params
	var haps: Array = (src["pattern"] as CuePattern).onsets_in(begin, stop, controls)
	controls["params"] = live
	return haps

# The repeats of a stutter that start in [from_c, to_c).
func _collect_repeats(entries: Array[Dictionary], si: int, src: Dictionary, stutter: Dictionary, from_c: float, to_c: float) -> void:
	var at: float = stutter["at"]
	var slice: float = stutter["slice"]
	var lo := maxf(from_c, at)
	var hi := minf(to_c, float(stutter["until"]))
	if hi <= lo:
		return
	var t0: float = src["t0"]
	# What process_window() has kept of the slice. The repeats go on where the source has ended:
	# an intro that is stuttered into the body. A look ahead asks for the rest, and keeps nothing.
	var haps: Array = stutter.get("haps", [])
	var have: float = stutter.get("done", maxf(at, float(src["start"])))
	var need := minf(minf(hi, at + slice), float(src["end"]))
	if need > have:
		haps = haps + _slice_haps(src, have, need, stutter.get("params", controls.get("params")))
	var muted_from: float = audible_until.get(src["group"], INF)
	var k := maxi(0, floori((lo - at) / slice) - 1)
	while at + k * slice < hi - EPS:
		var cut := minf(at + (k + 1) * slice, float(stutter["until"]))
		for i in haps.size():
			var hap: CueHap = haps[i]
			var first := t0 + hap.whole.begin.to_float()
			var on := first + k * slice
			if on < lo - EPS or on >= hi - EPS:
				continue
			var length := (hap.whole.end.to_float() - hap.whole.begin.to_float()) * _legato_of(hap)
			entries.append({"on": on, "off": minf(on + length, cut), "si": si, "hi": i, "hap": hap,
					"src": src, "muted": on >= muted_from})
		k += 1

static func _legato_of(hap: CueHap) -> float:
	return _num(hap.value.get("legato", 1.0), 1.0) if hap.value is Dictionary else 1.0

## For music that starts at [param at] as if it had been playing: the notes of [param pattern],
## counted from [param t0] and playing since [param since], that began before [param at] and still
## sound there. The next window starts them at [param at] with what is left of their length. Drums
## and markers are left out (a hit is not a held sound), as are short rests of notes and notes that
## began more than HELD_LOOKBACK cycles back. [param until] is where the pattern stopped, if before
## [param at], as an intro does.
func hold_over(group: String, pattern: CuePattern, t0: float, since: float, at: float, until: float = INF) -> void:
	var work := HELD_WORK
	var to := minf(at, until)
	var first := maxf(since, at - HELD_LOOKBACK)
	while to > first + 1.0e-9 and work > 0:
		var from := maxf(first, to - 1.0)
		var begin := CueFrac.from_float(from - t0)
		var stop := CueFrac.from_float(to - t0)
		to = from
		if not begin.lt(stop):
			continue
		# What is held over are the notes of intros, states and layers, which count from t0.
		controls["count"] = []
		for hap: CueHap in pattern.onsets_in(begin, stop, controls):
			work -= 1
			if work < 0:
				break
			if not hap.value is Dictionary:
				continue
			var value: Dictionary = hap.value
			var s := String(value.get("s", ""))
			if s == "" or not catalog.has_instrument(s) or catalog.is_silent(s) or catalog.role(s) == "drums":
				continue
			var on := t0 + hap.whole.begin.to_float()
			var off := on + (hap.whole.end.to_float() - hap.whole.begin.to_float()) * _num(value.get("legato", 1.0), 1.0)
			if on < at - 1.0e-9 and off - at >= HELD_LEAST - 1.0e-9:
				_held.append({"on": at, "off": off, "hap": hap, "src": {"group": group}})

## Emits the note events of every source for [from_c, to_c).
func process_window(from_c: float, to_c: float) -> void:
	if to_c <= from_c:
		return
	_keep_slices(to_c)
	var entries := collect(from_c, to_c)
	var all := entries
	if not _held.is_empty():
		for entry in _held:
			entry["muted"] = from_c >= float(audible_until.get(entry["src"]["group"], INF))
		all = _held + entries
		_held = []
	for entry in all:
		var hap: CueHap = entry["hap"]
		var v: Variant = hap.value
		if not v is Dictionary:
			continue
		var value: Dictionary = v
		var s := String(value.get("s", ""))
		if s == "" or not catalog.has_instrument(s):
			if not _warned.has(s):
				_warned[s] = true
				push_warning("CueScheduler: unknown instrument '%s'" % s)
			continue
		if catalog.is_silent(s):
			continue # a marker: only the game hears of it, through on_window
		var pitch := pitch_of(catalog, s, value)
		var velocity := velocity_of(value)
		var legato := _num(value.get("legato", 1.0), 1.0)
		var on_c: float = entry["on"]
		var dur := hap.whole.end.to_float() - hap.whole.begin.to_float()
		var on_frame := int(cycle_to_frame.call(on_c))
		var off_frame := int(cycle_to_frame.call(float(entry.get("off", on_c + dur * legato))))
		var src: Dictionary = entry["src"]
		# A slice of a baked cue ends by itself where the tempo became slower: past its end its
		# file goes on with the next one. A wind-down slows the sound itself.
		var slice := catalog.slice_seconds(s)
		if slice > 0.0 and not src.has("wind"):
			var clock := cycle_to_frame.get_object()
			if clock is SynthTransport:
				off_frame = mini(off_frame, on_frame + roundi(slice * legato * (clock as SynthTransport).sample_rate))
		if off_frame <= on_frame:
			off_frame = on_frame + 1
		var track := String(src["group"]) + "/" + s
		if entry["muted"]:
			# A drum hit is over long before anyone could miss it: it is not played, which is
			# what makes a silent drum layer cost next to nothing. Anything that may sustain is,
			# so that it is there when the layer fades in.
			if catalog.role(s) == "drums":
				continue
			sink.muted_note(track, pitch, velocity, on_frame, off_frame, catalog.map_controls(s, value))
		else:
			sink.note(track, pitch, velocity, on_frame, off_frame, catalog.map_controls(s, value))

	if on_hits.is_valid():
		on_hits.call(entries)
	if on_window.is_valid():
		on_window.call(all, to_c)

	# Stutters that are over are dropped. Sources past their end can then never produce another
	# onset, but for one that is still being repeated.
	for i in range(_sources.size() - 1, -1, -1):
		var src: Dictionary = _sources[i]
		if src.has("stutters"):
			src["stutters"] = (src["stutters"] as Array).filter(func(s: Dictionary) -> bool: return float(s["until"]) > to_c)
			if (src["stutters"] as Array).is_empty():
				src.erase("stutters")
		if float(src["end"]) <= to_c and not src.has("stutters"):
			_sources.remove_at(i)

## The MIDI note (not yet rounded) of a hap value that plays [param instrument].
static func pitch_of(from: CueCatalog, instrument: String, value: Dictionary) -> float:
	if value.has("note"):
		return _num(value["note"], 0.0)
	if value.has("n"):
		return _num(value["n"], 0.0) + 60.0
	return float(from.default_note(instrument))

## The velocity of a hap value: "velocity" times "gain", 0 to 1.
static func velocity_of(value: Dictionary) -> float:
	return clampf(_num(value.get("velocity", 0.8), 0.8) * _num(value.get("gain", 1.0), 1.0), 0.0, 1.0)

static func next_boundary(c: float, quant: Dictionary, beats_per_bar: int) -> float:
	var bpb := maxi(1, beats_per_bar)
	var count := maxi(1, int(quant.get("count", 1)))
	var eps := 1.0e-9
	var result: float
	match String(quant.get("kind", "bar")):
		"now":
			result = c
		"beat":
			result = ceilf(c * bpb - eps) / bpb
		"bars":
			result = ceilf(c / count - eps) * count
		"beats":
			var step := float(count) / bpb
			result = ceilf(c / step - eps) * step
		_:
			result = ceilf(c - eps)
	if c >= 0.0:
		result = maxf(result, 0.0)
	return result

static func _num(x: Variant, default: float) -> float:
	if x is int or x is float:
		return float(x)
	return default
