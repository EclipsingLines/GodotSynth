@tool
@icon("res://addons/godot_synth/icons/synth_utility.svg")
class_name SynthBake
extends Resource
## How a sound is written to WAV files, so that a game plays it as an ordinary sample.
##
## The sound stays the thing you edit: [method bake] writes the files, and writes them again
## after a change (see [method is_stale]). With more than one take there is also an
## [AudioStreamRandomizer] for each note. See "Bake to files" in the documentation.
## [br][br]
## Beside the files, [code]<output>.baked.cfg[/code] lists what was written. Only listed
## files are ever overwritten, and none is deleted.

const Files := preload("res://addons/godot_synth/bake/bake_files.gd")
const _Thumbnail := preload("res://addons/godot_synth/thumbnails/sound_thumbnail.gd")

enum Stereo {
	AUTO, ## Stereo only if the two sides differ.
	ON,
	OFF, ## The two sides are averaged.
}

## The longest note of a configuration, in seconds.
const MAX_LENGTH: float = 20.0
## The longest sound of a configuration, in seconds, tail included. A recipe ends at
## [constant SynthSfxRecipe.MAX_SECONDS].
const MAX_SECONDS: float = 30.0
const MAX_TAKES: int = 16
const RATES: Array[int] = [22050, 44100, 48000]
# A configuration has ended after this much silence: echoes may be far apart.
const _QUIET_SECONDS := 2.0
# The note length of the temporary recipe that rolls a configuration's variations. A recipe
# keeps a length within 0.005 to 5 s, so length offsets are drawn this much smaller.
const _ROLL_LENGTH := 2.5
const _ROLL_SCALE := 16.0
const _ADDON := "res://addons/godot_synth/"
const _NOTE_NAMES: Array[String] = ["c", "cs", "d", "ds", "e", "f", "fs", "g", "gs", "a", "as", "b"]
# Settings of a recipe that only the player reads.
const _PLAYER_ONLY: Array[String] = ["max_shots", "min_interval"]

## The sound: a [SynthConfiguration] or a [SynthSfxRecipe].
@export_custom(PROPERTY_HINT_RESOURCE_TYPE, "SynthConfiguration,SynthSfxRecipe") var source: Resource:
	set(value):
		source = value
		notify_property_list_changed()
		emit_changed()
## The MIDI notes to bake, one sound each. Empty means the note of the sound's
## [code]synth_note[/code] metadata, or middle C (60). Not used for a recipe.
@export var notes := PackedInt32Array():
	set(value):
		notes = value
		emit_changed()
## Note velocity. Not used for a recipe.
@export_range(0.01, 1.0, 0.01) var velocity: float = 0.8:
	set(value):
		velocity = value
		emit_changed()
## Seconds from note-on to note-off. The release and the effects ring out after it.
## Not used for a recipe.
@export_range(0.005, 20.0, 0.001, "suffix:s") var length: float = 1.0:
	set(value):
		length = value
		emit_changed()

@export_group("Takes")
## How many versions of each sound to write. They differ as far as the variations (or
## noise) make them differ.
@export_range(1, 16) var takes: int = 1:
	set(value):
		takes = value
		emit_changed()
## The seed of the first take; take 2 uses the next one, and so on. A recipe's take is
## [method SynthSfxRecipe.bake] with that seed.
@export var seed: int = 0:
	set(value):
		seed = value
		emit_changed()
## What differs from take to take. Not used for a recipe, which has its own.
@export var variations: Array[SynthSfxVariation] = []:
	set(value):
		variations = value
		emit_changed()

@export_group("Output")
## Samples per second: 22050, 44100 or 48000.
@export_enum("22050:22050", "44100:44100", "48000:48000") var sample_rate: int = 44100:
	set(value):
		sample_rate = value
		emit_changed()
@export var stereo: Stereo = Stereo.AUTO:
	set(value):
		stereo = value
		emit_changed()
## Scale the loudest sample of the whole bake to [member peak_db]. All takes and notes get
## the same gain, so their balance stays.
@export var normalize: bool = false:
	set(value):
		normalize = value
		emit_changed()
@export_range(-60.0, 0.0, 0.1, "suffix:dB") var peak_db: float = -1.0:
	set(value):
		peak_db = value
		emit_changed()
## Folder and base name of the files, such as [code]res://sounds/coin[/code]. A path
## without [code]res://[/code] starts at this resource's folder. Empty: beside this
## resource, so that [code]coin_bake.tres[/code] writes [code]coin_baked.wav[/code].
@export var output_path: String = "":
	set(value):
		output_path = value
		emit_changed()

## What the last bake did or why it failed, in words.
var last_message: String = ""
## The files the last bake wrote; empty if it failed.
var last_files := PackedStringArray()

# The file with the addon's version, which is part of the hash.
static var _version_file: String = _ADDON + "plugin.cfg"

# The bake in progress: base, hash, items, targets, frames, cut.
var _job: Dictionary = {}


func _validate_property(property: Dictionary) -> void:
	if source is SynthSfxRecipe and property.name in ["notes", "velocity", "length", "variations"]:
		property.usage &= ~PROPERTY_USAGE_EDITOR


## Writes the files. On an error [member last_message] says why, and the files of an
## earlier bake are as they were.
func bake() -> Error:
	var error := begin_bake()
	if error != OK:
		return error
	while bake_step():
		pass
	return finish_bake()


## The first part of [method bake] for a caller that wants frames between the renders:
## call this, then [method bake_step] while it returns [code]true[/code], then
## [method finish_bake].
func begin_bake() -> Error:
	_job = {}
	last_files = PackedStringArray()
	var problem := _input_problem()
	if not problem.is_empty():
		return _fail(ERR_INVALID_DATA, problem)
	var base := get_output_base()
	if base.is_empty():
		return _fail(ERR_INVALID_DATA, "Save this resource first, or set output_path to a folder and a file name.")
	if base.get_file().is_empty() or not base.get_file().is_valid_filename():
		return _fail(ERR_INVALID_DATA, "output_path needs a file name after the folder: '%s'." % output_path)
	if base.to_lower().begins_with(_ADDON):
		return _fail(ERR_INVALID_DATA, "Nothing is written into the addon's folder. Set output_path to a place under res:// of your own.")
	var items: Array[Dictionary] = []
	var note_list := get_bake_notes()
	for n in note_list.size():
		for take in takes:
			var stem := base
			if note_list.size() > 1:
				stem += "_" + note_name(note_list[n])
			var file := stem + ("_%d" % (take + 1) if takes > 1 else "") + ".wav"
			items.append({"note": note_list[n], "seed": seed + take, "file": file, "stem": stem})
	var targets := PackedStringArray()
	for item: Dictionary in items:
		targets.append(item.file)
		if takes > 1 and item.stem + ".tres" not in targets:
			targets.append(item.stem + ".tres")
	problem = Files.in_the_way(base, targets, resource_path)
	if not problem.is_empty():
		return _fail(ERR_ALREADY_EXISTS, problem)
	_job = {"base": base, "hash": get_source_hash(), "items": items, "targets": targets, "frames": [], "cut": false}
	return OK


## Renders one take. [code]false[/code] when there is nothing left to render.
func bake_step() -> bool:
	if _job.is_empty() or _job.frames.size() >= _job.items.size():
		return false
	var item: Dictionary = _job.items[_job.frames.size()]
	var info: Dictionary = {}
	_job.frames.append(_render(item.note, item.seed, info))
	_job.cut = _job.cut or info.get("cut", false)
	return _job.frames.size() < _job.items.size()


## How far a bake in progress is: renders done and renders in all.
func get_bake_progress() -> Vector2i:
	return Vector2i(0, 0) if _job.is_empty() else Vector2i(_job.frames.size(), _job.items.size())


## Writes what [method bake_step] rendered.
func finish_bake() -> Error:
	if _job.is_empty() or _job.frames.size() < _job.items.size():
		return _fail(ERR_UNCONFIGURED, "There is no finished render to write.")
	var job := _job
	_job = {}
	if job.hash != get_source_hash():
		return _fail(ERR_BUSY, "The sound or a setting changed while it was rendering, so nothing was written. Bake again.")
	var peak := 0.0
	var wide := stereo == Stereo.ON
	for i in job.frames.size():
		var loudest := 0.0
		for frame: Vector2 in job.frames[i]:
			loudest = maxf(loudest, maxf(absf(frame.x), absf(frame.y)))
			if stereo == Stereo.AUTO and not wide and absf(frame.x - frame.y) > 0.0001:
				wide = true
		if loudest < 0.0005:
			return _fail(ERR_INVALID_DATA, "%s would be silent. Check the sound, the note and the velocity." % job.items[i].file.get_file())
		peak = maxf(peak, loudest)
	var gain := db_to_linear(peak_db) / _written_peak(job.frames, wide) if normalize else 1.0
	var wavs: Array[Dictionary] = []
	var seconds := 0.0
	for i in job.frames.size():
		var frames: PackedVector2Array = job.frames[i]
		if normalize:
			for k in frames.size():
				frames[k] *= gain
		seconds = maxf(seconds, frames.size() / float(sample_rate))
		wavs.append({"file": job.items[i].file, "wav": SynthSfxRecipe.to_wav(frames, wide, sample_rate), "stem": job.items[i].stem})
	var old := Files.listed(job.base)
	var problem := Files.write(job.base, wavs, takes > 1, {"hash": job.hash, "seconds": seconds}, resource_path)
	if not problem.is_empty():
		return _fail(ERR_CANT_CREATE, problem)
	last_files = job.targets
	Files.tell_editor(job.base, job.targets)
	var total := 0
	for file: String in last_files:
		total += Files.size_of(file)
	last_message = "Baked %d file(s), %.2f s, %s: %s" % [last_files.size(), seconds, String.humanize_size(total), ", ".join(Array(last_files).map(func(f: String) -> String: return f.get_file()))]
	var unused := PackedStringArray()
	for name: String in old:
		var path: String = job.base.get_base_dir().path_join(name)
		if path not in job.targets and FileAccess.file_exists(path):
			unused.append(name)
	if not unused.is_empty():
		last_message += "\nNo longer part of this bake, delete them if nothing uses them: " + ", ".join(unused)
	if job.cut:
		last_message += "\nStill sounding at the time limit, so the end is faded out."
	return OK


# The peak of what is written: mono files hold the average of the sides.
func _written_peak(all: Array, wide: bool) -> float:
	var peak := 0.0
	for frames: PackedVector2Array in all:
		for frame: Vector2 in frames:
			peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)) if wide else absf(0.5 * (frame.x + frame.y)))
	return maxf(peak, 0.0001)


func _render(note: int, take_seed: int, info: Dictionary) -> PackedVector2Array:
	if source is SynthSfxRecipe:
		return source.render(take_seed, {}, sample_rate, info)
	# A recipe around the configuration draws the variations and the noise seed, so that
	# there is one way of rendering. Its note length is shorter than ours may be.
	var around := SynthSfxRecipe.new()
	around.configuration = source
	around.note = note
	around.length = _ROLL_LENGTH
	around.volume_db = linear_to_db(velocity)
	var scaled: Array[SynthSfxVariation] = []
	for variation: SynthSfxVariation in variations:
		if variation != null and variation.parameter == "length":
			scaled.append(SynthSfxVariation.make("length", variation.low / _ROLL_SCALE, variation.high / _ROLL_SCALE, variation.spread))
		else:
			scaled.append(variation)
	around.variations = scaled
	var shot := around.roll(take_seed)
	if shot.is_empty():
		return PackedVector2Array()
	shot[0].length = clampf(length + (shot[0].length - _ROLL_LENGTH) * _ROLL_SCALE, 0.005, MAX_LENGTH)
	var frames := SynthSfxRecipe.render_shot(shot, sample_rate, MAX_SECONDS, _QUIET_SECONDS, info)
	# What follows the last sample that can be heard goes to zero.
	var fade := mini(16, frames.size())
	for i in fade:
		frames[frames.size() - 1 - i] *= float(i) / fade
	return frames


func _input_problem() -> String:
	if source == null:
		return "No source. Give it a SynthConfiguration or a SynthSfxRecipe."
	if not (source is SynthConfiguration or source is SynthSfxRecipe):
		return "The source is a %s, not a SynthConfiguration or a SynthSfxRecipe." % source.get_class()
	if takes < 1 or takes > MAX_TAKES:
		return "takes must be 1 to %d." % MAX_TAKES
	if sample_rate not in RATES:
		return "sample_rate must be 22050, 44100 or 48000."
	if normalize and not (is_finite(peak_db) and peak_db <= 0.0):
		return "peak_db must be a number of 0 or less."
	if source is SynthSfxRecipe:
		for part: SynthSfxRecipe in source.parts():
			if part.configuration == null:
				return "A part of the recipe has no configuration."
		return ""
	if not is_finite(velocity) or velocity <= 0.0 or velocity > 1.0:
		return "velocity must be above 0 and at most 1."
	if not is_finite(length) or length <= 0.0 or length > MAX_LENGTH:
		return "length must be above 0 and at most %d seconds." % int(MAX_LENGTH)
	for note: int in get_bake_notes():
		if note < 0 or note > 127:
			return "Note %d is not a MIDI note (0 to 127)." % note
	return ""


## The notes that are baked, without repeats. A recipe has one, its own.
func get_bake_notes() -> PackedInt32Array:
	if source is SynthSfxRecipe:
		return PackedInt32Array([clampi(roundi(source.note), 0, 127) if is_finite(source.note) else 0])
	var out := PackedInt32Array()
	for note: int in notes:
		if note not in out:
			out.append(note)
	if out.is_empty():
		var meta: Variant = source.get_meta("synth_note", 60) if source != null else 60
		# A drum kit is silent on a key without a piece.
		if source is SynthDrumKitConfiguration:
			meta = _Thumbnail.note_of(source)
		out.append(clampi(roundi(meta), 0, 127) if (meta is int or meta is float) and is_finite(meta) else 60)
	return out


## The name of a note in file names: [code]c4[/code] is 60, [code]cs4[/code] 61.
static func note_name(note: int) -> String:
	return "%s%d" % [_NOTE_NAMES[note % 12], note / 12 - 1]


## Folder and base name of the files. Empty while there is none.
func get_output_base() -> String:
	var own := "" if "::" in resource_path else resource_path
	var path := output_path.strip_edges()
	if path.is_empty():
		if own.is_empty():
			return ""
		return own.get_base_dir().path_join(own.get_file().get_basename().trim_suffix("_bake") + "_baked")
	if path.get_extension().to_lower() in ["wav", "tres"]:
		path = path.get_basename()
	if path.begins_with("uid://"):
		return ""
	if not path.is_absolute_path():
		if own.is_empty():
			return ""
		path = own.get_base_dir().path_join(path)
	if path.ends_with("/"):
		return path
	return ProjectSettings.localize_path(path.simplify_path())


## [code]"never"[/code] baked, [code]"stale"[/code] (the sound, the settings or the addon's
## version changed since), [code]"missing"[/code] (a file is gone) or [code]"current"[/code].
func get_bake_state() -> String:
	var base := get_output_base()
	var record := Files.record(base)
	if record.is_empty() or not Files.is_owner(record, resource_path):
		return "never"
	if record.hash != get_source_hash():
		return "stale"
	for name: String in record.files:
		if not FileAccess.file_exists(base.get_base_dir().path_join(name)):
			return "missing"
	return "current"


## Whether [method bake] would now write something else than what is there.
func is_stale() -> bool:
	return get_bake_state() != "current"


## The WAV files of the last bake that are there, as paths.
func get_baked_files() -> PackedStringArray:
	var base := get_output_base()
	var out := PackedStringArray()
	for name: String in Files.record(base).get("files", PackedStringArray()):
		var path := base.get_base_dir().path_join(name)
		if name.get_extension() == "wav" and FileAccess.file_exists(path):
			out.append(path)
	return out


## A fingerprint of everything that decides the samples: the sound with all that is in it,
## by value, these settings and the addon's version.
func get_source_hash() -> String:
	var text := PackedStringArray()
	var plugin := ConfigFile.new()
	plugin.load(_version_file)
	text.append(str(plugin.get_value("plugin", "version", "")))
	var settings: Array = [takes, seed, sample_rate, stereo, normalize, peak_db if normalize else 0.0]
	if source is SynthConfiguration:
		settings.append_array([get_bake_notes(), velocity, length])
		_describe(variations, text, [])
	_describe(settings, text, [])
	_describe(source, text, [])
	return "\n".join(text).sha256_text()


# Writes a value into out, resources by their content.
func _describe(value: Variant, out: PackedStringArray, inside: Array) -> void:
	if value is Resource:
		if value in inside:
			out.append("cycle")
			return
		inside.append(value)
		var script: Script = value.get_script()
		out.append("<" + value.get_class() + " " + ("" if script == null else String(script.get_global_name())))
		for property: Dictionary in value.get_property_list():
			var name: String = property.name
			if not property.usage & PROPERTY_USAGE_STORAGE or name.begins_with("metadata/") \
					or name in ["resource_local_to_scene", "resource_name", "resource_path", "resource_scene_unique_id", "script", "output_bus"] \
					or (value is SynthSfxRecipe and name in _PLAYER_ONLY) \
					or (value is SynthAudioEffect and name == "enabled" and value.enabled):
				continue
			out.append(name)
			_describe(value.get(name), out, inside)
		out.append(">")
		inside.pop_back()
	elif typeof(value) == TYPE_PACKED_BYTE_ARRAY:
		# A recording's data: its hash, not megabytes of text.
		var hashing := HashingContext.new()
		hashing.start(HashingContext.HASH_SHA256)
		if not value.is_empty():
			hashing.update(value)
		out.append("bytes %d %s" % [value.size(), hashing.finish().hex_encode()])
	elif typeof(value) == TYPE_FLOAT:
		out.append(_number(value))
	elif typeof(value) in [TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR, TYPE_QUATERNION]:
		var count: int = {TYPE_VECTOR2: 2, TYPE_VECTOR3: 3}.get(typeof(value), 4)
		out.append(type_string(typeof(value)))
		for i in count:
			out.append(_number(value[i]))
	elif value is Array or typeof(value) in [TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY,
			TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_VECTOR4_ARRAY, TYPE_PACKED_COLOR_ARRAY]:
		out.append("[")
		for item: Variant in value:
			_describe(item, out, inside)
		out.append("]")
	elif value is Dictionary:
		out.append("{")
		var keys: Array = value.keys()
		keys.sort()
		for key: Variant in keys:
			out.append(str(key))
			_describe(value[key], out, inside)
		out.append("}")
	elif value is Object:
		out.append(value.get_class())
	else:
		out.append(var_to_str(value))


# A float as the hash sees it: to 32 bits, as the engine hears it. A .tres does not always
# give a 64-bit number back to the last digit, and leaves out one that is all but its default.
# What this rounds away is also below what the engine, in 32 bits, can tell apart: a slider's
# steps are larger for values up to some thousands.
static func _number(value: float) -> String:
	if absf(value) < 1.0e-9:
		return "0"
	var bytes := PackedByteArray()
	bytes.resize(4)
	bytes.encode_float(0, value)
	return bytes.hex_encode()


func _fail(error: Error, message: String) -> Error:
	_job = {}
	last_message = message
	return error


## The [SynthBake] resources saved under [param folder], as paths.
static func find_all(folder: String = "res://") -> PackedStringArray:
	var out := PackedStringArray()
	var dir := DirAccess.open(folder)
	if dir == null or FileAccess.file_exists(folder.path_join(".gdignore")):
		return out
	for name: String in dir.get_files():
		if name.get_extension() in ["tres", "res"] and is_bake_file(folder.path_join(name)):
			out.append(folder.path_join(name))
	for name: String in dir.get_directories():
		if not name.begins_with("."):
			out.append_array(find_all(folder.path_join(name)))
	return out


## Whether the file holds a [SynthBake]. Reads only its list of dependencies.
static func is_bake_file(path: String) -> bool:
	for dependency: String in ResourceLoader.get_dependencies(path):
		if dependency.contains("::::"):
			dependency = dependency.get_slice("::::", 1)
		else:
			dependency = dependency.get_slice("::", 2) if dependency.contains("::") else dependency
		if dependency.begins_with("uid://"):
			var id := ResourceUID.text_to_id(dependency)
			dependency = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
		if dependency == _ADDON + "bake/synth_bake.gd":
			return true
	return false
