@tool
extends EditorPlugin

const RELEASES_URL: String = "https://github.com/EclipsingLines/GodotSynth/releases"
const BUILD_URL: String = "https://github.com/EclipsingLines/GodotSynth#building-from-source"
const BAKE_MENU: String = "Bake synth sounds"

var modulated_parameter_inspector: EditorInspectorPlugin
var lfo_inspector: EditorInspectorPlugin
var adsr_inspector: EditorInspectorPlugin
var sfx_inspector: EditorInspectorPlugin
var bake_inspector: EditorInspectorPlugin
var variations_inspector: EditorInspectorPlugin
var effect_rack_inspector: EditorInspectorPlugin
var modulation_view_inspector: EditorInspectorPlugin
var missing_library_dialog: AcceptDialog
var cue_check
var cue_export
var audition
var audition_inspector
var cue_editor
var live_editor
var cue_audition_player
var instrument_rack
var sound_browser
var missing_library_dock: EditorDock
var sound_thumbnails: EditorResourcePreviewGenerator
var _baking: bool = false


func _enter_tree() -> void:
	# The inspector scripts use the extension's classes, so they only parse when
	# the native library is loaded. Check before loading any of them.
	if not ClassDB.class_exists("AudioSynthPlayer"):
		_report_missing_library()
		_add_missing_library_dock()
		return

	# Create the inspector plugins
	modulated_parameter_inspector = load("res://addons/godot_synth/inspectors/modulated_parameter_inspector_plugin.gd").new()
	lfo_inspector = load("res://addons/godot_synth/inspectors/lfo_inspector_plugin.gd").new()
	adsr_inspector = load("res://addons/godot_synth/inspectors/adsr_inspector_plugin.gd").new()

	# Add the inspector plugins
	add_inspector_plugin(modulated_parameter_inspector)
	add_inspector_plugin(lfo_inspector)
	add_inspector_plugin(adsr_inspector)
	effect_rack_inspector = load("res://addons/godot_synth/effect_rack/effect_rack_inspector_plugin.gd").new(get_undo_redo())
	add_inspector_plugin(effect_rack_inspector)
	
	# The editor puts what a later plugin adds on top: added before the play strip and the
	# buttons, the modulation section sits under them
	modulation_view_inspector = load("res://addons/godot_synth/modulation_view/modulation_view_inspector_plugin.gd").new(get_undo_redo())
	add_inspector_plugin(modulation_view_inspector)
	
	# Waveform thumbnails for saved sounds
	sound_thumbnails = load("res://addons/godot_synth/thumbnails/sound_thumbnail_generator.gd").new()
	EditorInterface.get_resource_previewer().add_preview_generator(sound_thumbnails)
	
	_add_audition()
	
	sfx_inspector = load("res://addons/godot_synth/sfx/synth_sfx_recipe_inspector.gd").new()
	add_inspector_plugin(sfx_inspector)
	
	bake_inspector = load("res://addons/godot_synth/bake/bake_inspector_plugin.gd").new()
	add_inspector_plugin(bake_inspector)
	add_tool_menu_item(BAKE_MENU, _bake_all)
	
	variations_inspector = load("res://addons/godot_synth/variations/variations_inspector_plugin.gd").new()
	add_inspector_plugin(variations_inspector)
	
	load("res://addons/godot_synth/cue/cue_catalog.gd").register_project_setting()
	
	# Report errors in .cue files when they appear or are saved, and keep them in
	# first-run exports
	cue_check = load("res://addons/godot_synth/cue/cue_editor_check.gd").new()
	cue_export = load("res://addons/godot_synth/cue/cue_export_plugin.gd").new(cue_check)
	add_export_plugin(cue_export)
	
	# The bottom dock that edits .cue files
	# It plays for the dock, and is the plugin's own child: never part of a scene, and moving
	# the dock does not take it out of the tree.
	cue_audition_player = load("res://addons/godot_synth/cue/editor/cue_audition_player.gd").new()
	add_child(cue_audition_player)
	cue_editor = load("res://addons/godot_synth/cue/editor/cue_editor_dock.gd").new(cue_check, cue_audition_player)
	add_dock(cue_editor)
	cue_editor.connect_editor()
	cue_editor.record.inspector_player = audition
	
	# The dock for the project's cue instruments, tabbed beside the cue editor
	instrument_rack = load("res://addons/godot_synth/cue/rack/rack_dock.gd").new(_check_cues)
	add_dock(instrument_rack)
	instrument_rack.connect_editor()
	
	# Every sound of the project, to search, hear and drag onto a player
	sound_browser = load("res://addons/godot_synth/browser/sound_dock.gd").new()
	add_dock(sound_browser)
	sound_browser.connect_editor()
	
	_add_live_editing()
	
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(_check_cues)
	# An edit to a cue that is not loaded raises only this one
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_reload)
	resource_saved.connect(_on_resource_saved)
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
	if resource_saved.is_connected(_on_resource_saved):
		resource_saved.disconnect(_on_resource_saved)
	if ProjectSettings.settings_changed.is_connected(_check_cues):
		ProjectSettings.settings_changed.disconnect(_check_cues)
	_remove_live_editing()
	if sound_browser != null:
		sound_browser.disconnect_editor()
		remove_dock(sound_browser)
		sound_browser.queue_free()
		sound_browser = null
	if instrument_rack != null:
		instrument_rack.disconnect_editor()
		remove_dock(instrument_rack)
		instrument_rack.queue_free()
		instrument_rack = null
	if cue_editor != null:
		cue_editor.disconnect_editor()
		remove_dock(cue_editor)
		cue_editor.queue_free()
		cue_editor = null
	if cue_audition_player != null:
		cue_audition_player.stop()
		cue_audition_player.queue_free()
		cue_audition_player = null
	if missing_library_dock != null:
		remove_dock(missing_library_dock)
		missing_library_dock.queue_free()
		missing_library_dock = null
	if cue_export != null:
		remove_export_plugin(cue_export)
		cue_export = null
	if sound_thumbnails != null:
		EditorInterface.get_resource_previewer().remove_preview_generator(sound_thumbnails)
		sound_thumbnails = null

	cue_check = null

	_remove_audition()
	if bake_inspector != null:
		remove_tool_menu_item(BAKE_MENU)

	if variations_inspector != null:
		variations_inspector.close()
		remove_inspector_plugin(variations_inspector)
		variations_inspector = null

	for inspector: EditorInspectorPlugin in [modulated_parameter_inspector, lfo_inspector, adsr_inspector, sfx_inspector, bake_inspector,
			effect_rack_inspector, modulation_view_inspector]:
		if inspector != null:
			remove_inspector_plugin(inspector)

	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null
	sfx_inspector = null
	bake_inspector = null
	effect_rack_inspector = null
	modulation_view_inspector = null

	if missing_library_dialog != null:
		missing_library_dialog.queue_free()
		missing_library_dialog = null


# Called before the project or a scene is run: the game brings its own music.
func _build() -> bool:
	if cue_audition_player != null:
		cue_audition_player.stop()
	if cue_editor != null:
		cue_editor.timeline.stop()
		cue_editor.record.shutdown()
	if instrument_rack != null:
		instrument_rack.panel.stop()
	if sound_browser != null:
		sound_browser.panel.stop()
	return true


# The cue editor's part of the plugin. cue_editor is null without the library.
func _handles(object: Object) -> bool:
	return cue_editor != null and object is CueFile


func _edit(object: Object) -> void:
	if cue_editor != null and object is CueFile and not object.resource_path.is_empty() \
			and not "::" in object.resource_path:
		cue_editor.edit(object.resource_path)


# Ctrl+S, Save All and quitting with "Save".
func _save_external_data() -> void:
	if instrument_rack != null:
		instrument_rack.save()
	if cue_editor == null:
		return
	for path: String in cue_editor.panel.save_all():
		push_warning("Cue editor: not saved: " + path)


func _get_unsaved_status(for_scene: String) -> String:
	if cue_editor == null or not for_scene.is_empty():
		return ""
	var messages := PackedStringArray([cue_editor.unsaved_message(), instrument_rack.panel.unsaved_message()])
	return "\n\n".join(Array(messages).filter(func(text: String) -> bool: return not text.is_empty()))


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


# The Cue dock cannot work without the library; it says so where it would be.
func _add_missing_library_dock() -> void:
	if DisplayServer.get_name() == "headless":
		return
	missing_library_dock = EditorDock.new()
	missing_library_dock.title = "Cue"
	missing_library_dock.layout_key = "GodotSynthCue"
	missing_library_dock.default_slot = EditorDock.DOCK_SLOT_BOTTOM
	missing_library_dock.available_layouts = EditorDock.DOCK_LAYOUT_ALL
	var message: Label = Label.new()
	message.text = "The Godot Synth native library is not loaded, so cues cannot be edited or played here."
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	message.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	message.custom_minimum_size = Vector2(200.0, 80.0)
	missing_library_dock.add_child(message)
	add_dock(missing_library_dock)


func _make_link(text: String, url: String) -> LinkButton:
	var link: LinkButton = LinkButton.new()
	link.text = text
	link.uri = url
	link.tooltip_text = url
	return link


# Project > Tools: every saved SynthBake that is not up to date, a frame between them.
func _bake_all() -> void:
	if _baking:
		return
	_baking = true
	var run: GDScript = load("res://addons/godot_synth/bake/bake_run.gd")
	var files: PackedStringArray = load("res://addons/godot_synth/bake/synth_bake.gd").find_all()
	var baked := 0
	var failed := 0
	for path: String in files:
		await get_tree().process_frame
		var done: Dictionary = run.one(path, false, false)
		if done.result == run.Result.FAILED:
			failed += 1
			push_error("Bake: " + done.line)
		elif done.result == run.Result.BAKED:
			baked += 1
			print("Bake: " + done.line)
	print("Bake: %d found, %d baked, %d failed" % [files.size(), baked, failed])
	_baking = false


# Sends edits of sounds and cues to the game run from the editor.
func _add_live_editing() -> void:
	var script: GDScript = load("res://addons/godot_synth/live/synth_live_editor.gd")
	script.register_setting()
	live_editor = script.new()
	add_child(live_editor)
	add_debugger_plugin(live_editor.debugger)
	add_inspector_plugin(live_editor.inspector)
	var undo_redo := get_undo_redo()
	undo_redo.history_changed.connect(live_editor.mark_dirty)
	undo_redo.version_changed.connect(live_editor.mark_dirty)
	EditorInterface.get_inspector().property_edited.connect(live_editor.mark_dirty)
	cue_editor.panel.file_saved.connect(live_editor.check_cue)
	cue_editor.game.set_link(live_editor.debugger)


func _remove_live_editing() -> void:
	if live_editor == null:
		return
	var undo_redo := get_undo_redo()
	undo_redo.history_changed.disconnect(live_editor.mark_dirty)
	undo_redo.version_changed.disconnect(live_editor.mark_dirty)
	EditorInterface.get_inspector().property_edited.disconnect(live_editor.mark_dirty)
	cue_editor.panel.file_saved.disconnect(live_editor.check_cue)
	cue_editor.game.set_link(null)
	remove_inspector_plugin(live_editor.inspector)
	remove_debugger_plugin(live_editor.debugger)
	live_editor.queue_free()
	live_editor = null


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


# A saved patch may be one the playing cue uses.
func _on_resource_saved(resource: Resource) -> void:
	if sound_browser != null:
		sound_browser.resource_saved(resource)
	if live_editor != null:
		live_editor.resource_saved(resource)
	if instrument_rack != null:
		instrument_rack.panel.sounds_changed.call_deferred()
	if cue_editor != null:
		cue_editor.audition.check_instruments.call_deferred()


func _on_resources_reload(paths: PackedStringArray) -> void:
	if cue_check != null:
		cue_check.check_reloaded(paths)
	if live_editor != null:
		live_editor.check_cues()


func _check_cues() -> void:
	if live_editor != null:
		live_editor.check_cues()
	if cue_check != null:
		cue_check.check_project(EditorInterface.get_resource_filesystem())
	if cue_editor != null:
		cue_editor.panel.refresh_catalog()
		cue_editor.audition.check_instruments()
