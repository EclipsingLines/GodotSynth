@tool
extends Node
## What cue_controls.gd controls: one cue that is loaded and playing, or nothing. A target overrides
## these methods; the defaults are those of a target that plays nothing. They are named after the
## CuePlayer methods they usually forward to.
##
## Emit changed when playback starts, stops or another cue takes its place, so that the controls
## read the names again. Everything else (state, values, position) they read each frame.

signal changed


## True while a cue plays. The other getters only mean something then.
func is_active() -> bool:
	return false


func stop() -> void:
	pass


func get_state_names() -> PackedStringArray:
	return PackedStringArray()


func get_state() -> String:
	return ""


func get_pending_state() -> String:
	return ""


func set_state(_name: String) -> void:
	pass


func get_stinger_names() -> PackedStringArray:
	return PackedStringArray()


func stinger(_name: String) -> void:
	pass


func get_param_names() -> PackedStringArray:
	return PackedStringArray()


func get_param_range(_name: String) -> Vector2:
	return Vector2.ZERO


func get_param(_name: String) -> float:
	return 0.0


func set_param(_name: String, _value: float) -> void:
	pass


## Beats per minute.
func get_tempo() -> float:
	return 0.0


func get_beats_per_bar() -> int:
	return 4


## Position in bars from the start.
func get_position_cycles() -> float:
	return 0.0


func set_volume_db(_db: float) -> void:
	pass


## Notes that were not played because the program could not keep up.
func get_skipped_note_count() -> int:
	return 0
