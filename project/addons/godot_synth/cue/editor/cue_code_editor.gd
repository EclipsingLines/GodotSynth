@tool
extends VBoxContainer
## A text editor for one cue: cue_code_edit.gd (highlighting, completion, help
## on hover, underlined errors) with comment toggling, find, and the diagnostics
## of CueChecker while typing. It does not use
## EditorInterface, so the tests can run it headless. Colours and icons come from
## the panel's style.
##
## Keys: Ctrl+S asks to save, Ctrl+K or Ctrl+/ toggles comments, Ctrl+F finds
## (Cmd on macOS).

## The user edited the text, or replace_text() did.
signal text_changed
## is_modified() is now `modified`.
signal modified_changed(modified: bool)
## A check of the current text has finished.
signal diagnostics_updated(diagnostics: Array)
signal save_requested

const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const RunnerScript = preload("res://addons/godot_synth/cue/editor/cue_check_runner.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const CodeEditScript = preload("res://addons/godot_synth/cue/editor/cue_code_edit.gd")

## Seconds without typing before the text is checked.
const CHECK_DELAY: float = 0.3
const MARK_GUTTER: int = 0

var code: CodeEditScript
var messages: ItemList
var status: Label
var find_bar: HBoxContainer
var find_field: LineEdit
## The diagnostics of the latest finished check, as CueChecker returns them.
var diagnostics: Array = []

var _highlighter: SyntaxHighlighter
var _runner: RefCounted
var _timer: Timer
var _baseline: String = ""
var _was_modified: bool = false
var _checked: bool = false
var _error_icon: Texture2D
var _warning_icon: Texture2D
var _custom_colors: bool = false


func _init() -> void:
	var catalog := CatalogScript.load_project()
	_runner = RunnerScript.new(catalog.validator_catalog())
	_runner.finished.connect(_on_checked)
	_highlighter = HighlighterScript.new(catalog.instrument_names())
	var split := VSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(split)

	code = CodeEditScript.new(catalog)
	code.size_flags_vertical = Control.SIZE_EXPAND_FILL
	code.size_flags_stretch_ratio = 4.0
	code.syntax_highlighter = _highlighter
	code.gutters_draw_line_numbers = true
	code.highlight_current_line = true
	# A state's layer lines start with exactly two spaces.
	code.indent_use_spaces = true
	code.indent_size = 2
	code.indent_automatic = true
	code.auto_brace_completion_enabled = true
	code.auto_brace_completion_pairs = {"(": ")", "[": "]", "\"": "\""}
	code.delimiter_comments = ["//"]
	code.delimiter_strings = ["\" \""]
	code.add_gutter(MARK_GUTTER)
	code.set_gutter_type(MARK_GUTTER, TextEdit.GUTTER_TYPE_ICON)
	code.set_gutter_width(MARK_GUTTER, 18)
	code.text_changed.connect(_on_text_changed)
	code.gui_input.connect(_on_code_input)
	split.add_child(code)

	messages = ItemList.new()
	messages.size_flags_vertical = Control.SIZE_EXPAND_FILL
	messages.custom_minimum_size.y = 64.0
	messages.item_selected.connect(_on_message_selected)
	messages.item_activated.connect(_on_message_selected)
	messages.gui_input.connect(_on_save_key.bind(messages))
	split.add_child(messages)

	_build_find_bar()

	status = Label.new()
	status.clip_text = true
	add_child(status)

	_timer = Timer.new()
	_timer.one_shot = true
	_timer.wait_time = CHECK_DELAY
	_timer.timeout.connect(check_now)
	add_child(_timer)
	set_process(false)


func _ready() -> void:
	if not _custom_colors:
		_use_default_colors()
	if not _checked:
		check_now()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		# Room for a line and a row of the completion list at any editor scale.
		code.custom_minimum_size.y = 60.0 * get_theme_default_base_scale()
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _custom_colors:
		_use_default_colors()
	elif what == NOTIFICATION_EXIT_TREE:
		shutdown()
	elif what == NOTIFICATION_ENTER_TREE and is_node_ready() and not _checked:
		check_now.call_deferred()


func _process(_delta: float) -> void:
	_runner.poll()
	if not _runner.is_busy():
		set_process(false)


## Reads the project's instruments again and checks the text against them.
func reload_catalog() -> void:
	var catalog := CatalogScript.load_project()
	_runner.set_catalog(catalog.validator_catalog())
	_highlighter.set_instruments(catalog.instrument_names())
	code.set_catalog(catalog)
	_checked = false
	check_now()


## Loads a text as the unmodified one, with an empty undo history.
func set_text(text: String) -> void:
	code.text = text
	code.dismiss_list()
	code.clear_undo_history()
	_baseline = code.text
	_update_modified()
	check_now()


func get_text() -> String:
	return code.text


## Puts another text in as one undoable edit, keeping the caret near its place.
func replace_text(text: String) -> void:
	if text == code.text:
		return
	var line := code.get_caret_line()
	var column := code.get_caret_column()
	var scroll := code.scroll_vertical
	var editable := code.editable
	code.editable = true
	code.dismiss_list()
	code.remove_secondary_carets()
	code.begin_complex_operation()
	code.select_all()
	code.delete_selection()
	code.insert_text(text, 0, 0)
	code.end_complex_operation()
	code.editable = editable
	code.deselect()
	code.set_caret_line(mini(line, code.get_line_count() - 1))
	code.set_caret_column(column)
	code.scroll_vertical = scroll
	_on_text_changed()


func is_modified() -> bool:
	return code.text != _baseline


## Says what the unmodified text is (after a save, the current one).
func set_saved_text(text: String) -> void:
	_baseline = text
	_update_modified()


func set_read_only(read_only: bool) -> void:
	code.editable = not read_only


## Checks the current text without waiting for a pause in typing.
func check_now() -> void:
	if not is_inside_tree():
		return
	_timer.stop()
	_checked = true
	_runner.request(code.text)
	set_process(true)


## True while a check is waiting or running.
func is_checking() -> bool:
	return _runner.is_busy() or not _timer.is_stopped()


## Stops checking and waits for a running check.
func shutdown() -> void:
	_timer.stop()
	_runner.stop()
	_checked = false
	set_process(false)


## Puts the caret at a 1-based line and column.
func goto(line: int, column: int) -> void:
	var at := clampi(line - 1, 0, code.get_line_count() - 1)
	code.dismiss_list()
	code.remove_secondary_carets()
	code.deselect()
	code.set_caret_line(at)
	code.set_caret_column(clampi(column - 1, 0, code.get_line(at).length()))
	code.center_viewport_to_caret()
	if code.is_inside_tree():
		code.grab_focus()


## Comments the selected lines out, or back in when all of them are comments.
func toggle_comments() -> void:
	if not code.editable:
		return
	var lines: PackedInt32Array = []
	for range_: Vector2i in code.get_line_ranges_from_carets():
		for line: int in range(range_.x, range_.y + 1):
			if not code.get_line(line).strip_edges().is_empty() and not line in lines:
				lines.append(line)
	if lines.is_empty():
		return
	var all_commented := true
	var indent := 1 << 30
	for line: int in lines:
		var text := code.get_line(line)
		var at := text.length() - text.lstrip(" \t").length()
		indent = mini(indent, at)
		all_commented = all_commented and text.substr(at, 2) == "//"
	code.dismiss_list()
	code.begin_complex_operation()
	for line: int in lines:
		var text := code.get_line(line)
		if all_commented:
			var at := text.find("//")
			var length := 3 if text.substr(at + 2, 1) == " " else 2
			code.remove_text(line, at, line, at + length)
		else:
			code.insert_text("// ", line, indent)
	code.end_complex_operation()


func open_find() -> void:
	find_bar.show()
	if code.has_selection() and not "\n" in code.get_selected_text():
		find_field.text = code.get_selected_text()
	code.set_search_text(find_field.text)
	if find_field.is_inside_tree():
		find_field.grab_focus()
		find_field.select_all()


func close_find() -> void:
	find_bar.hide()
	code.set_search_text("")
	if code.is_inside_tree():
		code.grab_focus()


## Selects the next or previous occurrence, wrapping around. Ignores case.
func find(backwards: bool = false) -> bool:
	var needle := find_field.text
	code.set_search_text(needle)
	if needle.is_empty():
		return false
	var line := code.get_caret_line()
	var column := code.get_caret_column()
	var flags := 0
	if backwards:
		flags = TextEdit.SEARCH_BACKWARDS
		if code.has_selection():
			line = code.get_selection_from_line()
			column = code.get_selection_from_column()
		column -= 1
		if column < 0:
			line = posmod(line - 1, code.get_line_count())
			column = code.get_line(line).length()
	var found := code.search(needle, flags, line, column)
	if found.x < 0:
		return false
	code.select(found.y, found.x, found.y, found.x + needle.length())
	code.center_viewport_to_caret()
	return true


## Colours by the names of cue_highlighter.gd. An empty dictionary goes back to
## the default: no highlighting, in the theme's font colour.
func set_colors(colors: Dictionary) -> void:
	_custom_colors = not colors.is_empty()
	if _custom_colors:
		_highlighter.set_colors(colors)
		code.queue_redraw()
	else:
		_use_default_colors()


func set_mark_icons(error_icon: Texture2D, warning_icon: Texture2D) -> void:
	_error_icon = error_icon
	_warning_icon = warning_icon
	_show_diagnostics()


func _use_default_colors() -> void:
	_highlighter.set_colors({"text": code.get_theme_color("font_color")})
	code.queue_redraw()


func _on_text_changed() -> void:
	_update_modified()
	text_changed.emit()
	if is_inside_tree():
		_timer.start()


func _update_modified() -> void:
	var modified := is_modified()
	if modified != _was_modified:
		_was_modified = modified
		modified_changed.emit(modified)


func _on_checked(result: Array) -> void:
	if not _timer.is_stopped():
		return   # typed since: the next check replaces this one
	diagnostics = result
	_show_diagnostics()
	diagnostics_updated.emit(diagnostics)


func _show_diagnostics() -> void:
	for line: int in code.get_line_count():
		code.set_line_gutter_icon(line, MARK_GUTTER, null)
		code.set_line_gutter_metadata(line, MARK_GUTTER, null)
		code.set_line_background_color(line, Color(0, 0, 0, 0))
	messages.clear()
	var errors := 0
	var warnings := 0
	for d: Dictionary in diagnostics:
		var error := String(d["severity"]) == "error"
		if error:
			errors += 1
		else:
			warnings += 1
		var index := messages.add_item("%d:%d  %s: %s" % [d["line"], d["col"], d["code"], d["message"]],
				_error_icon if error else _warning_icon)
		messages.set_item_metadata(index, d)
		var line := clampi(int(d["line"]) - 1, 0, code.get_line_count() - 1)
		# An error wins over a warning on the same line.
		if not error and code.get_line_gutter_metadata(line, MARK_GUTTER) == "error":
			continue
		code.set_line_gutter_metadata(line, MARK_GUTTER, "error" if error else "warning")
		code.set_line_gutter_icon(line, MARK_GUTTER, _error_icon if error else _warning_icon)
		code.set_line_background_color(line, Color(1.0, 0.25, 0.25, 0.18) if error else Color(1.0, 0.75, 0.15, 0.14))
	if diagnostics.is_empty():
		status.text = "No problems"
	else:
		status.text = "%d error%s, %d warning%s" % [errors, "" if errors == 1 else "s", warnings, "" if warnings == 1 else "s"]
	code.underlines.set_diagnostics(diagnostics)


func _on_message_selected(index: int) -> void:
	var d: Dictionary = messages.get_item_metadata(index)
	goto(int(d["line"]), int(d["col"]))


func _on_code_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed:
		return
	if key.keycode == KEY_ESCAPE and find_bar.visible and not code.is_completing():
		close_find()
	elif not key.is_command_or_control_pressed() or key.alt_pressed or key.shift_pressed:
		return
	elif key.keycode == KEY_S:
		save_requested.emit()
	elif key.keycode == KEY_K or key.keycode == KEY_SLASH:
		toggle_comments()
	elif key.keycode == KEY_F:
		open_find()
	else:
		return
	code.accept_event()


# Ctrl+S in the message list or the find field is meant for this cue too; left
# to the editor it would only save the scene.
func _on_save_key(event: InputEvent, control: Control) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and key.keycode == KEY_S and key.is_command_or_control_pressed() \
			and not key.alt_pressed and not key.shift_pressed:
		save_requested.emit()
		control.accept_event()


func _build_find_bar() -> void:
	find_bar = HBoxContainer.new()
	find_bar.hide()
	add_child(find_bar)
	find_field = LineEdit.new()
	find_field.placeholder_text = "Find"
	find_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	find_field.text_changed.connect(func(text: String) -> void: code.set_search_text(text))
	find_field.gui_input.connect(_on_find_input)
	find_field.gui_input.connect(_on_save_key.bind(find_field))
	find_bar.add_child(find_field)
	for entry: Array in [["Previous", find.bind(true)], ["Next", find.bind(false)], ["Close", close_find]]:
		var button := Button.new()
		button.text = entry[0]
		button.pressed.connect(entry[1])
		find_bar.add_child(button)


func _on_find_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed:
		return
	if key.keycode == KEY_ENTER or key.keycode == KEY_KP_ENTER:
		find(key.shift_pressed)
	elif key.keycode == KEY_ESCAPE:
		close_find()
	else:
		return
	find_field.accept_event()
