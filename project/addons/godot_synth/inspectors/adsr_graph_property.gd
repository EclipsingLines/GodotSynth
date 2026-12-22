@tool
extends EditorProperty
# Holds the ADSR graph. Unlike a plain custom control, an EditorProperty is told
# when the inspector is read-only, as for resources of an instanced scene.

const Visualizer := preload("adsr_visualizer.gd")

var _graph: Visualizer

func _init(adsr: ADSR) -> void:
	_graph = Visualizer.new(adsr)
	add_child(_graph)
	# No name column: the graph takes the whole row.
	draw_background = false
	name_split_ratio = 0.0

func _set_read_only(value: bool) -> void:
	_graph.set_read_only(value)

func _update_property() -> void:
	_graph.refresh()
