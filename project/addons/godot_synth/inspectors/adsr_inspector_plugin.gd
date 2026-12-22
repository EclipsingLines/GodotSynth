@tool
extends EditorInspectorPlugin

const GraphProperty := preload("adsr_graph_property.gd")

func _can_handle(object: Object) -> bool:
	return object is ADSR

func _parse_property(object: Object, type: Variant.Type, name: String, hint_type: PropertyHint, hint_string: String, usage_flags: int, wide: bool) -> bool:
	# The graph goes above the first envelope field. It is added as a property
	# editor of "attack" so that it follows the inspector's read-only state.
	if name == "attack":
		# A blank label, or the inspector would write "Attack" across the graph.
		add_property_editor(name, GraphProperty.new(object as ADSR), false, " ")
	# The stock editors handle every property.
	return false
