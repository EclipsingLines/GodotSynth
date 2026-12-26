class_name CueCatalog
extends RefCounted
## The instrument catalog of the cue language: the built-in instruments of
## catalog/instruments.json, and over them the project's own catalog ([method load_project]).
##
## An instrument is either a "preset" (a built-in VASynthPreset class), a "config" (a saved
## SynthConfiguration resource) or "silent": no sound at all, a marker for the game that
## [signal CuePlayer.note_played] reports.

const DEFAULT_PATH := "res://addons/godot_synth/cue/catalog/instruments.json"
## Project setting with the path of the project's own catalog. Empty: only the default one.
const PROJECT_SETTING := "godot_synth/cue/project_catalog"
## Starts the comment line in which a baked cue ([CueBake]) carries its own instruments.
const EMBEDDED_PREFIX := "//@baked "
## Names a cue can write, both in s("...") and in bind name.control.
const NAME_PATTERN := "^[a-zA-Z][a-zA-Z0-9_]*$"
## Largest cut an instrument's optional "trim_db" can ask for (SynthConfiguration.headroom_db range).
const MAX_TRIM_DB := 24.0
## Scheduler-level controls: every instrument accepts them, they are never mapped to a target.
const BASE_CONTROLS: Array[String] = ["gain", "velocity", "legato"]
## Every instrument that makes a sound has this control, whether its entry names it or not.
const PAN_SPEC := {"target": "pan", "lo": 0.0, "hi": 1.0, "curve": "linear", "out_lo": 0.0, "out_hi": 1.0}
## Keys of an instrument's entry. Others are reported and ignored.
const ENTRY_KEYS: Array[String] = ["preset", "config", "role", "tags", "description", "polyphony",
		"default_note", "trim_db", "controls", "silent", "slice_sec"]

## Problems found by from_dict (empty when the catalog is well formed).
var errors: Array[String] = []
## What from_dict ignored or cannot be used as written, in entries that still work: unknown keys and
## control names. Unlike [member errors], these do not stop a cue from loading.
var warnings: Array[String] = []
## Why the last [method create_configuration] returned null, or "".
var last_error: String = ""
var _inst: Dictionary = {}       # name -> normalised entry (below)
var _completed: Dictionary = {}  # names of saved patches whose envelope controls have been added
var _dead: Dictionary = {}       # name -> {control: message}: targets the sound does not have

static var _reported: String = ""   # the project catalog problems already warned about

## The built-in instruments only.
static func load_default() -> CueCatalog:
	return load_file(DEFAULT_PATH)

## The default catalog with the project's own catalog merged over it: new names are added, and a
## name that exists is replaced as a whole. With the project setting empty, the same as
## [method load_default]. What is wrong with the project catalog is warned about once and left out;
## [member errors] and [member warnings] hold only problems of the default catalog.
static func load_project() -> CueCatalog:
	var cat := load_default()
	var path := project_catalog_path()
	if path.is_empty():
		_reported = ""
		return cat
	var own := load_file(path)
	for name: String in own._inst:
		cat._inst[name] = own._inst[name]
		cat._completed.erase(name)
	var report := "\n".join(PackedStringArray(own.errors + own.warnings))
	if not report.is_empty() and report != _reported:
		push_warning("CueCatalog: problems in the project catalog %s:\n%s" % [path, report])
	_reported = report
	return cat

## The file the project setting names, as a path ("uid://" is resolved), or "".
static func project_catalog_path() -> String:
	var path := str(ProjectSettings.get_setting(PROJECT_SETTING, "")).strip_edges()
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		if ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return path

## Lists the setting in the project settings, with a file picker. Called by the editor plugin.
static func register_project_setting() -> void:
	if not ProjectSettings.has_setting(PROJECT_SETTING):
		ProjectSettings.set_setting(PROJECT_SETTING, "")
	ProjectSettings.set_initial_value(PROJECT_SETTING, "")
	ProjectSettings.set_as_basic(PROJECT_SETTING, true)
	ProjectSettings.add_property_info({"name": PROJECT_SETTING, "type": TYPE_STRING,
			"hint": PROPERTY_HINT_FILE, "hint_string": "*.json"})

## This catalog with the instruments that a baked cue carries in its text, on a line that starts
## with [constant EMBEDDED_PREFIX]; a name that exists is replaced. For any other cue, and where it
## has them already, it is this catalog itself; this one is never changed, so what one cue carries
## is not there for the next. Their sounds must be under res://: a cue from elsewhere cannot name
## files of the user's. [method CuePlayer.load_cue] and the renderer call it, so a baked cue needs
## no catalog of its own.
func with_source(source: String) -> CueCatalog:
	var own := embedded_in(source)
	if own == null:
		return self
	if not own.errors.is_empty():
		push_warning("CueCatalog: problems in the instruments of a baked cue:\n" + "\n".join(PackedStringArray(own.errors)))
	if own._inst.keys().all(_has_as.bind(own)):
		return self
	var merged := CueCatalog.new()
	merged.errors = errors.duplicate()
	merged.warnings = warnings.duplicate()
	merged._inst = _inst.duplicate()
	merged._completed = _completed.duplicate()
	for name: String in own._inst:
		merged._inst[name] = own._inst[name]
		merged._completed.erase(name)
	return merged

# Whether the instrument is here as [param other] has it. The same paths after a new bake hold other
# sounds, so what the entry says of them counts too.
func _has_as(name: String, other: CueCatalog) -> bool:
	return _inst.has(name) and config_path(name) == other.config_path(name) and polyphony(name) == other.polyphony(name) \
			and slice_seconds(name) == other.slice_seconds(name) \
			and (_inst[name]["controls"] as Dictionary).get("vowel") == (other._inst[name]["controls"] as Dictionary).get("vowel")

## The longest a note of this instrument lasts, in seconds, at a legato of 1: that of a slice of a
## baked cue. 0 for any other instrument, whose notes are as long as the cue says.
func slice_seconds(name: String) -> float:
	return float((_inst.get(name, {}) as Dictionary).get("slice_sec", 0.0))

## The instruments written into a cue's text as a catalog of their own, or null without any.
static func embedded_in(source: String) -> CueCatalog:
	var from := 0 if source.begins_with(EMBEDDED_PREFIX) else source.find("\n" + EMBEDDED_PREFIX)
	if from < 0:
		return null
	from = source.find(EMBEDDED_PREFIX, from) + EMBEDDED_PREFIX.length()
	var to := source.find("\n", from)
	var json := JSON.new()
	if json.parse(source.substr(from, -1 if to < 0 else to - from)) != OK or not json.data is Dictionary:
		var broken := CueCatalog.new()
		broken.errors.append("the %sline is not a JSON object" % EMBEDDED_PREFIX)
		return broken
	return from_dict(json.data)

static func load_file(path: String) -> CueCatalog:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		var cat := CueCatalog.new()
		cat.errors.append(path + ": file missing or empty")
		return cat
	var json := JSON.new()
	if json.parse(text) != OK:
		var cat := CueCatalog.new()
		cat.errors.append("%s: not valid JSON (line %d: %s)" % [path, json.get_error_line() + 1, json.get_error_message()])
		return cat
	if not json.data is Dictionary:
		var cat := CueCatalog.new()
		cat.errors.append(path + ": not a JSON object")
		return cat
	return from_dict(json.data)

static func from_dict(d: Dictionary) -> CueCatalog:
	var cat := CueCatalog.new()
	var version: Variant = d.get("version")
	if not cat._is_number(version) or int(version) != 1:
		cat.errors.append("version must be 1")
		return cat
	var raw_instruments: Variant = d.get("instruments")
	if not raw_instruments is Dictionary:
		cat.errors.append("instruments missing")
		return cat

	var instruments: Dictionary = raw_instruments
	var name_rule := RegEx.create_from_string(NAME_PATTERN)
	for name: String in instruments:
		if name_rule.search(name) == null:
			cat.errors.append("instrument name '%s' cannot be written in a cue: use a letter, then letters, digits or _" % name)
			continue
		var raw: Variant = instruments[name]
		if not raw is Dictionary:
			cat.errors.append(name + ": the entry must be an object")
			continue
		var entry: Dictionary = raw
		for key: String in entry:
			if not key in ENTRY_KEYS:
				cat.warnings.append("%s: unknown key '%s'" % [name, key])
		var raw_silent: Variant = entry.get("silent", false)
		if not raw_silent is bool:
			cat.errors.append(name + ": silent must be true or false")
			continue
		var silent: bool = raw_silent
		if silent and (entry.has("preset") or entry.has("config") or entry.has("controls")):
			cat.errors.append(name + ": a silent instrument has no preset, config or controls")
			continue
		if not silent and entry.has("preset") == entry.has("config"):
			if entry.has("preset"):
				cat.errors.append(name + ": has both preset and config, use one of them")
			else:
				cat.errors.append(name + ": needs a preset (a built-in class), a config (a saved patch) or \"silent\": true")
			continue
		var source_key := "preset" if entry.has("preset") else "config"
		var raw_source: Variant = entry.get(source_key, "")
		if not silent and (not raw_source is String or String(raw_source).is_empty()):
			cat.errors.append("%s: %s must be a non-empty string" % [name, source_key])
			continue
		var source := "" if silent else String(raw_source)
		if not silent and source_key == "config" and not (source.begins_with("res://") or source.begins_with("uid://")):
			cat.errors.append(name + ": config must be a res:// or uid:// path")
			continue

		var controls: Dictionary = {}
		var raw_controls: Variant = entry.get("controls", {})
		if not raw_controls is Dictionary:
			cat.errors.append(name + ": controls must be an object")
		else:
			var control_dict: Dictionary = raw_controls
			for control: String in control_dict:
				if control in BASE_CONTROLS:
					cat.warnings.append("%s.%s: every instrument has '%s' itself, a catalog cannot map it" % [name, control, control])
					continue
				var normalised: Dictionary = cat._normalise_control(name, control, control_dict[control])
				if not normalised.is_empty():
					controls[control] = normalised
				# Kept: a bind can still name it. For a macro that is what it is for.
				if not control in CueLib.CONTROL_METHODS and not String(normalised.get("target", "")).begins_with("macro."):
					cat.warnings.append("%s.%s: the language has no '%s' control, so no pattern can set it" % [name, control, control])

		var raw_trim: Variant = entry.get("trim_db", 0.0)
		var trim := 0.0
		if cat._is_number(raw_trim) and float(raw_trim) <= 0.0 and float(raw_trim) >= -MAX_TRIM_DB:
			trim = float(raw_trim)
		else:
			cat.errors.append(name + ": trim_db must be a number from -24 to 0")

		var polyphony_raw: Variant = entry.get("polyphony", 4)
		var note_raw: Variant = entry.get("default_note", 60)
		if not cat._is_number(polyphony_raw):
			cat.errors.append(name + ": polyphony must be a number")
			polyphony_raw = 4
		if not cat._is_number(note_raw):
			cat.errors.append(name + ": default_note must be a number")
			note_raw = 60

		if not silent and not controls.has("pan"):
			controls["pan"] = PAN_SPEC.duplicate()

		cat._inst[name] = {
			"preset": source if source_key == "preset" else "",
			"config": source if source_key == "config" else "",
			"role": str(entry.get("role", "")),
			"tags": _string_array(entry.get("tags", [])),
			"description": str(entry.get("description", "")),
			"polyphony": clampi(int(polyphony_raw), 1, 32),
			"default_note": int(note_raw),
			"controls": controls,
			"trim_db": trim,
			"silent": silent,
		}
		var slice: Variant = entry.get("slice_sec", 0.0)
		if cat._is_number(slice) and float(slice) > 0.0:
			cat._inst[name]["slice_sec"] = float(slice)
	return cat

func has_instrument(name: String) -> bool:
	return _inst.has(name)

## True for an instrument that makes no sound: it has no configuration and no player.
func is_silent(name: String) -> bool:
	return _inst.has(name) and bool(_inst[name]["silent"])

func instrument_names() -> PackedStringArray:
	var names := PackedStringArray()
	for name: String in _inst:
		names.append(name)
	names.sort()
	return names

func role(name: String) -> String:
	if not _inst.has(name):
		return ""
	return String(_inst[name]["role"])

func tags(name: String) -> PackedStringArray:
	if not _inst.has(name):
		return PackedStringArray()
	return _inst[name]["tags"]

func description(name: String) -> String:
	if not _inst.has(name):
		return ""
	return String(_inst[name]["description"])

func polyphony(name: String) -> int:
	if not _inst.has(name):
		return 4
	return int(_inst[name]["polyphony"])

func default_note(name: String) -> int:
	if not _inst.has(name):
		return 60
	return int(_inst[name]["default_note"])

## The instrument's level trim in dB (0 or negative).
func trim_db(name: String) -> float:
	if not _inst.has(name):
		return 0.0
	return float(_inst[name]["trim_db"])

func control_names(name: String) -> PackedStringArray:
	var names := PackedStringArray()
	if not _inst.has(name):
		return names
	var controls := _controls(name)
	for control: String in controls:
		names.append(control)
	return names

func control_target(name: String, control: String) -> String:
	if not _inst.has(name):
		return ""
	var controls := _controls(name)
	if not controls.has(control):
		return ""
	return String(controls[control]["target"])

func control_range(name: String, control: String) -> Vector2:
	if not _inst.has(name):
		return Vector2(0.0, 1.0)
	var controls := _controls(name)
	if not controls.has(control):
		return Vector2(0.0, 1.0)
	var spec: Dictionary = controls[control]
	return Vector2(float(spec["lo"]), float(spec["hi"]))

func map_control_value(name: String, control: String, v: float) -> float:
	if not _inst.has(name):
		return v
	var controls := _controls(name)
	if not controls.has(control):
		return v
	var spec: Dictionary = controls[control]
	var lo := float(spec["lo"])
	var hi := float(spec["hi"])
	var x := clampf(v, lo, hi)
	var t: float
	if String(spec["curve"]) == "log" and lo > 0.0:
		t = log(x / lo) / log(hi / lo)
	else:
		t = (x - lo) / (hi - lo)
	var out_lo := float(spec["out_lo"])
	var out_hi := float(spec["out_hi"])
	return out_lo + t * (out_hi - out_lo)

func map_controls(name: String, hap_value: Dictionary) -> Dictionary:
	var mapped: Dictionary = {}
	if not _inst.has(name):
		return mapped
	var controls := _controls(name)
	for control: String in controls:
		if not hap_value.has(control) or is_dead_control(name, control):
			continue
		var v: Variant = hap_value[control]
		if not (v is int or v is float):
			continue
		mapped[String(controls[control]["target"])] = map_control_value(name, control, float(v))
	return mapped

func validator_catalog() -> Dictionary:
	var catalog: Dictionary = {}
	for name: String in _inst:
		var controls: Array = []
		for control: String in BASE_CONTROLS:
			controls.append(control)
		for control: String in control_names(name):
			controls.append(control)
		catalog[name] = {"controls": controls}
		if is_silent(name):
			catalog[name]["silent"] = true
	return catalog

func to_prompt_table() -> String:
	var catalog := validator_catalog()
	var lines := PackedStringArray()
	for name: String in instrument_names():
		var control_names_all: Array = catalog[name]["controls"]
		var controls_text := ", ".join(PackedStringArray(control_names_all))
		var tags_text := ", ".join(tags(name))
		lines.append(name + " | " + role(name) + " | " + tags_text + " | " + controls_text + " | " + description(name))
	return "\n".join(lines)

## The saved patch the instrument plays ("res://" or "uid://"), or "" for a built-in preset.
func config_path(name: String) -> String:
	if not _inst.has(name):
		return ""
	return String(_inst[name]["config"])

## The built-in preset class the instrument plays, or "" for a saved patch.
func preset_name(name: String) -> String:
	if not _inst.has(name):
		return ""
	return String(_inst[name]["preset"])

## A new configuration for one player of the instrument, or null (see [member last_error]).
## Changing it changes neither the saved patch nor another player's configuration.
func create_configuration(name: String) -> SynthConfiguration:
	last_error = ""
	if not _inst.has(name):
		return null
	if is_silent(name):
		last_error = name + ": a silent instrument has no sound"
		return null
	var cfg: SynthConfiguration = null
	if config_path(name).is_empty():
		cfg = _preset_configuration(name)
	else:
		cfg = _saved_configuration(name)
	if cfg == null:
		push_error("CueCatalog: " + last_error)
		return null
	# The one place "trim_db" is applied: as headroom on the player's output, after every
	# effect, so it changes the level and nothing else (live and offline alike). A saved patch
	# keeps its own headroom, and the setter holds the sum to the property's range.
	cfg.headroom_db = cfg.headroom_db - trim_db(name)
	if not config_path(name).is_empty():
		_add_patch_controls(name, cfg)
		if OS.is_debug_build():
			# For editing the patch while the game runs: the copy keeps the file's path, and its trim.
			cfg.set_meta(&"synth_live_trim_db", trim_db(name))
	_find_dead_controls(name, cfg)
	return cfg

## True if the sound of the last [method create_configuration] does not have the control's target.
## Patterns and binds leave such a control out. It stays listed, so a cue that names it still loads.
func is_dead_control(name: String, control: String) -> bool:
	return _dead.has(name) and (_dead[name] as Dictionary).has(control)

## The W_CATALOG diagnostics of loading a cue that plays [param instruments], once their
## configurations are created: [member warnings], then each control that does nothing.
func load_warnings(instruments: PackedStringArray) -> Array[Dictionary]:
	var messages: Array[String] = warnings.duplicate()
	var seen: Dictionary = {}
	for name: String in instruments:
		if _dead.has(name) and not seen.has(name):
			seen[name] = true
			messages.append_array((_dead[name] as Dictionary).values())
	var out: Array[Dictionary] = []
	for message: String in messages:
		out.append({"code": "W_CATALOG", "message": message, "line": 0, "col": 0, "severity": "warning"})
	return out

# The entry's controls. For a saved patch the envelope controls are added on first use, which
# loads the patch; a patch that cannot be loaded has none, and create_configuration() says why.
func _controls(name: String) -> Dictionary:
	var path := config_path(name)
	if not path.is_empty() and not _completed.has(name) and ResourceLoader.exists(path):
		_completed[name] = true
		var loaded: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
		if loaded is SynthConfiguration:
			_add_patch_controls(name, loaded as SynthConfiguration)
	return _inst[name]["controls"]

# What an envelope, a resonator, a formant or a sample sound offers, for the controls the entry does not
# map itself. The patch may have changed on disk, so earlier additions are made anew.
func _add_patch_controls(name: String, cfg: SynthConfiguration) -> void:
	_completed[name] = true
	var controls: Dictionary = _inst[name]["controls"]
	for control: String in controls.keys():
		if (controls[control] as Dictionary).has("added"):
			controls.erase(control)
	var found: Dictionary = {}
	var amplitude: ModulatedParameter = cfg.get_parameter("amplitude")
	if amplitude != null and amplitude.source is ADSR:
		var envelope: ADSR = amplitude.source
		var source := "amplitude.source."
		found["attack"] = [source + "attack", 0.001, 5.0]
		# Without a sustain the sound is a hit: its decay is heard in full, however short the note.
		found["decay"] = [source + ("ring" if envelope.sustain_level <= 0.0 else "decay"), 0.01, 5.0]
		found["sustain"] = [source + "sustain", 0.0, 1.0]
		found["release"] = [source + "release", 0.005, 4.0]
	if cfg is ResonatorSynthConfiguration:
		# How long the string or object rings, held and after its release.
		found["decay"] = ["decay.note", 0.01, 30.0]
		found["release"] = ["release.note", 0.005, 2.0]
	if cfg is SynthFormantConfiguration:
		found["vowel"] = ["vowel", 0.0, 4.0]
	if cfg is SynthSampleConfiguration:
		# In cents, as the built-in instruments have it.
		found["detune"] = ["pitch", -100.0, 100.0, -1.0, 1.0]
	# A voice that can slide: mono and legato, or one that always glides.
	if (cfg is VASynthConfiguration or cfg is SynthFormantConfiguration or cfg is SynthSampleConfiguration) and (cfg.voice_mode != SynthConfiguration.VOICE_POLY or cfg.glide_mode == SynthConfiguration.GLIDE_ALWAYS):
		found["glide"] = ["glide", 0.0, 2.0]
	for control: String in found:
		if not controls.has(control):
			var spec: Array = found[control]
			controls[control] = {"target": spec[0], "lo": spec[1], "hi": spec[2], "curve": "linear",
					"out_lo": spec[3] if spec.size() > 3 else spec[1],
					"out_hi": spec[4] if spec.size() > 4 else spec[2], "added": true}

# Asked anew for every configuration: the patch on disk may have changed since the last one.
func _find_dead_controls(name: String, cfg: SynthConfiguration) -> void:
	_dead.erase(name)
	if control_names(name).is_empty():
		return
	var source := config_path(name) if not config_path(name).is_empty() else String(_inst[name]["preset"])
	var dead: Dictionary = {}
	var player := AudioSynthPlayer.new()
	player.configuration = cfg
	for control: String in control_names(name):
		var target := control_target(name, control)
		if not player.has_parameter(target):
			dead[control] = "%s.%s does nothing: %s has no parameter '%s'" % [name, control, source, target]
	player.free()
	if not dead.is_empty():
		_dead[name] = dead

func _preset_configuration(name: String) -> SynthConfiguration:
	var preset_name: String = _inst[name]["preset"]
	last_error = _preset_problem(name)
	if not last_error.is_empty():
		return null
	var preset := ClassDB.instantiate(preset_name) as VASynthPreset
	if preset == null:
		last_error = name + ": preset class '" + preset_name + "' could not be instantiated"
		return null
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(preset)
	return cfg

# Loaded past the resource cache, sub-resources and external files included: the configuration
# shares no object with the game's own copy of the patch or with another player's.
func _saved_configuration(name: String) -> SynthConfiguration:
	var path := config_path(name)
	if not ResourceLoader.exists(path):
		last_error = "%s: patch '%s' does not exist" % [name, path]
		return null
	var loaded: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
	if loaded == null:
		last_error = "%s: patch '%s' could not be loaded" % [name, path]
		return null
	if not loaded is SynthConfiguration:
		last_error = "%s: '%s' is a %s, not a SynthConfiguration" % [name, path, loaded.get_class()]
		return null
	return loaded as SynthConfiguration

func _preset_problem(name: String) -> String:
	var preset_name: String = _inst[name]["preset"]
	if not ClassDB.class_exists(preset_name):
		return name + ": preset class '" + preset_name + "' not found"
	if not ClassDB.is_parent_class(preset_name, "VASynthPreset"):
		return name + ": preset class '" + preset_name + "' is not a VASynthPreset"
	return ""

## Loads every instrument and returns what is wrong: an unknown preset class, a patch that is
## missing, broken or not a SynthConfiguration, or a control whose target the sound does not have.
func validate_presets() -> Array[String]:
	var problems: Array[String] = []
	for name: String in _inst:
		if is_silent(name):
			continue
		var cfg: SynthConfiguration = null
		if config_path(name).is_empty():
			cfg = _preset_configuration(name)
		else:
			cfg = _saved_configuration(name)
		if cfg == null:
			problems.append(last_error)
			continue
		var player := AudioSynthPlayer.new()
		player.configuration = cfg
		for control: String in control_names(name):
			var target := control_target(name, control)
			if not player.has_parameter(target):
				problems.append("%s.%s: the sound has no parameter '%s'" % [name, control, target])
		player.free()
	last_error = ""
	return problems

func _normalise_control(name: String, control: String, raw: Variant) -> Dictionary:
	var label := name + "." + control
	if not raw is Dictionary:
		errors.append(label + ": control must be an object")
		return {}
	var spec: Dictionary = raw

	var raw_target: Variant = spec.get("target")
	if not raw_target is String or String(raw_target).is_empty():
		errors.append(label + ": target missing")
		return {}
	var target := String(raw_target)

	var raw_lo: Variant = spec.get("lo")
	var raw_hi: Variant = spec.get("hi")
	if not _is_number(raw_lo) or not _is_number(raw_hi):
		errors.append(label + ": lo and hi must be numbers")
		return {}
	var lo := float(raw_lo)
	var hi := float(raw_hi)
	if lo >= hi:
		errors.append(label + ": lo must be less than hi")
		return {}

	var curve := str(spec.get("curve", "linear"))
	if curve != "linear" and curve != "log":
		errors.append(label + ": curve must be 'linear' or 'log'")
		return {}

	var raw_out_lo: Variant = spec.get("out_lo", lo)
	var raw_out_hi: Variant = spec.get("out_hi", hi)
	if not _is_number(raw_out_lo) or not _is_number(raw_out_hi):
		errors.append(label + ": out_lo and out_hi must be numbers")
		return {}

	return {
		"target": target,
		"lo": lo,
		"hi": hi,
		"curve": curve,
		"out_lo": float(raw_out_lo),
		"out_hi": float(raw_out_hi),
	}

func _is_number(v: Variant) -> bool:
	return v is int or v is float

static func _string_array(v: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	if v is Array:
		for item: Variant in v:
			out.append(str(item))
	return out
