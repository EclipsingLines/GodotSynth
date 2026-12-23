@tool
extends Control
## A small picture of a control's response: what a cue writes (across) against the value the sound
## gets (up), as CueCatalog.map_control_value gives it.

var _values := PackedFloat32Array()
var _scale: float


func _init(p_scale: float = 1.0) -> void:
	_scale = p_scale
	custom_minimum_size = Vector2(56.0, 32.0) * _scale
	size_flags_horizontal = Control.SIZE_SHRINK_BEGIN


func show_control(catalog: CueCatalog, instrument: String, control: String) -> void:
	_values.clear()
	if control in catalog.control_names(instrument):
		var range_in := catalog.control_range(instrument, control)
		for i in 33:
			_values.append(catalog.map_control_value(instrument, control, lerpf(range_in.x, range_in.y, i / 32.0)))
	queue_redraw()


func values() -> PackedFloat32Array:
	return _values


func _draw() -> void:
	var color := get_theme_color("font_color", "Label")
	draw_rect(Rect2(Vector2.ZERO, size), Color(color, 0.08))
	if _values.is_empty():
		return
	var low := _values[0]
	var high := _values[0]
	for value in _values:
		low = minf(low, value)
		high = maxf(high, value)
	var points := PackedVector2Array()
	var inset := 2.0 * _scale
	for i in _values.size():
		var up := 0.5 if high == low else (_values[i] - low) / (high - low)
		points.append(Vector2(lerpf(inset, size.x - inset, i / float(_values.size() - 1)),
				lerpf(size.y - inset, inset, up)))
	draw_polyline(points, color, _scale)
