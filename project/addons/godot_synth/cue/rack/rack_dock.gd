@tool
extends EditorDock
## The bottom dock "Instruments": rack_panel.gd, connected to the Godot editor.
## synth_plugin.gd adds it and passes the plugin's virtual calls on.

const PanelScript = preload("res://addons/godot_synth/cue/rack/rack_panel.gd")

## Edits that were not saved when the plugin was turned off wait here.
const PENDING_PATH := "res://.godot/godot_synth_rack_unsaved.json"

var panel: PanelScript
var _on_saved: Callable


## [param on_saved] is called after the catalog file was written.
func _init(on_saved: Callable = Callable()) -> void:
	_on_saved = on_saved
	title = "Instruments"
	layout_key = "GodotSynthInstruments"
	default_slot = EditorDock.DOCK_SLOT_BOTTOM
	available_layouts = EditorDock.DOCK_LAYOUT_ALL
	panel = PanelScript.new(EditorInterface.get_editor_scale())
	panel.saved.connect(_on_catalog_saved)
	add_child(panel)


## Connects to the editor. Call it once the dock is added.
func connect_editor() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(panel.check_disk)
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_reload)
	ProjectSettings.settings_changed.connect(panel.load_project)
	panel.load_project()
	var stored: Variant = JSON.parse_string(FileAccess.get_file_as_string(PENDING_PATH)) \
			if FileAccess.file_exists(PENDING_PATH) else null
	if stored is Dictionary and panel.model.restore_pending(stored):
		DirAccess.remove_absolute(PENDING_PATH)
		panel.tell("Unsaved edits of the last session are back. Undo drops them.")


## Disconnects and stops the panel, keeping unsaved edits for the next session.
func disconnect_editor() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.disconnect(panel.check_disk)
	fs.sources_changed.disconnect(_on_sources_changed)
	fs.resources_reload.disconnect(_on_resources_reload)
	ProjectSettings.settings_changed.disconnect(panel.load_project)
	panel.flush()
	var pending := panel.model.pending()
	if not pending.is_empty():
		var file := FileAccess.open(PENDING_PATH, FileAccess.WRITE)
		if file != null:
			file.store_string(JSON.stringify(pending))
	panel.shutdown()


## Ctrl+S, Save All and quitting with "Save".
func save() -> void:
	var error := panel.save()
	if not error.is_empty():
		push_warning("Instruments: not saved: " + error)


func _on_catalog_saved(path: String) -> void:
	if path.begins_with("res://"):
		EditorInterface.get_resource_filesystem().update_file(path)
	if _on_saved.is_valid():
		_on_saved.call()


func _on_sources_changed(_exist: bool) -> void:
	panel.check_disk()


func _on_resources_reload(_paths: PackedStringArray) -> void:
	panel.check_disk()
	panel.sounds_changed()
