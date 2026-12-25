@tool
extends Node
# The editor's side of editing while the game runs: keeps an eye on the sounds that were inspected
# or saved and on the project's cues, and sends what changed to the running games. On by default;
# the editor setting "godot_synth/live_editing" turns it off.

const Game := preload("synth_live_game.gd")
const Debugger := preload("synth_live_debugger.gd")
const Inspector := preload("synth_live_inspector.gd")
const Tracker := preload("synth_live_tracker.gd")
const Check := preload("../cue/cue_editor_check.gd")
const Catalog := preload("../cue/cue_catalog.gd")

const SETTING := "godot_synth/live_editing"
# At most this often is a sound sent, in seconds.
const INTERVAL := 0.1

var debugger := Debugger.new()
var inspector: EditorInspectorPlugin = Inspector.new(self)

var _tracker := Tracker.new(mark_dirty)
var _cues: Dictionary = {} # path -> hash of the text last seen
var _dirty := false
var _wait := 0.0
var _had_game := false


func _init() -> void:
	name = "SynthLiveEditor"
	process_mode = Node.PROCESS_MODE_ALWAYS


static func is_enabled() -> bool:
	var settings := EditorInterface.get_editor_settings()
	return not settings.has_setting(SETTING) or bool(settings.get_setting(SETTING))


static func register_setting() -> void:
	var settings := EditorInterface.get_editor_settings()
	if not settings.has_setting(SETTING):
		settings.set_setting(SETTING, true)
	settings.set_initial_value(SETTING, true, false)


# Something may have been edited.
func mark_dirty(_unused: Variant = null) -> void:
	_dirty = true


# A sound the user looks at, from the moment it is shown.
func track(config: SynthConfiguration) -> void:
	_tracker.track(config)


func resource_saved(resource: Resource) -> void:
	if resource is SynthConfiguration and not resource.resource_path.is_empty():
		if _tracker.has(resource.resource_path):
			mark_dirty()
		else:
			_tracker.track(resource)
			_send_sound(resource.resource_path, resource)


func _process(delta: float) -> void:
	_wait -= delta
	if _wait > 0.0:
		return
	_wait = INTERVAL
	var has_game := is_enabled() and debugger.has_game()
	if has_game and not _had_game:
		_start()
	_had_game = has_game
	if not has_game:
		_dirty = false
		return
	for change: Array in _tracker.take_changes(_dirty):
		_send_sound(change[0], change[1])
	_dirty = false


# A game has just connected. It reads the files, which running the project saved.
func _start() -> void:
	_cues.clear()
	for path: String in Check.disk_cue_paths("res://"):
		_cues[path] = FileAccess.get_file_as_string(path).hash()


func _send_sound(path: String, config: SynthConfiguration) -> void:
	if is_enabled() and debugger.has_game():
		debugger.send("sound", path, Game.serialize(config))


# A .cue file was saved in the dock or changed outside. Nothing is sent for a text with errors:
# the dock and the output show them.
func check_cue(path: String) -> void:
	if not is_enabled() or not debugger.has_game() or not FileAccess.file_exists(path):
		return
	var source := FileAccess.get_file_as_string(path)
	if _cues.get(path) == source.hash():
		return
	_cues[path] = source.hash()
	if Check.error_lines(source, path, Catalog.load_project().validator_catalog()).is_empty():
		debugger.send("cue", path, source)


func check_cues() -> void:
	if not is_enabled() or not debugger.has_game():
		return
	for path: String in Check.disk_cue_paths("res://"):
		check_cue(path)
