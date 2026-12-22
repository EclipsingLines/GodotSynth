@tool
extends Control
# Envelope graph with drag handles. Nothing is written while dragging: the
# release commits one undo action.

const InspectorMath := preload("inspector_math.gd")
const Refresh := preload("inspector_refresh.gd")
const Drag := preload("adsr_drag.gd")

# Sizes in pixels at 100% editor scale.
const HEIGHT := 110.0
const PADDING := 10.0
const HANDLE_RADIUS := 4.0
const HIT_RADIUS := 10.0
# How far the pointer travels before a click becomes a drag.
const DRAG_THRESHOLD := 4.0
const CURVE_STEPS := 16

var adsr: ADSR

var _drag := Drag.new()
var _read_only := false

func _init(p_adsr: ADSR) -> void:
	adsr = p_adsr
	custom_minimum_size = Vector2(0, HEIGHT * EditorInterface.get_editor_scale())
	clip_contents = true

func _enter_tree() -> void:
	Refresh.watch(refresh)

func _exit_tree() -> void:
	_cancel_drag()
	Refresh.unwatch(refresh)

func _notification(what: int) -> void:
	# A hidden control never gets the button release.
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_cancel_drag()

func refresh() -> void:
	_drag.cancel_if_changed(_stored_values())
	queue_redraw()

func set_read_only(value: bool) -> void:
	_read_only = value
	if value:
		mouse_default_cursor_shape = CURSOR_ARROW
		_cancel_drag()

func _stored_values() -> Dictionary:
	return {
		"attack": adsr.attack,
		"decay": adsr.decay,
		"sustain_level": adsr.sustain_level,
		"release": adsr.release,
	}

func _current_values() -> Dictionary:
	return _drag.values if _drag.is_active() else _stored_values()

func _current_span() -> float:
	return _drag.span if _drag.is_active() else InspectorMath.view_span(_stored_values())

func _plot() -> Rect2:
	# The space below the plot holds the stage labels.
	var padding := PADDING * EditorInterface.get_editor_scale()
	var label_height := get_theme_default_font_size() + 4.0 * EditorInterface.get_editor_scale()
	return Rect2(padding, padding, size.x - padding * 2.0, size.y - padding * 2.0 - label_height)

func _gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button:
		if button.button_index == MOUSE_BUTTON_LEFT:
			if button.pressed:
				_start_drag(button.position)
			else:
				_end_drag()
		elif button.button_index == MOUSE_BUTTON_RIGHT and button.pressed and _drag.is_active():
			_cancel_drag()
			accept_event()
		return
	var motion := event as InputEventMouseMotion
	if motion:
		if _drag.is_active():
			_drag.move(motion.position, _plot(), motion.button_mask & MOUSE_BUTTON_MASK_LEFT != 0)
			queue_redraw()
			accept_event()
		elif not _read_only:
			var hovered := InspectorMath.pick_handle(motion.position,
					InspectorMath.handle_positions(_current_values(), _current_span(), _plot()), HIT_RADIUS * EditorInterface.get_editor_scale())
			mouse_default_cursor_shape = CURSOR_ARROW if hovered == "" else CURSOR_POINTING_HAND

# Escape cancels a drag. The graph has no keyboard focus, so _gui_input misses it.
func _input(event: InputEvent) -> void:
	if _drag.is_active() and event.is_action_pressed("ui_cancel"):
		_cancel_drag()
		get_viewport().set_input_as_handled()

func _start_drag(pos: Vector2) -> void:
	_cancel_drag()
	if _read_only:
		return
	var editor_scale := EditorInterface.get_editor_scale()
	if _drag.start(pos, _stored_values(), _plot(), HIT_RADIUS * editor_scale, DRAG_THRESHOLD * editor_scale):
		queue_redraw()
		accept_event()

func _cancel_drag() -> void:
	if _drag.is_active():
		_drag.cancel()
		queue_redraw()

func _end_drag() -> void:
	if not _drag.is_active():
		return
	var change := _drag.commit(_stored_values())
	if not change.is_empty():
		var property: String = change.property
		var undo_redo := EditorInterface.get_editor_undo_redo()
		undo_redo.create_action("Drag ADSR %s" % property.capitalize(), UndoRedo.MERGE_DISABLE, adsr)
		undo_redo.add_do_property(adsr, property, change.to)
		undo_redo.add_undo_property(adsr, property, change.from)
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
	draw_polyline(line, Color.WHITE, 2.0 * EditorInterface.get_editor_scale())
	
	var positions := InspectorMath.handle_positions(values, span, plot)
	for handle: String in positions:
		var color := Color(0.2, 0.6, 1.0) if handle == _drag.handle else Color.WHITE
		draw_circle(positions[handle], HANDLE_RADIUS * EditorInterface.get_editor_scale(), color)
	
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var times := InspectorMath.label_times(values)
	for stage in 4:
		var text: String = ["A", "D", "S", "R"][stage]
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var x := InspectorMath.to_pixel(times[stage], 0.0, span, plot).x - width / 2.0
		draw_string(font, Vector2(x, size.y - PADDING * EditorInterface.get_editor_scale()), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color.WHITE)
