@tool
extends EditorPlugin

const RELEASES_URL: String = "https://github.com/EclipsingLines/GodotSynth/releases"
const BUILD_URL: String = "https://github.com/EclipsingLines/GodotSynth#building-from-source"

var modulated_parameter_inspector: EditorInspectorPlugin
var lfo_inspector: EditorInspectorPlugin
var adsr_inspector: EditorInspectorPlugin
var missing_library_dialog: AcceptDialog
var cue_check
var cue_export
var audition
var audition_inspector
var cue_editor


func _enter_tree() -> void:
	# The inspector scripts use the extension's classes, so they only parse when
	# the native library is loaded. Check before loading any of them.
	if not ClassDB.class_exists("AudioSynthPlayer"):
		_report_missing_library()
		return

	# Create the inspector plugins
	modulated_parameter_inspector = load("res://addons/godot_synth/inspectors/modulated_parameter_inspector_plugin.gd").new()
	lfo_inspector = load("res://addons/godot_synth/inspectors/lfo_inspector_plugin.gd").new()
	adsr_inspector = load("res://addons/godot_synth/inspectors/adsr_inspector_plugin.gd").new()

	# Add the inspector plugins
	add_inspector_plugin(modulated_parameter_inspector)
	add_inspector_plugin(lfo_inspector)
	add_inspector_plugin(adsr_inspector)
	
	_add_audition()
	
	load("res://addons/godot_synth/cue/cue_catalog.gd").register_project_setting()
	
	# Report errors in .cue files when they appear or are saved, and keep them in
	# first-run exports
	cue_check = load("res://addons/godot_synth/cue/cue_editor_check.gd").new()
	cue_export = load("res://addons/godot_synth/cue/cue_export_plugin.gd").new(cue_check)
	add_export_plugin(cue_export)
	
	# The bottom dock that edits .cue files
	cue_editor = load("res://addons/godot_synth/cue/editor/cue_editor_dock.gd").new(cue_check)
	add_dock(cue_editor)
	cue_editor.connect_editor()
	
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(_check_cues)
	# An edit to a cue that is not loaded raises only this one
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_reload)
	# Another project catalog changes what a cue may name
	ProjectSettings.settings_changed.connect(_check_cues)
	if not fs.is_scanning():
		_check_cues.call_deferred()


func _exit_tree() -> void:
	# Clean-up. Everything is null when the library was missing.
	var fs := EditorInterface.get_resource_filesystem()
	if fs.filesystem_changed.is_connected(_check_cues):
		fs.filesystem_changed.disconnect(_check_cues)
	if fs.sources_changed.is_connected(_on_sources_changed):
		fs.sources_changed.disconnect(_on_sources_changed)
	if fs.resources_reload.is_connected(_on_resources_reload):
		fs.resources_reload.disconnect(_on_resources_reload)
	if ProjectSettings.settings_changed.is_connected(_check_cues):
		ProjectSettings.settings_changed.disconnect(_check_cues)
	if cue_editor != null:
		cue_editor.disconnect_editor()
		remove_dock(cue_editor)
		cue_editor.queue_free()
		cue_editor = null
	if cue_export != null:
		remove_export_plugin(cue_export)
		cue_export = null
	cue_check = null

	_remove_audition()

	for inspector: EditorInspectorPlugin in [modulated_parameter_inspector, lfo_inspector, adsr_inspector]:
		if inspector != null:
			remove_inspector_plugin(inspector)

	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null

	if missing_library_dialog != null:
		missing_library_dialog.queue_free()
		missing_library_dialog = null


# The cue editor's part of the plugin. cue_editor is null without the library.
func _handles(object: Object) -> bool:
	return cue_editor != null and object is CueFile


func _edit(object: Object) -> void:
	if cue_editor != null and object is CueFile and not object.resource_path.is_empty() \
			and not "::" in object.resource_path:
		cue_editor.edit(object.resource_path)


# Ctrl+S, Save All and quitting with "Save".
func _save_external_data() -> void:
	if cue_editor == null:
		return
	for path: String in cue_editor.panel.save_all():
		push_warning("Cue editor: not saved: " + path)


func _get_unsaved_status(for_scene: String) -> String:
	if cue_editor == null or not for_scene.is_empty():
		return ""
	return cue_editor.unsaved_message()


func _report_missing_library() -> void:
	# No window in a headless run (CI, command-line import or export).
	if DisplayServer.get_name() == "headless":
		return

	missing_library_dialog = AcceptDialog.new()
	missing_library_dialog.title = "Godot Synth: native library missing"
	# Not exclusive: the editor may already show an exclusive window at startup.
	missing_library_dialog.exclusive = false

	var box: VBoxContainer = VBoxContainer.new()
	var message: Label = Label.new()
	message.text = "The Godot Synth native library is not loaded, so the addon is inactive.\n\n" \
			+ "Download a release (it includes the library) or build the library from source,\n" \
			+ "then restart the editor.\n\n" \
			+ "Other script errors that mention Godot Synth classes are expected\n" \
			+ "until the library is installed."
	box.add_child(message)
	box.add_child(_make_link("Releases page", RELEASES_URL))
	box.add_child(_make_link("Build instructions", BUILD_URL))
	missing_library_dialog.add_child(box)

	EditorInterface.get_base_control().add_child(missing_library_dialog)
	# Deferred so the editor window is ready to position the dialog.
	missing_library_dialog.popup_centered.call_deferred()


func _make_link(text: String, url: String) -> LinkButton:
	var link: LinkButton = LinkButton.new()
	link.text = text
	link.uri = url
	link.tooltip_text = url
	return link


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
	if cue_editor != null:
		cue_editor.panel.refresh_catalog()
