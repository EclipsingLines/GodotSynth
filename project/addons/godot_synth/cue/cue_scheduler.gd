class_name CueScheduler
extends RefCounted
## Turns pattern sources into frame-stamped note events, one lookahead window at a time.

var catalog: CueCatalog
var sink: CueSink
var cycle_to_frame: Callable          # float cycle -> int frame (relative to cycle 0)
var controls: Dictionary = {}         # passed to every pattern query, e.g. {"params": {"danger": 0.5}}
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
## hap, src, muted}. It changes nothing: the same sources and controls give the same entries again.
func collect(from_c: float, to_c: float) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for si in _sources.size():
		var src: Dictionary = _sources[si]
		var b := maxf(from_c, float(src["start"]))
		var e := minf(to_c, float(src["end"]))
		if e <= b:
			continue
		var pattern: CuePattern = src["pattern"]
		var begin := CueFrac.from_float(b - float(src["t0"]))
		var stop := CueFrac.from_float(e - float(src["t0"]))
		if skip_empty_spans and not begin.lt(stop):
			continue
		var haps := pattern.onsets_in(begin, stop, controls)
		var until: float = audible_until.get(src["group"], INF)
		for hi in haps.size():
			var hap: CueHap = haps[hi]
			var on: float = float(src["t0"]) + hap.whole.begin.to_float()
			entries.append({"on": on, "si": si, "hi": hi, "hap": hap, "src": src, "muted": on >= until})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["on"] != b["on"]:
			return a["on"] < b["on"]
		if a["si"] != b["si"]:
			return a["si"] < b["si"]
		return a["hi"] < b["hi"])
	return entries

## Emits the note events of every source for [from_c, to_c).
func process_window(from_c: float, to_c: float) -> void:
	if to_c <= from_c:
		return
	var entries := collect(from_c, to_c)
	for entry in entries:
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
		var off_frame := int(cycle_to_frame.call(on_c + dur * legato))
		if off_frame <= on_frame:
			off_frame = on_frame + 1
		var src: Dictionary = entry["src"]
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
		on_window.call(entries, to_c)

	# Sources past their end can never produce another onset.
	for i in range(_sources.size() - 1, -1, -1):
		if float(_sources[i]["end"]) <= to_c:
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
