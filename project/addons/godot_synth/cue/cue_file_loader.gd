@tool
class_name CueFileLoader
extends ResourceFormatLoader
## Loads *.cue files as CueFile resources. Godot registers it by itself because it
## has a class_name, in the editor and in exported games, without the plugin.
##
## The text file is the resource: nothing is imported or converted, so an export
## carries the source and FileAccess keeps working on the same res:// path.
## It never parses, so a cue with errors still loads.

func _get_recognized_extensions() -> PackedStringArray:
	return PackedStringArray(["cue"])

func _handles_type(type: StringName) -> bool:
	return type == &"Resource" or type == &"CueFile"

func _get_resource_type(path: String) -> String:
	return "Resource" if path.get_extension().to_lower() == "cue" else ""

func _get_resource_script_class(path: String) -> String:
	return "CueFile" if path.get_extension().to_lower() == "cue" else ""

func _load(path: String, _original_path: String, _use_sub_threads: bool, _cache_mode: int) -> Variant:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return FileAccess.get_open_error()
	var cue := CueFile.new()
	cue.source = file.get_as_text()
	return cue
