@tool
extends RefCounted
# One undo step of the rack, in the history of its chain. The actions name only
# one of these: a Resource brings its own history along, and a new effect has no
# path yet, so the editor takes it for a part of the open scene and complains.


func put(object: Object, property: StringName, value: Variant) -> void:
	object.set(property, value)


# undo_redo: the editor's EditorUndoRedoManager. Static, so that it can be called
# when the controls that made the change are already gone.
static func record(action: String, object: Object, property: String, value: Variant,
		previous: Variant, undo_redo: Object, chain: EffectChain) -> void:
	var writer := new()
	undo_redo.create_action("Rack: " + action, UndoRedo.MERGE_DISABLE, chain)
	undo_redo.add_do_method(writer, &"put", object, property, value)
	undo_redo.add_undo_method(writer, &"put", object, property, previous)
	undo_redo.commit_action()
