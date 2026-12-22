@tool
extends EditorProperty
# Editor for base_value and mod_amount, whose ranges depend on the parameter's
# limits and modulation type. base_value also gets the modulation range graph.

const InspectorMath := preload("inspector_math.gd")
const Refresh := preload("inspector_refresh.gd")
const ModulationGraph := preload("modulated_slider.gd")

var _property: String
var _slider := EditorSpinSlider.new()
var _graph: ModulationGraph
var _updating := false
var _held := false # The slider is being dragged.

func _init(property: String) -> void:
	_property = property
	_slider.flat = true
	_slider.value_changed.connect(_on_value_changed)
	_slider.grabbed.connect(_on_grabbed)
	_slider.ungrabbed.connect(_on_ungrabbed)
	# A click without movement opens the text field and never emits ungrabbed.
	_slider.value_focus_entered.connect(_on_ungrabbed)
	add_child(_slider)
	add_focusable(_slider)

func _ready() -> void:
	if _property == "base_value":
		_graph = ModulationGraph.new(get_edited_object() as ModulatedParameter)
		add_child(_graph)
		set_bottom_editor(_graph)

func _enter_tree() -> void:
	Refresh.watch(_refresh)

func _exit_tree() -> void:
	Refresh.unwatch(_refresh)

func _notification(what: int) -> void:
	# A hidden slider may never report the end of its drag.
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_held = false

func _on_grabbed() -> void:
	_held = true

func _on_ungrabbed() -> void:
	_held = false
	# Deferred: a right click restores the old value after this signal.
	_refresh.call_deferred()

func _refresh() -> void:
	if get_edited_object() != null:
		_update_property()

func _update_property() -> void:
	var parameter := get_edited_object() as ModulatedParameter
	var value: float = parameter.get(_property)
	var bounds := Vector2(parameter.mod_min, parameter.mod_max)
	if _property == "mod_amount":
		bounds = InspectorMath.amount_range(parameter.mod_type, parameter.mod_min, parameter.mod_max)
	var step := InspectorMath.step_for(bounds)
	bounds = InspectorMath.slider_bounds(Vector2(_slider.min_value, _slider.max_value),
			InspectorMath.fit_bounds(bounds, value, step), _held)
	# Changing the limits of a Range can change its value: don't write that back.
	_updating = true
	_slider.step = step
	_slider.min_value = bounds.x
	_slider.max_value = bounds.y
	_slider.set_value_no_signal(value)
	_slider.queue_redraw()
	_updating = false
	if _graph:
		_graph.queue_redraw()

func _set_read_only(value: bool) -> void:
	_slider.read_only = value

func _on_value_changed(value: float) -> void:
	if not _updating:
		emit_changed(get_edited_property(), value)
