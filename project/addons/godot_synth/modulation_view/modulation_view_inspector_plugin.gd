@tool
extends EditorInspectorPlugin
# Puts the modulation section under the play strip of every SynthConfiguration.

const Model := preload("modulation_view_model.gd")
const View := preload("modulation_view.gd")
const Undo := preload("modulation_view_undo.gd")
const Refresh := preload("../inspectors/inspector_refresh.gd")

var _undo_redo: EditorUndoRedoManager


func _init(undo_redo: EditorUndoRedoManager) -> void:
	_undo_redo = undo_redo


func _can_handle(object: Object) -> bool:
	return object is SynthConfiguration


func _parse_begin(object: Object) -> void:
	var config := object as SynthConfiguration
	var view := View.new(config, EditorInterface.get_editor_scale())
	var root := EditorInterface.get_edited_scene_root()
	view.read_only = Model.is_read_only(config, "" if root == null else root.scene_file_path)
	view.commit = Undo.record.bind(_undo_redo, config)
	# Deferred: the inspector is replaced, and this control with it.
	view.open_requested.connect(func(resource: Resource) -> void:
			EditorInterface.edit_resource.call_deferred(resource))
	view.tree_entered.connect(func() -> void: Refresh.watch(view.refresh))
	view.tree_exiting.connect(func() -> void: Refresh.unwatch(view.refresh))
	add_custom_control(view)
