@tool
extends RefCounted
## The settings of a sound, one item each: what SynthSoundMutator copies, moves and
## mixes. Every item draws its own random numbers from its key, so that a locked
## group changes nothing about the others.

const _ABSOLUTE := 2
# WaveHelper.WaveType, which scripts cannot see: the pitched waves that swap.
const _WAVES: Array[int] = [0, 1, 2, 3, 6, 11, 13]
const _LFO_WAVES: Array[int] = [0, 1, 2, 3]
const _DRUM_MODELS := 9
const _INTERVALS: Array[float] = [3.0, 4.0, 5.0, 7.0, 12.0]
const _SHIFTS: Array[float] = [-12.0, -7.0, 7.0, 12.0]
# The level of a sound is set apart (see SynthSoundMutator).
const _LEVELS: Array[String] = ["seed", "output_gain", "gain_db", "level", "makeup"]
const _ENVELOPE_PARAMETERS: Array[String] = ["decay", "release"]
const _PITCH_PARAMETERS: Array[String] = ["pitch", "chord_type", "inversion"]


# --- Copying -----------------------------------------------------------------

static func copy(resource: Resource) -> Resource:
	return _copy(resource, {}) if resource != null else null


# Whether a resource is a piece of a sound. Anything else (a Curve) is an asset.
static func _is_piece(resource: Resource) -> bool:
	return resource is SynthConfiguration or resource is ModulatedParameter \
			or resource is ModulationSource or resource is SynthAudioEffect \
			or resource is EffectChain or resource is SynthLayer or resource is SynthMacro \
			or resource is SynthSfxRecipe or resource is SynthSfxVariation


static func _copy(resource: Resource, done: Dictionary) -> Resource:
	if done.has(resource):
		return done[resource]
	if not _is_piece(resource):
		var path := resource.resource_path
		return resource.duplicate(true) if path.is_empty() or "::" in path else resource
	var out: Resource = ClassDB.instantiate(resource.get_class()) \
			if ClassDB.can_instantiate(resource.get_class()) else null
	var script: Script = resource.get_script()
	if script != null:
		if out == null or resource is SynthSfxRecipe or resource is SynthSfxVariation:
			out = script.new()
		else:
			out.set_script(script)
	done[resource] = out
	# A configuration nothing has read yet gets its default parameters only now.
	var parameters: Dictionary = resource.get_parameters() if resource.has_method("get_parameters") else {}
	var objects: Array[String] = []
	for info: Dictionary in resource.get_property_list():
		var name: String = info.name
		if not info.usage & PROPERTY_USAGE_STORAGE or name in ["script", "parameters", "preset"] \
				or name.begins_with("resource_") or name.begins_with("metadata/"):
			continue
		if info.type in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]:
			objects.append(name)
		elif out.get(name) != resource.get(name):
			out.set(name, resource.get(name))
	for name: String in objects:
		var value: Variant = _copy_value(resource.get(name), done)
		if value != null:
			out.set(name, value)
	for name: String in parameters:
		if parameters[name] != null:
			out.call("set_parameter", name, _copy(parameters[name], done))
	out.resource_name = resource.resource_name
	for meta: StringName in resource.get_meta_list():
		out.set_meta(meta, _copy_value(resource.get_meta(meta), done))
	return out


static func _copy_value(value: Variant, done: Dictionary) -> Variant:
	if value is Resource:
		return _copy(value, done)
	if value is Array:
		var array: Array = value.duplicate()
		for i in array.size():
			array[i] = _copy_value(array[i], done)
		return array
	if value is Dictionary:
		var dictionary: Dictionary = value.duplicate()
		for key: Variant in dictionary:
			dictionary[key] = _copy_value(dictionary[key], done)
		return dictionary
	return value.duplicate() if typeof(value) >= TYPE_PACKED_BYTE_ARRAY else value


# --- Moving and mixing -------------------------------------------------------

static func mutate(sound: SynthConfiguration, by: float, salt: Array, locks: PackedStringArray) -> void:
	# The whole sound moves by one fifth or octave, or not at all.
	var shift := 0.0
	var rng := _rng(salt, "shift")
	if by >= 0.7 and rng.randf() < (by - 0.6):
		shift = _SHIFTS[rng.randi() % _SHIFTS.size()]
	for item: Dictionary in items(sound):
		if item.group not in locks:
			_move(item, by, _rng(salt, item.draw), shift)


static func cross(out: SynthConfiguration, other: SynthConfiguration, salt: Array,
		locks: PackedStringArray) -> void:
	var others := {}
	for item: Dictionary in items(other):
		others[item.key] = item
	for item: Dictionary in items(out):
		# The note stays that of the first sound.
		if item.group in locks or item.rule == "transpose" or not others.has(item.key):
			continue
		var draw := _rng(salt, item.unit).randf()
		if draw < 0.4:
			continue
		var theirs: Variant = others[item.key].object.get(item.property)
		var mine: Variant = item.object.get(item.property)
		if draw >= 0.8 and mine is float:
			theirs = lerpf(mine, theirs, 0.5)
		item.object.set(item.property, theirs)


static func _rng(salt: Array, key: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([salt, key])
	return rng


static func _move(item: Dictionary, by: float, rng: RandomNumberGenerator, shift: float) -> void:
	# Never close to nothing, so that each relative differs.
	var step := by * rng.randf_range(0.3, 1.0) * (-1.0 if rng.randf() < 0.5 else 1.0)
	var object: Object = item.object
	var value: Variant = object.get(item.property)
	match item.rule:
		"ratio":
			if value > 0.0:
				object.set(item.property, _within(value * pow(item.span, step), value, item))
		"linear":
			object.set(item.property, _within(value + step * item.span, value, item))
		"sustain":
			# A sound that dies away stays one.
			if value > 0.0:
				object.set(item.property, _within(value + step * 0.35, value, item))
		"transpose":
			if shift != 0.0:
				object.set(item.property, _within(value + shift, value, item))
		"interval":
			var semitones := absf(value)
			if semitones >= 1.0 and is_equal_approx(semitones, roundf(semitones)):
				# A whole number is an interval: another one, or the same.
				if rng.randf() < by - 0.4:
					object.set(item.property, signf(value) * _INTERVALS[rng.randi() % _INTERVALS.size()])
			else:
				object.set(item.property, _within(value * pow(2.0, step), value, item))
		"choice":
			var pool: Array[int] = item.pool
			if by >= item.low and value in pool and rng.randf() < item.span * by * by:
				object.set(item.property, pool[rng.randi() % pool.size()])


# Inside the item's range, which a value already outside it widens.
static func _within(wanted: float, value: float, item: Dictionary) -> float:
	return clampf(wanted, minf(item.low, value), maxf(item.high, value))


# --- The items ---------------------------------------------------------------

static func items(sound: SynthConfiguration) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_sound_items(sound, "", out, {}, true)
	return out


static func _add(out: Array[Dictionary], unit: String, object: Object, property: String, group: String,
		rule: String, low: float = 0.0, high: float = 0.0, span: float = 0.0, draw: String = "") -> void:
	var key := unit + "." + property
	out.append({"key": key, "unit": unit, "draw": draw if not draw.is_empty() else key,
			"object": object, "property": property, "group": group, "rule": rule,
			"low": low, "high": high, "span": span})


static func _choice(out: Array[Dictionary], unit: String, object: Object, property: String,
		group: String, pool: Array[int], chance: float) -> void:
	_add(out, unit, object, property, group, "choice", 0.0, 0.0, chance)
	out.back().pool = pool


static func _sound_items(sound: SynthConfiguration, path: String, out: Array[Dictionary],
		seen: Dictionary, top: bool) -> void:
	if sound == null or seen.has(sound):
		return
	seen[sound] = true
	path += sound.get_class()
	for property: String in ["bottom_waveform", "middle_waveform", "top_waveform", "waveform"]:
		# For a VA sound "waveform" is the morph position, a parameter.
		if typeof(sound.get(property)) == TYPE_INT:
			_choice(out, path + "/" + property, sound, property, "tone", _WAVES, 0.7)
	if sound is SynthDrumConfiguration:
		var models: Array[int] = []
		models.assign(range(_DRUM_MODELS))
		# The kind of drum changes only far from the original.
		_choice(out, path + "/model", sound, "model", "tone", models, 0.2)
		out.back().low = 0.8
	var parameters := sound.get_parameters()
	var names := parameters.keys()
	names.sort()
	for name: String in names:
		# Layers are moved by their transpose, so their own pitch stays.
		_parameter_items(parameters[name], name, path + "/" + name, "", out, seen, top)
	var chain: EffectChain = sound.get("effect_chain")
	_chain_items(chain, path + "/fx", out, seen)
	_chain_items(sound.master_effect_chain, path + "/master", out, seen)
	if sound is SynthLayeredConfiguration:
		var layers: Array = sound.layers
		for i in layers.size():
			var layer: SynthLayer = layers[i]
			if layer == null:
				continue
			var at := "%s/layer%d of %d" % [path, i, layers.size()]
			_add(out, at + "/volume", layer, "volume_db", "tone", "linear", -60.0, 6.0, 5.0)
			_add(out, at + "/transpose", layer, "transpose", "pitch", "transpose", -48.0, 48.0)
			if layer.detune != 0.0:
				_add(out, at + "/detune", layer, "detune", "pitch", "linear", -100.0, 100.0, 6.0)
			_sound_items(layer.configuration, at + "/", out, seen, false)


static func _chain_items(chain: EffectChain, path: String, out: Array[Dictionary], seen: Dictionary) -> void:
	if chain == null:
		return
	var effects := chain.get_effects()
	for i in effects.size():
		var effect: SynthAudioEffect = effects[i]
		if effect == null or seen.has(effect):
			continue
		seen[effect] = true
		var parameters := effect.get_parameters()
		var names := parameters.keys()
		names.sort()
		for name: String in names:
			var at := "%s%d of %d/%s/%s" % [path, i, effects.size(), effect.get_class(), name]
			_parameter_items(parameters[name], name, at, "effects", out, seen, false)


static func _parameter_items(parameter: ModulatedParameter, name: String, path: String, forced: String,
		out: Array[Dictionary], seen: Dictionary, top: bool) -> void:
	if parameter == null or seen.has(parameter) or name in _LEVELS:
		return
	seen[parameter] = true
	var group := forced
	if group.is_empty():
		group = "pitch" if name in _PITCH_PARAMETERS else \
				("envelope" if name in _ENVELOPE_PARAMETERS else "tone")
	var absolute := parameter.source != null and parameter.mod_type == _ABSOLUTE
	if name == "amplitude":
		# Its envelope and tremolo are moved below; how loud is not.
		pass
	elif name == "pitch":
		if top:
			_add(out, path, parameter, "base_value", group, "transpose", parameter.mod_min, parameter.mod_max)
		var reach := parameter.mod_max - parameter.mod_min
		if parameter.source != null:
			_add(out, path, parameter, "mod_amount", group, "interval", -reach, reach)
	else:
		if not absolute:
			_value_item(out, path, parameter, "base_value", name, group)
		if parameter.source != null:
			var amount_group := group if forced != "" or absolute else "modulation"
			if absolute:
				_value_item(out, path, parameter, "mod_amount", name, amount_group)
			else:
				var reach := maxf(parameter.mod_max - parameter.mod_min, absf(parameter.mod_amount))
				_add(out, path, parameter, "mod_amount", amount_group, "ratio", -reach, reach, 3.0)
	_source_items(parameter.source, path + "/source", forced if forced != "" else group, out, seen)


static func _value_item(out: Array[Dictionary], path: String, parameter: ModulatedParameter,
		property: String, name: String, group: String) -> void:
	var low := parameter.mod_min
	var high := parameter.mod_max
	var range_size := high - low
	if range_size <= 0.0:
		return
	var value: float = parameter.get(property)
	if name.ends_with("cutoff") or name.ends_with("frequency"):
		_add(out, path, parameter, property, group, "ratio", low, high, 8.0)
	elif name.ends_with("time") or name in _ENVELOPE_PARAMETERS or name.ends_with("rate") \
			or range_size > 100.0 and low >= 0.0 and value > 0.0:
		_add(out, path, parameter, property, group, "ratio", low, high, 4.0)
	elif name == "unison_detune":
		_add(out, path, parameter, property, group, "linear", low, high, 25.0)
	elif name == "stiffness":
		_add(out, path, parameter, property, group, "linear", low, high, 0.15 * range_size)
	else:
		# Feedback near its limit rings for ever.
		if name in ["feedback", "resonance"]:
			high = maxf(low + 0.85 * range_size, value)
		_add(out, path, parameter, property, group, "linear", low, high, 0.5 * range_size)


static func _source_items(source: ModulationSource, path: String, group: String,
		out: Array[Dictionary], seen: Dictionary) -> void:
	if source == null or seen.has(source):
		return
	seen[source] = true
	path += "/" + source.get_class()
	var fixed := group in ["pitch", "effects"]
	var envelope := group if fixed else "envelope"
	var movement := group if fixed else "modulation"
	if source is ADSR:
		_add(out, path, source, "attack", envelope, "ratio", 0.0005, 5.0, 6.0)
		_add(out, path, source, "decay", envelope, "ratio", 0.005, 8.0, 4.0)
		_add(out, path, source, "release", envelope, "ratio", 0.005, 8.0, 4.0)
		_add(out, path, source, "sustain_level", envelope, "sustain", 0.0, 1.0)
	elif source is SynthCurveModSource:
		_add(out, path, source, "duration", envelope, "ratio", 0.01, 10.0, 3.0)
	elif source is LFO:
		_add(out, path, source, "rate", movement, "ratio", 0.02, 40.0, 4.0)
		_choice(out, path, source, "wave_type", movement, _LFO_WAVES, 0.5)
	elif source is NoteDurationModSource:
		# One draw for both, so that a ramp keeps its shape.
		_add(out, path, source, "attack_time", movement, "ratio", 0.001, 30.0, 3.0, path)
		_add(out, path, source, "max_time", movement, "ratio", 0.001, 30.0, 3.0, path)
	elif source is SynthStepModSource or source is SynthRandomModSource:
		_add(out, path, source, "rate", movement, "ratio", 0.02, 100.0, 3.0)
