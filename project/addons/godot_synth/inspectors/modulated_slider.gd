@tool
extends Control

const InspectorMath := preload("inspector_math.gd")

var parameter: ModulatedParameter

func _init(param: ModulatedParameter) -> void:
	parameter = param

	# Set minimum height for drawing the modulation range
	custom_minimum_size = Vector2(0, 50.0 * EditorInterface.get_editor_scale())

func _draw() -> void:
	# Get the control's rect
	var local_rect := Rect2(Vector2.ZERO, size)
	var editor_scale := EditorInterface.get_editor_scale()

	# Calculate the normalized positions
	var min_val := parameter.mod_min
	var max_val := parameter.mod_max
	var range_val := max_val - min_val

	# Get modulation parameters
	var base_value := parameter.base_value

	# Range that the result of get_value() covers.
	var mod_min := base_value
	var mod_max := base_value
	if parameter.source:
		var span := InspectorMath.modulation_span(base_value, parameter.mod_amount, parameter.mod_type,
				parameter.invert_mod, InspectorMath.source_range(parameter.source), min_val, max_val)
		mod_min = span.x
		mod_max = span.y

	# Convert to normalized positions (0-1)
	var norm_min := (mod_min - min_val) / range_val if range_val > 0 else 0.0
	var norm_max := (mod_max - min_val) / range_val if range_val > 0 else 1.0
	var norm_base := clampf((base_value - min_val) / range_val, 0.0, 1.0) if range_val > 0 else 0.5

	# Calculate positions on the visualization
	var padding := 10.0 * editor_scale # Padding on both sides
	var usable_width := local_rect.size.x - padding * 2.0

	var min_x := padding + norm_min * usable_width
	var max_x := padding + norm_max * usable_width
	var base_x := padding + norm_base * usable_width

	var top := 5.0 * editor_scale
	var bar_height := local_rect.size.y - 25.0 * editor_scale
	var axis_y := local_rect.size.y - 20.0 * editor_scale

	# Draw background
	var bg_color := Color(0.2, 0.2, 0.2, 0.5)
	draw_rect(Rect2(padding, top, usable_width, bar_height), bg_color)

	# Draw the modulation range
	var mod_color := Color(0.2, 0.6, 1.0, 0.3) # Light blue with transparency
	draw_rect(Rect2(min_x, top, max_x - min_x, bar_height), mod_color)

	# Draw a line at the base value position
	draw_line(Vector2(base_x, top), Vector2(base_x, axis_y), Color.WHITE, 2.0 * editor_scale)

	# Draw markers at 0%, 33%, 66%, and 100%
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var marker_positions: Array[float] = [0.0, 0.33, 0.66, 1.0]

	for pos: float in marker_positions:
		var marker_x := padding + pos * usable_width
		var marker_value := min_val + pos * range_val
		var marker_text := str(snappedf(marker_value, 0.01))

		# Draw tick mark
		draw_line(Vector2(marker_x, axis_y), Vector2(marker_x, axis_y + 5.0 * editor_scale), Color.WHITE, editor_scale)

		# Draw value text
		var text_size := font.get_string_size(marker_text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
		var text_x := clampf(marker_x - text_size.x / 2.0, 0.0, maxf(local_rect.size.x - text_size.x, 0.0))
		draw_string(font, Vector2(text_x, local_rect.size.y - top), marker_text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size, Color.WHITE)
