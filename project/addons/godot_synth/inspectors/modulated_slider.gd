@tool
extends Control

const InspectorMath := preload("inspector_math.gd")

var parameter: ModulatedParameter

func _init(param: ModulatedParameter):
	parameter = param
	
	# Set minimum height for drawing the modulation range
	custom_minimum_size = Vector2(0, 50)

func _draw():
	# Get the control's rect
	var local_rect = Rect2(Vector2.ZERO, size)
	
	# Calculate the normalized positions
	var min_val = parameter.get_mod_min()
	var max_val = parameter.get_mod_max()
	var range_val = max_val - min_val
	
	# Get modulation parameters
	var base_value = parameter.get_base_value()
	var mod_amount = parameter.get_mod_amount()
	var mod_type = parameter.get_mod_type()
	var invert_mod = parameter.get_invert_mod()
	
	# Range that the result of get_value() covers. An LFO swings both ways.
	var mod_min: float = base_value
	var mod_max: float = base_value
	if parameter.source:
		var span := InspectorMath.modulation_span(base_value, mod_amount, mod_type, invert_mod, parameter.source is LFO, min_val, max_val)
		mod_min = span.x
		mod_max = span.y
	
	# Convert to normalized positions (0-1)
	var norm_min = (mod_min - min_val) / range_val if range_val > 0 else 0
	var norm_max = (mod_max - min_val) / range_val if range_val > 0 else 1
	var norm_base = clampf((base_value - min_val) / range_val, 0.0, 1.0) if range_val > 0 else 0.5
	
	# Calculate positions on the visualization
	var padding = 10 # Padding on both sides
	var usable_width = local_rect.size.x - (padding * 2)
	
	var min_x = padding + (norm_min * usable_width)
	var max_x = padding + (norm_max * usable_width)
	var base_x = padding + (norm_base * usable_width)
	
	# Draw background
	var bg_color = Color(0.2, 0.2, 0.2, 0.5)
	draw_rect(Rect2(padding, 5, usable_width, local_rect.size.y - 25), bg_color)
	
	# Draw the modulation range
	var mod_color = Color(0.2, 0.6, 1.0, 0.3) # Light blue with transparency
	draw_rect(Rect2(min_x, 5, max_x - min_x, local_rect.size.y - 25), mod_color)
	
	# Draw a line at the base value position
	draw_line(Vector2(base_x, 5), Vector2(base_x, local_rect.size.y - 20), Color.WHITE, 2)
	
	# Draw markers at 0%, 33%, 66%, and 100%
	var font = get_theme_default_font()
	var font_size = get_theme_default_font_size()
	var marker_positions = [0.0, 0.33, 0.66, 1.0]
	
	for pos in marker_positions:
		var marker_x = padding + (pos * usable_width)
		var marker_value = min_val + pos * range_val
		var marker_text = str(snappedf(marker_value, 0.01))
		
		# Draw tick mark
		draw_line(Vector2(marker_x, local_rect.size.y - 20), Vector2(marker_x, local_rect.size.y - 15), Color.WHITE, 1)
		
		# Draw value text
		var text_size = font.get_string_size(marker_text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
		draw_string(font, Vector2(clampf(marker_x - text_size.x / 2, 0.0, maxf(local_rect.size.x - text_size.x, 0.0)), local_rect.size.y - 5), marker_text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size, Color.WHITE)
