@tool
extends RefCounted
# The sounds the editor keeps an eye on, by the file they are in, and what each was last seen as.

const Game := preload("synth_live_game.gd")

# The sounds inspected last are looked at every time, the others after an edit.
const RECENT := 4

var _sounds: Dictionary = {} # path -> {ref: WeakRef, seen: the snapshot last taken}
var _recent: Array[String] = []
var _unsaved: Array[WeakRef] = [] # shown before they had a path
var _on_changed: Callable


func _init(p_on_changed: Callable) -> void:
	_on_changed = p_on_changed


func has(path: String) -> bool:
	return _sounds.has(path)


func track(config: SynthConfiguration) -> void:
	var path := config.resource_path
	if path.is_empty():
		if not _unsaved.any(func(ref: WeakRef) -> bool: return ref.get_ref() == config):
			_unsaved.append(weakref(config))
		return
	# "Save As" moves a sound: the file it was in is not edited with it.
	for other: String in _sounds.keys():
		if other != path and (_sounds[other]["ref"] as WeakRef).get_ref() == config:
			_forget(other)
	_recent.erase(path)
	_recent.push_front(path)
	if _recent.size() > RECENT:
		_recent.pop_back()
	var known: Dictionary = _sounds.get(path, {})
	if known.is_empty() or (known["ref"] as WeakRef).get_ref() != config:
		_sounds[path] = {"ref": weakref(config), "seen": Game.snapshot(config)}
		if not config.changed.is_connected(_on_changed):
			config.changed.connect(_on_changed)


# The sounds that differ from when they were last asked about, as [path, config]. `all`: every
# one is compared, not only those inspected last.
func take_changes(all: bool) -> Array[Array]:
	for ref: WeakRef in _unsaved.duplicate():
		var unsaved: SynthConfiguration = ref.get_ref()
		if unsaved == null or not unsaved.resource_path.is_empty():
			_unsaved.erase(ref)
			if unsaved != null:
				track(unsaved)
	for path: String in _sounds.keys():
		var config: SynthConfiguration = (_sounds[path]["ref"] as WeakRef).get_ref()
		if config == null:
			_forget(path)
		elif config.resource_path != path:
			_forget(path)
			track(config)
	var out: Array[Array] = []
	for path: String in (_sounds.keys() if all else _recent.duplicate()):
		var config: SynthConfiguration = (_sounds[path]["ref"] as WeakRef).get_ref()
		var now := Game.snapshot(config)
		if now != _sounds[path]["seen"]:
			_sounds[path]["seen"] = now
			out.append([path, config])
	return out


func _forget(path: String) -> void:
	_sounds.erase(path)
	_recent.erase(path)
