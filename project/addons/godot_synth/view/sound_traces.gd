@tool
extends RefCounted
## The curves of a sound's modulated settings over one note. Every value is read
## from the sound's own parameters and sources, the way a voice reads them.
## Sources keep state, so pass a copy of the sound that nothing else uses. No
## editor classes: safe on a worker thread, after the note has been made on the
## main thread.

const RATE := 44100.0
## The most reads of one note: a long one is read less often than a voice does.
const MAX_STEPS := 60000
## As many layers as play (SynthLayeredConfiguration).
const MAX_LAYERS := 4


## The parameters of config that have a source: {name, parameter, semitones}.
## "skipped" gets a line for each that cannot be drawn.
static func collect(config: SynthConfiguration, skipped: PackedStringArray) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	_add_sound(config, "", 0.0, found, skipped)
	# Only the whole sound's master chain runs: those of layers are ignored.
	_add_chain(config.master_effect_chain, "master", 0.0, found, skipped)
	var layered := config as SynthLayeredConfiguration
	if layered != null:
		var index := 0
		for layer: SynthLayer in layered.layers.slice(0, MAX_LAYERS):
			if layer != null and layer.enabled and layer.configuration != null:
				_add_sound(layer.configuration, "layer%d." % index,
						layer.transpose + layer.detune / 100.0, found, skipped)
			index += 1
	return found


## {name, values, low, high, source} per parameter, `points` values from the
## start of the note to `seconds`. The key is let go at `hold`. `context` comes
## from SynthAnalyzer.create_trace_note(config).
static func sample(config: SynthConfiguration, context: SynthNoteContext, note: float,
		velocity: float, hold: float, seconds: float, points: int,
		skipped: PackedStringArray) -> Array[Dictionary]:
	var found := collect(config, skipped)
	var traces: Array[Dictionary] = []
	for entry: Dictionary in found:
		var values := PackedFloat32Array()
		values.resize(points)
		var source: ModulationSource = (entry.parameter as ModulatedParameter).source
		traces.append({"name": entry.name, "values": values, "source": source.get_class()})
	if found.is_empty() or points < 2 or not seconds > 0.0:
		return traces
	# As often as a voice reads them, unless that is too often for so long a note.
	var step := maxf(maxi(config.mod_update_rate, 1) / RATE, seconds / MAX_STEPS)
	context.note_on(note, velocity)
	var released := false
	var point := 0
	var index := 0
	while point < points:
		var time := index * step
		if not released and time >= hold:
			context.note_off(time)
			released = true
		context.update_time(time)
		var wanted := time >= seconds * point / (points - 1) - step * 0.5
		for i: int in found.size():
			var entry: Dictionary = found[i]
			# A layer's note is this one at another pitch.
			if entry.semitones != 0.0:
				context.note = note + entry.semitones
			var value: float = (entry.parameter as ModulatedParameter).get_value(context)
			if entry.semitones != 0.0:
				context.note = note
			if wanted:
				traces[i].values[point] = value if is_finite(value) else 0.0
		if wanted:
			point += 1
		index += 1
	for trace: Dictionary in traces:
		var values: PackedFloat32Array = trace.values
		var low := values[0]
		var high := values[0]
		for value: float in values:
			low = minf(low, value)
			high = maxf(high, value)
		trace.low = low
		trace.high = high
	return traces


static func _add_sound(config: SynthConfiguration, prefix: String, semitones: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	_add(config.get_parameters(), prefix, semitones, found, skipped)
	_add_chain(config.effect_chain, prefix + "fx", semitones, found, skipped)


static func _add_chain(chain: EffectChain, prefix: String, semitones: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	if chain == null:
		return
	var index := 0
	# Numbered as the voices number them: empty slots are left out.
	for effect: Variant in chain.get_effects():
		if effect != null:
			_add(effect.get_parameters(), "%s%d." % [prefix, index], semitones, found, skipped)
			index += 1


static func _add(parameters: Dictionary, prefix: String, semitones: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	for key: Variant in parameters:
		var parameter := parameters[key] as ModulatedParameter
		if parameter == null or parameter.source == null:
			continue
		if parameter.source is SynthLevelModSource:
			skipped.append("%s%s follows the sound's level: not drawn" % [prefix, key])
			continue
		found.append({"name": prefix + str(key), "parameter": parameter, "semitones": semitones})
