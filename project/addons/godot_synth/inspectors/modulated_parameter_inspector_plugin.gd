@tool
extends EditorInspectorPlugin

const ParameterEditor := preload("modulated_parameter_editor.gd")

func _can_handle(object: Object) -> bool:
	return object is ModulatedParameter

func _parse_property(object: Object, type: Variant.Type, name: String, hint_type: PropertyHint, hint_string: String, usage_flags: int, wide: bool) -> bool:
	match name:
		"base_value", "mod_amount":
			add_property_editor(name, ParameterEditor.new(name))
			return true
		"mod_min", "mod_max":
			# The limits are set by the code that owns the parameter.
			return true
	# source, mod_type and invert_mod use the stock editors.
	return false
