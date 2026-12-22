@tool
extends EditorExportPlugin
## Safety net for the first run on a project that has no .godot/ yet (a fresh
## clone, a CI job): the editor's first scan runs before it knows the .cue
## extension, so an export in that same run would silently leave the cues out.
## Adds the files the editor missed. In every later run it finds none, and the
## export handles .cue files like any other resource.

const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")

func _get_name() -> String:
	return "GodotSynthCue"

func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	for path: String in EditorCheckScript.unlisted_cue_paths(EditorInterface.get_resource_filesystem()):
		add_file(path, FileAccess.get_file_as_bytes(path), false)
