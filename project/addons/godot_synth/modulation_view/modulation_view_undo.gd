@tool
extends RefCounted
# One undo step of the modulation section, which may change several properties. As the
# effect rack's: the actions name only one of these, never a Resource.

const RackUndo := preload("../effect_rack/effect_rack_undo.gd")


# changes: [object, property, value, previous] each. undo_redo: the editor's
# EditorUndoRedoManager. context: the sound, which decides the history.
static func record(action: String, changes: Array, undo_redo: Object, context: Resource) -> void:
	var writer := RackUndo.new()
	undo_redo.create_action("Modulation: " + action, UndoRedo.MERGE_DISABLE, context)
	for change: Array in changes:
		undo_redo.add_do_method(writer, &"put", change[0], change[1], change[2])
		undo_redo.add_undo_method(writer, &"put", change[0], change[1], change[3])
	undo_redo.commit_action()
