@tool
extends RefCounted
# Calls a method after every inspector edit, undo and redo. The resources don't
# emit "changed" from all their setters (the audio thread calls some of them),
# so custom inspector controls can't rely on that signal.


static func watch(refresh: Callable) -> void:
	var undo_redo := EditorInterface.get_editor_undo_redo()
	undo_redo.history_changed.connect(refresh, CONNECT_DEFERRED)
	undo_redo.version_changed.connect(refresh, CONNECT_DEFERRED)
	EditorInterface.get_inspector().property_edited.connect(refresh.unbind(1), CONNECT_DEFERRED)


static func unwatch(refresh: Callable) -> void:
	var undo_redo := EditorInterface.get_editor_undo_redo()
	undo_redo.history_changed.disconnect(refresh)
	undo_redo.version_changed.disconnect(refresh)
	EditorInterface.get_inspector().property_edited.disconnect(refresh.unbind(1))
