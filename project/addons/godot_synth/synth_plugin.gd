@tool
extends EditorPlugin

var modulated_parameter_inspector
var lfo_inspector
var adsr_inspector
var cue_check
var cue_export

func _enter_tree() -> void:
	# Create the inspector plugins
	modulated_parameter_inspector = load("res://addons/godot_synth/inspectors/modulated_parameter_inspector_plugin.gd").new()
	lfo_inspector = load("res://addons/godot_synth/inspectors/lfo_inspector_plugin.gd").new()
	adsr_inspector = load("res://addons/godot_synth/inspectors/adsr_inspector_plugin.gd").new()
	
	# Add the inspector plugins
	add_inspector_plugin(modulated_parameter_inspector)
	add_inspector_plugin(lfo_inspector)
	add_inspector_plugin(adsr_inspector)
	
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
	
	remove_inspector_plugin(modulated_parameter_inspector)
	remove_inspector_plugin(lfo_inspector)
	remove_inspector_plugin(adsr_inspector)
	
	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null


func _on_sources_changed(_exist: bool) -> void:
	_check_cues()


func _on_resources_reload(paths: PackedStringArray) -> void:
	if cue_check != null:
		cue_check.check_reloaded(paths)


func _check_cues() -> void:
	if cue_check != null:
		cue_check.check_project(EditorInterface.get_resource_filesystem())
