@tool
extends EditorExportPlugin
## Safety net for the first run on a project that has no .godot/ yet (a fresh
## clone, a CI job): the editor's first scan runs before it knows the .cue
## extension, so an export in that same run would silently leave the cues out.
##
## It registers the missed files with the editor file system and adds nothing to
## the pack itself. _export_begin runs before Godot collects the files, so Godot
## then applies the preset (mode, include and exclude filters, dependencies) to
## them exactly as it does in an imported project, and packs each one once.

var _cue_check: RefCounted   # cue_editor_check.gd, shared with the plugin

func _init(cue_check: RefCounted) -> void:
	_cue_check = cue_check

func _get_name() -> String:
	return "GodotSynthCue"

func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	_cue_check.register_missed(EditorInterface.get_resource_filesystem())
