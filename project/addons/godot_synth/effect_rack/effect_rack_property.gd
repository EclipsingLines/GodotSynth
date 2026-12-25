@tool
extends EditorProperty
# The rack as the editor of EffectChain.effects. Changes go to the editor's undo
# directly: most are on an effect or a parameter, not on the chain.

const View := preload("effect_rack_view.gd")
const Refresh := preload("../inspectors/inspector_refresh.gd")

var _undo_redo: EditorUndoRedoManager
var _view: View


func _init(undo_redo: EditorUndoRedoManager, chain: EffectChain) -> void:
	_undo_redo = undo_redo
	_view = View.new(chain, EditorInterface.get_editor_scale())
	_view.commit = _commit
	# Deferred: the inspector is replaced, and this control with it.
	_view.open_requested.connect(func(resource: Resource) -> void:
			EditorInterface.edit_resource.call_deferred(resource))
	add_child(_view)
	set_bottom_editor(_view)


func _enter_tree() -> void:
	Refresh.watch(_view.refresh)


func _exit_tree() -> void:
	Refresh.unwatch(_view.refresh)


func _update_property() -> void:
	_view.refresh()


func _set_read_only(value: bool) -> void:
	_view.read_only = value


func _commit(action: String, object: Object, property: String, value: Variant, previous: Variant) -> void:
	# What has no file of its own belongs where the chain belongs.
	var context: Object = _view.chain if object is Resource and object.resource_path.is_empty() else null
	_undo_redo.create_action("Rack: " + action, UndoRedo.MERGE_DISABLE, context)
	_undo_redo.add_do_property(object, property, value)
	_undo_redo.add_undo_property(object, property, previous)
	_undo_redo.commit_action()
