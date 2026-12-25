@tool
extends EditorInspectorPlugin
# Shows the effects of an EffectChain as a rack of cards.

const RackProperty := preload("effect_rack_property.gd")

var _undo_redo: EditorUndoRedoManager


func _init(undo_redo: EditorUndoRedoManager) -> void:
	_undo_redo = undo_redo


func _can_handle(object: Object) -> bool:
	return object is EffectChain


func _parse_property(object: Object, _type: Variant.Type, name: String, _hint_type: PropertyHint,
		_hint_string: String, _usage_flags: int, _wide: bool) -> bool:
	if name != "effects":
		return false
	add_property_editor(name, RackProperty.new(_undo_redo, object as EffectChain), false, "Effects")
	return true
