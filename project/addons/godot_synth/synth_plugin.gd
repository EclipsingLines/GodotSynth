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
	
	cue_export = load("res://addons/godot_synth/cue/cue_export_plugin.gd").new()
	add_export_plugin(cue_export)
	
	# Report errors in .cue files when they appear or are saved
	cue_check = load("res://addons/godot_synth/cue/cue_editor_check.gd").new()
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(_check_cues)
	fs.resources_reload.connect(_on_resources_reload)
	if not fs.is_scanning():
		_check_cues.call_deferred()


func _exit_tree() -> void:
	# Clean-up
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.disconnect(_check_cues)
	fs.resources_reload.disconnect(_on_resources_reload)
	cue_check = null
	remove_export_plugin(cue_export)
	cue_export = null
	
	remove_inspector_plugin(modulated_parameter_inspector)
	remove_inspector_plugin(lfo_inspector)
	remove_inspector_plugin(adsr_inspector)
	
	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null


func _on_resources_reload(_paths: PackedStringArray) -> void:
	_check_cues()


func _check_cues() -> void:
	if cue_check != null:
		cue_check.check_project(EditorInterface.get_resource_filesystem())
