@tool
extends RefCounted
# Editor-independent logic of the inspectors, so tests/test_inspectors.gd can run it.

# Values of ModulationType (src/synth/core/modulated_parameter.h).
const ADDITIVE := 0
const MULTIPLICATIVE := 1
const ABSOLUTE := 2
const GATE := 3

# A multiplicative amount is a ratio: value = base * (1 + mod * amount).
const MAX_RATIO := 4.0

# ADSR stage limits, matching the range hints in src/synth/mod/adsr/adsr.cpp.
const MIN_TIME := 0.00001
const MAX_TIME := 5.0
const TIME_STEP := 0.001
const LEVEL_STEP := 0.01
# Width of the sustain stage in the graph, in seconds. It has no length of its own.
const SUSTAIN_VIEW := 0.5
# Free space right of the release stage, so its handle can be dragged outwards.
const HEADROOM := 1.25


# Bounds of the Amount control as (min, max).
static func amount_range(mod_type: int, mod_min: float, mod_max: float) -> Vector2:
	var limit := MAX_RATIO if mod_type == MULTIPLICATIVE else absf(mod_max - mod_min)
	return Vector2(-limit, limit)


static func step_for(bounds: Vector2) -> float:
	var span := bounds.y - bounds.x
	if span <= 4.0:
		return 0.0001
	return 0.001 if span <= 200.0 else 0.01


# Widens bounds to include value, so that showing a value never clamps it.
# The result lies on multiples of step because Range snaps relative to its minimum.
static func fit_bounds(bounds: Vector2, value: float, step: float) -> Vector2:
	var low := minf(minf(bounds.x, bounds.y), value)
	var high := maxf(maxf(bounds.x, bounds.y), value)
	return Vector2(floorf(low / step + 0.001) * step, ceilf(high / step - 0.001) * step)


# Slider bounds to apply while showing a value. While the slider is held they
# only widen: a right click has to restore the value the drag started from.
static func slider_bounds(shown: Vector2, fitted: Vector2, held: bool) -> Vector2:
	if not held:
		return fitted
	return Vector2(minf(shown.x, fitted.x), maxf(shown.y, fitted.y))


# Lowest and highest value a modulation source returns. Sources without range
# settings of their own, apart from LFO, stay in 0..1.
static func source_range(source: ModulationSource) -> Vector2:
	if source is LFO:
		var amplitude := absf((source as LFO).amplitude)
		return Vector2(-amplitude, amplitude)
	if source is SynthStepModSource:
		var steps: PackedFloat32Array = (source as SynthStepModSource).steps
		if steps.is_empty():
			return Vector2.ZERO
		var sorted := steps.duplicate()
		sorted.sort()
		return Vector2(sorted[0], sorted[-1])
	if source is SynthCurveModSource:
		var curve: Curve = (source as SynthCurveModSource).curve
		return Vector2(0.0, 1.0) if curve == null else Vector2(curve.min_value, curve.max_value)
	if source is SynthRandomModSource:
		var from: float = (source as SynthRandomModSource).min_value
		var to: float = (source as SynthRandomModSource).max_value
		return Vector2(minf(from, to), maxf(from, to))
	if source is VelocityModSource or source is KeyboardTrackingModSource or source is NoteDurationModSource \
			or source is SynthMacroModSource or source is SynthExpressionModSource:
		var low: float = source.get("min_value")
		var high: float = source.get("max_value")
		var result := Vector2(minf(low, high), maxf(low, high))
		# A bipolar velocity source runs from min_value to 0, then from 0 to max_value.
		if (source is VelocityModSource or source is SynthExpressionModSource) and source.get("bipolar"):
			result = Vector2(minf(result.x, 0.0), maxf(result.y, 0.0))
		return result
	return Vector2(0.0, 1.0)


# Lowest and highest result of ModulatedParameter::get_value while its source
# moves over source_values (lowest, highest).
static func modulation_span(base: float, amount: float, mod_type: int, invert: bool, source_values: Vector2, mod_min: float, mod_max: float) -> Vector2:
	var results: Array[float] = []
	for source: float in [source_values.x, source_values.y]:
		var m := 1.0 - source if invert else source
		match mod_type:
			ADDITIVE:
				results.append(base + m * amount)
			MULTIPLICATIVE:
				results.append(base * (1.0 + m * amount))
			ABSOLUTE:
				results.append(m * amount)
			GATE:
				results.append(base + amount if m > 0.5 else base)
	var low := clampf(results.min(), mod_min, mod_max)
	var high := clampf(results.max(), mod_min, mod_max)
	return Vector2(low, high)


# "values" below maps the ADSR property names (attack, decay, sustain_level,
# release) to their values. A handle is named after the property it edits.

# Start of attack, decay, sustain and release, and the end of release, in seconds.
static func stage_boundaries(values: Dictionary) -> Array[float]:
	var attack_end: float = values.attack
	var decay_end: float = attack_end + values.decay
	var sustain_end: float = decay_end + SUSTAIN_VIEW
	return [0.0, attack_end, decay_end, sustain_end, sustain_end + values.release]


# Where the A, D, S and R labels go: the middle of each stage, in seconds.
static func label_times(values: Dictionary) -> Array[float]:
	var bounds := stage_boundaries(values)
	var times: Array[float] = []
	for i in 4:
		times.append((bounds[i] + bounds[i + 1]) * 0.5)
	return times


static func view_span(values: Dictionary) -> float:
	return stage_boundaries(values)[4] * HEADROOM


static func to_pixel(time: float, level: float, span: float, plot: Rect2) -> Vector2:
	return Vector2(plot.position.x + time / span * plot.size.x, plot.end.y - level * plot.size.y)


static func handle_positions(values: Dictionary, span: float, plot: Rect2) -> Dictionary:
	var bounds := stage_boundaries(values)
	var sustain: float = values.sustain_level
	return {
		"attack": to_pixel(bounds[1], 1.0, span, plot),
		"decay": to_pixel(bounds[2], sustain, span, plot),
		"sustain_level": to_pixel((bounds[2] + bounds[3]) * 0.5, sustain, span, plot),
		"release": to_pixel(bounds[4], 0.0, span, plot),
	}


# The closest handle within radius of pos, or "" when there is none.
static func pick_handle(pos: Vector2, positions: Dictionary, radius: float) -> String:
	var best := ""
	var best_distance := radius
	for handle: String in positions:
		var distance := pos.distance_to(positions[handle])
		if distance <= best_distance:
			best = handle
			best_distance = distance
	return best


# The property value that puts the handle at pos, clamped to the property's range.
static func value_from_position(handle: String, pos: Vector2, values: Dictionary, span: float, plot: Rect2, max_time := MAX_TIME) -> float:
	if handle == "sustain_level":
		return clampf(snappedf((plot.end.y - pos.y) / plot.size.y, LEVEL_STEP), 0.0, 1.0)
	var time := (pos.x - plot.position.x) / plot.size.x * span
	var bounds := stage_boundaries(values)
	match handle:
		"decay":
			time -= bounds[1]
		"release":
			time -= bounds[3]
	return clampf(snappedf(time, TIME_STEP), MIN_TIME, max_time)
