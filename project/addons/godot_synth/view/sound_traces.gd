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
## As many pieces as play (SynthDrumKitConfiguration).
const MAX_PIECES := 32


## The parameters that have a source and are heard when this note plays:
## {name, parameter, semitones, master}. "skipped" gets a line for each that
## cannot be drawn.
static func collect(config: SynthConfiguration, note: float, velocity: float,
		skipped: PackedStringArray) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	_add(config.get_parameters(), "", 0.0, found, skipped)
	_add_chain(config.effect_chain, "fx", 0.0, found, skipped)
	var layered := config as SynthLayeredConfiguration
	if layered != null:
		_add_layers(layered, note, velocity, found, skipped)
	var kit := config as SynthDrumKitConfiguration
	if kit != null:
		_add_pieces(kit, note, found, skipped)
	# Only the whole sound's master chain runs: those of layers are ignored.
	var first_master := found.size()
	_add_chain(config.master_effect_chain, "master", 0.0, found, skipped)
	for i in range(first_master, found.size()):
		found[i].master = true
	return found


## {name, values, low, high, source} per parameter, `points` values from the
## start of the note to `seconds`. The key is let go at `hold`. `context` comes
## from SynthAnalyzer.create_trace_note(config).
static func sample(config: SynthConfiguration, context: SynthNoteContext, note: float,
		velocity: float, hold: float, seconds: float, points: int,
		skipped: PackedStringArray) -> Array[Dictionary]:
	var found := collect(config, note, velocity, skipped)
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
	_read(found, traces, false, context, hold, seconds, step)
	# The master chain does not run with the note: it has one of its own, note 60
	# at full velocity, never let go.
	var master := SynthNoteContext.new()
	master.note_on(60.0, 1.0)
	_read(found, traces, true, master, INF, seconds, step)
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


# Fills the traces of the voices, or of the master chain.
static func _read(found: Array[Dictionary], traces: Array[Dictionary], master: bool,
		context: SynthNoteContext, hold: float, seconds: float, step: float) -> void:
	var wanted_entries: Array[int] = []
	for i: int in found.size():
		if found[i].master == master:
			wanted_entries.append(i)
			# A source may serve a voice setting too, and keeps state.
			(found[i].parameter as ModulatedParameter).source.reset()
	if wanted_entries.is_empty():
		return
	var note := context.note
	var points: int = (traces[0].values as PackedFloat32Array).size()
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
		for i: int in wanted_entries:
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


# The pieces of the note's key.
static func _add_pieces(config: SynthDrumKitConfiguration, note: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	var key := floori(note + 0.5)
	var index := 0
	for piece: SynthDrumKitPiece in config.pieces.slice(0, MAX_PIECES):
		var prefix := "piece%d." % index
		index += 1
		if piece == null or not piece.enabled or piece.configuration == null or piece.key != key:
			continue
		var semitones := piece.get_sounding_note() - piece.key
		_add(piece.configuration.get_parameters(), prefix, semitones, found, skipped)
		_add_chain(piece.configuration.effect_chain, prefix + "fx", semitones, found, skipped)


static func _add_layers(config: SynthLayeredConfiguration, note: float, velocity: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	# As the layered engine decides which layers play a note.
	var key := floori(note + 0.5)
	# The engine compares 32-bit floats, as the borders are stored: a velocity
	# on a border plays.
	var loudness := PackedFloat32Array([velocity])[0]
	var index := 0
	for layer: SynthLayer in config.layers.slice(0, MAX_LAYERS):
		var prefix := "layer%d." % index
		index += 1
		if layer == null or not layer.enabled or layer.configuration == null:
			continue
		var in_keys := (layer.key_low <= 0 or key >= layer.key_low) \
				and (layer.key_high >= 127 or key <= layer.key_high)
		if not in_keys or loudness < layer.velocity_low or loudness > layer.velocity_high:
			skipped.append("%s does not play this note" % prefix.trim_suffix("."))
			continue
		var first := found.size()
		var semitones := layer.transpose + layer.detune / 100.0
		_add(layer.configuration.get_parameters(), prefix, semitones, found, skipped)
		_add_chain(layer.configuration.effect_chain, prefix + "fx", semitones, found, skipped)
		# A later layer draws its random numbers under an id of its own, which a
		# script cannot give a note.
		if index > 1:
			for i in range(found.size() - 1, first - 1, -1):
				if (found[i].parameter as ModulatedParameter).source is SynthRandomModSource:
					skipped.append("%s is random in a later layer: not drawn" % found[i].name)
					found.remove_at(i)


static func _add_chain(chain: EffectChain, prefix: String, semitones: float,
		found: Array[Dictionary], skipped: PackedStringArray) -> void:
	if chain == null:
		return
	var index := 0
	# Numbered as the voices number them: empty slots are left out.
	for effect: Variant in chain.get_effects():
		if effect != null:
			if effect.enabled:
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
		found.append({"name": prefix + str(key), "parameter": parameter, "semitones": semitones,
				"master": false})
