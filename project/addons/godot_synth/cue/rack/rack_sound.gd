@tool
extends RefCounted
## What the Instruments dock asks about a sound: its configuration, the problems of an entry, the
## parameters a control can move, good ranges, and the trim for the common loudness. No UI.

const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")

## The levels of the built-in instruments (tests/test_preset_levels.gd): a held note in LUFS, a
## hit by its sample peak in dBFS.
const HELD_LUFS := -19.0
const HIT_PEAK_DBFS := -10.0
## The settings of a virtual analog sound that have no parameter until one is set: {name: range}.
const OPTIONAL_TARGETS: Dictionary[String, Vector2] = {
		"unison_detune": Vector2(0.0, 100.0), "unison_spread": Vector2(0.0, 1.0),
		"osc_b_pitch": Vector2(-48.0, 48.0), "osc_b_mix": Vector2(0.0, 1.0),
		"osc_b_ring": Vector2(0.0, 1.0), "osc_b_fm": Vector2(0.0, 12.0)}
const RATE := 44100
const HITS := 25
## Targets that a configuration's parameter list may not name. Only those the sound has are offered.
const EXTRA_TARGETS: Array[String] = ["amplitude.source.attack", "amplitude.source.decay",
		"amplitude.source.ring", "amplitude.source.sustain", "amplitude.source.release",
		"decay.note", "release.note", "pan"]


static func catalog_of(name: String, entry: Dictionary) -> CueCatalog:
	return CueCatalog.from_dict({"version": 1, "instruments": {name: entry}})


## A new configuration of the entry's sound without its trim, or null ([param r_error] says why).
static func configuration(entry: Dictionary, r_error: Array[String] = []) -> SynthConfiguration:
	var bare: Dictionary = {}
	for key: String in ["preset", "config", "silent"]:
		if entry.has(key):
			bare[key] = entry[key]
	var catalog := catalog_of("x", bare)
	if not catalog.errors.is_empty():
		r_error.append(catalog.errors[0].trim_prefix("x: "))
		return null
	if catalog.is_silent("x"):
		return null
	var path := catalog.config_path("x")
	if not path.is_empty() and not ResourceLoader.exists(path):
		r_error.append("patch '%s' does not exist" % path)
		return null
	var cfg := catalog.create_configuration("x")
	if cfg == null:
		r_error.append(catalog.last_error.trim_prefix("x: "))
	return cfg


## What the catalog reports for this entry, in its own words.
static func problems(name: String, entry: Dictionary) -> PackedStringArray:
	var catalog := catalog_of(name, entry)
	var out := PackedStringArray(catalog.errors + catalog.warnings)
	if not catalog.has_instrument(name) or catalog.is_silent(name):
		return out
	var path := catalog.config_path(name)
	if not path.is_empty() and not ResourceLoader.exists(path):
		out.append("%s: patch '%s' does not exist" % [name, path])
		return out
	if catalog.create_configuration(name) == null:
		out.append(catalog.last_error)
		return out
	for warning: Dictionary in catalog.load_warnings(PackedStringArray([name])):
		if not warning["message"] in out:
			out.append(warning["message"])
	return out


## The parameter a target names in the configuration's own chains, or null.
static func parameter_of(cfg: SynthConfiguration, target: String) -> ModulatedParameter:
	for info: Dictionary in _parameters(cfg):
		if info["target"] == target:
			return info["parameter"]
	return null


## The targets of the sound to offer for a control, confirmed with the check the catalog makes:
## [{target, label, class, key, min, max}]. [param used] are targets the entry names already: those
## the sound has are listed too, such as "fx0.cutoff.amount" or "decay.note".
static func targets(cfg: SynthConfiguration, used: Array = []) -> Array[Dictionary]:
	var found := _parameters(cfg)
	var player := AudioSynthPlayer.new()
	player.configuration = cfg
	for macro: String in player.get_macro_names():
		found.append({"target": "macro." + macro, "label": "Macro %s (macro.%s)" % [macro, macro],
				"class": "", "key": macro, "min": 0.0, "max": 1.0})
	for extra: String in EXTRA_TARGETS:
		found.append({"target": extra, "label": extra, "class": "",
					"key": extra.get_slice(".", extra.get_slice_count(".") - 1), "min": 0.0,
					"max": 1.0 if extra in ["pan", "amplitude.source.sustain"] else 5.0})
	# A unison sound, or one with oscillator B, has these also before they are set.
	var va := cfg as VASynthConfiguration
	if va != null:
		for name: String in OPTIONAL_TARGETS:
			var wanted := va.osc_b if name.begins_with("osc_b") else va.unison > 1
			if wanted and not found.any(func(info: Dictionary) -> bool: return info["target"] == name):
				var limits: Vector2 = OPTIONAL_TARGETS[name]
				found.append({"target": name, "label": "%s (%s)" % [name.capitalize(), name], "class": "",
						"key": name, "min": limits.x, "max": limits.y})
	var listed := found.map(func(info: Dictionary) -> String: return info["target"])
	for target: Variant in used:
		if target is String and not target in listed:
			listed.append(target)
			found.append({"target": target, "label": target, "class": "",
					"key": target.get_slice(".", target.get_slice_count(".") - 1),
					"min": 0.0, "max": 1.0 if target.ends_with(".amount") else 5.0})
	var out: Array[Dictionary] = []
	for info: Dictionary in found:
		if player.has_parameter(info["target"]):
			out.append(info)
	player.free()
	return out


## The number the sound has at [param target] now, or null where none can be read.
static func value_of(cfg: SynthConfiguration, target: String) -> Variant:
	if cfg == null:
		return null
	if target == "pan":
		return 0.5
	if target in OPTIONAL_TARGETS:
		return cfg.get(target)
	if target.begins_with("macro."):
		var macro := macro_of(cfg, target.trim_prefix("macro."))
		return macro.default_value if macro != null else 0.0
	var at := target.find(".source.")
	var parameter := parameter_of(cfg, target.left(at) if at > 0 else target.trim_suffix(".amount").trim_suffix(".note"))
	if parameter == null:
		return null
	if at > 0:
		var field := target.substr(at + 8)
		var names := {"sustain": "sustain_level", "ring": "decay"}
		return parameter.source.get(names.get(field, field)) if parameter.source != null else null
	return parameter.mod_amount if target.ends_with(".amount") else parameter.base_value


## The configuration's declaration of a macro, or null.
static func macro_of(cfg: SynthConfiguration, macro_name: String) -> SynthMacro:
	for macro: SynthMacro in cfg.macros:
		if macro != null and macro.name == macro_name:
			return macro
	return null


static func _parameters(cfg: SynthConfiguration) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if cfg == null:
		return out
	var own: Dictionary = cfg.get("parameters")
	for key: Variant in own:
		var parameter := own[key] as ModulatedParameter
		if parameter != null:
			out.append(_info(cfg, str(key), str(key), str(key).capitalize(), "", parameter))
	for chain_name: String in ["effect_chain", "master_effect_chain"]:
		var chain := cfg.get(chain_name) as EffectChain
		if chain == null:
			continue
		var prefix := "" if chain_name == "effect_chain" else "master."
		var index := 0
		for effect: SynthAudioEffect in chain.get_effects():
			if effect == null:
				continue
			var effect_name := effect.get_class().capitalize().trim_suffix(" Filter")
			var parameters: Dictionary = effect.get_parameters()
			for key: Variant in parameters:
				var parameter := parameters[key] as ModulatedParameter
				if parameter == null:
					continue
				var target := "%sfx%d.%s" % [prefix, index, key]
				var label := "%s %s" % [effect_name, str(key).replace("_", " ")]
				if not prefix.is_empty():
					label = "Master " + label
				out.append(_info(effect, str(key), target, label, effect.get_class(), parameter))
			index += 1
	return out


static func _info(owner: Object, key: String, target: String, label: String, type: String,
		parameter: ModulatedParameter) -> Dictionary:
	var low := parameter.mod_min
	var high := parameter.mod_max
	# The inspector's range of the number is better than the modulation's, where there is one.
	for property: Dictionary in owner.get_property_list():
		if (property["name"] == key + "_base_value" or property["name"] == key) \
				and property["hint"] == PROPERTY_HINT_RANGE:
			var parts: PackedStringArray = str(property["hint_string"]).split(",")
			low = parts[0].to_float()
			high = parts[1].to_float()
			break
	if not low < high:
		low = 0.0
		high = 1.0
	return {"target": target, "label": "%s (%s)" % [label, target], "class": type, "key": key,
			"min": low, "max": high, "parameter": parameter}


## The catalog spec of a control that moves [param target] (an element of [method targets]).
## A cue writes the parameter's own units, so that lpf(800) is 800 Hz, as with the built-ins.
static func default_control(control: String, target: Dictionary) -> Dictionary:
	var low: float = target["min"]
	var high: float = target["max"]
	var spec := {"target": target["target"], "lo": _round(low), "hi": _round(high), "curve": "linear",
			"out_lo": _round(low), "out_hi": _round(high)}
	if control == "detune" and target["key"] == "pitch":
		# Cents in the cue, semitones in the sound. A control sets the pitch, so the range lies
		# around the patch's own: detune(0) leaves it as it is.
		var parameter: ModulatedParameter = target.get("parameter")
		var own: float = parameter.base_value if parameter != null else 0.0
		spec.merge({"lo": -100, "hi": 100, "out_lo": _round(own - 1.0), "out_hi": _round(own + 1.0)}, true)
	return spec


static func _round(value: float) -> Variant:
	return int(value) if value == roundf(value) else snappedf(value, 0.001)


## The usual controls the sound has, as the built-in instruments map them: {control: spec}.
static func suggest(cfg: SynthConfiguration) -> Dictionary:
	var out: Dictionary = {}
	var found := targets(cfg)
	# A low-pass before the other filters that darken a sound.
	for classes: Array in [["LowPassFilter"], ["MoogFilter", "MS20Filter", "SteinerParkerFilter"]]:
		for info: Dictionary in found:
			if not out.has("lpf") and info["class"] in classes and info["key"] == "cutoff" \
					and not str(info["target"]).begins_with("master."):
				out["lpf"] = default_control("lpf", info)
				var resonance := str(info["target"]).get_basename() + ".resonance"
				for other: Dictionary in found:
					if other["target"] == resonance:
						out["lpq"] = default_control("lpq", other)
	for info: Dictionary in found:
		if not out.has("hpf") and info["class"] == "HighPassFilter" and info["key"] == "cutoff":
			out["hpf"] = default_control("hpf", info)
	for info: Dictionary in found:
		if info["target"] == "pitch":
			out["detune"] = default_control("detune", info)
	return out


## The trim_db that brings the sound to the common level. [param cfg] carries no trim.
## [param mode] is "held", "hit" or "auto". Returns {trim, level, target, kind, note}, or
## {error}. A trim only turns down: a quieter sound keeps 0 and [code]note[/code] says so.
static func measure(cfg: SynthConfiguration, midi_note: int, mode: String = "auto") -> Dictionary:
	if cfg == null:
		return {"error": "no sound to measure"}
	var held := PackedVector2Array()
	var kind := mode
	if kind == "auto":
		var amplitude: ModulatedParameter = cfg.get_parameter("amplitude")
		if amplitude != null and amplitude.source is ADSR and (amplitude.source as ADSR).sustain_level <= 0.0:
			kind = "hit"
		else:
			held = SynthOfflineRenderer.render_note_stereo(cfg, midi_note, 1.0, 5.0, 3.0)
			# A sound that has died away while its note was still held is a hit.
			kind = "hit" if _rms(held, 2.5, 3.0) < _loudest_rms(held) * 0.03 else "held"
	var level: float
	var target := HELD_LUFS
	if kind == "held":
		if held.is_empty():
			held = SynthOfflineRenderer.render_note_stereo(cfg, midi_note, 1.0, 5.0, 3.0)
		level = Analysis.analyze(held, RATE, []).total.lufs
	else:
		target = HIT_PEAK_DBFS
		# Noise makes each hit differ: the median of several.
		var peaks: Array[float] = []
		for i in HITS:
			var peak := 0.0
			for frame: Vector2 in SynthOfflineRenderer.render_note_stereo(cfg, midi_note, 1.0, 0.4, 0.125):
				peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
			peaks.append(linear_to_db(maxf(peak, 1.0e-9)))
		peaks.sort()
		level = peaks[HITS / 2]
	if not is_finite(level) or level < -70.0:
		return {"error": "the note is silent"}
	var trim := snappedf(clampf(target - level, -CueCatalog.MAX_TRIM_DB, 0.0), 0.1)
	var note := ""
	if level < target - 0.5:
		note = "%.1f dB under the common level: a trim cannot turn up, raise the patch's level" % (target - level)
	elif level - target > CueCatalog.MAX_TRIM_DB:
		note = "more than %d dB over the common level: lower the patch's level" % int(CueCatalog.MAX_TRIM_DB)
	return {"trim": trim, "level": level, "target": target, "kind": kind, "note": note}


static func _rms(frames: PackedVector2Array, from: float, to: float) -> float:
	var sum := 0.0
	var first := mini(int(from * RATE), frames.size())
	var last := mini(int(to * RATE), frames.size())
	for i in range(first, last):
		sum += frames[i].length_squared()
	return sqrt(sum / maxi(last - first, 1))


static func _loudest_rms(frames: PackedVector2Array) -> float:
	var loudest := 0.0
	for i in int(frames.size() / float(RATE) / 0.05):
		loudest = maxf(loudest, _rms(frames, i * 0.05, (i + 1) * 0.05))
	return loudest


## The .cue files under [param root] that name the instrument, in a pattern or a bind.
static func cue_files_using(name: String, root: String = "res://") -> PackedStringArray:
	var out := PackedStringArray()
	var word := RegEx.create_from_string("\\b%s\\b" % name)
	var bound := RegEx.create_from_string("\\bbind\\s+%s\\." % name)
	var folders: Array[String] = [root]
	while not folders.is_empty():
		var folder: String = folders.pop_back()
		for sub: String in DirAccess.get_directories_at(folder):
			if not sub.begins_with("."):
				folders.append(folder.path_join(sub))
		for file: String in DirAccess.get_files_at(folder):
			if file.get_extension().to_lower() != "cue":
				continue
			var source := FileAccess.get_file_as_string(folder.path_join(file))
			var parsed := CueParser.parse(source)
			var found := false
			if parsed["ast"] == null:
				found = word.search(source) != null
			else:
				var groups := CueScan.instruments(parsed["ast"])
				for group: String in groups:
					found = found or name in (groups[group] as PackedStringArray)
				found = found or bound.search(source) != null
			if found:
				out.append(folder.path_join(file))
	out.sort()
	return out
