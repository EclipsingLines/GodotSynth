@tool
extends EditorInspectorPlugin

const Visualizer := preload("adsr_visualizer.gd")

func _can_handle(object: Object) -> bool:
	return object is ADSR

func _parse_begin(object: Object) -> void:
	add_custom_control(Visualizer.new(object as ADSR))

func _parse_property(object: Object, type: Variant.Type, name: String, hint_type: PropertyHint, hint_string: String, usage_flags: int, wide: bool) -> bool:
	# The stock editors handle every property.
	return false
