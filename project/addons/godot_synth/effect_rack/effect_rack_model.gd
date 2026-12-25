@tool
extends RefCounted
# What the effect rack does that needs no editor, so tests/test_effect_rack.gd can run it.

const InspectorMath := preload("../inspectors/inspector_math.gd")

# A parameter whose highest value is this many times its lowest gets a logarithmic slider.
const LOG_RATIO := 100.0
# Parameters that count something, where the effect has no property that says so.
const WHOLE: PackedStringArray = ["oversampling", "taps", "voices", "stages"]
const GROUPS: PackedStringArray = ["Filter", "Delay", "Distortion", "Modulation", "Space", "Other"]
const _NOT_SETTINGS: PackedStringArray = ["script", "enabled", "resource_local_to_scene", "resource_name",
		"resource_path", "resource_scene_unique_id"]


static func copy(effects: Array) -> Array[SynthAudioEffect]:
	var out: Array[SynthAudioEffect] = []
	out.assign(effects)
	return out


# Each of these returns a new array: the old one is what undo puts back.
static func added(effects: Array, effect: SynthAudioEffect) -> Array[SynthAudioEffect]:
	var out := copy(effects)
	out.append(effect)
	return out


static func removed(effects: Array, index: int) -> Array[SynthAudioEffect]:
	var out := copy(effects)
	if index >= 0 and index < out.size():
		out.remove_at(index)
	return out


# The effect at "from" ends up at "to".
static func moved(effects: Array, from: int, to: int) -> Array[SynthAudioEffect]:
	var out := copy(effects)
	if from >= 0 and from < out.size():
		var effect := out[from]
		out.remove_at(from)
		out.insert(clampi(to, 0, out.size()), effect)
	return out


# With an independent copy of the effect behind it: parameters and their sources too.
static func duplicated(effects: Array, index: int) -> Array[SynthAudioEffect]:
	var out := copy(effects)
	if index >= 0 and index < out.size() and out[index] != null:
		out.insert(index + 1, out[index].duplicate(true) as SynthAudioEffect)
	return out


# With a new effect of the same class in its place, as enabled as the old one. The old
# object is left alone: it may be a file that other sounds use.
static func reset_to_defaults(effects: Array, index: int) -> Array[SynthAudioEffect]:
	var out := copy(effects)
	if index >= 0 and index < out.size() and out[index] != null:
		var fresh := create(out[index].get_class())
		if fresh != null:
			fresh.enabled = out[index].enabled
			out[index] = fresh
	return out


static func create(type: String) -> SynthAudioEffect:
	return ClassDB.instantiate(type) as SynthAudioEffect if ClassDB.can_instantiate(type) else null


static func title(type: String) -> String:
	return type.trim_prefix("Synth").capitalize().replace("Ms 20", "MS20").replace("Ms20", "MS20")


# The family icon that godot_synth.gdextension gives the class, or "".
static func icon_path(type: String) -> String:
	var config := ConfigFile.new()
	config.load("res://addons/godot_synth/godot_synth.gdextension")
	return config.get_value("icons", type, "")


static func group_of(type: String) -> String:
	for pair: Array in [["FilterEffect", "Filter"], ["ModulationEffect", "Modulation"],
			["DelayEffect", "Delay"], ["DistortionEffect", "Distortion"]]:
		if ClassDB.is_parent_class(type, pair[0]):
			return pair[1]
	for suffix: String in ["Filter", "Delay", "Distortion"]:
		if type.ends_with(suffix):
			return suffix
	return "Space" if type.ends_with("Reverb") else "Other"


# What can be added, by group: {group: [class names]}, empty groups left out.
static func palette() -> Dictionary:
	var classes := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect"))
	classes.sort()
	var out := {}
	for group: String in GROUPS:
		var found: Array = classes.filter(func(type: String) -> bool:
				return ClassDB.can_instantiate(type) and group_of(type) == group)
		if not found.is_empty():
			out[group] = found
	return out


# One per ModulatedParameter of the effect: {name, parameter, bounds, step, log, options}.
# "options" is not empty for a parameter that picks one of a list.
static func rows(effect: SynthAudioEffect) -> Array[Dictionary]:
	var properties := {}
	for info: Dictionary in effect.get_property_list():
		properties[info.name] = info
	var out: Array[Dictionary] = []
	var parameters := effect.get_parameters()
	for key: Variant in parameters:
		var parameter := parameters[key] as ModulatedParameter
		if parameter == null:
			continue
		var name := str(key)
		var options := PackedStringArray()
		var step := 0.0
		for property: String in [name, name + "_base_value"]:
			var info: Dictionary = properties.get(property, {})
			if info.is_empty():
				continue
			if info.hint == PROPERTY_HINT_ENUM:
				options = info.hint_string.split(",")
			elif info.hint == PROPERTY_HINT_RANGE and info.hint_string.get_slice(",", 2) == "1":
				step = 1.0
		if name in WHOLE:
			step = 1.0
		var limits := Vector2(parameter.mod_min, parameter.mod_max)
		if step == 0.0:
			step = step_for(limits)
		var bounds := InspectorMath.fit_bounds(limits, parameter.base_value, step)
		out.append({"name": name, "parameter": parameter, "bounds": bounds, "step": step,
				"log": bounds.x > 0.0 and bounds.y / bounds.x >= LOG_RATIO, "options": options})
	return out


# Fine enough for short ranges too, a flanger's delay of a few milliseconds.
static func step_for(limits: Vector2) -> float:
	var span := absf(limits.y - limits.x)
	var step := InspectorMath.step_for(limits)
	while span > 0.0 and span / step < 1000.0 and step > 0.000001:
		step /= 10.0
	return step


# The settings that are not parameters: exported properties such as key_tracking.
static func settings(effect: SynthAudioEffect) -> Array[Dictionary]:
	var names := {}
	for info: Dictionary in effect.get_property_list():
		names[info.name] = true
	var parameters := effect.get_parameters()
	var out: Array[Dictionary] = []
	for info: Dictionary in effect.get_property_list():
		var name: String = info.name
		if not info.usage & PROPERTY_USAGE_EDITOR or not info.type in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT] \
				or name in _NOT_SETTINGS or parameters.has(name) \
				or parameters.has(name.trim_suffix("_base_value")) or names.has(name + "_parameter"):
			continue
		out.append(info)
	return out


# The slider's position, 0 to 1, for a value, and back.
static func to_position(value: float, bounds: Vector2, logarithmic: bool) -> float:
	if bounds.y <= bounds.x:
		return 0.0
	if logarithmic:
		return clampf(log(maxf(value, bounds.x) / bounds.x) / log(bounds.y / bounds.x), 0.0, 1.0)
	return clampf((value - bounds.x) / (bounds.y - bounds.x), 0.0, 1.0)


static func from_position(position: float, bounds: Vector2, logarithmic: bool, step: float) -> float:
	var value: float = bounds.x * pow(bounds.y / bounds.x, position) if logarithmic \
			else lerpf(bounds.x, bounds.y, position)
	return clampf(snappedf(value, step), bounds.x, bounds.y)


# A short name for a modulation source: "ADSR", "Velocity".
static func source_name(source: ModulationSource) -> String:
	return source.get_class().trim_suffix("ModSource").trim_prefix("Synth")
