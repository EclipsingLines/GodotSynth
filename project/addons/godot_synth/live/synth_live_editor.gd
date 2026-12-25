@tool
extends Node
# The editor's side of editing while the game runs: keeps an eye on the sounds that were inspected
# or saved and on the project's cues, and sends what changed to the running games. On by default;
# the editor setting "godot_synth/live_editing" turns it off.

const Game := preload("synth_live_game.gd")
const Debugger := preload("synth_live_debugger.gd")
const Tracker := preload("synth_live_inspector.gd")
const Check := preload("../cue/cue_editor_check.gd")
const Catalog := preload("../cue/cue_catalog.gd")

const SETTING := "godot_synth/live_editing"
# At most this often is a sound sent, in seconds.
const INTERVAL := 0.1
# The sounds inspected last are looked at every time, the others after an edit.
const RECENT := 4

var debugger := Debugger.new()
var inspector: EditorInspectorPlugin = Tracker.new(self)

var _sounds: Dictionary = {} # path -> {ref: WeakRef, seen: the snapshot last sent}
var _recent: Array[String] = []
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
	var path := config.resource_path
	if path.is_empty():
		return
	_recent.erase(path)
	_recent.push_front(path)
	if _recent.size() > RECENT:
		_recent.pop_back()
	var known: Dictionary = _sounds.get(path, {})
	if known.is_empty() or (known["ref"] as WeakRef).get_ref() != config:
		_sounds[path] = {"ref": weakref(config), "seen": Game.snapshot(config)}
		config.changed.connect(mark_dirty)


func resource_saved(resource: Resource) -> void:
	if resource is SynthConfiguration and not resource.resource_path.is_empty():
		if _sounds.has(resource.resource_path):
			mark_dirty()
		else:
			track(resource)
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
	var paths: Array = _sounds.keys() if _dirty else _recent.duplicate()
	_dirty = false
	for path: String in paths:
		if not _sounds.has(path):
			continue
		var config: SynthConfiguration = (_sounds[path]["ref"] as WeakRef).get_ref()
		if config == null:
			_sounds.erase(path)
			_recent.erase(path)
			continue
		var now := Game.snapshot(config)
		if now != _sounds[path]["seen"]:
			_sounds[path]["seen"] = now
			_send_sound(path, config)


# A game has just connected. It reads the files, which running the project saved.
func _start() -> void:
	_cues.clear()
	for path: String in Check.disk_cue_paths("res://"):
		_cues[path] = FileAccess.get_file_as_string(path).hash()


func _send_sound(path: String, config: SynthConfiguration) -> void:
	if not is_enabled() or not debugger.has_game():
		return
	var text := Game.serialize(config)
	if text.is_empty():
		push_warning("Godot Synth: could not send %s to the running game" % path)
	else:
		debugger.send("sound", path, text)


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
