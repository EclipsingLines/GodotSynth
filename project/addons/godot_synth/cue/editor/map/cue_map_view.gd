@tool
extends Control
## Draws the map of cue_map_model.gd as cue_map_layout.gd places it, in the theme's colours, and
## says what was pointed at. Zoomed out to fit `room` while the text stays readable, else it is as
## large as it needs and its ScrollContainer scrolls.

## A click: put the caret on this line of the text (1-based).
signal line_requested(line: int)
## A double click on a state's box.
signal state_requested(state: String)
## The theme changed: the model has to be measured and laid out again.
signal stale

const ModelScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_model.gd")
const LayoutScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_layout.gd")

const MIN_FIT := 0.7
const MIN_ZOOM := 0.3
const MAX_ZOOM := 2.0
const NEAR := 6.0

var model: Dictionary = {}
var layout: Dictionary = {}
## The size of the area it is seen in.
var room := Vector2.ZERO:
	set(value):
		if value != room:
			room = value
			_fit()
## 0: fit the room. Set with Ctrl and the wheel.
var zoom_override := 0.0
var zoom := 1.0
## The names of the state that is heard and of the one that waits, "" for none.
var lit := ""
var waiting := ""
## Bars until the switch, -1 without one.
var bars := -1.0

var _hover: Dictionary = {}   # as _at() returns it


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS   # the wheel goes on to the ScrollContainer


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and not model.is_empty():
		stale.emit()
	elif what == NOTIFICATION_MOUSE_EXIT and not _hover.is_empty():
		_hover = {}
		queue_redraw()


## `p_layout` is the model's, made beforehand; without one it is made here.
func show_model(p_model: Dictionary, p_layout: Dictionary = {}) -> void:
	model = p_model
	_hover = {}
	layout = p_layout
	if layout.is_empty() and not model.is_empty():
		layout = LayoutScript.make(model, get_theme_default_font(), _font_size(), get_theme_default_base_scale())
	_fit()


## The same picture with new line numbers.
func set_lines(p_model: Dictionary) -> void:
	model = p_model


## The sizes of a model's texts in this view's font, for LayoutScript.place().
func measure(p_model: Dictionary) -> Dictionary:
	return LayoutScript.measure(p_model, get_theme_default_font(), _font_size(), get_theme_default_base_scale())


## Lights the state that is heard and marks the one that waits.
func set_live(p_lit: String, p_waiting: String, p_bars: float) -> void:
	p_bars = snappedf(p_bars, 0.1)
	if p_lit == lit and p_waiting == waiting and p_bars == bars:
		return
	lit = p_lit
	waiting = p_waiting
	bars = p_bars
	queue_redraw()


## What is at a point of this control: {kind: "node"|"edge"|"any", index, line}, or {}.
func at(point: Vector2) -> Dictionary:
	if layout.is_empty():
		return {}
	var p := (point - _origin()) / zoom
	for i: int in (layout["nodes"] as Array).size():
		if (layout["nodes"][i]["rect"] as Rect2).has_point(p):
			return {"kind": "node", "index": i, "line": model["nodes"][i]["line"]}
	for i: int in (layout["any"] as Array).size():
		var badge: Dictionary = layout["any"][i]
		if (badge["rect"] as Rect2).has_point(p):
			return {"kind": "any", "index": i, "line": _row_line(model["any"][i], badge["rect"], badge["rows"], p)}
	for i: int in (layout["edges"] as Array).size():
		var edge: Dictionary = layout["edges"][i]
		if (edge["label"] as Rect2).has_point(p):
			return {"kind": "edge", "index": i, "line": _row_line(model["edges"][i], edge["label"], edge["rows"], p)}
	var reach := NEAR * get_theme_default_base_scale() / zoom
	for i: int in (layout["edges"] as Array).size():
		var points: PackedVector2Array = layout["edges"][i]["points"]
		for k: int in points.size() - 1:
			if Geometry2D.get_closest_point_to_segment(p, points[k], points[k + 1]).distance_to(p) <= reach:
				return {"kind": "edge", "index": i, "line": model["edges"][i]["line"]}
	return {}


func _get_tooltip(point: Vector2) -> String:
	var found := at(point)
	match found.get("kind", ""):
		"node":
			return ModelScript.node_text(model["nodes"][found["index"]])
		"edge":
			return ModelScript.edge_text(model, model["edges"][found["index"]])
		"any":
			return ModelScript.edge_text(model, model["any"][found["index"]])
	return ""


func _gui_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null:
		var found := at(motion.position)
		if found.get("kind") != _hover.get("kind") or found.get("index") != _hover.get("index"):
			_hover = found
			mouse_default_cursor_shape = CURSOR_ARROW if found.is_empty() else CURSOR_POINTING_HAND
			queue_redraw()
		return
	var button := event as InputEventMouseButton
	if button == null or not button.pressed:
		return
	if button.ctrl_pressed and button.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var step := 1.15 if button.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.15
		zoom_override = clampf(zoom * step, MIN_ZOOM, MAX_ZOOM)
		_fit()
		accept_event()
		return
	if button.button_index != MOUSE_BUTTON_LEFT:
		return
	var found := at(button.position)
	if found.is_empty():
		return
	accept_event()
	if button.double_click and found["kind"] == "node":
		state_requested.emit(model["nodes"][found["index"]]["name"])
	else:
		line_requested.emit(found["line"])


func _fit() -> void:
	if layout.is_empty():
		custom_minimum_size = Vector2.ZERO
		queue_redraw()
		return
	var size_1: Vector2 = layout["size"]
	zoom = zoom_override
	if zoom <= 0.0:
		zoom = 1.0
		if room.x > 0.0 and room.y > 0.0:
			zoom = clampf(minf(room.x / size_1.x, room.y / size_1.y), MIN_FIT, 1.0)
	custom_minimum_size = (size_1 * zoom).floor()
	queue_redraw()


# In the middle where there is more room than the map needs.
func _origin() -> Vector2:
	return ((size - (layout["size"] as Vector2) * zoom) / 2.0).max(Vector2.ZERO).floor()


func _font_size() -> int:
	return get_theme_default_font_size()


func _row_line(item: Dictionary, rect: Rect2, rows: Array, point: Vector2) -> int:
	var row := clampi(int((point.y - rect.position.y) / float(layout["line_height"])), 0, rows.size() - 1)
	var reason: int = rows[row]["reason"]
	return item["line"] if reason < 0 else item["reasons"][reason]["line"]


func _theme_color(name: String, fallback: Color) -> Color:
	return get_theme_color(name, "Editor") if has_theme_color(name, "Editor") else fallback


func _draw() -> void:
	if layout.is_empty():
		return
	var scale := get_theme_default_base_scale()
	var ink := get_theme_color("font_color", "Label")
	var light := ink.get_luminance() < 0.5
	var paper := _theme_color("base_color", Color(0.95, 0.95, 0.95) if light else Color(0.16, 0.17, 0.2))
	var accent := _theme_color("accent_color", Color(0.1, 0.45, 0.85) if light else Color(0.44, 0.73, 0.98))
	var warning := _theme_color("warning_color", Color(0.65, 0.42, 0.0) if light else Color(1.0, 0.87, 0.4))
	var font := get_theme_default_font()
	var font_size := _font_size()
	# Arrows of what is pointed at stay as they are, the others step back.
	var focus: Array[int] = []
	if not _hover.is_empty():
		for i: int in (model["edges"] as Array).size():
			var edge: Dictionary = model["edges"][i]
			if (_hover["kind"] == "edge" and _hover["index"] == i) \
					or (_hover["kind"] == "node" and _hover["index"] in [edge["from"], edge["to"]]):
				focus.append(i)

	draw_set_transform(_origin(), 0.0, Vector2(zoom, zoom))
	var names: Array = model["nodes"].map(func(node: Dictionary) -> String: return node["name"])
	for i: int in (layout["edges"] as Array).size():
		var edge: Dictionary = model["edges"][i]
		var switching: bool = names[edge["from"]] == lit and names[edge["to"]] == waiting
		var color := Color(ink, 0.55)
		if switching:
			color = warning
		elif i in focus:
			color = accent
		elif not focus.is_empty():
			color = Color(ink, 0.18)
		var points: PackedVector2Array = layout["edges"][i]["points"]
		draw_polyline(points, color, (3.0 if switching or i in focus else 1.5) * scale, true)
		_draw_head(points, color, scale)
	for i: int in (layout["any"] as Array).size():
		var badge: Dictionary = layout["any"][i]
		# Not where the switch that waits has an arrow of its own.
		var to: int = model["any"][i]["to"]
		var switching: bool = names[to] == waiting and not model["edges"].any(func(e: Dictionary) -> bool:
			return e["to"] == to and names[e["from"]] == lit)
		var color := warning if switching else Color(ink, 0.55)
		draw_polyline(badge["points"], color, 1.5 * scale, true)
		_draw_head(badge["points"], color, scale)
		_draw_rows(badge["rect"], badge["rows"], font, font_size, ink, paper, color, 1.0)
	for i: int in (layout["edges"] as Array).size():
		var item: Dictionary = layout["edges"][i]
		var strong := i in focus
		_draw_rows(item["label"], item["rows"], font, font_size, ink, paper,
				accent if strong else Color.TRANSPARENT, 1.0 if strong or focus.is_empty() else 0.3)
	for i: int in (layout["nodes"] as Array).size():
		_draw_node(i, font, font_size, scale, ink, paper, accent, warning)
	draw_set_transform(Vector2.ZERO)


func _draw_node(i: int, font: Font, font_size: int, scale: float, ink: Color, paper: Color, accent: Color, warning: Color) -> void:
	var node: Dictionary = model["nodes"][i]
	var rect: Rect2 = layout["nodes"][i]["rect"]
	var rows: PackedStringArray = layout["nodes"][i]["rows"]
	var is_lit: bool = node["name"] == lit
	var is_waiting: bool = node["name"] == waiting
	var box := StyleBoxFlat.new()
	box.set_corner_radius_all(int(5.0 * scale))
	box.bg_color = paper.blend(Color(accent, 0.4)) if is_lit else paper.blend(Color(ink, 0.08))
	box.border_color = accent if is_lit or (_hover.get("kind") == "node" and _hover["index"] == i) else Color(ink, 0.45)
	box.set_border_width_all(int(maxf(1.0, (3.0 if is_lit else 1.0) * scale)))
	draw_style_box(box, rect)
	if is_waiting:
		var ring := rect.grow(4.0 * scale)
		var corners := [ring.position, Vector2(ring.end.x, ring.position.y), ring.end, Vector2(ring.position.x, ring.end.y)]
		for k: int in 4:
			draw_dashed_line(corners[k], corners[(k + 1) % 4], warning, 2.0 * scale, 6.0 * scale)
	# The start: a dot with an arrow into the box.
	if node["initial"]:
		var tip := Vector2(rect.position.x, rect.position.y + 9.0 * scale)
		var from := tip + Vector2(-14.0, -9.0) * scale
		draw_circle(from, 3.5 * scale, ink)
		draw_line(from, tip, ink, 1.5 * scale, true)
		_draw_head(PackedVector2Array([from, tip]), ink, scale)
	var y := rect.position.y + 3.0 * scale + font.get_ascent(font_size)
	for k: int in rows.size():
		draw_string(font, Vector2(rect.position.x, y), rows[k], HORIZONTAL_ALIGNMENT_CENTER, rect.size.x,
				font_size, ink if k == 0 else Color(ink, 0.7))
		y += font.get_height(font_size)
	if is_waiting and bars >= 0.0:
		var text := "in %.1f bars" % bars
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x + 8.0 * scale
		# Below the box, clear of its name.
		var chip := Rect2(rect.get_center().x - width / 2.0, rect.end.y + 3.0 * scale, width, font.get_height(font_size))
		draw_rect(chip, paper)
		draw_rect(chip, warning, false, scale)
		draw_string(font, chip.position + Vector2(4.0 * scale, font.get_ascent(font_size)), text,
				HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, warning)


func _draw_head(points: PackedVector2Array, color: Color, scale: float) -> void:
	var tip := points[points.size() - 1]
	# Clipping at the box can leave the last points all but on top of each other.
	var from := points.size() - 2
	while from > 0 and points[from].distance_to(tip) < 2.0:
		from -= 1
	var back := (points[from] - tip).normalized() * 9.0 * scale
	draw_colored_polygon(PackedVector2Array([tip, tip + back.rotated(0.42), tip + back.rotated(-0.42)]), color)


func _draw_rows(rect: Rect2, rows: Array, font: Font, font_size: int, ink: Color, paper: Color, border: Color, alpha: float) -> void:
	draw_rect(rect, Color(paper, 0.92 * alpha))
	if border.a > 0.0:
		draw_rect(rect, border, false, get_theme_default_base_scale())
	var y := rect.position.y + font.get_ascent(font_size) + 2.0
	for row: Dictionary in rows:
		draw_string(font, Vector2(rect.position.x, y), row["text"], HORIZONTAL_ALIGNMENT_CENTER, rect.size.x,
				font_size, Color(ink, (0.65 if row["reason"] < 0 else 1.0) * alpha))
		y += font.get_height(font_size)
