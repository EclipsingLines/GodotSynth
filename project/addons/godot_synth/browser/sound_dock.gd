@tool
extends EditorDock
## The "Sounds" dock: sound_panel.gd, connected to the Godot editor. synth_plugin.gd
## adds it and passes the plugin's virtual calls on.

const PanelScript := preload("sound_panel.gd")
const Index := preload("sound_index.gd")

const METADATA_SECTION := "godot_synth_sounds"

var panel: PanelScript
var copy_dialog: EditorFileDialog
var _copy_source := ""


func _init() -> void:
	title = "Sounds"
	layout_key = "GodotSynthSounds"
	# Beside the FileSystem dock: the inspector stays in view to drag a sound onto.
	default_slot = EditorDock.DOCK_SLOT_LEFT_BR
	available_layouts = EditorDock.DOCK_LAYOUT_ALL
	panel = PanelScript.new(EditorInterface.get_editor_scale())
	panel.lister = _list_files
	panel.thumbnailer = _request_thumbnail
	panel.edit_requested.connect(_edit)
	panel.copy_requested.connect(_ask_copy)
	panel.reveal_requested.connect(_reveal)
	add_child(panel)

	copy_dialog = EditorFileDialog.new()
	copy_dialog.title = "Make a copy of the sound"
	copy_dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	copy_dialog.access = EditorFileDialog.ACCESS_RESOURCES
	# A copy never replaces a file, so there is nothing to confirm.
	copy_dialog.disable_overwrite_warning = true
	copy_dialog.add_filter("*.tres, *.res", "Resource")
	copy_dialog.file_selected.connect(_on_copy_chosen)
	add_child(copy_dialog)


## Connects to the editor. Call it once the dock is added.
func connect_editor() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(panel.files_changed)
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_changed)
	var state: Variant = EditorInterface.get_editor_settings().get_project_metadata(METADATA_SECTION, "view", {})
	if state is Dictionary:
		panel.set_view_state(state)
	panel.view_changed.connect(_store_view)


func disconnect_editor() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.disconnect(panel.files_changed)
	fs.sources_changed.disconnect(_on_sources_changed)
	fs.resources_reload.disconnect(_on_resources_changed)
	panel.view_changed.disconnect(_store_view)
	panel.stop()


func resource_saved(resource: Resource) -> void:
	panel.file_edited(resource.resource_path)


func _list_files() -> Array[Dictionary]:
	return Index.list_directory(EditorInterface.get_resource_filesystem().get_filesystem())


func _on_sources_changed(_exist: bool) -> void:
	panel.files_changed()


func _on_resources_changed(paths: PackedStringArray) -> void:
	for path: String in paths:
		panel.file_edited(path)


func _store_view() -> void:
	EditorInterface.get_editor_settings().set_project_metadata(METADATA_SECTION, "view", panel.get_view_state())


func _edit(path: String) -> void:
	var sound := load(path)
	if sound != null:
		EditorInterface.edit_resource(sound)


func _reveal(path: String) -> void:
	var files := EditorInterface.get_file_system_dock()
	# It may be a tab behind this one.
	files.make_visible()
	files.navigate_to_path(path)


func _ask_copy(source: String, proposed: String) -> void:
	_copy_source = source
	copy_dialog.current_path = proposed
	copy_dialog.popup_file_dialog()


func _on_copy_chosen(destination: String) -> void:
	var error := panel.make_copy(_copy_source, destination)
	if not error.is_empty():
		var alert := AcceptDialog.new()
		alert.title = "No copy made"
		alert.dialog_text = error
		alert.confirmed.connect(alert.queue_free)
		alert.canceled.connect(alert.queue_free)
		EditorInterface.popup_dialog_centered(alert)
		return
	var fs := EditorInterface.get_resource_filesystem()
	# A folder made for the copy is only found by a scan.
	if fs.get_filesystem_path(destination.get_base_dir()) == null:
		fs.scan()
	else:
		fs.update_file(destination)
	# A file of this name that was deleted may still be cached.
	ResourceLoader.load(destination, "", ResourceLoader.CACHE_MODE_REPLACE)
	_edit(destination)


# A recipe is drawn as its configuration at the recipe's note.
func _request_thumbnail(entry: Index.Entry, resource: Resource) -> void:
	var previewer := EditorInterface.get_resource_previewer()
	if entry.kind == Index.Kind.SOUND:
		previewer.queue_resource_preview(entry.path, self, "_on_preview", entry.path)
		return
	var recipe := resource as SynthSfxRecipe
	if recipe.configuration != null:
		var copy := recipe.configuration.duplicate() as SynthConfiguration
		copy.set_meta("synth_note", entry.note)
		previewer.queue_edited_resource_preview(copy, self, "_on_preview", entry.path)


func _on_preview(_source: String, preview: Texture2D, _small: Texture2D, path: Variant) -> void:
	panel.set_thumbnail(path, preview)
