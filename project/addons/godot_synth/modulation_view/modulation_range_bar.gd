@tool
extends Control
# The parameter's range, with what the source moves it over and the base value marked.

const Model := preload("modulation_view_model.gd")
const RackModel := preload("../effect_rack/effect_rack_model.gd")

var parameter: ModulatedParameter


func _init(p_parameter: ModulatedParameter, editor_scale: float) -> void:
	parameter = p_parameter
	custom_minimum_size = Vector2(40.0, 6.0) * editor_scale
	size_flags_horizontal = Control.SIZE_EXPAND_FILL


# Where a value of the parameter lies on the bar, 0 to 1.
func place(value: float) -> float:
	var low := parameter.mod_min
	var high := parameter.mod_max
	return RackModel.to_position(value, Vector2(low, high), low > 0.0 and high / low >= RackModel.LOG_RATIO)


func update() -> void:
	var span := Model.span(parameter)
	tooltip_text = "Moves between %s and %s (base %s, limits %s to %s)." % [Model.number(span.x),
			Model.number(span.y), Model.number(parameter.base_value), Model.number(parameter.mod_min),
			Model.number(parameter.mod_max)]
	queue_redraw()


func _draw() -> void:
	var span := Model.span(parameter)
	var from := place(span.x) * size.x
	var to := place(span.y) * size.x
	var accent := get_theme_color(&"accent_color", &"Editor") if has_theme_color(&"accent_color", &"Editor") \
			else Color(0.3, 0.65, 1.0)
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.5, 0.5, 0.5, 0.3))
	draw_rect(Rect2(from, 0.0, maxf(to - from, 2.0), size.y), accent)
	var base := place(parameter.base_value) * size.x
	draw_rect(Rect2(clampf(base - 1.0, 0.0, size.x - 2.0), 0.0, 2.0, size.y), Color.WHITE)
