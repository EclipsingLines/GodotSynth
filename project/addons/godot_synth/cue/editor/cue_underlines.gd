@tool
extends Control
## Wavy lines under the words the diagnostics point at. CodeEdit has no
## underline of its own, so this is a child that covers it and draws over the
## text, asking the CodeEdit where each character is. Only the lines on screen
## are looked at, so a long list of errors does not slow drawing.
##
## A diagnostic has a line and a column but no end. The end is read from the
## text there: the word, number or sign at the column, a whole string at its
## quote, or the mini-notation word inside one.

const ContextScript = preload("res://addons/godot_synth/cue/editor/cue_context.gd")

## These say something about the whole file, whatever their line and column.
const FILE_CODES: PackedStringArray = ["E_NO_STATE", "E_LIMIT_SOURCE"]
## What one line draws at most.
const MAX_PER_LINE: int = 100
const MAX_CHARS: int = 200

## The code hint the CodeEdit shows, and whether below the caret: the lines keep
## off it. The CodeEdit cannot be asked.
var hint: String = ""
var hint_below: bool = false

var _hint_lead: String = ""   # the hint up to its current argument, where the caret is

var _edit: CodeEdit
var _context: ContextScript
# Line -> {text: the line as it was checked, spans: [{from, to, error, message}]}
var _lines: Dictionary = {}


func _init(edit: CodeEdit, context: ContextScript) -> void:
	_edit = edit
	_context = context
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	clip_contents = true


## Takes the text given to set_code_hint().
func set_hint(text: String) -> void:
	var mark := String.chr(0xFFFF)
	_hint_lead = text.left(maxi(text.find(mark), 0))
	hint = text.replace(mark, "")


func set_diagnostics(diagnostics: Array) -> void:
	_lines.clear()
	var last := _edit.get_line_count() - 1
	for d: Dictionary in diagnostics:
		if int(d["line"]) < 1 or String(d["code"]) in FILE_CODES:
			continue
		var line := mini(int(d["line"]) - 1, last)
		var text := _edit.get_line(line)
		if not _lines.has(line):
			_lines[line] = {"text": text, "spans": []}
		var spans: Array = _lines[line]["spans"]
		if spans.size() >= MAX_PER_LINE:
			continue
		# A line past the end is the end of the last one.
		var column := text.length() if int(d["line"]) - 1 > last else maxi(int(d["col"]) - 1, 0)
		var at := span(text, column)
		spans.append({"from": at.x, "to": at.y, "error": d["severity"] == "error",
				"message": "%s: %s" % [d["code"], d["message"]]})
	queue_redraw()


## The columns [from, to) to underline for a diagnostic at a column (from 0).
## Past the end of the line it is one cell there.
func span(text: String, column: int) -> Vector2i:
	if column >= text.length():
		return Vector2i(text.length(), text.length() + 1)
	for token: Array in _context.lex(text)["tokens"]:
		if column < token[2] or column >= token[3]:
			continue
		if token[0] != ContextScript.Tok.STRING or column == token[2]:
			return Vector2i(token[2], token[3])
		var from := column
		var to := column
		while from > token[2] + 1 and _in_word(text, column) and _in_word(text, from - 1):
			from -= 1
		while to < token[3] and _in_word(text, to):
			to += 1
		return Vector2i(from, maxi(to, column + 1))
	return Vector2i(column, column + 1)


static func _in_word(text: String, at: int) -> bool:
	return ContextScript.is_word(text.unicode_at(at)) or text[at] in ["#", ":", ".", "-"]


## The underlined columns of a line, or [] when the line changed since the check.
func spans(line: int) -> Array:
	if not _lines.has(line) or line >= _edit.get_line_count() or _lines[line]["text"] != _edit.get_line(line):
		return []
	return _lines[line]["spans"]


## The messages of the underlines that cover a column of a line.
func messages_at(line: int, column: int) -> PackedStringArray:
	var out := PackedStringArray()
	for entry: Dictionary in spans(line):
		if column >= entry["from"] and column < entry["to"] and not entry["message"] in out:
			out.append(entry["message"])
	return out


## Where the underlines are on screen: [{rect, line, error}], one rect for the
## characters of a span that stand together on one row.
func rects() -> Array:
	var out: Array = []
	var line := _edit.get_first_visible_line()
	var shown := 0
	var count := _edit.get_line_count()
	while line < count and shown <= _edit.get_visible_line_count() + 1:
		for entry: Dictionary in spans(line):
			_add_rects(out, line, entry)
		shown += 1
		if line + 1 >= count:
			break
		line += _edit.get_next_visible_line_offset_from(line + 1, 1)   # past folded lines
	return out


## Where the character at a column is, with a negative x off screen. CodeEdit
## gives it for the column after the character, which after the last one of a
## wrapped row is on the next row: that one is placed after the one before it.
func char_rect(line: int, column: int) -> Rect2:
	var length := _edit.get_line(line).length()
	var after := mini(column + 1, length)
	if column > 0 and after < length \
			and _edit.get_line_wrap_index_at_column(line, column) != _edit.get_line_wrap_index_at_column(line, after):
		var before := Rect2(_edit.get_rect_at_line_column(line, column))
		if before.position.x < 0.0:
			return before
		var width := _edit.get_theme_font("font").get_char_size(_edit.get_line(line).unicode_at(column),
				_edit.get_theme_font_size("font_size")).x
		return Rect2(before.end.x, before.position.y, width, before.size.y)
	return Rect2(_edit.get_rect_at_line_column(line, after))


func _add_rects(out: Array, line: int, entry: Dictionary) -> void:
	var length := _edit.get_line(line).length()
	var run := Rect2()
	for column: int in range(entry["from"], mini(entry["to"], entry["from"] + MAX_CHARS)):
		var at := char_rect(line, column)
		if at.position.x < 0.0:
			continue
		if column >= length:   # the cell after the line
			at = Rect2(at.position.x + (at.size.x if length > 0 else 0.0), at.position.y, _cell(), at.size.y)
		if run.has_area() and is_equal_approx(run.position.y, at.position.y) and at.position.x <= run.end.x + 1.0:
			run = run.merge(at)
			continue
		if run.has_area():
			out.append({"rect": run, "line": line, "error": entry["error"]})
		run = at
	if run.has_area():
		out.append({"rect": run, "line": line, "error": entry["error"]})


func _cell() -> float:
	var font := _edit.get_theme_font("font")
	return font.get_string_size(" ", HORIZONTAL_ALIGNMENT_LEFT, -1, _edit.get_theme_font_size("font_size")).x


## The line thickness, which grows with the font and so with the editor scale.
func thickness() -> float:
	return maxf(1.0, roundf(_edit.get_theme_font_size("font_size") / 14.0))


## The rects() to draw: none while the completion list is open, which CodeEdit
## draws below this child, and none where the code hint is.
func drawn() -> Array:
	if _lines.is_empty() or _edit.get_code_completion_selected_index() >= 0:
		return []
	var covered := hint_rect()
	return rects().filter(func(entry: Dictionary) -> bool: return not covered.intersects(entry["rect"]))


func _draw() -> void:
	var found := drawn()
	if found.is_empty():
		return
	var dark := _edit.get_theme_color("font_color").get_luminance() > 0.5
	var error := Color(1.0, 0.36, 0.36) if dark else Color(0.82, 0.0, 0.05)
	var warning := Color(1.0, 0.82, 0.25) if dark else Color(0.68, 0.43, 0.0)
	var width := thickness()
	# Warnings first, so that an error on the same word stays on top.
	for errors: bool in [false, true]:
		for entry: Dictionary in found:
			var rect: Rect2 = entry["rect"]
			if entry["error"] != errors:
				continue
			var y := rect.end.y - width * 2.0
			var points := PackedVector2Array()
			var x := rect.position.x
			var up := false
			while x < rect.end.x:
				points.append(Vector2(x, y + (-width if up else width)))
				x += width * 2.0
				up = not up
			points.append(Vector2(rect.end.x, y + (-width if up else width)))
			draw_polyline(points, error if errors else warning, width, true)


## Where CodeEdit draws the code hint: from the current argument's place at the
## caret, on the row above or below it.
func hint_rect() -> Rect2:
	if hint.is_empty():
		return Rect2()
	var font := _edit.get_theme_font("font")
	var font_size := _edit.get_theme_font_size("font_size")
	var box := _edit.get_theme_stylebox("panel", "TooltipPanel").get_minimum_size() + Vector2(
			font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x, font.get_height(font_size))
	var at := _edit.get_caret_draw_pos()
	var spacing := float(_edit.get_theme_constant("line_spacing"))
	at.x -= font.get_string_size(_hint_lead, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	at.y += spacing / 2.0 if hint_below else spacing - box.y - _edit.get_line_height()
	return Rect2(at, box)
