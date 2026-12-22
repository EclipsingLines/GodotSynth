@tool
extends Control

const Refresh := preload("inspector_refresh.gd")

var lfo: LFO
var points: Array[Vector2] = []
var sample_count := 100 # Number of points to sample

func _init(p_lfo: LFO) -> void:
	lfo = p_lfo
	custom_minimum_size = Vector2(0, 80.0 * EditorInterface.get_editor_scale()) # Set minimum height
	_generate_points()

func _enter_tree() -> void:
	Refresh.watch(refresh)

func _exit_tree() -> void:
	Refresh.unwatch(refresh)

func refresh() -> void:
	_generate_points()
	queue_redraw()

func _generate_points() -> void:
	points.clear()
	
	if not lfo:
		return
	
	# Sample LFO over 1 second
	for i in sample_count:
		var time := float(i) / float(sample_count - 1) # 0 to 1 second
		var value := lfo.process(time)
		points.append(Vector2(time, value))

func _draw() -> void:
	if points.size() < 2:
		return
	
	var padding := 10.0 * EditorInterface.get_editor_scale()
	var plot := Rect2(Vector2(padding, padding), size - Vector2(padding, padding) * 2.0)
	
	# Draw background
	draw_rect(plot, Color(0.2, 0.2, 0.2, 0.5))
	
	# Draw center line (zero value)
	var center_y := plot.position.y + plot.size.y / 2.0
	draw_line(Vector2(plot.position.x, center_y), Vector2(plot.end.x, center_y), Color(0.5, 0.5, 0.5, 0.5))
	
	# Draw waveform (some shapes exceed -1..1, so clamp them into the plot)
	var line := PackedVector2Array()
	for point in points:
		var x := plot.position.x + point.x * plot.size.x
		# Map value from -1,1 to plot y coordinates (inverted)
		var y := center_y - clampf(point.y, -1.0, 1.0) * plot.size.y / 2.0
		line.append(Vector2(x, y))
	draw_polyline(line, Color.WHITE, 2.0 * EditorInterface.get_editor_scale())
