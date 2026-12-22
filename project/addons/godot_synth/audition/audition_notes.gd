@tool
extends RefCounted
# Which input holds which note. A "source" names one finger: the mouse, one
# computer key, the Play button or one MIDI note.

var _held := {} # source -> {note: int, velocity: float, voice: Variant}


func has(source: String) -> bool:
	return _held.has(source)


func is_empty() -> bool:
	return _held.is_empty()


# False when the source already holds a note, as with key repeat.
func press(source: String, note: int, velocity: float, voice: Variant = null) -> bool:
	if _held.has(source):
		return false
	_held[source] = {"note": note, "velocity": velocity, "voice": voice}
	return true


# The voice the source held, or null when it held none.
func release(source: String) -> Variant:
	var entry: Dictionary = _held.get(source, {})
	_held.erase(source)
	return entry.get("voice")


func note_of(source: String) -> int:
	return _held[source].note if _held.has(source) else -1


func sources(prefix: String = "") -> Array[String]:
	var found: Array[String] = []
	for source: String in _held:
		if source.begins_with(prefix):
			found.append(source)
	return found


func notes() -> Array[int]:
	var found: Array[int] = []
	for entry: Dictionary in _held.values():
		if not found.has(entry.note):
			found.append(entry.note)
	return found


func entry(source: String) -> Dictionary:
	return _held.get(source, {})


func clear() -> void:
	_held.clear()
