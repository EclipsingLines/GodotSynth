@tool
extends Control
## Lights up the words of the text whose notes are heard now, while the Cue dock plays. A child of
## the CodeEdit that covers it and draws a soft rounded box over each word, asking the CodeEdit
## where its characters are. It redraws only while something glows, and never touches the text.
##
## The places of the notes are those of the text as it was loaded (load_text()). Edited lines are
## followed: a line that was moved by lines added or removed above it still lights up. A line that
## no longer reads as it did does not, nor one that an edit leaves in doubt (moved by Alt+Up or Down,
## or one of two lines that read alike where one was added or removed): dark rather than wrong.

const UnderlineScript = preload("res://addons/godot_synth/cue/editor/cue_underlines.gd")

## A word fades out over this long, and glows at least this long.
const FADE_SEC := 0.25
## And at most this long, however long its note is.
const MAX_SEC := 2.0
## A new note on a word that still glows shows by being brighter for this long.
const FLASH_SEC := 0.1
## So many words glow at once at most.
const MAX_WORDS := 64

## Returns the time in milliseconds. Default: Time.get_ticks_msec. For tests.
var ticks_source: Callable = Callable()

var _edit: CodeEdit
var _underlines: UnderlineScript
var _loaded := PackedStringArray()   # the lines of the text that plays, empty while none does
var _origin := PackedInt32Array()    # per line of the CodeEdit: its line in _loaded, or -1
var _texts := PackedStringArray()      # the lines of the CodeEdit before the next edit
var _lines: Dictionary = {}          # the other way round, filled as asked
# Vector3i(line in _loaded, column, length), all from 0 -> {start: ms, until: ms}
var _glows: Dictionary = {}
var _box := StyleBoxFlat.new()


func _init(edit: CodeEdit, underlines: UnderlineScript) -> void:
	_edit = edit
	_underlines = underlines
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	clip_contents = true
	_box.set_corner_radius_all(3)
	_box.anti_aliasing = true
	_edit.lines_edited_from.connect(_on_lines_edited)
	set_process(false)


func _ready() -> void:
	# Godot turns processing on at ready, whatever _init() asked for.
	set_process(not _glows.is_empty())


## The CodeEdit's text is what plays from now on.
func load_text() -> void:
	_loaded.resize(_edit.get_line_count())
	_origin.resize(_loaded.size())
	for line: int in _loaded.size():
		_loaded[line] = _edit.get_line(line)
		_origin[line] = line
	_texts = _loaded.duplicate()
	_lines.clear()
	clear()


## Nothing of this text plays any more.
func forget() -> void:
	_loaded.clear()
	_origin.clear()
	_texts.clear()
	_lines.clear()
	clear()


## Puts all lights out.
func clear() -> void:
	if _glows.is_empty():
		return
	_glows.clear()
	set_process(false)
	queue_redraw()


## Lights the words of notes that are heard now: [{from: as CueHap.from, seconds}].
func light(heard: Array) -> void:
	if _loaded.is_empty():
		return
	var now := _now()
	for note: Dictionary in heard:
		var from: PackedInt32Array = note["from"]
		var until := now + int(clampf(float(note["seconds"]), FADE_SEC, MAX_SEC) * 1000.0)
		for i: int in range(0, from.size(), 3):
			var word := Vector3i(from[i] - 1, from[i + 1] - 1, from[i + 2])
			if word.x < 0 or word.x >= _loaded.size():
				continue
			if not _glows.has(word) and _glows.size() >= MAX_WORDS:
				_drop_oldest()
			_glows[word] = {"start": now, "until": until}
	if not _glows.is_empty():
		set_process(true)
		queue_redraw()


## The words that glow now, where they are in the text now: [{line, column, length, strength}],
## lines and columns from 0, the strength from 0 to 1.
func lit() -> Array:
	var out: Array = []
	var now := _now()
	for word: Vector3i in _glows:
		var glow: Dictionary = _glows[word]
		if now >= glow["until"]:
			continue
		var line := _line_of(word.x)
		if line < 0:
			continue
		var fade := clampf(float(glow["until"] - now) / (FADE_SEC * 1000.0), 0.0, 1.0)
		var flash := clampf(1.0 - float(now - glow["start"]) / (FLASH_SEC * 1000.0), 0.0, 1.0)
		out.append({"line": line, "column": word.y, "length": word.z, "strength": fade * (0.7 + 0.3 * flash)})
	return out


## Where to draw: [{rect, strength}] for the glowing words on screen.
func rects() -> Array:
	var out: Array = []
	if _glows.is_empty():
		return out
	var shown := _visible_lines()
	for word: Dictionary in lit():
		var line: int = word["line"]
		if not shown.has(line):
			continue
		var found: Array = []
		_underlines._add_rects(found, line, {"from": word["column"], "to": word["column"] + word["length"], "error": false})
		for part: Dictionary in found:
			out.append({"rect": part["rect"], "strength": word["strength"]})
	return out


# The lines on screen, past folded ones, as a set.
func _visible_lines() -> Dictionary:
	var out: Dictionary = {}
	var line := _edit.get_first_visible_line()
	var count := _edit.get_line_count()
	while line < count and out.size() <= _edit.get_visible_line_count() + 1:
		out[line] = true
		if line + 1 >= count:
			break
		line += _edit.get_next_visible_line_offset_from(line + 1, 1)
	return out


func redraw_if_lit() -> void:
	if not _glows.is_empty():
		queue_redraw()


func _process(_delta: float) -> void:
	var now := _now()
	for word: Vector3i in _glows.keys():
		if now >= _glows[word]["until"]:
			_glows.erase(word)
	if _glows.is_empty():
		set_process(false)
	queue_redraw()


func _draw() -> void:
	# The completion list is drawn by the CodeEdit, below this child: keep off it.
	if _glows.is_empty() or _edit.get_code_completion_selected_index() >= 0:
		return
	var accent := Color(0.3, 0.6, 1.0)
	if has_theme_color("accent_color", "Editor"):
		accent = get_theme_color("accent_color", "Editor")
	var covered := _underlines.hint_rect()
	for entry: Dictionary in rects():
		var rect: Rect2 = entry["rect"]
		if covered.intersects(rect):
			continue
		var strength: float = entry["strength"]
		_box.bg_color = Color(accent, 0.45 * strength)
		_box.border_color = Color(accent, 0.9 * strength)
		_box.set_border_width_all(1)
		draw_style_box(_box, rect.grow_individual(1.0, 0.0, 1.0, 0.0))


func _now() -> int:
	return int(ticks_source.call()) if ticks_source.is_valid() else Time.get_ticks_msec()


func _drop_oldest() -> void:
	var oldest: Variant = null
	for word: Vector3i in _glows:
		if oldest == null or _glows[word]["until"] < _glows[oldest]["until"]:
			oldest = word
	_glows.erase(oldest)


# The line of the CodeEdit that is line `loaded` of the text that plays and still reads the same,
# or -1.
func _line_of(loaded: int) -> int:
	if _lines.is_empty():
		for line: int in _origin.size():
			if _origin[line] >= 0:
				_lines[_origin[line]] = line
	var line: int = _lines.get(loaded, -1)
	if line < 0 or line >= _edit.get_line_count() or _edit.get_line(line) != _loaded[loaded]:
		return -1
	return line


# Lines were added (to > from) or removed (to < from), or one line changed. Keeps _origin, the
# loaded line each line of the CodeEdit is. The signal does not say where in a line the edit was,
# so where two lines could be the loaded one, neither is.
func _on_lines_edited(from: int, to: int) -> void:
	if _loaded.is_empty():
		return
	_lines.clear()
	var first := mini(from, to)
	var count := _edit.get_line_count()
	if _origin.size() + (to - from) != count or maxi(from, first) >= _origin.size():
		_origin.resize(count)   # not followed: nothing is known any more
		_origin.fill(-1)
		_texts.resize(count)
		for line: int in count:
			_texts[line] = _edit.get_line(line)
	elif from == to:
		# Alt+Up and Down move no line: they empty each one and write another into it.
		var origin := _origin[first]
		_texts[first] = _edit.get_line(first)
		if origin >= 0 and _texts[first].is_empty() and not _loaded[origin].is_empty():
			_origin[first] = -1
	elif to > from:
		_lines_added(first, to)
	else:
		_lines_removed(first, from)
	redraw_if_lit()


# The line `first` became the lines `first` to `last`.
func _lines_added(first: int, last: int) -> void:
	var origin := _origin[first]
	var before := _texts[first]
	for i: int in last - first:
		_origin.insert(first + 1, -1)
		_texts.insert(first + 1, "")
	for line: int in range(first, last + 1):
		_texts[line] = _edit.get_line(line)
	if origin < 0:
		return
	var text := _loaded[origin]
	var head := _texts[first]
	var tail := _texts[last]
	var at := first
	if head == text or tail == text:
		# One end still reads as the line did. Not where the other could be it too: a copy
		# pasted above or below, or a line that was changed by the paste.
		at = -1
		if before == text and head == text and not tail.ends_with(text):
			at = first
		elif before == text and tail == text and not head.begins_with(text):
			at = last
	elif tail.ends_with(text) and not head.begins_with(text):
		at = last
	_origin[first] = -1
	if at >= 0:
		_origin[at] = origin


# The lines `first` to `last` became the line `first`: its start and the end of `last`.
func _lines_removed(first: int, last: int) -> void:
	var head := _origin[first]
	var tail := _origin[last]
	var head_was := _texts[first]
	var tail_was := _texts[last]
	for i: int in last - first:
		_origin.remove_at(first + 1)
		_texts.remove_at(first + 1)
	var text := _edit.get_line(first)
	_texts[first] = text
	var joined := head
	if text == head_was:
		if text == tail_was:
			joined = -1   # either of the two
	elif text == tail_was:
		joined = tail
	elif tail >= 0 and _loaded[tail] == text:
		joined = -1 if head >= 0 and _loaded[head] == text else tail
	_origin[first] = joined
