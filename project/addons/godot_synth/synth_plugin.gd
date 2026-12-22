@tool
extends EditorPlugin

var modulated_parameter_inspector
var lfo_inspector
var adsr_inspector
var cue_check
var cue_export
var audition
var audition_inspector

func _enter_tree() -> void:
	# Create the inspector plugins
	modulated_parameter_inspector = load("res://addons/godot_synth/inspectors/modulated_parameter_inspector_plugin.gd").new()
	lfo_inspector = load("res://addons/godot_synth/inspectors/lfo_inspector_plugin.gd").new()
	adsr_inspector = load("res://addons/godot_synth/inspectors/adsr_inspector_plugin.gd").new()
	
	# Add the inspector plugins
	add_inspector_plugin(modulated_parameter_inspector)
	add_inspector_plugin(lfo_inspector)
	add_inspector_plugin(adsr_inspector)
	
	_add_audition()
	
	# Report errors in .cue files when they appear or are saved, and keep them in
	# first-run exports
	cue_check = load("res://addons/godot_synth/cue/cue_editor_check.gd").new()
	cue_export = load("res://addons/godot_synth/cue/cue_export_plugin.gd").new(cue_check)
	add_export_plugin(cue_export)
	
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(_check_cues)
	# An edit to a cue that is not loaded raises only this one
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_reload)
	if not fs.is_scanning():
		_check_cues.call_deferred()


func _exit_tree() -> void:
	# Clean-up
	var fs := EditorInterface.get_resource_filesystem()
	# _enter_tree() stops early when the native library is missing
	if fs.filesystem_changed.is_connected(_check_cues):
		fs.filesystem_changed.disconnect(_check_cues)
	if fs.sources_changed.is_connected(_on_sources_changed):
		fs.sources_changed.disconnect(_on_sources_changed)
	if fs.resources_reload.is_connected(_on_resources_reload):
		fs.resources_reload.disconnect(_on_resources_reload)
	if cue_export != null:
		remove_export_plugin(cue_export)
		cue_export = null
	cue_check = null
	
	_remove_audition()
	
	remove_inspector_plugin(modulated_parameter_inspector)
	remove_inspector_plugin(lfo_inspector)
	remove_inspector_plugin(adsr_inspector)
	
	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null


# The play strip on top of a SynthConfiguration, and the one player behind it.
func _add_audition() -> void:
	audition = load("res://addons/godot_synth/audition/audition_player.gd").new()
	add_child(audition)
	audition_inspector = load("res://addons/godot_synth/audition/audition_inspector_plugin.gd").new(audition)
	add_inspector_plugin(audition_inspector)
	# Most resource setters emit nothing, so every edit, undo and redo is checked.
	var undo_redo := get_undo_redo()
	undo_redo.history_changed.connect(audition.mark_dirty)
	undo_redo.version_changed.connect(audition.mark_dirty)
	EditorInterface.get_inspector().property_edited.connect(_on_property_edited)
	scene_changed.connect(_on_scene_changed)
	scene_closed.connect(_on_scene_closed)
	# Enabled with a resource already open: show its strip now.
	audition.rebuild_inspector(EditorInterface.get_inspector().get_edited_object())


func _remove_audition() -> void:
	if audition == null:
		return
	var undo_redo := get_undo_redo()
	undo_redo.history_changed.disconnect(audition.mark_dirty)
	undo_redo.version_changed.disconnect(audition.mark_dirty)
	EditorInterface.get_inspector().property_edited.disconnect(_on_property_edited)
	scene_changed.disconnect(_on_scene_changed)
	scene_closed.disconnect(_on_scene_closed)
	remove_inspector_plugin(audition_inspector)
	audition.shutdown()
	audition.queue_free()
	audition = null
	audition_inspector = null


func _on_property_edited(_property: String) -> void:
	audition.mark_dirty()


func _on_scene_changed(_root: Node) -> void:
	audition.stop_all()


func _on_scene_closed(_path: String) -> void:
	audition.stop_all()


func _on_sources_changed(_exist: bool) -> void:
	_check_cues()


func _on_resources_reload(paths: PackedStringArray) -> void:
	if cue_check != null:
		cue_check.check_reloaded(paths)


func _check_cues() -> void:
	if cue_check != null:
		cue_check.check_project(EditorInterface.get_resource_filesystem())
