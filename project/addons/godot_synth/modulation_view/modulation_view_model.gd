@tool
extends RefCounted
# What the modulation section does that needs no editor, so tests/test_modulation_view.gd
# can run it: which parameters of a sound are modulated, and what a new modulation is.

const InspectorMath := preload("../inspectors/inspector_math.gd")
const RackModel := preload("../effect_rack/effect_rack_model.gd")

const SOUND := "Sound"
const VOICE := "Voice effects"
const MASTER := "Master effects"

# The sources in the order they are offered: [class, name, what it does].
const SOURCES: Array = [
	["ADSR", "Envelope", "Rises and falls with every note: attack, decay, sustain, release."],
	["LFO", "LFO", "Swings up and down all the time: vibrato, tremolo, wobble."],
	["VelocityModSource", "Velocity", "How hard the note is played."],
	["KeyboardTrackingModSource", "Key tracking", "How high the note is."],
	["NoteDurationModSource", "Note time", "Rises for as long as the note is held."],
	["SynthCurveModSource", "Curve", "A shape you draw, run once with every note."],
	["SynthStepModSource", "Steps", "A row of values, one after the other."],
	["SynthRandomModSource", "Random", "A new value several times a second."],
	["ArticulationModSource", "Articulation", "A value the game gives each note."],
	["SynthExpressionModSource", "Expression", "A value the game changes while a note sounds."],
	["SynthLevelModSource", "Level", "How loud the synth itself is: auto-wah, ducking."],
	["SynthMacroModSource", "Macro", "A value the game sets by name (see the sound's macros)."],
]
# Sources that follow a note. The master chain starts none.
const NOTE_BASED: PackedStringArray = ["ADSR", "VelocityModSource", "KeyboardTrackingModSource",
		"NoteDurationModSource", "ArticulationModSource", "SynthExpressionModSource"]
# On the amplitude these take from the loudness instead of shaping it from silence: they
# can be 0 for as long as they like (Level for ever, as it follows the sound itself).
const DUCKS: PackedStringArray = ["SynthLevelModSource", "SynthMacroModSource", "KeyboardTrackingModSource",
		"SynthRandomModSource", "SynthExpressionModSource"]
# Sources that change under a note. A setting read at the note's start never hears them.
const UNDER_A_NOTE: PackedStringArray = ["ADSR", "LFO", "SynthCurveModSource", "SynthStepModSource",
		"NoteDurationModSource", "SynthLevelModSource", "SynthExpressionModSource"]
# Filters whose gain does nothing.
const NO_GAIN: PackedStringArray = ["LowPassFilter", "HighPassFilter", "BandPassFilter", "MoogFilter",
		"MS20Filter", "NotchFilter", "SteinerParkerFilter", "FormantFilter"]
# Settings read when a note starts: the resonator's exciter, and where a sample begins.
const EXCITER: PackedStringArray = ["brightness", "noise", "pick_position"]
# Settings one mode of the resonator does not use.
const STRING_ONLY: PackedStringArray = ["pick_position", "stiffness"]
const MODAL_ONLY: PackedStringArray = ["material", "strike_position"]
# Settings of a sample that are heard only while it is granular.
const GRAINS: PackedStringArray = ["speed", "position", "grain_size", "overlap", "spray", "pitch_spray",
		"grain_spread"]
# Parameters in semitones, where a quarter of the range would be wild.
const SEMITONES: PackedStringArray = ["pitch", "transpose", "osc_b_pitch"]
# Parameters that make a sound louder as they rise: a new modulation takes from them.
const LOUDER: PackedStringArray = ["gain", "output_gain", "input_gain", "makeup", "level", "drive", "feedback",
		"resonance"]
# Parameters a source would do nothing for, or nothing useful: read by their base value
# only, or counting something.
const NOT_TARGETS: PackedStringArray = ["seed"]


static func title(type: String) -> String:
	for entry: Array in SOURCES:
		if entry[0] == type:
			return entry[1]
	return type.trim_suffix("ModSource").trim_prefix("Synth").capitalize()


static func description(type: String) -> String:
	for entry: Array in SOURCES:
		if entry[0] == type:
			return entry[2]
	return ""


# Every source class that can be made, in the order above; new ones come last.
static func source_types() -> PackedStringArray:
	var found := Array(ClassDB.get_inheriters_from_class("ModulationSource")).filter(
			func(type: String) -> bool: return ClassDB.can_instantiate(type))
	found.sort()
	var out := PackedStringArray()
	for entry: Array in SOURCES:
		if entry[0] in found:
			out.append(entry[0])
	for type: String in found:
		if not type in out:
			out.append(type)
	return out


static func number(value: float, decimals: int = 3) -> String:
	return String.num(value, decimals).trim_suffix(".0")


# The source and what tells it apart: "LFO 5 Hz".
static func label(source: ModulationSource) -> String:
	var type := source.get_class()
	var name := title(type)
	match type:
		"LFO":
			if source.get("sync") != 0:
				return "%s %s beats" % [name, number(source.get("beats"), 3)]
			return "%s %s Hz" % [name, number(source.get("rate"), 2)]
		"SynthRandomModSource":
			return "%s %s Hz" % [name, number(source.get("rate"), 2)]
		"SynthExpressionModSource":
			return "%s %d" % [name, source.get("slot")]
		"SynthStepModSource":
			return "%s (%d)" % [name, (source.get("steps") as PackedFloat32Array).size()]
		"SynthMacroModSource":
			var macro := str(source.get("macro"))
			return name if macro == "" else "%s %s" % [name, macro]
	return name


static func _parameters(object: Object) -> Dictionary:
	return object.get_parameters() if object != null and object.has_method("get_parameters") else {}


# Every ModulatedParameter of the sound, once each, in signal order:
# {parameter, name, key, label, group, owner, chain, master, enabled, options}.
static func parameters(config: SynthConfiguration) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen := {}
	var own := _parameters(config)
	for name: Variant in own:
		_add(out, seen, own[name], {"name": str(name), "key": str(name), "label": str(name).capitalize(),
				"group": SOUND, "owner": config, "chain": null, "master": false, "enabled": true,
				"options": false})
	for master: bool in [false, true]:
		var chain := config.get("master_effect_chain" if master else "effect_chain") as EffectChain
		if chain == null:
			continue
		var effects := chain.get_effects()
		# The players' names leave empty slots out: fx0 is the first effect there is.
		var index := 0
		for slot in effects.size():
			var effect := effects[slot] as SynthAudioEffect
			if effect == null:
				continue
			for row: Dictionary in RackModel.rows(effect):
				var text := "%s (%s %d)" % [str(row.name).capitalize(), RackModel.title(effect.get_class()), slot + 1]
				_add(out, seen, row.parameter, {"name": row.name,
						"key": "%sfx%d.%s" % ["master." if master else "", index, row.name],
						"label": "Master: " + text if master else text, "group": MASTER if master else VOICE,
						"owner": effect, "chain": chain, "master": master, "enabled": effect.enabled,
						"options": not (row.options as PackedStringArray).is_empty()})
			index += 1
	return out


static func _add(out: Array[Dictionary], seen: Dictionary, parameter: Variant, entry: Dictionary) -> void:
	if parameter is ModulatedParameter and not seen.has(parameter):
		seen[parameter] = true
		entry.parameter = parameter
		out.append(entry)


# The parameters that have a source.
static func routings(config: SynthConfiguration) -> Array[Dictionary]:
	return parameters(config).filter(func(entry: Dictionary) -> bool: return entry.parameter.source != null)


# Whether a new source of this class can go on the parameter, and be heard there.
static func accepts(entry: Dictionary, type: String) -> bool:
	if entry.master and type in NOTE_BASED:
		return false
	var owner: Object = entry.owner
	if entry.name == "gain" and owner.get_class() in NO_GAIN:
		return false
	if owner is SynthDrumConfiguration and entry.name == "drive" and type == "NoteDurationModSource":
		return false
	if owner is ResonatorSynthConfiguration:
		if entry.name == "release" and type == "ADSR":
			return false
		if entry.name in (MODAL_ONLY if owner.get("mode") == 0 else STRING_ONLY):
			return false
		if entry.name in EXCITER and type in UNDER_A_NOTE:
			return false
	if owner is SynthSampleConfiguration:
		if entry.name in GRAINS and not owner.get("granular"):
			return false
		if entry.name == "start" and type in UNDER_A_NOTE:
			return false
	# A silent sound has no level to follow, and a macro at 0 would leave nothing of one
	# whose base value is 0.
	return not (type in ["SynthLevelModSource", "SynthMacroModSource"] and entry.name == "amplitude"
			and entry.parameter.base_value <= 0.0)


# The parameters a source of this class can be added to.
static func targets(config: SynthConfiguration, type: String) -> Array[Dictionary]:
	return parameters(config).filter(func(entry: Dictionary) -> bool:
			return entry.parameter.source == null and not entry.options and accepts(entry, type) \
			and not entry.name in NOT_TARGETS and not entry.name in RackModel.WHOLE)


# The layers of a layered sound and the pieces of a kit, which are sounds of their own:
# {label, configuration}.
static func children(config: SynthConfiguration) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for pair: Array in [["layers", "Layer"], ["pieces", "Piece"]]:
		var list: Variant = config.get(pair[0])
		if list is Array:
			for i in (list as Array).size():
				var part: Resource = list[i]
				var child: SynthConfiguration = null if part == null else part.get("configuration")
				if child != null:
					out.append({"label": "%s %d" % [pair[1], i + 1], "configuration": child})
	return out


static func macro_names(config: SynthConfiguration) -> PackedStringArray:
	var out := PackedStringArray()
	for macro: Variant in config.get_macros():
		if macro != null and str(macro.name) != "":
			out.append(str(macro.name))
	return out


# How many parameters of the sound use each source object.
static func uses(entries: Array[Dictionary]) -> Dictionary:
	var out := {}
	for entry: Dictionary in entries:
		var source: ModulationSource = entry.parameter.source
		if source != null:
			out[source] = out.get(source, 0) + 1
	return out


# The file a resource is saved in by itself, or "" when it is a part of another.
static func file_of(resource: Resource) -> String:
	if resource == null or "::" in resource.resource_path:
		return ""
	return resource.resource_path


# The file a resource is saved in when that is not the sound's own, or "". A part of
# another file ("b.tres::LowPassFilter_x") names that file.
static func outside(config: SynthConfiguration, resource: Resource) -> String:
	if resource == null or resource == config:
		return ""
	var file := resource.resource_path.get_slice("::", 0)
	return "" if file == config.resource_path.get_slice("::", 0) else file


# The files other than the sound's own that a change of this routing would write to.
static func external_files(config: SynthConfiguration, entry: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for resource: Resource in [entry.parameter, entry.owner, entry.chain]:
		var path := outside(config, resource)
		if path != "" and not path in out:
			out.append(path)
	return out


# As the editor's inspector decides it: a part of an imported file, or of a scene that
# is not the one being edited.
static func is_read_only(resource: Resource, edited_scene: String) -> bool:
	var path := resource.resource_path
	if path == "":
		return false
	var file := path.get_slice("::", 0)
	if FileAccess.file_exists(file + ".import"):
		return true
	return "::" in path and file.get_extension() in ["tscn", "scn"] and file != edited_scene


# A new source with settings that are heard.
static func create(type: String, entry: Dictionary, config: SynthConfiguration) -> ModulationSource:
	if not ClassDB.can_instantiate(type):
		return null
	var source := ClassDB.instantiate(type) as ModulationSource
	match type:
		"ADSR":
			var loudness: bool = entry.name == "amplitude"
			source.set("attack", 0.01)
			source.set("decay", 0.25)
			source.set("sustain_level", 0.7 if loudness else 0.2)
			source.set("release", 0.25)
		"LFO":
			source.set("rate", 5.0)
			source.set("amplitude", 1.0)
		"NoteDurationModSource":
			# Equal times: one ramp from 0 to 1. A struck sound is over before a second is.
			var ramp := 0.2 if _is_hit_loudness(entry) else 1.0
			source.set("max_time", ramp)
			source.set("attack_time", ramp)
		"SynthCurveModSource":
			var curve := Curve.new()
			curve.add_point(Vector2(0.0, 1.0))
			curve.add_point(Vector2(1.0, 0.0))
			source.set("curve", curve)
			source.set("duration", 0.5)
			source.set("loop", entry.master)
		"SynthStepModSource":
			source.set("steps", PackedFloat32Array([1.0, 0.25, 0.75, 0.0]))
			source.set("rate", 8.0)
			source.set("loop", true)
		"SynthRandomModSource":
			source.set("rate", 6.0)
			# Around the base value; on the loudness only downwards from it.
			source.set("min_value", 0.0 if entry.name == "amplitude" else -1.0)
			source.set("max_value", 1.0)
		"SynthLevelModSource":
			source.set("sensitivity", 4.0)
		"SynthMacroModSource":
			var names := macro_names(config)
			if not names.is_empty():
				source.set("macro", names[0])
	return source


# The loudness of a sound that is struck and dies away by itself.
static func _is_hit_loudness(entry: Dictionary) -> bool:
	return entry.name == "amplitude" and (entry.owner is SynthDrumConfiguration
			or entry.owner is ResonatorSynthConfiguration)


# {mod_type, mod_amount, invert_mod} for a new source on the parameter: enough to be
# heard, and no more. A source that goes both ways stays inside the limits, around the
# base value; where that sits at a limit, the invert switch turns it to one side.
static func defaults(entry: Dictionary, source: ModulationSource, invert: bool = false) -> Dictionary:
	var parameter: ModulatedParameter = entry.parameter
	var type := source.get_class()
	var base := parameter.base_value
	var low := parameter.mod_min
	var high := parameter.mod_max
	var name: String = entry.name
	var range := InspectorMath.source_range(source)
	# What the engine counts with: the source, or 1 - source.
	var values := Vector2(1.0 - range.y, 1.0 - range.x) if invert else range
	var both_ways := values.x < 0.0 and values.y > 0.0
	if name == "amplitude" and not both_ways:
		if base > 0.0 and _takes_from(entry, type):
			return _settings(InspectorMath.ADDITIVE, -0.5 * base / maxf(values.y, 1.0), invert)
		# A loudness that the source shapes, from silence up to where it was.
		# No more than the parameter's limit, which a preset may set low.
		return _settings(InspectorMath.ABSOLUTE, minf(base if base > 0.0 else 1.0, high), invert)

	var wide := low > 0.0 and high / low >= RackModel.LOG_RATIO
	var amount := (high - low) * 0.25
	if name in SEMITONES:
		amount = {"LFO": 0.4, "SynthRandomModSource": 0.5, "SynthStepModSource": 7.0}.get(type, 3.0)
	elif wide:
		# Two octaves up, or to 0.4 and 1.6 times the base around it.
		amount = maxf(base, low) * (0.6 if both_ways else 3.0)
	var up := maxf(high - base, 0.0)
	var down := maxf(base - low, 0.0)
	if both_ways:
		var room := minf(up / values.y, down / -values.x) * 0.9
		if room >= amount * 0.25:
			return _settings(InspectorMath.ADDITIVE, minf(amount, room), invert)
		# At a limit: all of the swing goes to the side that has room.
		invert = not invert
		values = Vector2(1.0 - values.y, 1.0 - values.x)
		var reach := maxf(values.y, 0.001)
		if up >= down:
			return _settings(InspectorMath.ADDITIVE, minf(amount, up * 0.9) / reach, invert)
		return _settings(InspectorMath.ADDITIVE, -minf(amount, down * 0.9) / reach, invert)

	var fall := name in LOUDER and down >= up * 0.25 and down > 0.0
	if fall:
		amount = -minf(amount, down)
	elif up < amount * 0.5 and down > up:
		amount = -minf(amount, down * 0.75)
	else:
		amount = minf(amount, up) if up > 0.0 else amount
		if name in LOUDER:
			amount *= 0.5
	return _settings(InspectorMath.ADDITIVE, amount / maxf(values.y, 1.0), invert)


# Whether a new source of this class takes from the amplitude instead of shaping it.
static func _takes_from(entry: Dictionary, type: String) -> bool:
	return type in DUCKS or type == "NoteDurationModSource" and _is_hit_loudness(entry)


# Whether the amplitude, with the type and amount it has, could stay silent under this
# source: one that may be 0 for long, or one that spends half its swing below 0.
static func _holds_silent(entry: Dictionary, source: ModulationSource) -> bool:
	var parameter: ModulatedParameter = entry.parameter
	if entry.name != "amplitude" or parameter.base_value <= 0.0:
		return false
	var range := InspectorMath.source_range(source)
	var span := InspectorMath.modulation_span(parameter.base_value, parameter.mod_amount, parameter.mod_type,
			parameter.invert_mod, range, parameter.mod_min, parameter.mod_max)
	return span.x <= parameter.base_value * 0.1 \
			and (_takes_from(entry, source.get_class()) or range.x < 0.0 and range.y > 0.0)


static func _settings(type: int, amount: float, invert: bool) -> Dictionary:
	return {"mod_type": type, "mod_amount": amount, "invert_mod": invert}


# What gives a parameter a new source, as the changes of one undo step:
# [object, property, value, previous].
static func added(entry: Dictionary, source: ModulationSource, invert: bool = false) -> Array:
	var settings := defaults(entry, source, invert)
	settings.source = source
	return _changes(entry.parameter, settings)


# An independent copy of a source on another parameter. One that has a source keeps its
# amount and type, and only the source is exchanged: unless that could silence the sound,
# when it gets the settings of an added one.
static func copied(from: ModulatedParameter, entry: Dictionary) -> Array:
	var source := from.source.duplicate(true) as ModulationSource
	# A curve saved by itself would otherwise be the same one in the copy.
	if source is SynthCurveModSource and source.get("curve") != null:
		source.set("curve", (source.get("curve") as Curve).duplicate(true))
	if entry.parameter.source != null and not _holds_silent(entry, source):
		return _changes(entry.parameter, {"source": source})
	return added(entry, source, from.invert_mod)


static func removed(parameter: ModulatedParameter) -> Array:
	return _changes(parameter, {"source": null})


static func _changes(object: Object, values: Dictionary) -> Array:
	var out: Array = []
	for property: String in values:
		out.append([object, property, values[property], object.get(property)])
	return out


# The amount slider: {bounds, step, log}.
static func amount_control(parameter: ModulatedParameter, name: String = "") -> Dictionary:
	var limits := InspectorMath.amount_range(parameter.mod_type, parameter.mod_min, parameter.mod_max)
	var step := RackModel.step_for(limits)
	var bounds := InspectorMath.fit_bounds(limits, parameter.mod_amount, step)
	var wide := parameter.mod_min > 0.0 and parameter.mod_max / parameter.mod_min >= RackModel.LOG_RATIO
	# Semitones too: a vibrato is a small part of their range.
	return {"bounds": bounds, "step": step,
			"log": (wide or name in SEMITONES) and parameter.mod_type != InspectorMath.MULTIPLICATIVE}


# Slider positions, 0 to 1. A logarithmic amount slider is fine around 0 on both sides.
static func to_position(value: float, control: Dictionary) -> float:
	var bounds: Vector2 = control.bounds
	if not control.log:
		return RackModel.to_position(value, bounds, false)
	var limit := bounds.y if value >= 0.0 else -bounds.x
	if limit <= 0.0:
		return 0.5
	return clampf(0.5 + 0.5 * signf(value) * log(1.0 + absf(value)) / log(1.0 + limit), 0.0, 1.0)


static func from_position(position: float, control: Dictionary) -> float:
	var bounds: Vector2 = control.bounds
	if not control.log:
		return RackModel.from_position(position, bounds, false, control.step)
	var side := position * 2.0 - 1.0
	var limit := bounds.y if side >= 0.0 else -bounds.x
	var value := signf(side) * (pow(1.0 + maxf(limit, 0.0), absf(side)) - 1.0)
	return clampf(snappedf(value, control.step), bounds.x, bounds.y)


# Lowest and highest value the source moves the parameter to.
static func span(parameter: ModulatedParameter) -> Vector2:
	if parameter.source == null:
		var held := clampf(parameter.base_value, parameter.mod_min, parameter.mod_max)
		return Vector2(held, held)
	return InspectorMath.modulation_span(parameter.base_value, parameter.mod_amount, parameter.mod_type,
			parameter.invert_mod, InspectorMath.source_range(parameter.source), parameter.mod_min,
			parameter.mod_max)
