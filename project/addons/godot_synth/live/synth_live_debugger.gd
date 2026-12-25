@tool
extends EditorDebuggerPlugin
# The editor's end of the debugger link to the running games.

## A game answered the Cue dock's "Game" view.
signal music_received(session_id: int, message: String, data: Array)


# True while a game run from the editor is connected.
func has_game() -> bool:
	return not active_sessions().is_empty()


func active_sessions() -> Array[int]:
	var out: Array[int] = []
	var all := get_sessions()
	for id: int in all.size():
		if (all[id] as EditorDebuggerSession).is_active():
			out.append(id)
	return out


# Stopped at a breakpoint or an error.
func is_breaked(session_id: int) -> bool:
	return get_session(session_id).is_breaked()


func send(message: String, path: String, content: Variant) -> void:
	for id: int in active_sessions():
		send_to(id, message, [path, content])


func send_to(session_id: int, message: String, data: Array) -> void:
	get_session(session_id).send_message("godot_synth:" + message, data)


func _has_capture(capture: String) -> bool:
	return capture == "godot_synth"


func _capture(message: String, data: Array, session_id: int) -> bool:
	music_received.emit(session_id, message, data)
	return true
