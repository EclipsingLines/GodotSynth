@tool
extends CodeEdit
## The CodeEdit of cue_code_editor.gd, with completion as you type and on
## Ctrl+Space, the arguments of the call you are typing in, help on hover and
## underlined errors. It does not use EditorInterface.
##
## A list that opened by itself with nothing typed (after a dot or a quote) takes
## Enter and Tab only once an entry was picked with the arrows; until then they
## do what they do without it.
##
## The list is updated in text_changed, which TextEdit emits deferred, and keys
## can come faster than that. So the list remembers the text and caret it was made
## for, and takes no key or click for any other.

const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const ContextScript = preload("res://addons/godot_synth/cue/editor/cue_context.gd")
const UnderlineScript = preload("res://addons/godot_synth/cue/editor/cue_underlines.gd")
const PlayingScript = preload("res://addons/godot_synth/cue/editor/cue_playing_tokens.gd")

## Keys that neither type nor act by themselves.
const MODIFIERS: Array[Key] = [KEY_SHIFT, KEY_CTRL, KEY_ALT, KEY_META, KEY_CAPSLOCK]

var completion: CompletionScript
var underlines: UnderlineScript
var playing: PlayingScript   # the words of the notes heard now

var _typed: String = ""      # what the last key typed, "\b" for Backspace
var _passive: bool = false   # the open list leaves Enter and Tab alone
var _hinting: bool = false   # the code hint follows the caret
var _hint_due: bool = false
var _edits: int = 0          # changes of the text so far, counted as they happen
var _listed: Array = []      # _place() the open list was made for


func _init(catalog: CueCatalog = null) -> void:
	completion = CompletionScript.new(catalog if catalog != null else CueCatalog.load_default())
	underlines = UnderlineScript.new(self, completion.context)
	playing = PlayingScript.new(self, underlines)
	add_child(playing)   # under the underlines
	add_child(underlines)
	code_completion_enabled = true
	lines_edited_from.connect(_count_edit)
	text_changed.connect(_after_edit)
	caret_changed.connect(_queue_hint)
	resized.connect(_close_if_no_room)
	focus_exited.connect(_drop_hint)
	draw.connect(underlines.queue_redraw)
	draw.connect(playing.redraw_if_lit)
	# A moved caret and a new selection are both drawn; only one has a signal.
	draw.connect(_close_if_left, CONNECT_DEFERRED)


func set_catalog(catalog: CueCatalog) -> void:
	completion.catalog = catalog
	cancel_code_completion()   # it offers the old one's entries


## Closes the list, and opens none for what was typed before this call.
func dismiss_list() -> void:
	_typed = ""
	cancel_code_completion()


func is_completing() -> bool:
	return get_code_completion_selected_index() >= 0


## Opens, updates or closes the list for the caret's place. `explicit` is Ctrl+Space.
func suggest(explicit: bool) -> void:
	var entries: Array = []
	if editable and get_caret_count() == 1 and not has_selection() and _row_fits():
		entries = completion.entries(self, get_caret_line(), get_caret_column(), explicit)
	if entries.is_empty():
		cancel_code_completion()
		return
	_passive = not explicit and String(completion.context.analyze(self, get_caret_line(), get_caret_column())["prefix"]).is_empty()
	var color := get_theme_color("font_color")
	for entry: Dictionary in entries:
		add_code_completion_option(entry["kind"], entry["label"], entry["insert"], color, null, entry)
	update_code_completion_options(explicit)
	_listed = _place()
	underlines.queue_redraw()


## Puts an entry of completion.entries() in place of the word left of the caret,
## and with `replace` (Shift+Enter, Shift+Tab) of the rest of that word too.
func accept(entry: Dictionary, replace: bool = false) -> void:
	var line := get_caret_line()
	var column := get_caret_column()
	var text := get_line(line)
	var start := column - String(completion.context.analyze(self, line, column)["prefix"]).length()
	var end := column
	while replace and end < text.length() and (ContextScript.is_word(text.unicode_at(end)) or text[end] == "#"):
		end += 1
	var insert: String = entry["insert"]
	var back: int = entry["back"]
	var next := text.substr(end, 1)
	if next == "(" and insert.contains("("):
		insert = insert.get_slice("(", 0)
		back = 0
	elif not next.is_empty() and (next == " " or next == ":") and insert.ends_with(next):
		insert = insert.left(-1)
	begin_complex_operation()
	if end > start:
		remove_text(line, start, line, end)
	insert_text(insert, line, start)
	set_caret_line(line)
	set_caret_column(start + insert.length() - back)
	end_complex_operation()
	_hinting = true
	_queue_hint()
	# Inside new quotes or after a root's colon there is more to offer.
	if back > 0 or insert.ends_with(":"):
		_suggest_later.call_deferred(_place())


# Deferred twice: after text_changed of the edit above, which closes the list.
func _suggest_later(place: Array) -> void:
	_suggest_at.call_deferred(place)


# Not when something was typed, pasted or undone since.
func _suggest_at(place: Array) -> void:
	if place == _place():
		suggest(false)


# What a list is made for. It is not get_version(), which goes back on undo.
func _place() -> Array:
	return [_edits, get_caret_count(), get_caret_line(), get_caret_column(), has_selection()]


func _count_edit(_from_line: int, _to_line: int) -> void:
	_edits += 1


# The caret left the list's place without an edit, or there is a selection now:
# Ctrl+A, a jump to a message, typing over an automatic bracket. After an edit,
# text_changed decides.
func _close_if_left() -> void:
	if is_completing() and _listed[0] == _edits and _listed != _place():
		cancel_code_completion()


# Whether the list has room for a row above or below the caret's, placed as
# CodeEdit places it. With none it would take keys without being seen.
func _row_fits() -> bool:
	var line := get_caret_line()
	var row := float(get_line_height())
	var rows_above := get_scroll_pos_for_line(line, get_caret_wrap_index()) - scroll_vertical
	if rows_above < 0.0 or rows_above * row >= size.y:
		return size.y >= row * 2.0   # scrolled away: the next frame brings it back
	var bottom := get_theme_stylebox("normal").get_margin(SIDE_TOP) + (rows_above + 1.0) * row
	var above := bottom - row
	var below := size.y - bottom
	var up := above > below
	var room := (above if up else below) - get_theme_stylebox("completion").get_minimum_size().y
	# The code hint takes its place first, and pushes the list further out.
	if _hinting and up != (line <= get_first_visible_line()) \
			and not completion.hint(self, line, get_caret_column()).is_empty():
		room -= get_theme_stylebox("panel", "TooltipPanel").get_minimum_size().y \
				+ get_theme_font("font").get_height(get_theme_font_size("font_size"))
	return room >= row


func _close_if_no_room() -> void:
	if is_completing() and not _row_fits():
		cancel_code_completion()


func _request_code_completion(force: bool) -> void:
	if force:
		suggest(true)


func _filter_code_completion_candidates(candidates: Array[Dictionary]) -> Array[Dictionary]:
	return candidates   # completion.entries() has filtered them


func _confirm_code_completion(replace: bool) -> void:
	var index := get_code_completion_selected_index()
	if index < 0 or not editable:
		return
	var current := _listed == _place()
	var entry: Dictionary = get_code_completion_option(index)["default_value"]
	cancel_code_completion()
	if current:
		accept(entry, replace)


func _gui_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null and button.pressed:
		if is_completing() and _listed != _place():
			cancel_code_completion()
		_typed = ""
		_passive = false   # a click in the list picks
		_drop_hint()
		return
	var key := event as InputEventKey
	if key == null or not key.pressed or key.keycode in MODIFIERS:
		return
	# Before this key sees a list of another text or caret.
	if is_completing() and _listed != _place():
		if _listed[0] != _edits:
			_after_edit()   # what the deferred text_changed is about to do
		else:
			cancel_code_completion()
	if is_completing():
		if key.is_action("ui_text_completion_accept", true) or key.is_action("ui_text_completion_replace", true):
			if _passive:
				cancel_code_completion()   # CodeEdit then takes the key as usual
		elif key.is_action("ui_up", true) or key.is_action("ui_down", true) \
				or key.is_action("ui_page_up", true) or key.is_action("ui_page_down", true):
			_passive = false
		elif key.keycode in [KEY_LEFT, KEY_RIGHT, KEY_HOME, KEY_END]:
			cancel_code_completion()
	_typed = ""
	if key.keycode == KEY_BACKSPACE:
		_typed = "\b"
	elif key.keycode == KEY_ESCAPE:
		_drop_hint()
	elif key.unicode >= 32 and not key.ctrl_pressed and not key.meta_pressed:
		_typed = String.chr(key.unicode)
		_hinting = true


func _after_edit() -> void:
	var typed := _typed
	_typed = ""
	if is_completing() and _listed == _place():
		_queue_hint()
		return   # the list is already the one for this text and caret
	var opens := not typed.is_empty() and (ContextScript.is_word(typed.unicode_at(0)) or typed in [".", "\"", ":", "#"])
	if opens or typed == "\b" and is_completing():
		suggest(false)
	else:
		cancel_code_completion()
	_queue_hint()


func _drop_hint() -> void:
	_hinting = false
	_queue_hint()


func _queue_hint() -> void:
	if _hint_due or not _hinting and underlines.hint.is_empty():
		return
	_hint_due = true
	_update_hint.call_deferred()


func _update_hint() -> void:
	_hint_due = false
	var text := ""
	if _hinting and editable and not has_selection():
		text = completion.hint(self, get_caret_line(), get_caret_column())
	if text.is_empty():
		_hinting = false
	underlines.hint_below = get_caret_line() <= get_first_visible_line()
	set_code_hint_draw_below(underlines.hint_below)
	set_code_hint(text)
	underlines.set_hint(text)
	underlines.queue_redraw()


## The column of the character at a position, and its line: (-1, -1) outside the
## text. Past the end of a line the column is its length.
func char_at(at_position: Vector2) -> Vector2i:
	var found := get_line_column_at_pos(Vector2i(at_position), false, true)
	if found.y < 0:
		return Vector2i(-1, -1)
	var length := get_line(found.y).length()
	# The column found is the nearest gap between characters.
	for column: int in [found.x, found.x - 1]:
		if column >= 0 and column < length:
			var rect := underlines.char_rect(found.y, column)
			if at_position.x >= rect.position.x and at_position.x < rect.end.x \
					and at_position.y >= rect.position.y and at_position.y < rect.end.y:
				return Vector2i(column, found.y)
	if found.x >= length:
		return Vector2i(length, found.y)
	return Vector2i(-1, -1)


func _get_tooltip(at_position: Vector2) -> String:
	if is_completing():
		return ""
	var at := char_at(at_position)
	if at.y < 0:
		return ""
	var parts := PackedStringArray()
	for message: String in underlines.messages_at(at.y, at.x):
		parts.append(CompletionScript.wrap_text(message))
	var help := completion.help(self, at.y, at.x)
	if not help.is_empty():
		parts.append(help)
	return "\n\n".join(parts)
