@tool
extends RefCounted
# Waits until requests have stopped for `delay` seconds.

var delay: float
var _left := -1.0


func _init(p_delay: float) -> void:
	delay = p_delay


func request() -> void:
	_left = delay


func cancel() -> void:
	_left = -1.0


func is_pending() -> bool:
	return _left >= 0.0


# True once, when the wait is over.
func advance(delta: float) -> bool:
	if _left < 0.0:
		return false
	_left -= delta
	if _left > 0.0:
		return false
	_left = -1.0
	return true
