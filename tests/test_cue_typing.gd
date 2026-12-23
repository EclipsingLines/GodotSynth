extends SceneTree
# Typing in the Cue dock, with completion on: every corpus and demo cue typed
# key by key comes out as in a plain CodeEdit, however many keys arrive between
# two frames. What the list does is in test_cue_completion.gd.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_typing.gd

const CodeScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

const KEYS_PER_FRAME: Array[int] = [1, 2, 3, 5, 7, 13]

var failures: Array[String] = []


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	await test_typing_whole_cues()
	await process_frame
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func type_key(c: String) -> void:
	var keycode := KEY_ENTER if c == "\n" else KEY_TAB if c == "\t" else KEY_SPACE if c == " " \
			else OS.find_keycode_from_string(c.to_upper())
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = keycode
		event.physical_keycode = keycode
		event.unicode = c.unicode_at(0) if pressed and c != "\n" and c != "\t" else 0
		event.pressed = pressed
		root.push_input(event)


# As the dock sets its control up, without anything of cue_code_edit.gd.
func plain_like(code: CodeEdit) -> CodeEdit:
	var plain := CodeEdit.new()
	for property: String in ["indent_use_spaces", "indent_size", "indent_automatic", "auto_brace_completion_enabled",
			"auto_brace_completion_pairs", "delimiter_comments", "delimiter_strings"]:
		plain.set(property, code.get(property))
	plain.size = Vector2(800, 500)
	root.add_child(plain)
	return plain


func test_typing_whole_cues() -> void:
	var editor := CodeScript.new()
	editor.size = Vector2(800, 500)
	root.add_child(editor)
	var code := editor.code
	var plain := plain_like(code)
	var paths: Array[String] = CheckerScript.collect_files([ProjectSettings.globalize_path("res://") + "../tests/cue_corpus",
			"res://addons/godot_synth/cue/demo"])
	var texts: Array[String] = []
	for path: String in paths:
		texts.append(FileAccess.get_file_as_string(path).replace("\r\n", "\n"))
	var lists := 0
	# Headless, a frame is mostly a pause.
	var pause := OS.low_processor_usage_mode_sleep_usec
	OS.low_processor_usage_mode_sleep_usec = 0
	var keys := 0
	for braces: bool in [true, false]:
		code.auto_brace_completion_enabled = braces
		plain.auto_brace_completion_enabled = braces
		# A plain CodeEdit does nothing between frames, so it needs one pass.
		var expected: Array[String] = []
		plain.grab_focus()
		for text: String in texts:
			plain.text = ""
			for c: String in text:
				type_key(c)
			expected.append(plain.text)
		for rate: int in KEYS_PER_FRAME:
			var wrong: Array[String] = []
			for i: int in texts.size():
				code.dismiss_list()
				code.text = ""
				code.grab_focus()
				await process_frame
				var text := texts[i]
				for k: int in text.length():
					type_key(text[k])
					keys += 1
					if (k + 1) % rate == 0:
						await process_frame
						lists += 1 if code.is_completing() else 0
				for frame: int in 3:
					await process_frame
				if code.text != expected[i]:
					var at := 0
					while at < mini(code.text.length(), expected[i].length()) and code.text[at] == expected[i][at]:
						at += 1
					wrong.append("%s at %d: %s" % [paths[i].get_file(), at, code.text.substr(maxi(at - 30, 0), 60).c_escape()])
			check("cues typed %d keys a frame%s come out as typed" % [rate, "" if braces else " without automatic brackets"],
					wrong.is_empty(), str(wrong))
	OS.low_processor_usage_mode_sleep_usec = pause
	print("%d keys typed, a list open after %d frames" % [keys, lists])
	check("lists were open while typing them", texts.size() > 30 and lists > 100, "%d cues, %d" % [texts.size(), lists])
	plain.free()
	editor.shutdown()
	editor.free()
