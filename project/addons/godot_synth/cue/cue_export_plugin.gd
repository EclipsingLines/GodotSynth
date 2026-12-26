@tool
extends EditorExportPlugin
## Two safety nets for exports.
##
## On the first run on a project that has no .godot/ yet (a fresh clone, a CI job) the
## editor's first scan runs before it knows the .cue extension, so an export in that same
## run would silently leave the cues out. _export_begin registers the missed files with the
## editor file system before Godot collects the files, so Godot then applies the preset
## (mode, include and exclude filters, dependencies) to them exactly as it does in an
## imported project, and packs each one once.
##
## The project cue catalog and the patches it names are only reached by path, which the
## "selected scenes" and "selected resources" modes do not follow. In those modes they are
## added to the pack here, unless the selection already brings them in. A file added this way
## has no "uid://" in the game, so the catalog in the pack names its patches by "res://" path.

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

var _cue_check: RefCounted   # cue_editor_check.gd, shared with the plugin
var _rewrite_path: String = ""   # the catalog to replace when Godot exports it itself

func _init(cue_check: RefCounted) -> void:
	_cue_check = cue_check

func _get_name() -> String:
	return "GodotSynthCue"

func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	_cue_check.register_missed(EditorInterface.get_resource_filesystem())
	_add_project_catalog()
	_add_tuning_files()
	_add_baked_sounds()

# A cue names its tuning file by path only: a .scl is no resource, and the "selected" modes do not
# follow the path of a .tres either.
func _add_tuning_files() -> void:
	var preset := get_export_preset()
	if preset == null:
		return
	var mode := preset.get_export_filter()
	var selects := mode == EditorExportPreset.EXPORT_SELECTED_SCENES or mode == EditorExportPreset.EXPORT_SELECTED_RESOURCES
	var selected: Dictionary = {}
	if selects:
		for path: String in preset.get_files_to_export():
			_collect(path, selected)
	var files: Dictionary = {}
	_tuning_files("res://", files)
	for path: String in files:
		var scala := path.get_extension().to_lower() == "scl"
		if (scala or selects) and not selected.has(path):
			add_file(path, FileAccess.get_file_as_bytes(path), false)

# A baked cue names its sounds in a line of its text, which the "selected" modes do not follow.
func _add_baked_sounds() -> void:
	var preset := get_export_preset()
	if preset == null:
		return
	var mode := preset.get_export_filter()
	if mode != EditorExportPreset.EXPORT_SELECTED_SCENES and mode != EditorExportPreset.EXPORT_SELECTED_RESOURCES:
		return
	var selected: Dictionary = {}
	for path: String in preset.get_files_to_export():
		_collect(path, selected)
	var needed: Dictionary = {}
	for cue: String in _packed_cues(_cue_check.disk_cue_paths("res://"), selected, preset.get_include_filter()):
		var catalog: CueCatalog = CatalogScript.embedded_in(FileAccess.get_file_as_string(cue))
		if catalog != null:
			for name: String in catalog.instrument_names():
				_collect(catalog.config_path(name), needed)
	for file: String in _additions(needed, selected):
		add_file(file, FileAccess.get_file_as_bytes(file), false)

# The cues among `cues` that the pack will hold: those the selection brings, and those the
# include filter names.
static func _packed_cues(cues: PackedStringArray, selected: Dictionary, include_filter: String) -> PackedStringArray:
	var out := PackedStringArray()
	for cue: String in cues:
		var packed := selected.has(cue)
		for filter: String in include_filter.split(",", false):
			var pattern := filter.strip_edges()
			packed = packed or cue.matchn(pattern) or cue.get_file().matchn(pattern) or cue.trim_prefix("res://").matchn(pattern)
		if packed:
			out.append(cue)
	return out

# The files the "tuning" statements of the cues under `dir` name.
static func _tuning_files(dir: String, out: Dictionary) -> void:
	var line := RegEx.create_from_string("(?m)^tuning[ \\t]+\"([^\"\\n]*)\"")
	for name: String in DirAccess.get_files_at(dir):
		if name.get_extension().to_lower() == "cue":
			for found: RegExMatch in line.search_all(FileAccess.get_file_as_string(dir.path_join(name))):
				var path := _resolve(found.get_string(1))
				if path.begins_with("res://") and FileAccess.file_exists(path):
					out[path] = true
	for name: String in DirAccess.get_directories_at(dir):
		if not name.begins_with("."):
			_tuning_files(dir.path_join(name), out)

func _add_project_catalog() -> void:
	_rewrite_path = ""
	var catalog_path: String = CatalogScript.project_catalog_path()
	var preset := get_export_preset()
	if catalog_path.is_empty() or preset == null or not FileAccess.file_exists(catalog_path):
		return
	var catalog: CueCatalog = CatalogScript.load_file(catalog_path)
	for message: String in _missing_patches(catalog):
		push_warning(message)
	var mode := preset.get_export_filter()
	if mode != EditorExportPreset.EXPORT_SELECTED_SCENES and mode != EditorExportPreset.EXPORT_SELECTED_RESOURCES:
		return   # the other modes take every resource, the catalog and the patches among them
	var needed: Dictionary = {}
	for name: String in catalog.instrument_names():
		_collect(catalog.config_path(name), needed)
	var selected: Dictionary = {}
	for path: String in preset.get_files_to_export():
		_collect(path, selected)
	for file: String in _additions(needed, selected):
		add_file(file, FileAccess.get_file_as_bytes(file), false)
	if selected.has(catalog_path):
		_rewrite_path = catalog_path
	else:
		add_file(catalog_path, _with_res_paths(catalog_path), false)

# The files to add for what the patches need and the selection leaves out. An imported file (a
# patch's recording) is loaded from what the import made of it, not from its source.
static func _additions(needed: Dictionary, selected: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for path: String in needed:
		if selected.has(path):
			continue
		var import := ConfigFile.new()
		if not FileAccess.file_exists(path + ".import") or import.load(path + ".import") != OK:
			out.append(path)
			continue
		out.append(path + ".import")
		out.append_array(PackedStringArray(import.get_value("deps", "dest_files", [])))
	return out

# One warning for each instrument whose patch is not there to export.
static func _missing_patches(catalog: CueCatalog) -> PackedStringArray:
	var out := PackedStringArray()
	for name: String in catalog.instrument_names():
		var path := catalog.config_path(name)
		if not path.is_empty() and not FileAccess.file_exists(_resolve(path)):
			out.append("CueCatalog: %s: patch '%s' does not exist, so the export lacks it" % [name, path])
	return out

func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
	if path == _rewrite_path:
		skip()
		add_file(path, _with_res_paths(path), false)

func _export_end() -> void:
	_rewrite_path = ""

# The catalog's bytes, with every "uid://" config turned into its path.
static func _with_res_paths(catalog_path: String) -> PackedByteArray:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(catalog_path))
	if not data is Dictionary or not (data as Dictionary).get("instruments") is Dictionary:
		return FileAccess.get_file_as_bytes(catalog_path)   # broken: as it is, the game reports it
	var instruments: Dictionary = (data as Dictionary)["instruments"]
	for name: String in instruments:
		var entry: Variant = instruments[name]
		if entry is Dictionary and str((entry as Dictionary).get("config", "")).begins_with("uid://"):
			var resolved := _resolve(str(entry["config"]))
			if not resolved.is_empty():
				entry["config"] = resolved
	return JSON.stringify(data, "\t", false).to_utf8_buffer()

static func _resolve(path: String) -> String:
	if not path.begins_with("uid://"):
		return path
	var id := ResourceUID.text_to_id(path)
	return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""

# Adds the file a res:// or uid:// path names, and everything it depends on.
static func _collect(path: String, out: Dictionary) -> void:
	path = _resolve(path)
	if path.is_empty() or out.has(path) or not FileAccess.file_exists(path):
		return
	out[path] = true
	for dependency: String in ResourceLoader.get_dependencies(path):
		# "res://path", or "uid://...::Type::res://path"
		var parts := dependency.split("::")
		_collect(parts[parts.size() - 1] if parts[parts.size() - 1] != "" else parts[0], out)
