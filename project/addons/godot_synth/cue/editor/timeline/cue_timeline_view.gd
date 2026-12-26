@tool
extends Control
## Draws the model of cue_timeline_model.gd as a piano roll with a ruler, the states and a row for
## the scenario's markers. Only what is in view is drawn.
##
## The wheel zooms around the pointer, Shift+wheel or a drag scrolls. It asks for changes to the
## markers by signal and changes none itself.

const ModelScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")

## A click that was not a drag, at a time in cycles.
signal seek_requested(cycle: float)
## A double click on a note that says where in the text it comes from (CueHap.from).
signal source_requested(from: PackedInt32Array)
## A click in the empty part of the marker row. `at` is snapped to a beat.
signal add_requested(at: float, screen_position: Vector2)
signal move_requested(index: int, at: float)
signal edit_requested(index: int, screen_position: Vector2)
signal remove_requested(index: int)

const MIN_PPC := 4.0
const MAX_PPC := 2000.0
const GUTTER := 72.0
const RULER := 15.0
const STATES := 15.0
const MARKERS := 18.0
const DRUM_HEIGHT := 12.0
const PITCHED_HEIGHT := 22.0
const DRAG_DISTANCE := 4.0
## The narrowest note that gets a mark at its start, in pixels.
const MARK_FROM := 4.0

var model: Dictionary = {}
var markers: Array = []
## One text per marker, "" where it is fine (see ModelScript.marker_problem()).
var problems: PackedStringArray = []
## The length the scenario asks for, while there is no model or it is out of date.
var bars: int = 16
var beats: int = 4
## Pixels per cycle. 0: fit the whole length on the next draw.
var pixels_per_cycle: float = 0.0
var scroll := Vector2.ZERO   # x in cycles, y in pixels
## Drawn by a child of its own, so that playing does not draw the notes again each frame.
var playhead: float = 0.0:
	set(value):
		if value != playhead:
			playhead = value
			_head.queue_redraw()
var selected: int = -1
## What the last draw made, for tests: a {lane, note, rect, outlined} per note and the state names.
var drawn: Array[Dictionary] = []
var drawn_states: PackedStringArray = []
## The filled rectangles the last draw made for notes, in order: [rect, colour].
var painted: Array[Array] = []

var _head := Control.new()
var _lanes: Array = []   # [top, height] per lane, before scrolling
var _lanes_height: float = 0.0
var _press: Vector2
var _pressing: bool = false
var _dragging: bool = false
var _drag_marker: int = -1
var _scroll_at_press: Vector2


func _init() -> void:
	clip_contents = true
	focus_mode = Control.FOCUS_CLICK
	custom_minimum_size = Vector2(200, 90)
	_head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_head.set_anchors_preset(Control.PRESET_FULL_RECT)
	_head.draw.connect(_draw_head)
	add_child(_head)


func _draw_head() -> void:
	var x := x_of(playhead)
	if x >= gutter():
		_head.draw_line(Vector2(x, 0), Vector2(x, size.y), _colors()["accent"], 2.0)


func set_model(value: Dictionary) -> void:
	model = value
	beats = int(model.get("beats", beats))
	_layout()
	queue_redraw()


func set_markers(value: Array, value_problems: PackedStringArray) -> void:
	markers = value
	problems = value_problems
	selected = mini(selected, markers.size() - 1)
	queue_redraw()


func length() -> float:
	return maxf(float(model.get("length", 0.0)), float(bars))


func scale_factor() -> float:
	return maxf(1.0, get_theme_default_font_size() / 16.0)


func gutter() -> float:
	return GUTTER * scale_factor()


func header() -> float:
	return (RULER + STATES + MARKERS) * scale_factor()


func x_of(cycle: float) -> float:
	return gutter() + (cycle - scroll.x) * _ppc()


func cycle_at(x: float) -> float:
	return (x - gutter()) / _ppc() + scroll.x


func snapped_to_beat(cycle: float) -> float:
	var at := roundf(cycle * beats) / beats
	return clampf(at, 0.0, float(bars) - 1.0 / beats)


func _ppc() -> float:
	if pixels_per_cycle > 0.0:
		return pixels_per_cycle
	return maxf(MIN_PPC, (size.x - gutter() - 8.0) / maxf(length(), 1.0))


func _fix_scroll() -> void:
	var visible_cycles := maxf(0.0, size.x - gutter()) / _ppc()
	scroll.x = clampf(scroll.x, 0.0, maxf(0.0, length() + 0.25 - visible_cycles))
	scroll.y = clampf(scroll.y, 0.0, maxf(0.0, _lanes_height - (size.y - header())))


# Drums keep a low row; the others share the height that is left.
func _layout() -> void:
	_lanes.clear()
	var lanes: Array = model.get("lanes", [])
	var factor := scale_factor()
	var fixed := 0.0
	var pitched := 0
	for lane: Dictionary in lanes:
		if lane["pitched"]:
			pitched += 1
		else:
			fixed += DRUM_HEIGHT * factor
	var each := PITCHED_HEIGHT * factor
	if pitched > 0:
		each = maxf(each, (size.y - header() - fixed) / pitched)
	var top := 0.0
	for lane: Dictionary in lanes:
		var height: float = each if lane["pitched"] else DRUM_HEIGHT * factor
		_lanes.append([top, height])
		top += height
	_lanes_height = top


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED or what == NOTIFICATION_THEME_CHANGED:
		_layout()
		queue_redraw()


func _colors() -> Dictionary:
	var text := get_theme_color("font_color", "Label")
	var dark := text.get_luminance() > 0.5
	var background := Color(0.13, 0.14, 0.17) if dark else Color(0.93, 0.93, 0.94)
	if has_theme_color("base_color", "Editor"):
		background = get_theme_color("base_color", "Editor")
	var accent := Color(0.44, 0.73, 0.98) if dark else Color(0.1, 0.4, 0.8)
	if has_theme_color("accent_color", "Editor"):
		accent = get_theme_color("accent_color", "Editor")
	return {
		"dark": dark,
		"text": text,
		"faint": Color(text, 0.55),
		"background": background,
		"header": background.darkened(0.15) if dark else background.darkened(0.06),
		"line": Color(text, 0.12),
		"bar": Color(text, 0.3),
		"accent": accent,
		"warning": Color(1.0, 0.75, 0.3) if dark else Color(0.65, 0.35, 0.0),
		"error": Color(1.0, 0.45, 0.45) if dark else Color(0.75, 0.1, 0.1),
	}


func _state_color(state: String) -> Color:
	var names: Array = []
	for section: Dictionary in model.get("sections", []):
		if not section["state"] in names:
			names.append(section["state"])
	return Color.from_hsv(fposmod(0.58 + 0.31 * names.find(state), 1.0), 0.6, 0.9)


static func _lane_color(index: int, dark: bool) -> Color:
	return Color.from_hsv(fposmod(0.09 + 0.17 * index, 1.0), 0.55 if dark else 0.85, 0.95 if dark else 0.62)


func _text(at: Vector2, text: String, color: Color, width: float = INF) -> void:
	if width < 8.0:
		return
	var font := get_theme_default_font()
	var font_size := roundi(11 * scale_factor())
	draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0 if is_inf(width) else width, font_size, color)


func _draw() -> void:
	drawn.clear()
	drawn_states.clear()
	painted.clear()
	var colors := _colors()
	var factor := scale_factor()
	_fix_scroll()
	draw_rect(Rect2(Vector2.ZERO, size), colors["background"])
	var left := gutter()
	var top := header()
	var from := scroll.x
	var to := cycle_at(size.x)

	var sections: Array = model.get("sections", [])
	for section: Dictionary in sections:
		if section["end"] < from or section["start"] > to:
			continue
		var x := maxf(left, x_of(section["start"]))
		var width := x_of(section["end"]) - x
		var color := _state_color(section["state"])
		var part: bool = section["part"] != "body"
		draw_rect(Rect2(x, top, width, size.y - top), Color(color, 0.14 if part else 0.08))
		draw_rect(Rect2(x, RULER * factor, width, STATES * factor), Color(color, 0.25 if part else 0.45))
	_draw_grid(colors, from, to)
	_draw_notes(colors, from, to)
	draw_rect(Rect2(left, 0, size.x - left, RULER * factor), colors["header"])
	_draw_ruler(colors, from, to)
	for section: Dictionary in sections:
		if section["end"] <= from or section["start"] >= to:
			continue
		var start := x_of(section["start"])
		var x := maxf(left, start)
		var room := x_of(section["end"]) - x - 4.0
		var title: String = section["state"]
		if section["part"] != "body":
			title += " " + String(section["part"])
			# A short intro has room for that word only.
			if get_theme_default_font().get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1,
					roundi(11 * factor)).x > room:
				title = section["part"]
		if start >= left:
			draw_line(Vector2(start, RULER * factor), Vector2(start, size.y), Color(colors["text"], 0.45))
		if room >= 8.0:
			drawn_states.append(title)
			_text(Vector2(x + 3, (RULER + STATES - 4) * factor), title, colors["text"], room)
	_draw_fades(colors)
	_draw_events(colors, from, to)
	_draw_markers(colors)
	_draw_gutter(colors)
	var past := x_of(float(bars))
	if past < size.x:
		draw_rect(Rect2(maxf(left, past), 0, size.x, size.y), Color(colors["background"], 0.45))
	_head.queue_redraw()


func _draw_grid(colors: Dictionary, from: float, to: float) -> void:
	var ppc := _ppc()
	var top := header()
	if ppc / beats >= 14.0:
		for beat: int in range(floori(from * beats), ceili(to * beats) + 1):
			var x := x_of(float(beat) / beats)
			if beat % beats != 0 and x >= gutter():
				draw_line(Vector2(x, top), Vector2(x, size.y), Color(colors["text"], 0.05))
	for bar: int in range(floori(from), ceili(to) + 1, _bar_step(4.0)):
		var x := x_of(float(bar))
		if x >= gutter():
			draw_line(Vector2(x, top), Vector2(x, size.y), colors["line"])


# Every how many bars something is drawn that needs `room` pixels.
func _bar_step(room: float) -> int:
	var step := 1
	while step * _ppc() < room and step < 1024:
		step *= 2
	return step


func _draw_ruler(colors: Dictionary, from: float, to: float) -> void:
	var step := _bar_step(30.0 * scale_factor())
	for bar: int in range(floori(from / step) * step, ceili(to) + 1, step):
		var x := x_of(float(bar))
		if x < gutter() or bar < 0:
			continue
		draw_line(Vector2(x, 2), Vector2(x, RULER * scale_factor()), colors["bar"])
		_text(Vector2(x + 3, (RULER - 4) * scale_factor()), str(bar + 1), colors["faint"])


func _draw_fades(colors: Dictionary) -> void:
	for switch: Dictionary in model.get("switches", []):
		if switch["fade"] <= 0.0:
			continue
		var x0 := x_of(switch["at"])
		var x1 := x_of(float(switch["at"]) + float(switch["fade"]))
		if x1 < gutter() or x0 > size.x:
			continue
		var y1 := (RULER + STATES) * scale_factor()
		# A rising line under the state's name: the new state comes up over this time.
		draw_line(Vector2(x0, y1 - 1), Vector2(x1, y1 - 6), Color(colors["text"], 0.7), 1.5, true)
		draw_rect(Rect2(x0, header(), x1 - x0, size.y - header()), Color(colors["text"], 0.05))


func _draw_notes(colors: Dictionary, from: float, to: float) -> void:
	var lanes: Array = model.get("lanes", [])
	var top := header()
	for i: int in lanes.size():
		var lane: Dictionary = lanes[i]
		var y: float = top + _lanes[i][0] - scroll.y
		var height: float = _lanes[i][1]
		if y > size.y or y + height < top:
			continue
		draw_line(Vector2(0, y + height), Vector2(size.x, y + height), colors["line"])
		if lane["silent"]:
			_text(Vector2(gutter() + 4, y + height - 3), "silent marker: not part of the preview", colors["faint"])
		var color := _lane_color(i, colors["dark"])
		var notes: Array = lane["notes"]
		var found := ModelScript.visible_range(lane, from, to)
		# Looked up once: asking the theme for every note is slow.
		var place := _placement(i)
		# Zoomed far out, notes can fall on the very same pixels: one of them stands for all.
		var taken: Dictionary = {}
		# How far the notes of each row have got, to mark one that begins inside another.
		var reached: Dictionary = {}
		for n: int in range(found.x, found.y):
			var note: Dictionary = notes[n]
			var rect := _rect(place, note)
			if rect.end.x < place.left:
				continue
			var outlined: bool = note["muted"]   # a layer that is off
			var row := Vector2i(roundi(rect.position.y), int(outlined))
			var pixels := Vector4i(floori(rect.position.x), floori(rect.end.x), row.x, row.y)
			if taken.has(pixels):
				continue
			taken[pixels] = true
			drawn.append({"lane": i, "note": note, "rect": rect, "outlined": outlined})
			if outlined:
				draw_rect(rect, Color(color, 0.6), false)
				continue
			_paint(rect, Color(color, 0.45 + 0.55 * clampf(note["velocity"], 0.0, 1.0)))
			# Marks where a note starts, and where one inside a longer note ends. A darker shade
			# inside the note, and only in a note wide enough: nothing is ever painted out.
			var end: float = reached.get(row, -INF)
			reached[row] = maxf(end, rect.end.x)
			if rect.size.x >= MARK_FROM:
				var shade := color.darkened(0.45)
				_paint(Rect2(rect.position, Vector2(1, rect.size.y)), shade)
				if rect.end.x < end - 0.5:
					_paint(Rect2(rect.end.x - 1, rect.position.y, 1, rect.size.y), shade)


func _paint(rect: Rect2, color: Color) -> void:
	painted.append([rect, color])
	draw_rect(rect, color)


## Where a note of lane `index` is drawn, with the present zoom and scroll.
func note_rect(index: int, note: Dictionary) -> Rect2:
	return _rect(_placement(index), note)


class Placement:
	var left: float
	var ppc: float
	var from: float
	var y: float
	var row: float
	var step: float
	var high: float


func _placement(index: int) -> Placement:
	var lane: Dictionary = model["lanes"][index]
	var height: float = _lanes[index][1]
	var place := Placement.new()
	place.left = gutter()
	place.ppc = _ppc()
	place.from = scroll.x
	place.y = header() + _lanes[index][0] - scroll.y + 3.0
	place.row = height - 6.0
	if lane["pitched"]:
		var span := float(lane["hi"]) - float(lane["lo"]) + 1.0
		place.row = clampf((height - 6.0) / span, 3.0, 8.0 * scale_factor())
		place.step = (height - 6.0 - place.row) / maxf(1.0, span - 1.0)
		place.high = lane["hi"]
	return place


static func _rect(place: Placement, note: Dictionary) -> Rect2:
	var x := place.left + (float(note["start"]) - place.from) * place.ppc
	var width := maxf(2.0, (float(note["end"]) - float(note["start"])) * place.ppc - 1.0)
	var y := place.y
	if place.step != 0.0:
		y += (place.high - float(note["pitch"])) * place.step
	return Rect2(x, y, width, place.row)


func _draw_events(colors: Dictionary, from: float, to: float) -> void:
	var factor := scale_factor()
	var y := (RULER + STATES) * factor
	draw_line(Vector2(gutter(), header()), Vector2(size.x, header()), colors["bar"])
	# Where a change was asked for, and from there to where it happens.
	for request: Dictionary in model.get("requests", []):
		var x0 := x_of(request["at"])
		var x1 := x_of(request["due"])
		if x1 < gutter() or x0 > size.x:
			continue
		var line_y := header() - 3.0
		draw_line(Vector2(x0, line_y), Vector2(x1, line_y), colors["warning"], 2.0)
		draw_line(Vector2(x0, line_y - 4), Vector2(x0, line_y + 2), colors["warning"], 2.0)
		draw_colored_polygon(PackedVector2Array([Vector2(x1, line_y), Vector2(x1 - 5, line_y - 4), Vector2(x1 - 5, line_y + 3)]), colors["warning"])
	for switch: Dictionary in model.get("switches", []):
		if switch["at"] >= from and switch["at"] <= to:
			draw_line(Vector2(x_of(switch["at"]), y), Vector2(x_of(switch["at"]), size.y), colors["warning"], 1.0)
	for stinger: Dictionary in model.get("stingers", []):
		var x := x_of(stinger["at"])
		if stinger["at"] >= from and stinger["at"] <= to:
			draw_dashed_line(Vector2(x, header()), Vector2(x, size.y), colors["accent"], 1.0, 4.0)
	for layer: Dictionary in model.get("layers", []):
		var x := x_of(layer["at"])
		if layer["at"] >= from and layer["at"] <= to:
			draw_dashed_line(Vector2(x, header()), Vector2(x, size.y), colors["faint"], 1.0, 2.0)
			var label := "%s %s" % [layer["name"], "in" if layer["on"] else "out"]
			var width := get_theme_default_font().get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(11 * scale_factor())).x
			draw_rect(Rect2(x + 1, header() + 1, width + 4, 13 * scale_factor()), Color(colors["background"], 0.85))
			_text(Vector2(x + 3, header() + 11 * scale_factor()), label, colors["faint"])


## The box of marker `index` in the marker row. Its width is that of its text.
func marker_rect(index: int) -> Rect2:
	var factor := scale_factor()
	var label := ModelScript.marker_label(markers[index])
	var width := get_theme_default_font().get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, roundi(11 * factor)).x + 8.0
	# Markers on one beat stand one behind the other.
	var x := x_of(markers[index]["at"])
	for i: int in index:
		if is_equal_approx(markers[i]["at"], markers[index]["at"]):
			x += marker_rect(i).size.x + 1.0
	# A label stops where the next marker begins.
	for other: Dictionary in markers:
		if other["at"] > markers[index]["at"] + 1e-4:
			width = minf(width, maxf(10.0, x_of(other["at"]) - x - 1.0))
	return Rect2(x, (RULER + STATES + 1) * factor, width, (MARKERS - 7) * factor)


func _draw_markers(colors: Dictionary) -> void:
	for i: int in markers.size():
		var rect := marker_rect(i)
		if rect.end.x < gutter() or rect.position.x > size.x:
			continue
		var bad := i < problems.size() and problems[i] != ""
		var edge: Color = colors["error"] if bad else colors["accent"]
		draw_rect(rect, colors["background"])
		draw_rect(rect, Color(edge, 0.45 if i == selected else 0.2))
		draw_rect(Rect2(rect.position, Vector2(2, rect.size.y)), edge)
		_text(Vector2(rect.position.x + 4, rect.end.y - 3), ModelScript.marker_label(markers[i]),
				colors["faint"] if bad else colors["text"], rect.size.x - 5)
		if bad:
			draw_line(Vector2(rect.position.x + 3, rect.get_center().y), Vector2(rect.end.x - 2, rect.get_center().y), edge)


func _draw_gutter(colors: Dictionary) -> void:
	var factor := scale_factor()
	var left := gutter()
	var top := header()
	var lanes: Array = model.get("lanes", [])
	draw_rect(Rect2(0, top, left, size.y - top), colors["header"])
	for i: int in lanes.size():
		var lane: Dictionary = lanes[i]
		var y: float = top + _lanes[i][0] - scroll.y
		var height: float = _lanes[i][1]
		if y + height < top or y > size.y:
			continue
		var baseline := y + minf(height - 3, 12 * factor)
		if baseline - 8 * factor < top:
			continue
		draw_rect(Rect2(0, y + 2, 3, height - 4), _lane_color(i, colors["dark"]))
		_text(Vector2(6, baseline), lane["name"], colors["faint"] if lane["notes"].is_empty() else colors["text"], left - 8)
		if lane["pitched"] and height >= 26 * factor:
			_text(Vector2(6, y + height - 3), "%s-%s" % [ModelScript.note_name(lane["lo"]), ModelScript.note_name(lane["hi"])],
					colors["faint"], left - 8)
		draw_line(Vector2(0, y + height), Vector2(left, y + height), colors["line"])
	draw_rect(Rect2(0, 0, left, top), colors["header"])
	_text(Vector2(6, (RULER - 4) * factor), "Bar", colors["faint"])
	_text(Vector2(6, (RULER + STATES - 4) * factor), "State", colors["faint"])
	_text(Vector2(6, (RULER + STATES + MARKERS - 6) * factor), "Events", colors["faint"])
	draw_line(Vector2(left, 0), Vector2(left, size.y), colors["bar"])


func marker_at(point: Vector2) -> int:
	for i: int in range(markers.size() - 1, -1, -1):
		if marker_rect(i).grow(2.0).has_point(point):
			return i
	return -1


## The note under a point as {lane, note}, or {}.
func note_at(point: Vector2) -> Dictionary:
	if point.y < header() or point.x < gutter():
		return {}
	var lanes: Array = model.get("lanes", [])
	for i: int in lanes.size():
		var found := ModelScript.visible_range(lanes[i], cycle_at(point.x - 2.0), cycle_at(point.x + 1.0))
		for n: int in range(found.y - 1, found.x - 1, -1):
			if note_rect(i, lanes[i]["notes"][n]).grow(1.0).has_point(point):
				return {"lane": lanes[i], "note": lanes[i]["notes"][n]}
	return {}


func _get_tooltip(at_position: Vector2) -> String:
	var marker := marker_at(at_position)
	if marker >= 0:
		var text := "%s at %s" % [ModelScript.marker_label(markers[marker]),
				ModelScript.position_text(markers[marker]["at"], beats)]
		if marker < problems.size() and problems[marker] != "":
			return text + "\nLeft out: " + problems[marker]
		return text + "\nDrag to move, double-click to change, right-click or Delete to remove."
	var found := note_at(at_position)
	if found.is_empty():
		return ""
	var note: Dictionary = found["note"]
	var long := (float(note["end"]) - float(note["start"])) * beats
	return "%s  %s\nvelocity %.2f\nbar.beat %s\nlength %s beat%s%s" % [found["lane"]["name"],
			ModelScript.note_name(note["pitch"]), note["velocity"], ModelScript.position_text(note["start"], beats),
			String.num(long, 2), "" if is_equal_approx(long, 1.0) else "s",
			"\nnot heard: its layer is off" if note["muted"] else ""] \
			+ ("\nDouble-click to show it in the text." if note.has("from") else "")


func zoom(factor: float, around_x: float) -> void:
	var under := cycle_at(around_x)
	pixels_per_cycle = clampf(_ppc() * factor, MIN_PPC, MAX_PPC)
	scroll.x = under - (around_x - gutter()) / pixels_per_cycle
	_fix_scroll()
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null:
		_on_button(button)
		return
	var motion := event as InputEventMouseMotion
	if motion != null and _pressing:
		if not _dragging and motion.position.distance_to(_press) < DRAG_DISTANCE:
			return
		_dragging = true
		if _drag_marker >= 0:
			var at := snapped_to_beat(cycle_at(motion.position.x))
			if at != markers[_drag_marker]["at"]:
				move_requested.emit(_drag_marker, at)
		else:
			scroll.x = _scroll_at_press.x - (motion.position.x - _press.x) / _ppc()
			scroll.y = _scroll_at_press.y - (motion.position.y - _press.y)
			_fix_scroll()
			queue_redraw()
		accept_event()
		return
	var key := event as InputEventKey
	if key != null and key.pressed and selected >= 0 and (key.keycode == KEY_DELETE or key.keycode == KEY_BACKSPACE):
		accept_event()
		remove_requested.emit(selected)


func _on_button(button: InputEventMouseButton) -> void:
	var wheel := button.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN,
			MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT]
	if wheel:
		accept_event()
		if not button.pressed:
			return
		var back := button.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_LEFT]
		if button.shift_pressed or button.button_index >= MOUSE_BUTTON_WHEEL_LEFT:
			scroll.x += (-60.0 if back else 60.0) / _ppc()
			_fix_scroll()
			queue_redraw()
		else:
			zoom(1.2 if back else 1.0 / 1.2, button.position.x)
		return
	var marker := marker_at(button.position)
	if button.button_index == MOUSE_BUTTON_RIGHT and button.pressed and marker >= 0:
		accept_event()
		remove_requested.emit(marker)
		return
	if button.button_index != MOUSE_BUTTON_LEFT:
		return
	accept_event()
	if button.pressed:
		grab_focus()
		selected = marker
		_press = button.position
		_pressing = true
		_dragging = false
		_drag_marker = marker
		_scroll_at_press = scroll
		if marker < 0 and button.double_click:
			var found := note_at(button.position)
			if not found.is_empty() and found["note"].has("from"):
				_pressing = false
				source_requested.emit(found["note"]["from"])
				return
		if marker >= 0 and button.double_click:
			_pressing = false
			edit_requested.emit(marker, button.global_position)
		queue_redraw()
		return
	if _pressing and not _dragging and marker < 0 and button.position.x >= gutter():
		var factor := scale_factor()
		if button.position.y >= (RULER + STATES) * factor and button.position.y < header():
			add_requested.emit(snapped_to_beat(cycle_at(button.position.x)), button.global_position)
		else:
			seek_requested.emit(maxf(0.0, cycle_at(button.position.x)))
	_pressing = false
	_dragging = false
