@tool
extends RefCounted
## Editor diagnostics for cue files. The plugin calls check_project() whenever the
## editor's file system changes; each new or saved .cue with errors is reported
## as one warning per error, "res://path.cue:line:col: CODE: message".

const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

var _seen: Dictionary = {}   # path -> "modified time:text hash" at the last check
var _registered: Dictionary = {}   # paths already handed to the editor file system

## Warning lines for the errors in one source (warning-severity diagnostics are left out).
static func error_lines(source: String, path: String, catalog: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var result: Dictionary = CheckerScript.check_source(source, path, catalog)
	for d: Dictionary in result["diagnostics"]:
		if String(d["severity"]) == "error":
			out.append("%s:%d:%d: %s: %s" % [path, d["line"], d["col"], d["code"], d["message"]])
	return out

## Warning lines for those paths that are new or saved since the previous call.
func check_paths(paths: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var catalog: Dictionary = {}
	for path: String in paths:
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			_seen.erase(path)
			continue
		var source := file.get_as_text()
		file.close()
		var stamp := "%d:%d" % [FileAccess.get_modified_time(path), source.hash()]
		if _seen.get(path, "") == stamp:
			continue
		if catalog.is_empty():
			catalog = CatalogScript.load_default().validator_catalog()
		_seen[path] = stamp
		out.append_array(error_lines(source, path, catalog))
	return out

## Checks every .cue file in the project and pushes the warnings. Files the editor
## missed (see cue_export_plugin.gd) are registered, so the FileSystem dock lists them.
func check_project(fs: EditorFileSystem) -> void:
	for path: String in unlisted_cue_paths(fs):
		if not _registered.has(path):
			_registered[path] = true
			fs.update_file(path)
	for line: String in check_paths(disk_cue_paths("res://")):
		push_warning(line)

## .cue files on disk that the editor file system does not list.
static func unlisted_cue_paths(fs: EditorFileSystem) -> PackedStringArray:
	var out := PackedStringArray()
	for path: String in disk_cue_paths("res://"):
		var dir := fs.get_filesystem_path(path.get_base_dir())
		if dir == null or dir.find_file_index(path.get_file()) == -1:
			out.append(path)
	return out

## Every .cue file under a directory. Like the editor, skips hidden folders, folders
## with a .gdignore and nested projects.
static func disk_cue_paths(root: String) -> PackedStringArray:
	var out := PackedStringArray()
	for name: String in DirAccess.get_files_at(root):
		if name.get_extension().to_lower() == "cue":
			out.append(root.path_join(name))
	for name: String in DirAccess.get_directories_at(root):
		var sub := root.path_join(name)
		if name.begins_with(".") or FileAccess.file_exists(sub.path_join(".gdignore")) or FileAccess.file_exists(sub.path_join("project.godot")):
			continue
		out.append_array(disk_cue_paths(sub))
	return out
