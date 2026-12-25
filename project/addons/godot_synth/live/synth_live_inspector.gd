@tool
extends EditorInspectorPlugin
# Notes every SynthConfiguration the inspector shows, nested ones too. Adds nothing to it.

var _live: Node


func _init(p_live: Node) -> void:
	_live = p_live


func _can_handle(object: Object) -> bool:
	return object is SynthConfiguration


func _parse_begin(object: Object) -> void:
	_live.track(object as SynthConfiguration)
