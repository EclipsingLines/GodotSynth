@tool
extends EditorDock
## The bottom dock "Cue": cue_editor_panel.gd, connected to the Godot editor.
## synth_plugin.gd adds it and passes the plugin's virtual calls on.

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const AuditionPlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const TimelineScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_panel.gd")
const MixScript = preload("res://addons/godot_synth/cue/editor/cue_mix_panel.gd")
const RecordScript = preload("res://addons/godot_synth/cue/editor/cue_record_panel.gd")
const MapScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_panel.gd")
const GameScript = preload("res://addons/godot_synth/live/synth_live_music_view.gd")

## Where the playback volume is kept, in the editor's settings for this project.
const VOLUME_KEY: Array[String] = ["godot_synth", "cue_volume_db"]
## And whether the words light up while it plays.
const LIGHTS_KEY: Array[String] = ["godot_synth", "cue_light_notes"]

const COLOR_SETTINGS: Dictionary = {
	"text": "text_color", "symbol": "symbol_color", "keyword": "keyword_color",
	"function": "function_color", "instrument": "engine_type_color", "scale": "user_type_color",
	"number": "number_color", "comment": "comment_color", "string": "string_color",
	"rest": "comment_color", "bracket": "symbol_color", "repeat": "control_flow_keyword_color",
	"alternation": "keyword_color", "probability": "number_color",
}

var panel: PanelScript
var audition: AuditionScript
var timeline: TimelineScript
var timeline_button: Button
var mix: MixScript
## The cue's states and the ways between them, beside the text.
var map: MapScript
var map_button: Button
## Records what is played on a keyboard into the text, above it.
var record: RecordScript
var record_button: Button
## What the music of the running game does. The plugin gives it the debugger link.
var game: GameScript
var game_button: Button
var _connected: bool = false
var _cue_check: RefCounted   # cue_editor_check.gd, shared with the plugin


func _init(cue_check: RefCounted = null, audition_player: AuditionPlayerScript = null) -> void:
	_cue_check = cue_check
	title = "Cue"
	layout_key = "GodotSynthCue"
	default_slot = EditorDock.DOCK_SLOT_BOTTOM
	available_layouts = EditorDock.DOCK_LAYOUT_ALL
	panel = PanelScript.new()
	panel.file_saved.connect(_on_file_saved)
	add_child(panel)
	if audition_player != null:
		audition = AuditionScript.new(panel, audition_player)
	timeline = TimelineScript.new(panel, audition)
	timeline_button = panel.set_alternate("Timeline", timeline)
	timeline_button.tooltip_text = "Show what the cue plays, hear it and export it, in place of the text."
	timeline.text_requested.connect(func() -> void: timeline_button.button_pressed = false)
	mix = MixScript.new(panel)
	game = GameScript.new()
	game_button = panel.set_alternate("Game", game)
	game_button.tooltip_text = "See and steer the music of the game that runs, in place of the text."
	map = MapScript.new(panel, audition, game)
	map_button = panel.set_beside("Map", map)
	map_button.tooltip_text = "Draw the cue's states and the ways between them, next to the text."
	record = RecordScript.new(panel, audition)
	record_button = panel.set_strip("Record", record)
	record_button.tooltip_text = "Record what you play on a keyboard into the cue."
	mix.line_requested.connect(func() -> void:
		timeline_button.button_pressed = false
		game_button.button_pressed = false)


## Connects to the editor. Call it once the dock is added.
func connect_editor() -> void:
	var files := EditorInterface.get_file_system_dock()
	files.files_moved.connect(panel.move_file)
	files.folder_moved.connect(panel.move_folder)
	files.file_removed.connect(_on_removed)
	files.folder_removed.connect(_on_removed)
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(panel.check_disk)
	fs.sources_changed.connect(_on_sources_changed)
	fs.resources_reload.connect(_on_resources_reload)
	EditorInterface.get_editor_settings().settings_changed.connect(_apply_editor_style)
	_connected = true
	_apply_editor_style()
	if audition != null:
		var settings := EditorInterface.get_editor_settings()
		audition.controls.set_volume_db(settings.get_project_metadata(VOLUME_KEY[0], VOLUME_KEY[1],
				audition.controls.DEFAULT_VOLUME_DB))
		audition.controls.volume_committed.connect(_on_volume_committed)
		audition.set_lights(bool(settings.get_project_metadata(LIGHTS_KEY[0], LIGHTS_KEY[1], true)))
		audition.lights_committed.connect(_on_lights_committed)


## Disconnects and stops the panel, keeping unsaved text for the next session.
func disconnect_editor() -> void:
	var files := EditorInterface.get_file_system_dock()
	files.files_moved.disconnect(panel.move_file)
	files.folder_moved.disconnect(panel.move_folder)
	files.file_removed.disconnect(_on_removed)
	files.folder_removed.disconnect(_on_removed)
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.disconnect(panel.check_disk)
	fs.sources_changed.disconnect(_on_sources_changed)
	fs.resources_reload.disconnect(_on_resources_reload)
	EditorInterface.get_editor_settings().settings_changed.disconnect(_apply_editor_style)
	_connected = false
	record.shutdown()
	map.shutdown()
	mix.shutdown()
	timeline.shutdown()
	panel.shutdown()


# The editor rewrites its text colours when the theme is rebuilt, which is after
# settings_changed.
func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and _connected:
		_apply_editor_style.call_deferred()


func _on_volume_committed(db: float) -> void:
	EditorInterface.get_editor_settings().set_project_metadata(VOLUME_KEY[0], VOLUME_KEY[1], db)


func _on_lights_committed(on: bool) -> void:
	EditorInterface.get_editor_settings().set_project_metadata(LIGHTS_KEY[0], LIGHTS_KEY[1], on)


func edit(path: String) -> void:
	if panel.open_file(path):
		make_visible()


func unsaved_message() -> String:
	var paths := panel.unsaved_paths()
	if paths.is_empty():
		return ""
	return "Save changes in these cue files before closing?\n" + "\n".join(paths)


func _on_file_saved(path: String) -> void:
	if not path.begins_with("res://"):
		return
	# The panel shows this file's errors, so the check on save keeps quiet.
	if _cue_check != null:
		_cue_check.mark_checked(path)
	EditorInterface.get_resource_filesystem().update_file(path)


# Deferred: the editor reports a removal while the file may still be there.
func _on_removed(_path: String) -> void:
	panel.check_disk.call_deferred()


func _on_sources_changed(_exist: bool) -> void:
	panel.check_disk()


func _on_resources_reload(_paths: PackedStringArray) -> void:
	panel.check_disk()


func _apply_editor_style() -> void:
	var settings := EditorInterface.get_editor_settings()
	var colors: Dictionary = {}
	for kind: String in COLOR_SETTINGS:
		var key: String = "text_editor/theme/highlighting/" + COLOR_SETTINGS[kind]
		if settings.has_setting(key):
			colors[kind] = settings.get_setting(key)
	var theme := EditorInterface.get_editor_theme()
	var style: Dictionary = {
		"error_icon": theme.get_icon("StatusError", "EditorIcons"),
		"warning_icon": theme.get_icon("StatusWarning", "EditorIcons"),
		"font": theme.get_font("source", "EditorFonts"),
		"font_size": theme.get_font_size("source_size", "EditorFonts"),
	}
	var background := "text_editor/theme/highlighting/background_color"
	# Only with a full set of colours, so that text never meets a wrong background.
	if colors.size() == COLOR_SETTINGS.size() and settings.has_setting(background):
		style["colors"] = colors
		style["background"] = settings.get_setting(background)
	panel.apply_style(style)
