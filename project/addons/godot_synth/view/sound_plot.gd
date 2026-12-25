@tool
extends Control
## Draws one tab of the Look view: the present version of a sound over an earlier
## one. The static functions turn a version's data into points and text.

const Render := preload("sound_render.gd")

enum Tab { WAVE, SPECTRUM, SPECTROGRAM, MOVEMENT }

const TOP_DB := 0.0
const BOTTOM_DB := -90.0
## The spectrogram shows this far down.
const MAP_DB := -84.0
const DARK_TRACES: Array[Color] = [Color(0.36, 0.83, 0.96), Color(0.98, 0.78, 0.3),
		Color(0.55, 0.9, 0.5), Color(0.95, 0.52, 0.75), Color(0.72, 0.63, 1.0), Color(1.0, 0.55, 0.45),
		Color(0.45, 0.9, 0.8), Color(0.8, 0.8, 0.82)]

signal hovered(text: String)

var tab := Tab.WAVE
var present := {}
var ghost := {}
## Names of the traces that Movement draws.
var shown: PackedStringArray = []
var ui_scale := 1.0

var _map: ImageTexture


func set_data(p_present: Dictionary, p_ghost: Dictionary) -> void:
	present = p_present
	ghost = p_ghost
	_map = null
	queue_redraw()


func redraw() -> void:
	_map = null
	queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		redraw()
	elif what == NOTIFICATION_MOUSE_EXIT:
		hovered.emit("")


func _gui_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null and not present.is_empty():
		hovered.emit(readout(tab, motion.position, plot_rect(), present, ghost, shown))


func plot_rect() -> Rect2:
	var line := 14.0 * ui_scale
	return Rect2(Vector2(0.0, 2.0), Vector2(maxf(size.x, 1.0), maxf(size.y - line - 2.0, 1.0)))


static func is_light(text: Color) -> bool:
	return text.get_luminance() < 0.5


static func present_color(light: bool) -> Color:
	return Color(0.0, 0.4, 0.72) if light else Color(0.36, 0.83, 0.96)


static func ghost_color(light: bool) -> Color:
	return Color(0.75, 0.36, 0.0, 0.6) if light else Color(1.0, 0.62, 0.25, 0.6)


static func trace_color(index: int, light: bool) -> Color:
	var color := DARK_TRACES[posmod(index, DARK_TRACES.size())]
	return color.darkened(0.45) if light else color


## The time the picture spans: the longer of the two versions.
static func span(now: Dictionary, before: Dictionary) -> float:
	return maxf(now.get("seconds", 0.0), before.get("seconds", 0.0))


## The outline of a waveform as one point pair per pixel: top, bottom.
static func wave_lines(version: Dictionary, rect: Rect2, seconds: float, peak: float) -> PackedVector2Array:
	var lines := PackedVector2Array()
	var low: PackedFloat32Array = version.low
	var high: PackedFloat32Array = version.high
	var width := int(rect.size.x * version.seconds / seconds)
	var middle := rect.position.y + rect.size.y * 0.5
	var reach := rect.size.y * 0.48 / maxf(peak, 1.0e-4)
	for x in width:
		var from := x * low.size() / width
		var to := maxi((x + 1) * low.size() / width, from + 1)
		var bottom := low[from]
		var top := high[from]
		for i in range(from + 1, to):
			bottom = minf(bottom, low[i])
			top = maxf(top, high[i])
		var upper := middle - top * reach
		lines.append(Vector2(rect.position.x + x + 0.5, upper))
		lines.append(Vector2(rect.position.x + x + 0.5, maxf(middle - bottom * reach, upper + 1.0)))
	return lines


static func hz_at(fraction: float) -> float:
	return Render.MIN_HZ * pow(Render.MAX_HZ / Render.MIN_HZ, clampf(fraction, 0.0, 1.0))


static func fraction_of_hz(hz: float) -> float:
	return log(hz / Render.MIN_HZ) / log(Render.MAX_HZ / Render.MIN_HZ)


## The level of a spectrum between two frequencies: the highest bin, or a value
## between the two around them.
static func level_between(spectrum: PackedFloat32Array, low_hz: float, high_hz: float) -> float:
	var per_hz := (spectrum.size() - 1) * 2.0 / Render.RATE
	var first := ceili(low_hz * per_hz)
	var last := mini(floori(high_hz * per_hz), spectrum.size() - 1)
	if first <= last:
		var level := spectrum[first]
		for k in range(first + 1, last + 1):
			level = maxf(level, spectrum[k])
		return level
	var middle := clampf(sqrt(low_hz * high_hz) * per_hz, 0.0, spectrum.size() - 1.001)
	return lerpf(spectrum[int(middle)], spectrum[int(middle) + 1], middle - int(middle))


static func spectrum_points(spectrum: PackedFloat32Array, rect: Rect2) -> PackedVector2Array:
	var points := PackedVector2Array()
	var width := int(rect.size.x)
	for x in width:
		var level := level_between(spectrum, hz_at(float(x) / width), hz_at(float(x + 1) / width))
		var down := clampf((TOP_DB - level) / (TOP_DB - BOTTOM_DB), 0.0, 1.0)
		points.append(Vector2(rect.position.x + x, rect.position.y + down * rect.size.y))
	return points


static func trace_points(values: PackedFloat32Array, rect: Rect2, low: float, high: float,
		width_share: float) -> PackedVector2Array:
	var points := PackedVector2Array()
	var count := values.size()
	for i in count:
		var up := 0.5 if high - low <= 0.0 else (values[i] - low) / (high - low)
		points.append(Vector2(rect.position.x + rect.size.x * width_share * i / maxi(count - 1, 1),
				rect.position.y + rect.size.y * (0.95 - 0.9 * up)))
	return points


static func find_trace(version: Dictionary, name: String) -> Dictionary:
	for trace: Dictionary in version.get("traces", []):
		if trace.name == name:
			return trace
	return {}


## The range a trace is drawn in: that of both versions, so they compare.
static func range_of(name: String, now: Dictionary, before: Dictionary) -> Vector2:
	var span_of := Vector2(INF, -INF)
	for version: Dictionary in [now, before]:
		var trace := find_trace(version, name)
		if not trace.is_empty():
			span_of = Vector2(minf(span_of.x, trace.low), maxf(span_of.y, trace.high))
	return span_of


## The present spectrogram as colour, the earlier one showing where only it has
## sound. The image spans the longer of the two. Row 0 of the levels is at the
## bottom.
static func map_image(now: Dictionary, before: Dictionary, light: bool) -> Image:
	var image := Image.create_empty(Render.COLUMNS, Render.ROWS, false, Image.FORMAT_RGBA8)
	var quiet := present_color(light)
	var loud := Color(0.45, 0.0, 0.35) if light else Color(1.0, 0.97, 0.75)
	var old := ghost_color(light)
	var seconds := span(now, before)
	for column in Render.COLUMNS:
		var time := (column + 0.5) / Render.COLUMNS * seconds
		for row in Render.ROWS:
			var here := _loudness(now, time, row)
			var color := quiet.lerp(loud, clampf(here * 2.0 - 1.0, 0.0, 1.0))
			color.a = clampf(here * 1.6, 0.0, 1.0)
			var was := _loudness(before, time, row)
			var lost := clampf((was - here) * 3.0, 0.0, 1.0)
			color = color.lerp(Color(old, clampf(was * 1.2, 0.0, 0.8)), lost)
			image.set_pixel(column, Render.ROWS - 1 - row, color)
	return image


# 0 (silent or past the end) to 1 (full scale).
static func _loudness(version: Dictionary, time: float, row: int) -> float:
	if time >= version.get("seconds", 0.0):
		return 0.0
	var column := int(time / version.seconds * Render.COLUMNS)
	return clampf(1.0 - version.spectrogram[row * Render.COLUMNS + column] / MAP_DB, 0.0, 1.0)


static func time_text(seconds: float) -> String:
	return "%.0f ms" % (seconds * 1000.0) if seconds < 0.9995 else "%.2f s" % seconds


static func hz_text(hz: float) -> String:
	return "%.0f Hz" % hz if hz < 1000.0 else "%.2f kHz" % (hz / 1000.0)


static func level_text(level: float) -> String:
	return "silent" if level <= -120.0 else "%.1f dB" % level


## Three or so figures: a cutoff in thousands and a level below 1 both read well.
static func number_text(value: float) -> String:
	var size := absf(value)
	return String.num(value, 0 if size >= 100.0 else (1 if size >= 10.0 else (2 if size >= 1.0 else 3)))


## What is under the pointer.
static func readout(p_tab: Tab, at: Vector2, rect: Rect2, now: Dictionary, before: Dictionary,
		names: PackedStringArray) -> String:
	var across := clampf((at.x - rect.position.x) / rect.size.x, 0.0, 1.0)
	var down := clampf((at.y - rect.position.y) / rect.size.y, 0.0, 1.0)
	var time := across * span(now, before)
	var share: float = time / now.seconds
	match p_tab:
		Tab.SPECTRUM:
			var hz := hz_at(across)
			var level := level_between(now.spectrum, hz_at(across - 0.004), hz_at(across + 0.004))
			return "%s  %s" % [hz_text(hz), level_text(level)]
		Tab.SPECTROGRAM:
			var row := mini(int((1.0 - down) * Render.ROWS), Render.ROWS - 1)
			var column := mini(int(share * Render.COLUMNS), Render.COLUMNS - 1)
			var level: float = now.spectrogram[row * Render.COLUMNS + column] if share <= 1.0 else -140.0
			return "%s  %s  %s" % [time_text(time), hz_text(hz_at(1.0 - down)), level_text(level)]
		Tab.MOVEMENT:
			var parts := PackedStringArray([time_text(time)])
			for name: String in names:
				var trace := find_trace(now, name)
				if not trace.is_empty() and share <= 1.0:
					var values: PackedFloat32Array = trace.values
					parts.append("%s %s" % [name, number_text(values[roundi(share * (values.size() - 1))])])
			return "  ".join(parts)
	var level := -140.0
	if share <= 1.0:
		var column := mini(int(share * Render.WAVE_COLUMNS), Render.WAVE_COLUMNS - 1)
		var value := maxf(now.high[column], -now.low[column])
		if value > 0.0:
			level = linear_to_db(value)
	return "%s  peak %s" % [time_text(time), level_text(level)]


func _draw() -> void:
	var font := get_theme_font("font", "Label")
	var font_size := int(10.0 * ui_scale)
	var text := get_theme_color("font_color", "Label")
	var light := is_light(text)
	var rect := plot_rect()
	draw_rect(rect, Color(1, 1, 1, 0.55) if light else Color(0, 0, 0, 0.35))
	if present.is_empty():
		draw_string(font, rect.get_center() - Vector2(30.0 * ui_scale, 0.0), "Rendering…",
				HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, text)
		return
	var grid := Color(text, 0.15)
	var faint := Color(text, 0.65)
	var seconds := span(present, ghost)
	if tab == Tab.SPECTRUM:
		for db: int in [-18, -36, -54, -72]:
			var y := rect.position.y + rect.size.y * (TOP_DB - db) / (TOP_DB - BOTTOM_DB)
			draw_line(Vector2(rect.position.x, y), Vector2(rect.end.x, y), grid)
			draw_string(font, Vector2(2.0, y - 2.0), "%d dB" % db, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, faint)
		for hz: float in [100.0, 1000.0, 10000.0]:
			var x := rect.position.x + rect.size.x * fraction_of_hz(hz)
			draw_line(Vector2(x, rect.position.y), Vector2(x, rect.end.y), grid)
			draw_string(font, Vector2(x - 10.0 * ui_scale, size.y - 3.0), "100" if hz == 100.0 else "%dk" % int(hz / 1000.0),
					HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, faint)
		if not ghost.is_empty():
			draw_polyline(spectrum_points(ghost.spectrum, rect), ghost_color(light), ui_scale)
		draw_polyline(spectrum_points(present.spectrum, rect), present_color(light), ui_scale)
		return
	match tab:
		Tab.WAVE:
			var peak := maxf(present.peak, ghost.get("peak", 0.0))
			draw_line(Vector2(rect.position.x, rect.get_center().y), Vector2(rect.end.x, rect.get_center().y), grid)
			if not ghost.is_empty():
				_lines(wave_lines(ghost, rect, seconds, peak), ghost_color(light))
			# Lets the earlier outline show through.
			_lines(wave_lines(present, rect, seconds, peak), Color(present_color(light), 0.8))
			var top := "full height %s" % level_text(linear_to_db(maxf(peak, 1.0e-7)))
			# A loud outline reaches the top: the text gets a ground of its own.
			var ground := font.get_string_size(top, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
			draw_rect(Rect2(rect.position, ground + Vector2(6.0, 0.0)),
					Color(1, 1, 1, 0.8) if light else Color(0, 0, 0, 0.75))
			draw_string(font, Vector2(3.0, rect.position.y + font_size), top, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, text)
		Tab.SPECTROGRAM:
			if _map == null:
				_map = ImageTexture.create_from_image(map_image(present, ghost, light))
			draw_texture_rect(_map, rect, false)
			for hz: float in [100.0, 1000.0, 10000.0]:
				var y := rect.end.y - rect.size.y * fraction_of_hz(hz)
				draw_line(Vector2(rect.position.x, y), Vector2(rect.position.x + 6.0 * ui_scale, y), faint)
				draw_string(font, Vector2(8.0 * ui_scale, y + font_size * 0.4), "100" if hz == 100.0 else "%dk" % int(hz / 1000.0),
						HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, faint)
		Tab.MOVEMENT:
			_draw_traces(rect, seconds, light)
			if (present.traces as Array).is_empty():
				draw_string(font, Vector2(6.0, rect.get_center().y), "Nothing is modulated.",
						HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, text)
	# Where the key is let go, and the time axis.
	var release: float = rect.position.x + rect.size.x * present.hold / seconds
	draw_dashed_line(Vector2(release, rect.position.y), Vector2(release, rect.end.y), faint, 1.0, 3.0 * ui_scale)
	draw_string(font, Vector2(2.0, size.y - 3.0), "0", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, faint)
	if release < rect.end.x - 90.0 * ui_scale:
		draw_string(font, Vector2(release + 2.0, size.y - 3.0), "release", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, faint)
	draw_string(font, Vector2(rect.end.x - 60.0 * ui_scale, size.y - 3.0), time_text(seconds),
			HORIZONTAL_ALIGNMENT_RIGHT, 58.0 * ui_scale, font_size, faint)


func _lines(lines: PackedVector2Array, color: Color) -> void:
	if lines.size() >= 2:
		draw_multiline(lines, color, 1.0)


func _draw_traces(rect: Rect2, seconds: float, light: bool) -> void:
	var traces: Array = present.traces
	for index in traces.size():
		var trace: Dictionary = traces[index]
		if not shown.has(trace.name):
			continue
		var limits := range_of(trace.name, present, ghost)
		var color := trace_color(index, light)
		var old := find_trace(ghost, trace.name)
		if not old.is_empty():
			draw_polyline(trace_points(old.values, rect, limits.x, limits.y, ghost.seconds / seconds),
					Color(color, 0.35), 3.0 * ui_scale)
		draw_polyline(trace_points(trace.values, rect, limits.x, limits.y, present.seconds / seconds),
				color, 1.5 * ui_scale)
