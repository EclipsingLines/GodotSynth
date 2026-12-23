@tool
extends RefCounted
## Editor diagnostics for cue files. The plugin calls check_project() whenever the
## editor's file system changes; each new or saved .cue with errors is reported
## as one warning per error, "res://path.cue:line:col: CODE: message".

const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

var _seen: Dictionary = {}   # path -> "modified time:text hash:catalog hash" at the last check
var _walked := false   # the one disk walk of this plugin session is done

## Warning lines for the errors in one source (warning-severity diagnostics are left out).
static func error_lines(source: String, path: String, catalog: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var result: Dictionary = CheckerScript.check_source(source, path, catalog)
	for d: Dictionary in result["diagnostics"]:
		if String(d["severity"]) == "error":
			out.append("%s:%d:%d: %s: %s" % [path, d["line"], d["col"], d["code"], d["message"]])
	return out

## Warning lines for those paths that are new or saved since the previous call, and for all of
## them when the project catalog's path or content has changed.
func check_paths(paths: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var catalog: Dictionary = {}
	var current_catalog := catalog_hash()
	for path: String in paths:
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			_seen.erase(path)
			continue
		var source := file.get_as_text()
		file.close()
		var stamp := _stamp(path, source, current_catalog)
		if _seen.get(path, "") == stamp:
			continue
		if catalog.is_empty():
			catalog = CatalogScript.load_project().validator_catalog()
		_seen[path] = stamp
		out.append_array(error_lines(source, path, catalog))
	return out

static func _stamp(path: String, source: String, of_catalog: int) -> String:
	return "%d:%d:%d" % [FileAccess.get_modified_time(path), source.hash(), of_catalog]

## Changes with the project catalog's path and content.
static func catalog_hash() -> int:
	var path: String = CatalogScript.project_catalog_path()
	var text := "" if path.is_empty() else FileAccess.get_file_as_string(path)
	return (path + "\n" + text).hash()

## Records a file as checked, so that it is not reported until it changes again.
## For the cue editor, which shows the errors of what it saves itself.
func mark_checked(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file != null:
		_seen[path] = _stamp(path, file.get_as_text(), catalog_hash())

## Checks every .cue file the editor lists and pushes the warnings.
func check_project(fs: EditorFileSystem) -> void:
	register_missed(fs)
	var paths := listed_cue_paths(fs.get_filesystem())
	for path: String in _seen.keys():
		if not path in paths:
			_seen.erase(path)   # deleted or moved: report it again if it comes back
	_push(check_paths(paths))

## Checks just these files, for EditorFileSystem.resources_reload.
func check_reloaded(paths: PackedStringArray) -> void:
	var cues := PackedStringArray()
	for path: String in paths:
		if path.get_extension().to_lower() == "cue":
			cues.append(path)
	_push(check_paths(cues))

## Registers the .cue files the editor's first scan missed (see
## cue_export_plugin.gd), so the FileSystem dock lists them and exports see them.
## Only the first scan can miss files, so the disk is walked once per session.
func register_missed(fs: EditorFileSystem) -> void:
	if _walked or fs.is_scanning():
		return   # update_file() does nothing during a scan
	_walked = true
	for path: String in disk_cue_paths("res://"):
		var dir := fs.get_filesystem_path(path.get_base_dir())
		if dir == null or dir.find_file_index(path.get_file()) == -1:
			fs.update_file(path)

func _push(lines: PackedStringArray) -> void:
	for line: String in lines:
		push_warning(line)

## Every .cue file in the editor's in-memory tree.
static func listed_cue_paths(dir: EditorFileSystemDirectory) -> PackedStringArray:
	var out := PackedStringArray()
	for i: int in dir.get_file_count():
		if dir.get_file(i).get_extension().to_lower() == "cue":
			out.append(dir.get_file_path(i))
	for i: int in dir.get_subdir_count():
		out.append_array(listed_cue_paths(dir.get_subdir(i)))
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
