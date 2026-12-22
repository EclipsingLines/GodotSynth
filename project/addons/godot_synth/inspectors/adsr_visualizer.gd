@tool
extends Control
# Envelope graph with drag handles. Nothing is written while dragging: the
# release commits one undo action.

const InspectorMath := preload("inspector_math.gd")
const Refresh := preload("inspector_refresh.gd")

const PADDING := 10.0
const HANDLE_RADIUS := 4.0
const HIT_RADIUS := 10.0
const CURVE_STEPS := 16

var adsr: ADSR

var _handle := "" # Property being dragged, or "".
var _values := {} # Values at the start of the drag, with the dragged one updated.
var _start_value := 0.0
var _span := 0.0 # Time scale, frozen during a drag so the handle follows the mouse.
var _grab_offset := Vector2.ZERO
var _moved := false

func _init(p_adsr: ADSR) -> void:
	adsr = p_adsr
	custom_minimum_size = Vector2(0, 110)
	clip_contents = true

func _enter_tree() -> void:
	Refresh.watch(queue_redraw)

func _exit_tree() -> void:
	Refresh.unwatch(queue_redraw)

func _current_values() -> Dictionary:
	if _handle != "":
		return _values
	return {
		"attack": adsr.attack,
		"decay": adsr.decay,
		"sustain_level": adsr.sustain_level,
		"release": adsr.release,
	}

func _current_span() -> float:
	return _span if _handle != "" else InspectorMath.view_span(_current_values())

func _plot() -> Rect2:
	# The space below the plot holds the stage labels.
	var label_height := get_theme_default_font_size() + 4.0
	return Rect2(PADDING, PADDING, size.x - PADDING * 2.0, size.y - PADDING * 2.0 - label_height)

func _gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button and button.button_index == MOUSE_BUTTON_LEFT:
		if button.pressed:
			_start_drag(button.position)
		else:
			_end_drag()
		return
	var motion := event as InputEventMouseMotion
	if motion:
		if _handle != "":
			_drag_to(motion.position)
		else:
			var hovered := InspectorMath.pick_handle(motion.position,
					InspectorMath.handle_positions(_current_values(), _current_span(), _plot()), HIT_RADIUS * EditorInterface.get_editor_scale())
			mouse_default_cursor_shape = CURSOR_ARROW if hovered == "" else CURSOR_POINTING_HAND

func _start_drag(pos: Vector2) -> void:
	var values := _current_values()
	var span := InspectorMath.view_span(values)
	var positions := InspectorMath.handle_positions(values, span, _plot())
	var handle := InspectorMath.pick_handle(pos, positions, HIT_RADIUS * EditorInterface.get_editor_scale())
	if handle == "":
		return
	_values = values
	_span = span
	_handle = handle
	_start_value = values[handle]
	_grab_offset = positions[handle] - pos
	_moved = false
	accept_event()

func _drag_to(pos: Vector2) -> void:
	_values[_handle] = InspectorMath.value_from_position(_handle, pos + _grab_offset, _values, _span, _plot())
	_moved = true
	queue_redraw()
	accept_event()

func _end_drag() -> void:
	if _handle == "":
		return
	var property := _handle
	var value: float = _values[property]
	_handle = ""
	# A click without movement must not round the stored value.
	if _moved and not is_equal_approx(value, _start_value):
		var undo_redo := EditorInterface.get_editor_undo_redo()
		undo_redo.create_action("Drag ADSR %s" % property.capitalize(), UndoRedo.MERGE_DISABLE, adsr)
		undo_redo.add_do_property(adsr, property, value)
		undo_redo.add_undo_property(adsr, property, _start_value)
		undo_redo.commit_action()
	queue_redraw()
	accept_event()

# How far a stage has got at t (0..1), as ADSR::get_value curves it.
func _curve(type: int, t: float) -> float:
	match type:
		ADSR.EXPONENTIAL:
			return t * t
		ADSR.LOGARITHMIC:
			return sqrt(t)
	return t

func _draw() -> void:
	if not adsr:
		return
	var values := _current_values()
	var span := _current_span()
	var plot := _plot()
	var bounds := InspectorMath.stage_boundaries(values)
	var sustain: float = values.sustain_level
	
	draw_rect(plot, Color(0.2, 0.2, 0.2, 0.5))
	
	# Level at the start and end of each stage, and the curve between them.
	var levels: Array[float] = [0.0, 1.0, sustain, sustain, 0.0]
	var types: Array[int] = [adsr.attack_type, adsr.decay_type, ADSR.LINEAR, adsr.release_type]
	var line := PackedVector2Array([InspectorMath.to_pixel(0.0, 0.0, span, plot)])
	for stage in 4:
		for i in range(1, CURVE_STEPS + 1):
			var t := float(i) / CURVE_STEPS
			line.append(InspectorMath.to_pixel(lerpf(bounds[stage], bounds[stage + 1], t),
					lerpf(levels[stage], levels[stage + 1], _curve(types[stage], t)), span, plot))
	draw_polyline(line, Color.WHITE, 2.0)
	
	var positions := InspectorMath.handle_positions(values, span, plot)
	for handle: String in positions:
		var color := Color(0.2, 0.6, 1.0) if handle == _handle else Color.WHITE
		draw_circle(positions[handle], HANDLE_RADIUS * EditorInterface.get_editor_scale(), color)
	
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var times := InspectorMath.label_times(values)
	for stage in 4:
		var text: String = ["A", "D", "S", "R"][stage]
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var x := InspectorMath.to_pixel(times[stage], 0.0, span, plot).x - width / 2.0
		draw_string(font, Vector2(x, size.y - PADDING), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color.WHITE)
