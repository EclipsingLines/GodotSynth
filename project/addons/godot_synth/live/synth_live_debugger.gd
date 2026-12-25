@tool
extends EditorDebuggerPlugin
# The editor's end of the debugger link to the running games.


# True while a game run from the editor is connected.
func has_game() -> bool:
	for session: EditorDebuggerSession in get_sessions():
		if session.is_active():
			return true
	return false


func send(message: String, path: String, content: Variant) -> void:
	for session: EditorDebuggerSession in get_sessions():
		if session.is_active():
			session.send_message("godot_synth:" + message, [path, content])
