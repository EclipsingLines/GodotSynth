@tool
extends RefCounted
# State of one drag on the ADSR graph. It doesn't touch the editor or the
# resource: the caller passes the current values in and writes the result of
# commit() itself, so tests/test_inspectors.gd can run it.
# "values" are the dictionaries described in inspector_math.gd.

const InspectorMath := preload("inspector_math.gd")

var handle := "" # Property being dragged, or "".
var values := {} # Values at the start of the drag, with the dragged one updated.
var span := 0.0 # Time scale, frozen during a drag so the handle follows the mouse.

var _start_values := {}
var _start_pos := Vector2.ZERO
var _grab_offset := Vector2.ZERO
var _threshold := 0.0
var _travelled := false # The pointer has moved far enough for this to be a drag.


func is_active() -> bool:
	return handle != ""


# Grabs the handle at pos, if there is one. A drag still open is dropped.
func start(pos: Vector2, current: Dictionary, plot: Rect2, hit_radius: float, threshold: float) -> bool:
	cancel()
	var view := InspectorMath.view_span(current)
	var positions := InspectorMath.handle_positions(current, view, plot)
	var picked := InspectorMath.pick_handle(pos, positions, hit_radius)
	if picked == "":
		return false
	handle = picked
	span = view
	values = current.duplicate()
	_start_values = current.duplicate()
	_start_pos = pos
	_grab_offset = (positions[picked] as Vector2) - pos
	_threshold = threshold
	_travelled = false
	return true


# button_held is false when the release never reached the graph.
func move(pos: Vector2, plot: Rect2, button_held: bool) -> void:
	if not is_active():
		return
	if not button_held:
		cancel()
		return
	if not _travelled and pos.distance_to(_start_pos) < _threshold:
		return
	_travelled = true
	var start_value: float = _start_values[handle]
	# Back where it started, the value is exactly the stored one, not a snapped one.
	var offset := pos - _start_pos
	if is_zero_approx(offset.y if handle == "sustain_level" else offset.x):
		values[handle] = start_value
		return
	# A time already above the range hint must not be cut down to it.
	values[handle] = InspectorMath.value_from_position(handle, pos + _grab_offset, values, span, plot,
			maxf(InspectorMath.MAX_TIME, start_value))


func cancel() -> void:
	handle = ""


# Drops the drag if the resource was changed by something else, such as an undo.
func cancel_if_changed(current: Dictionary) -> void:
	if is_active() and current != _start_values:
		cancel()


# Ends the drag. Returns {property, from, to}, or {} when there is nothing to write.
func commit(current: Dictionary) -> Dictionary:
	cancel_if_changed(current)
	if not is_active():
		return {}
	var property := handle
	handle = ""
	var from: float = _start_values[property]
	var to: float = values[property]
	if not _travelled or is_equal_approx(from, to):
		return {}
	return {"property": property, "from": from, "to": to}
