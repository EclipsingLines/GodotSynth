extends SceneTree
# The cue editor: highlighting, diagnostics while typing, and what happens to the
# files (save, reload, changed or deleted by someone else, unsaved text).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_editor.gd

const CodeScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const RunnerScript = preload("res://addons/godot_synth/cue/editor/cue_check_runner.gd")
const DocumentScript = preload("res://addons/godot_synth/cue/editor/cue_document.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")

const DIR := "user://test_cue_editor"
const GOOD := "state a:\n  s(\"kick\")\n"
const OTHER := "state b:\n  s(\"snare\")\n"
const BAD := "state a:\n  s(\"gong\")\n"

var failures: Array[String] = []
var catalog: Dictionary


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	catalog = CheckerScript.default_catalog()
	remove_tree(DIR)
	DirAccess.make_dir_recursive_absolute(DIR)
	var objects_before := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	test_highlighting()
	await test_corpus()
	await test_diagnostics()
	await test_editing()
	await test_save_and_reload()
	test_changed_on_disk()
	test_files()
	test_recovery()
	test_failed_writes()
	test_links_and_permissions()
	await test_lone_return()
	test_tabs_that_keep_text()
	await test_deleted_and_read_only()
	await test_drafts()
	await test_project_catalog()
	await test_shutdown()
	await process_frame
	await process_frame
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	check("no node is left behind", orphans == objects_before, "%d -> %d" % [objects_before, orphans])
	remove_tree(DIR)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


# The colour name under one column.
func kind_at(h: HighlighterScript, line: String, needle: String, offset: int = 0) -> String:
	var column := line.find(needle) + offset
	var kind := ""
	for span: Array in h.scan(line):
		if span[0] <= column:
			kind = span[1]
	return kind


func expect(h: HighlighterScript, line: String, wanted: Array) -> void:
	var wrong: Array[String] = []
	for pair: Array in wanted:
		var got := kind_at(h, line, pair[0], pair[2] if pair.size() > 2 else 0)
		if got != pair[1]:
			wrong.append("%s is %s, not %s" % [pair[0], got, pair[1]])
	check("colours of: " + line, wrong.is_empty(), ", ".join(wrong))


func test_highlighting() -> void:
	var h := HighlighterScript.new(CatalogScript.load_default().instrument_names())
	expect(h, "tempo 96 3/4 // slow", [["tempo", "keyword"], ["96", "number"], ["3/4", "number"], ["/4", "symbol"], ["// slow", "comment"]])
	expect(h, "let bass = n(\"0 ~\").scale(\"D4:minor\").s(\"bass\")",
			[["let", "keyword"], ["bass", "text"], ["n(", "function"], ["0 ~", "number"], ["~", "rest"],
			["scale", "function"], ["D4", "scale"], ["minor", "scale"], ["\"bass", "string"], ["\"bass", "instrument", 1]])
	expect(h, "  s(\"kick(3,8) [hat*2 <snare ~>] bd:3 a?0.3 | c#4, x!2@3\")",
			[["kick", "instrument"], ["(3", "repeat"], [",8", "repeat"], ["[", "bracket"], ["*2", "repeat"],
			["<", "alternation"], [">", "alternation"], ["]", "bracket"], ["bd", "string"], ["?", "probability"],
			["0.3", "probability"], ["|", "alternation"], ["c#4", "string", 1], [", x", "alternation"], ["!2", "repeat"], ["@3", "repeat"]])
	expect(h, "bind pad.lpf <- danger -2..4000",
			[["bind", "keyword"], ["pad", "instrument"], ["lpf", "function"], ["<-", "symbol"], ["danger", "text"], ["-2", "number"], ["4000", "number"]])
	expect(h, "transition * -> explore on 4 bars fade 2", [["transition", "keyword"], ["->", "symbol"], ["bars", "keyword"], ["fade", "keyword"]])
	expect(h, "  s(\"a // b\") // c", [["a ", "string"], ["b\"", "string"], ["// c", "comment"]])
	# Half-typed and broken lines
	expect(h, "  s(\"kick [snare", [["kick", "instrument"], ["[", "bracket"], ["snare", "instrument"]])
	expect(h, "  n(\"0 -", [["-", "string"]])
	expect(h, "let = .( 1. \"", [["let", "keyword"], ["1", "number"], ["\"", "string"]])
	var broken: Array[String] = ["", "\"", "/", "-", "  .", "\")\"", "s(\"D:", "?", "a?", "é ü 🎵 \"é🎵\"", "\t\t", "(((((", "\"\"\"\"\""]
	var ok := true
	for line: String in broken:
		var last := -1
		for span: Array in h.scan(line):
			ok = ok and span[0] > last and span[0] < line.length() and HighlighterScript.KINDS.has(span[1])
			last = span[0]
	check("broken lines give ascending, known spans", ok)

	var edit := CodeEdit.new()
	edit.syntax_highlighter = h
	h.set_colors({"text": Color.RED, "keyword": Color.GREEN})
	edit.text = "state a:\n" + "state ".repeat(HighlighterScript.LONG_LINE)
	check("a very long line is left in one colour",
			not h.get_line_syntax_highlighting(0).is_empty() and h.get_line_syntax_highlighting(1).is_empty())
	check("a colour that is left out is the text colour",
			h.get_color("number") == Color.RED and h.get_color("keyword") == Color.GREEN)
	edit.free()

	var missing: Array[String] = []
	for word: String in CueLib.FUNCTIONS:
		if kind_at(h, "x." + word, word) != "function" and not word in CueValidator._Run.KEYWORDS:
			missing.append(word)
	for word: String in CueValidator._Run.KEYWORDS:
		if kind_at(h, word, word) != "keyword":
			missing.append(word)
	for word: String in CueTheory.SCALES:
		if kind_at(h, "\"c:%s\"" % word, word) != "scale":
			missing.append(word)
	for word: String in CatalogScript.load_default().instrument_names():
		if kind_at(h, "s(\"%s\")" % word, word) != "instrument":
			missing.append(word)
	check("every word of the language tables is coloured", missing.is_empty(), str(missing))


func wait_checked(editor: CodeScript) -> void:
	for i: int in 2000:
		if not editor.is_checking():
			return
		await process_frame
		OS.delay_msec(2)
	check("a check finishes", false, "still checking")


func expected(text: String) -> Array:
	return CheckerScript.check_source(text, "", catalog)["diagnostics"]


func test_corpus() -> void:
	var paths: Array[String] = CheckerScript.collect_files([ProjectSettings.globalize_path("res://") + "../tests/cue_corpus",
			"res://addons/godot_synth/cue/demo"])
	var editor := CodeScript.new()
	root.add_child(editor)
	var different: Array[String] = []
	for path: String in paths:
		var text := FileAccess.get_file_as_string(path).replace("\r\n", "\n")
		editor.set_text(text)
		for line: int in editor.code.get_line_count():
			editor.code.syntax_highlighter.get_line_syntax_highlighting(line)
		await wait_checked(editor)
		if editor.diagnostics != expected(text) or editor.messages.item_count != editor.diagnostics.size() or editor.get_text() != text:
			different.append(path.get_file())
	check("every corpus and demo cue shows the diagnostics of CueChecker", paths.size() > 20 and different.is_empty(),
			"%d files, %s" % [paths.size(), different])
	editor.free()


func test_diagnostics() -> void:
	var editor := CodeScript.new()
	root.add_child(editor)
	editor.set_mark_icons(GradientTexture1D.new(), GradientTexture2D.new())
	editor.set_text("let unused = s(\"kick\")\nstate a:\n  s(\"gong\")\n")
	await wait_checked(editor)
	var code := editor.code
	check("an error and a warning mark their lines",
			code.get_line_gutter_metadata(2, 0) == "error" and code.get_line_gutter_metadata(0, 0) == "warning"
			and code.get_line_gutter_metadata(1, 0) == null, str(editor.diagnostics))
	check("with different icons and colours",
			code.get_line_gutter_icon(2, 0) != code.get_line_gutter_icon(0, 0)
			and code.get_line_background_color(2) != code.get_line_background_color(0)
			and code.get_line_background_color(1).a == 0.0)
	var message := ""
	for i: int in editor.messages.item_count:
		var d: Dictionary = editor.messages.get_item_metadata(i)
		if d["severity"] == "error":
			message = editor.messages.get_item_text(i)
			editor.messages.item_selected.emit(i)
	check("a message has line, column and code", message.begins_with("3:6  E_UNKNOWN_INSTRUMENT: "), message)
	check("a click on it jumps there", code.get_caret_line() == 2 and code.get_caret_column() == 5,
			"%d %d" % [code.get_caret_line(), code.get_caret_column()])

	# Typing: nothing at once, the new result after a pause.
	code.select(2, 5, 2, 9)
	code.insert_text_at_caret("kick")
	await process_frame
	check("typing does not check at once", editor.is_checking() and editor.messages.item_count == 2)
	await create_timer(CodeScript.CHECK_DELAY + 0.1).timeout
	await wait_checked(editor)
	check("the check follows a pause in typing",
			editor.diagnostics == expected(editor.get_text()) and code.get_line_gutter_metadata(2, 0) == null,
			str(editor.diagnostics))

	var runner := RunnerScript.new(catalog)
	var results: Array = []
	runner.finished.connect(func(d: Array) -> void: results.append(d))
	runner.request(BAD)
	runner.request("state a:\n  s(\n")
	runner.request("let x = 1\n")
	for i: int in 2000:
		runner.poll()
		if not runner.is_busy():
			break
		OS.delay_msec(2)
	check("results of replaced texts are dropped", results == [expected("let x = 1\n")], str(results))

	# Text typed while a check runs: its result must not be shown.
	editor.set_text(BAD)
	code.insert_text("\n", 0, 0)
	await process_frame
	var shown: Array = []
	editor.diagnostics_updated.connect(func(d: Array) -> void: shown.append(d))
	await create_timer(CodeScript.CHECK_DELAY + 0.1).timeout
	await wait_checked(editor)
	check("only the result of the current text is shown", shown == [expected("\n" + BAD)], str(shown))
	editor.free()


func press(editor: CodeScript, keycode: Key) -> void:
	var key := InputEventKey.new()
	key.keycode = keycode
	key.ctrl_pressed = true
	key.meta_pressed = OS.get_name() == "macOS"
	key.pressed = true
	editor.code.gui_input.emit(key)


func test_editing() -> void:
	var editor := CodeScript.new()
	root.add_child(editor)
	editor.set_text("state a:\n  s(\"kick\")\n\n  s(\"hat\")\n")
	var original := editor.get_text()
	editor.code.select(1, 0, 3, 8)
	press(editor, KEY_K)
	check("comment toggling comments the selected lines", editor.get_text() == "state a:\n  // s(\"kick\")\n\n  // s(\"hat\")\n", editor.get_text())
	press(editor, KEY_SLASH)
	check("and back", editor.get_text() == original, editor.get_text())
	editor.code.undo()
	editor.code.undo()
	check("each toggle is one undo step", editor.get_text() == original and not editor.is_modified(), editor.get_text())
	check("tabs are two spaces", editor.code.indent_use_spaces and editor.code.indent_size == 2)

	var saves: Array = []
	editor.save_requested.connect(func() -> void: saves.append(true))
	press(editor, KEY_S)
	check("Ctrl+S asks to save", saves.size() == 1)

	press(editor, KEY_F)
	editor.find_field.text = "S(\""
	editor.code.set_caret_line(0)
	editor.code.set_caret_column(0)
	var lines: Array = []
	for i: int in 3:
		editor.find()
		lines.append(editor.code.get_selection_from_line())
	editor.find(true)
	lines.append(editor.code.get_selection_from_line())
	check("find goes forwards, wraps and goes back", editor.find_bar.visible and lines == [1, 3, 1, 3], str(lines))
	await process_frame
	editor.free()


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(text.to_utf8_buffer())
	file.close()


func read(path: String) -> String:
	return FileAccess.get_file_as_bytes(path).get_string_from_utf8()


func make_panel(saved: Array = []) -> PanelScript:
	var panel := PanelScript.new()
	panel.recovery_dir = DIR.path_join("recovery")
	panel.file_saved.connect(func(path: String) -> void: saved.append(path))
	root.add_child(panel)
	return panel


func type(panel: PanelScript, text: String) -> void:
	panel.current_entry().editor.code.insert_text(text, 0, 0)


func text_of(panel: PanelScript) -> String:
	return panel.current_entry().editor.get_text()


func test_save_and_reload() -> void:
	var saved: Array = []
	var panel := make_panel(saved)
	var path := DIR.path_join("a.cue")
	write(path, GOOD)
	var cue: CueFile = load(path)
	check("a file opens", panel.open_file(path) and text_of(panel) == GOOD and panel.unsaved_paths().is_empty())
	var time := FileAccess.get_modified_time(path)
	OS.delay_msec(1100)
	panel.save_current()
	panel.save_all()
	type(panel, "x")
	panel.current_entry().editor.code.undo()
	panel.save_all()
	check("nothing is written without a change",
			saved.is_empty() and FileAccess.get_modified_time(path) == time, str(saved))

	type(panel, "// new\n")
	await process_frame   # CodeEdit reports a change at the end of the frame
	check("a change is noticed", panel.unsaved_paths() == PackedStringArray([path]) and panel.tabs.get_tab_title(0) == "a.cue (*)")
	check("it saves", panel.save_current() == OK and read(path) == "// new\n" + GOOD and saved == [path] and panel.unsaved_paths().is_empty(), read(path))
	check("a loaded CueFile has the saved text", cue.source == "// new\n" + GOOD, cue.source)
	var editor_check := EditorCheckScript.new()
	write(path, BAD)
	editor_check.mark_checked(path)
	check("the check on save skips what the editor saved", editor_check.check_paths(PackedStringArray([path])).is_empty())

	var other := DIR.path_join("b.cue")
	write(other, OTHER)
	panel.open_file(other)
	type(panel, "// b\n")
	panel.open_file(path)
	panel.open_file(other)
	check("switching files keeps unsaved text and undo",
			panel.entries.size() == 2 and text_of(panel) == "// b\n" + OTHER and panel.current_entry().editor.code.has_undo())
	panel.request_close(1)
	check("closing a changed file asks first", panel.entries.size() == 2 and panel.close_dialog != null)
	panel.close_dialog.confirmed.emit()
	check("and can save it", panel.entries.size() == 1 and read(other) == "// b\n" + OTHER, read(other))

	for variant: Array in [["\r\n", "CRLF"], ["\n", "LF"], ["\r\n", "a byte order mark"]]:
		var eol: String = variant[0]
		var bytes := "// é%sstate a:%s  s(\"kick\")" % [eol, eol]
		if variant[1] == "a byte order mark":
			bytes = String.chr(0xFEFF) + bytes
		var file_path := DIR.path_join("eol.cue")
		var file := FileAccess.open(file_path, FileAccess.WRITE)
		file.store_buffer(bytes.to_utf8_buffer())
		file.close()
		var raw := FileAccess.get_file_as_bytes(file_path)
		panel.open_file(file_path)
		type(panel, "\n")
		panel.save_current()
		var after := FileAccess.get_file_as_bytes(file_path)
		var head := 3 if variant[1] == "a byte order mark" else 0
		var wanted := raw.slice(0, head)
		wanted.append_array(eol.to_utf8_buffer())
		wanted.append_array(raw.slice(head))
		check("saving keeps " + variant[1] + " and no final newline", after == wanted, str(after))
		panel.close(panel.current_entry())
	panel.shutdown()
	panel.free()


func test_changed_on_disk() -> void:
	var saved: Array = []
	var panel := make_panel(saved)
	var path := DIR.path_join("c.cue")
	write(path, GOOD)
	panel.open_file(path)

	write(path, OTHER)
	panel.check_disk()
	check("an unchanged text follows the disk",
			text_of(panel) == OTHER and panel.unsaved_paths().is_empty() and not panel.bar.visible, text_of(panel))
	panel.current_entry().editor.code.undo()
	check("undo brings the old text back", text_of(panel) == GOOD and panel.unsaved_paths().size() == 1, text_of(panel))
	panel.current_entry().editor.code.redo()

	type(panel, "// mine\n")
	write(path, BAD)
	panel.check_disk()
	check("a changed text is kept and the panel asks",
			text_of(panel) == "// mine\n" + OTHER and panel.current_entry().conflict and panel.bar.visible)
	check("saving does not overwrite the other version",
			panel.save_current() == ERR_BUSY and panel.save_all() == PackedStringArray([path]) and read(path) == BAD and saved.is_empty())
	panel.keep_mine(panel.current_entry())
	check("keeping the text lets it be saved",
			panel.save_current() == OK and read(path) == "// mine\n" + OTHER and not panel.bar.visible, read(path))

	type(panel, "// again\n")
	write(path, GOOD)
	# Saving looks at the disk first, without a notification.
	check("a save notices a change by itself", panel.save_current() == ERR_BUSY and read(path) == GOOD, read(path))
	panel.reload(panel.current_entry())
	check("reloading takes the disk version", text_of(panel) == GOOD and panel.unsaved_paths().is_empty())
	panel.current_entry().editor.code.undo()
	check("and can be undone", text_of(panel) == "// again\n// mine\n" + OTHER, text_of(panel))
	panel.shutdown()
	panel.free()
	remove_tree(DIR.path_join("recovery"))


func test_files() -> void:
	var saved: Array = []
	var panel := make_panel(saved)
	var made := DIR.path_join("new")
	check("a new cue is created", panel.new_file(made) and saved == [made + ".cue"])
	check("its example has no diagnostics", expected(read(made + ".cue")).is_empty(), str(expected(read(made + ".cue"))))
	var path := DIR.path_join("d.cue")
	write(path, GOOD)
	panel.new_file(path)
	check("a file that exists is opened, not overwritten", read(path) == GOOD and text_of(panel) == GOOD)

	var moved := DIR.path_join("sub/e.cue")
	DirAccess.make_dir_recursive_absolute(DIR.path_join("sub"))
	type(panel, "// moved\n")
	DirAccess.rename_absolute(path, moved)
	panel.move_file(path, moved)
	check("a moved file keeps its tab and text",
			panel.current_entry().doc.path == moved and not panel.current_entry().missing and panel.save_current() == OK
			and read(moved) == "// moved\n" + GOOD and not FileAccess.file_exists(path))
	DirAccess.rename_absolute(DIR.path_join("sub"), DIR.path_join("sub2"))
	panel.move_folder(DIR.path_join("sub") + "/", DIR.path_join("sub2") + "/")
	moved = DIR.path_join("sub2/e.cue")
	check("so does a file in a moved folder", panel.current_entry().doc.path == moved and not panel.current_entry().missing)

	DirAccess.remove_absolute(moved)
	saved.clear()
	panel.check_disk()
	panel.save_all()
	check("a deleted file is reported and not brought back by itself",
			panel.current_entry().missing and panel.bar.visible and not FileAccess.file_exists(moved) and saved.is_empty())
	check("until asked to", panel.save_entry(panel.current_entry(), true) == OK and read(moved) == "// moved\n" + GOOD)

	var locked := DIR.path_join("locked.cue")
	write(locked, GOOD)
	if FileAccess.set_unix_permissions(locked, FileAccess.UNIX_READ_OWNER) == OK:
		panel.open_file(locked)
		check("a read-only file cannot be edited",
				not panel.current_entry().editor.code.editable and panel.bar.visible and panel.tabs.get_tab_title(panel.tabs.current_tab).ends_with("[read-only]"))
		type(panel, "x")
		check("nor written", panel.save_current() != OK and read(locked) == GOOD)
		panel.close(panel.current_entry())
		FileAccess.set_unix_permissions(locked, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)

	var latin := DIR.path_join("latin.cue")
	var file := FileAccess.open(latin, FileAccess.WRITE)
	file.store_buffer(PackedByteArray([47, 47, 32, 0xE9, 10]))
	file.close()
	print("(a Unicode error is expected here)")
	panel.open_file(latin)
	check("a file that is not UTF-8 is read-only", panel.current_entry().read_only and not panel.current_entry().editor.code.editable)
	panel.shutdown()
	panel.free()
	remove_tree(DIR.path_join("recovery"))


func test_recovery() -> void:
	var path := DIR.path_join("f.cue")
	write(path, GOOD)
	var panel := make_panel()
	panel.open_file(path)
	type(panel, "// unsaved\n")
	panel.shutdown()
	panel.free()
	check("closing the panel does not write the file", read(path) == GOOD)

	panel = make_panel()
	check("the next session offers the unsaved text", panel.recovery_bar.visible)
	panel.restore_offer()
	check("restoring puts it back, unsaved",
			text_of(panel) == "// unsaved\n" + GOOD and panel.unsaved_paths() == PackedStringArray([path]) and not panel.recovery_bar.visible)
	panel.shutdown()
	panel.free()

	panel = make_panel()
	panel.discard_offer()
	panel.shutdown()
	panel.free()
	panel = make_panel()
	check("a discarded offer is gone", not panel.recovery_bar.visible)
	panel.shutdown()
	panel.free()


func bytes_of(path: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(path)


func hidden_files(dir: String) -> PackedStringArray:
	var access := DirAccess.open(dir)
	access.include_hidden = true
	var out := PackedStringArray()
	for name: String in access.get_files():
		if name.begins_with("."):
			out.append(name)
	return out


# A folder of its own with one cue in it, and no recovery files from before.
func fresh_file(folder: String, text: String) -> String:
	var dir := DIR.path_join(folder)
	remove_tree(dir)
	remove_tree(DIR.path_join("recovery"))
	DirAccess.make_dir_recursive_absolute(dir)
	write(dir.path_join("x.cue"), text)
	return dir.path_join("x.cue")


func recovery_files() -> PackedStringArray:
	var dir := DIR.path_join("recovery")
	return DirAccess.get_files_at(dir) if DirAccess.dir_exists_absolute(dir) else PackedStringArray()


func drop(panel: PanelScript) -> void:
	panel.shutdown()
	panel.free()


# A disk that takes only the first `room` bytes of a file and says nothing.
func full_disk(room: int) -> Callable:
	return func(path: String, bytes: PackedByteArray) -> void:
		var file := FileAccess.open(path, FileAccess.WRITE)
		file.store_buffer(bytes.slice(0, room))
		file.close()


func test_failed_writes() -> void:
	var path := fresh_file("writes", GOOD)
	var dir := path.get_base_dir()
	var saved: Array = []
	var panel := make_panel(saved)
	panel.open_file(path)
	var long := "// " + "a long line of text\n// ".repeat(1000) + "\n"
	type(panel, long)
	for room: int in [0, 4096]:
		DocumentScript.store_hook = full_disk(room)
		var error := panel.save_current()
		panel.check_disk()
		check("a full disk (%d bytes fit) fails the save and keeps file and text" % room,
				error != OK and read(path) == GOOD and text_of(panel) == long + GOOD
				and panel.unsaved_paths().size() == 1 and saved.is_empty() and panel.bar.visible
				and hidden_files(dir).is_empty(), "%s %d %d" % [error_string(error), read(path).length(), text_of(panel).length()])
	panel.shutdown()
	check("a full disk at quit leaves no broken recovery file", recovery_files().is_empty(), str(recovery_files()))
	DocumentScript.store_hook = Callable()
	check("a long text is stored whole", panel.save_current() == OK and read(path) == long + GOOD, str(read(path).length()))

	# A rename that is refused, as when another program holds the file.
	type(panel, "// held\n")
	DocumentScript.rename_hook = func(_from: String, _to: String) -> Error: return FAILED
	check("a refused rename keeps the old file and leaves nothing",
			panel.save_current() != OK and read(path) == long + GOOD and panel.unsaved_paths().size() == 1
			and hidden_files(dir).is_empty(), str(hidden_files(dir)))

	# Windows: the old file is deleted, then the move fails.
	var names: Array = []
	DocumentScript.rename_hook = func(from: String, to: String) -> Error:
		names.append(from)
		DirAccess.remove_absolute(to)
		return FAILED
	var error := panel.save_current()
	var kept := hidden_files(dir)
	check("when the old file is gone the new copy is kept",
			error != OK and not FileAccess.file_exists(path) and kept.size() == 1
			and read(dir.path_join(kept[0])) == "// held\n" + long + GOOD, str(kept))
	check("the rename was tried again", names.size() == DocumentScript.RENAME_TRIES, str(names.size()))
	check("and the panel says where the copy is",
			kept.size() == 1 and panel.bar.visible and kept[0] in panel.bar_label.text
			and panel.current_entry().missing and panel.unsaved_paths().size() == 1, panel.bar_label.text)
	panel.check_disk()
	check("also after looking at the disk again", kept.size() == 1 and kept[0] in panel.bar_label.text, panel.bar_label.text)

	# A leftover like that one must not be in the way.
	DocumentScript.rename_hook = Callable()
	check("a leftover does not block the next save",
			panel.save_entry(panel.current_entry(), true) == OK and read(path) == "// held\n" + long + GOOD
			and hidden_files(dir) == kept, str(hidden_files(dir)))

	var tries: Array = []
	DocumentScript.rename_hook = func(from: String, to: String) -> Error:
		tries.append(from)
		if tries.size() == 1:
			DirAccess.remove_absolute(to)
			return FAILED
		return DirAccess.rename_absolute(from, to)
	type(panel, "// once\n")
	check("a rename that works the second time saves", panel.save_current() == OK and read(path).begins_with("// once\n"))

	var temps: Array = []
	DocumentScript.rename_hook = func(from: String, to: String) -> Error:
		temps.append(from.get_file())
		return DirAccess.rename_absolute(from, to)
	DocumentScript.new(dir.path_join("y.cue")).write(GOOD)
	DocumentScript.new(dir.path_join("z.cue")).write(GOOD)
	check("temporary names are hidden, apart and not cues",
			temps.size() == 2 and temps[0] != temps[1] and temps[0].begins_with(".") and temps[1].begins_with(".")
			and temps[0].get_extension() == "saving" and temps[1].get_extension() == "saving", str(temps))
	DocumentScript.rename_hook = Callable()
	drop(panel)


func test_links_and_permissions() -> void:
	if OS.get_name() == "Windows":
		return
	var path := fresh_file("links", GOOD)
	var dir := path.get_base_dir()
	var access := DirAccess.open(dir)
	DirAccess.make_dir_recursive_absolute(dir.path_join("in"))
	var real := ProjectSettings.globalize_path(path)
	# A relative link in a folder, and a link to that link.
	access.create_link("../x.cue", ProjectSettings.globalize_path(dir.path_join("in/one.cue")))
	access.create_link("in/one.cue", ProjectSettings.globalize_path(dir.path_join("two.cue")))
	var mode := FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER
	FileAccess.set_unix_permissions(real, mode)
	var doc := DocumentScript.new(dir.path_join("two.cue"))
	doc.read()
	check("saving through symbolic links writes the file and keeps the links",
			doc.write(OTHER) == OK and read(path) == OTHER and access.is_link(dir.path_join("two.cue"))
			and access.is_link(dir.path_join("in/one.cue")), read(path))
	check("and keeps the permissions", FileAccess.get_unix_permissions(path) == mode, str(FileAccess.get_unix_permissions(path)))


func test_lone_return() -> void:
	for other: String in ["a\rb\n", "a\r\r\nb\n"]:
		var path := fresh_file("cr", "start\n")
		var panel := make_panel()
		panel.open_file(path)
		write(path, other)
		panel.check_disk()
		await process_frame
		panel.save_all()
		check("a lone return that appears on disk is never written back (%s)" % other.c_escape(),
				read(path) == other and panel.current_entry().read_only and not panel.current_entry().editor.code.editable
				and panel.unsaved_paths().is_empty(), read(path).c_escape())
		drop(panel)

	var path := fresh_file("cr", "start\n")
	var panel := make_panel()
	panel.open_file(path)
	type(panel, "// mine\n")
	write(path, "sta\rrt\n")   # reads like the text that was opened
	panel.check_disk()
	check("such a version under unsaved text is a conflict", panel.current_entry().conflict)
	panel.keep_mine(panel.current_entry())
	check("keeping the text does not write over it, and says why",
			panel.save_current() != OK and read(path) == "sta\rrt\n" and text_of(panel) == "// mine\nstart\n"
			and "UTF-8" in panel.bar_label.text, panel.bar_label.text)
	drop(panel)


func test_tabs_that_keep_text() -> void:
	var path := fresh_file("tabs", GOOD)
	var panel := make_panel()
	panel.open_file(path)
	write(path, GOOD.replace("kick", "bass"))
	panel.check_disk()
	check("a change of the same length is noticed", text_of(panel) == GOOD.replace("kick", "bass"), text_of(panel))

	var other := path.get_base_dir().path_join("y.cue")
	write(other, OTHER)
	panel.open_file(other)
	type(panel, "// y\n")
	panel.move_file(path, other)
	var texts: Array = panel.entries.map(func(e: PanelScript.Entry) -> String: return e.editor.get_text())
	check("a file moved onto an unsaved tab does not close it", "// y\n" + OTHER in texts, str(texts))

	panel.close(panel.entries[0])
	var disk := read(other)
	write(other, BAD)
	panel.request_close(0)
	panel.close_dialog.confirmed.emit()
	check("a tab stays open when its Save on closing fails",
			panel.entries.size() == 1 and text_of(panel) == "// y\n" + OTHER and read(other) == BAD, disk)
	drop(panel)

	var mixed := "a\r\nb\r\nc\nd\r\n"
	path = fresh_file("tabs", mixed)
	panel = make_panel()
	panel.open_file(path)
	type(panel, "x")
	panel.save_current()
	check("mixed line endings are saved with the more common one", read(path) == "xa\r\nb\r\nc\r\nd\r\n", read(path).c_escape())
	drop(panel)


func test_deleted_and_read_only() -> void:
	var path := fresh_file("gone", GOOD)
	var panel := make_panel()
	panel.open_file(path)
	type(panel, "// mine\n")
	DirAccess.remove_absolute(path)
	var failed := panel.save_all()
	check("saving a scene does not bring back a deleted file with unsaved text",
			failed == PackedStringArray([path]) and not FileAccess.file_exists(path)
			and panel.current_entry().missing and panel.unsaved_paths().size() == 1, str(failed))
	press(panel.current_entry().editor, KEY_S)
	check("Ctrl+S in the dock does", read(path) == "// mine\n" + GOOD, read(path))

	var editor := panel.current_entry().editor
	var saves: Array = []
	editor.save_requested.connect(func() -> void: saves.append(true))
	var key := InputEventKey.new()
	key.keycode = KEY_S
	key.ctrl_pressed = true
	key.meta_pressed = OS.get_name() == "macOS"
	key.pressed = true
	editor.find_field.gui_input.emit(key)
	editor.messages.gui_input.emit(key)
	check("Ctrl+S also saves from the find field and the message list", saves.size() == 2, str(saves.size()))

	var read_only := FileAccess.UNIX_READ_OWNER
	var writable := FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER
	if FileAccess.set_unix_permissions(path, read_only) != OK:
		drop(panel)
		return
	type(panel, "// more\n")
	await process_frame
	panel.check_disk()
	check("unsaved text stays editable when its file turns read-only",
			panel.current_entry().read_only and panel.current_entry().editor.code.editable)
	check("but is not written", panel.save_current() != OK and read(path) == "// mine\n" + GOOD)
	FileAccess.set_unix_permissions(path, writable)
	check("after a successful save the tab is no longer read-only",
			panel.save_current() == OK and not panel.current_entry().read_only and not panel.bar.visible
			and not panel.tabs.get_tab_title(0).contains("read-only"), panel.tabs.get_tab_title(0))
	FileAccess.set_unix_permissions(path, read_only)
	panel.check_disk()
	check("an unchanged tab locks", not panel.current_entry().editor.code.editable)
	FileAccess.set_unix_permissions(path, writable)
	panel.check_disk()
	check("and unlocks when the file is writable again",
			panel.current_entry().editor.code.editable and not panel.current_entry().read_only and not panel.bar.visible)

	# Read-only, then deleted, then written anew.
	FileAccess.set_unix_permissions(path, read_only)
	panel.check_disk()
	FileAccess.set_unix_permissions(path, writable)
	DirAccess.remove_absolute(path)
	panel.check_disk()
	check("a read-only file that is deleted and saved again is not read-only any more",
			panel.save_entry(panel.current_entry(), true) == OK and not panel.current_entry().read_only
			and panel.current_entry().editor.code.editable and not panel.bar.visible, panel.tabs.get_tab_title(0))
	drop(panel)


# One session that leaves `text` unsaved in the file and ignores any offer.
func leave_unsaved(path: String, text: String) -> void:
	var panel := make_panel()
	panel.open_file(path)
	panel.current_entry().editor.replace_text(text)
	drop(panel)
	OS.delay_msec(20)


func test_drafts() -> void:
	check("the recovery folder is of this project's path",
			PanelScript.new_recovery_dir().get_file() == ProjectSettings.globalize_path("res://").md5_text())

	var path := fresh_file("drafts", GOOD)
	var odd := "// a" + String.chr(11) + "b" + String.chr(12) + " é 🎵\n"
	leave_unsaved(path, odd)
	var panel := make_panel()
	panel.restore_offer()
	check("text with a vertical tab is recovered", panel.current_entry() != null and text_of(panel) == odd,
			str(recovery_files()))
	drop(panel)

	path = fresh_file("drafts", GOOD)
	leave_unsaved(path, "")
	panel = make_panel()
	panel.restore_offer()
	check("so is an emptied text", panel.current_entry() != null and text_of(panel).is_empty())
	drop(panel)

	path = fresh_file("drafts", GOOD)
	leave_unsaved(path, "// draft\n")
	write(path, OTHER)
	panel = make_panel()
	panel.restore_offer()
	check("a draft older than the file is a conflict, not a save over it",
			panel.current_entry().conflict and panel.save_current() == ERR_BUSY and read(path) == OTHER
			and panel.save_all().size() == 1 and read(path) == OTHER and text_of(panel) == "// draft\n", read(path))
	check("its file is still there", recovery_files().size() == 1, str(recovery_files()))
	drop(panel)
	panel = make_panel()
	panel.restore_offer()
	check("and the conflict is there again next time", panel.current_entry().conflict and recovery_files().size() == 1)
	panel.keep_mine(panel.current_entry())
	check("saving it deletes the recovery file",
			panel.save_current() == OK and read(path) == "// draft\n" and recovery_files().is_empty(), str(recovery_files()))
	drop(panel)

	path = fresh_file("drafts", GOOD)
	leave_unsaved(path, "// draft\n")
	panel = make_panel()
	panel.restore_offer()
	var kept := recovery_files()
	check("Restore does not delete the recovery file", kept.size() == 1 and not panel.recovery_bar.visible, str(kept))
	panel.request_close(0)
	panel.close_dialog.custom_action.emit(&"discard")
	check("discarding the text does", recovery_files().is_empty(), str(recovery_files()))
	drop(panel)

	# Neither saved nor discarded: undone, then something else is saved.
	leave_unsaved(path, "// draft\n")
	panel = make_panel()
	panel.restore_offer()
	await process_frame
	panel.current_entry().editor.code.undo()
	await process_frame
	panel.save_current()
	type(panel, "// other\n")
	await process_frame
	panel.save_current()
	check("a restore that was undone keeps its file through a save",
			recovery_files().size() == 1 and panel.recovery_bar.visible, str(recovery_files()))
	panel.restore_offer()
	panel.reload(panel.current_entry())
	panel.close(panel.current_entry())
	check("so does closing a tab without saving or discarding",
			recovery_files().size() == 1 and panel.recovery_bar.visible)
	drop(panel)

	panel = make_panel()
	panel.restore_offer()
	await process_frame
	panel.current_entry().editor.code.undo()
	await process_frame
	panel.close(panel.current_entry())
	check("closing after undoing a restore offers the draft again", panel.recovery_bar.visible)
	panel.restore_offer()
	type(panel, "// newer\n")
	await process_frame
	DocumentScript.store_hook = full_disk(4)
	panel.shutdown()
	panel.free()
	DocumentScript.store_hook = Callable()
	check("a draft stays when the newer text cannot be kept at quit", recovery_files().size() == 1, str(recovery_files()))

	# Restored, edited on and left unsaved: only the newer text is kept.
	panel = make_panel()
	panel.restore_offer()
	type(panel, "// further\n")
	await process_frame
	drop(panel)
	panel = make_panel()
	panel.restore_offer()
	check("a restored and edited text replaces its draft",
			recovery_files().size() == 1 and text_of(panel) == "// further\n// draft\n", str(recovery_files()))
	drop(panel)

	path = fresh_file("drafts", GOOD)
	for text: String in ["// one\n", "// two\n", "// one\n"]:
		leave_unsaved(path, text)
		OS.delay_msec(1000)
	panel = make_panel()
	check("different drafts are all kept, the same one once", recovery_files().size() == 2, str(recovery_files()))
	check("the label has the time and says the text was not saved",
			panel.recovery_bar.visible and panel._recovery_label.text.begins_with("Not saved last time (20")
			and "(1 of 2)" in panel._recovery_label.text, panel._recovery_label.text)
	panel.restore_offer()
	var first := text_of(panel)
	panel.restore_offer()
	check("the newest is offered first", first == "// one\n" and text_of(panel) == "// two\n", first + text_of(panel))
	check("and the one it replaced is offered again", panel.recovery_bar.visible and recovery_files().size() == 2)
	panel.save_current()
	check("saving deletes only the draft that was saved", recovery_files().size() == 1, str(recovery_files()))
	drop(panel)

	path = fresh_file("drafts", "a\r\nb\r\n")
	leave_unsaved(path, "a\nc\n")
	DirAccess.remove_absolute(path)
	panel = make_panel()
	panel.restore_offer()
	check("a draft of a deleted file is restored", panel.current_entry() != null and text_of(panel) == "a\nc\n"
			and panel.current_entry().missing and recovery_files().size() == 1)
	check("and saved with the line endings it had",
			panel.save_current() == OK and read(path) == "a\r\nc\r\n" and recovery_files().is_empty(), read(path).c_escape())
	drop(panel)
	remove_tree(DIR.path_join("recovery"))


# Freed while a check runs, and taken out of the tree and put back (a moved dock).
# The instruments of the project's own catalog, also when it changes while a cue is open.
func test_project_catalog() -> void:
	var path := DIR.path_join("own.cue")
	var own := DIR.path_join("own_catalog.json")
	write(path, "state a:\n  s(\"mypad\")\n")
	write(own, JSON.stringify({"version": 1, "instruments": {"mypad": {"preset": "PadSynthPreset"}}}))
	var panel := make_panel()
	panel.open_file(path)
	var editor: CodeScript = panel.current_entry().editor
	await wait_checked(editor)
	check("an unknown instrument is an error", editor.diagnostics.size() == 1, str(editor.diagnostics))
	panel.refresh_catalog()
	check("the same catalog is not checked again", not editor.is_checking())
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, own)
	panel.refresh_catalog()
	await wait_checked(editor)
	check("an instrument of the project catalog is known", editor.diagnostics.is_empty(), str(editor.diagnostics))
	check("and has the colour of one", kind_at(editor.code.syntax_highlighter, "s(\"mypad\")", "mypad") == "instrument")
	var watch := EditorCheckScript.new()
	watch.mark_checked(path)
	write(own, JSON.stringify({"version": 1, "instruments": {"other": {"preset": "PadSynthPreset"}}}))
	check("a file marked as checked is reported when the catalog changes",
			watch.check_paths(PackedStringArray([path])).size() == 1)
	panel.refresh_catalog()
	await wait_checked(editor)
	check("an instrument taken out of it is an error again", editor.diagnostics.size() == 1, str(editor.diagnostics))
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, "")
	panel.free()


func test_shutdown() -> void:
	var long := "state a:\n" + "  s(\"bass\").slow(64)\n".repeat(600)
	var editor := CodeScript.new()
	root.add_child(editor)
	editor.set_text(long)
	check("a check is running", editor.is_checking())
	root.remove_child(editor)
	check("leaving the tree stops it", not editor.is_checking() and not editor.is_processing())
	root.add_child(editor)
	await process_frame
	await wait_checked(editor)
	check("coming back checks again", editor.diagnostics == expected(long))
	editor.check_now()
	editor.free()
	var runner := RunnerScript.new(catalog)
	runner.request(long)
	runner = null


func remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var access := DirAccess.open(path)
	access.include_hidden = true   # temporary files and links
	for name: String in access.get_files():
		FileAccess.set_unix_permissions(path.path_join(name), FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
		DirAccess.remove_absolute(path.path_join(name))
	for name: String in access.get_directories():
		remove_tree(path.path_join(name))
	DirAccess.remove_absolute(path)
