extends SceneTree
# Completion, the call hint, help on hover and underlines of the Cue dock.
# In the tables, ¦ marks the caret ( | means something in mini-notation).
# Whole cues are typed in test_cue_typing.gd.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_completion.gd

const CodeScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const EditScript = preload("res://addons/godot_synth/cue/editor/cue_code_edit.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const ReferenceScript = preload("res://addons/godot_synth/cue/cue_reference.gd")

const MARK := "¦"
const TWO := "state calm:\n  s(\"kick\")\nstate fight:\n  s(\"snare\")\n"
const PARAM := "param danger 0..1 = 0.25\n"
## Slowest answer allowed at any caret place, with room for a slow CI machine.
const SLOWEST_MSEC := 100.0
## A time over this is measured again, and the quickest counts: a busy machine
## slows one try, slow code all of them.
const AGAIN_OVER_MSEC := 25.0
const TRIES := 5

var failures: Array[String] = []
var completion: CompletionScript
var scratch: CodeEdit


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	var orphans_before := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	completion = CompletionScript.new(CueCatalog.load_default())
	scratch = CodeEdit.new()
	test_places()
	test_accept()
	test_accepted_functions_parse()
	test_every_position()
	test_project_catalog()
	test_hints()
	test_help()
	test_cache()
	test_examples()
	await test_typing()
	await test_keys_in_one_frame()
	await test_list_left_behind()
	await test_list_on_screen()
	await test_underlines()
	await test_wrapped_lines()
	await test_off_the_list_and_hint()
	scratch.free()
	await process_frame
	await process_frame
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	check("no node is left behind", orphans == orphans_before, "%d -> %d" % [orphans_before, orphans])
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


# Puts the text in the CodeEdit and the caret at the mark.
func put(edit: CodeEdit, marked: String) -> void:
	var at := marked.find(MARK)
	var before := marked.substr(0, at)
	edit.text = before + marked.substr(at + 1)
	edit.set_caret_line(before.count("\n"))
	edit.set_caret_column(before.length() - before.rfind("\n") - 1)


func marked_text(edit: CodeEdit) -> String:
	var lines := edit.text.split("\n")
	var line := edit.get_caret_line()
	lines[line] = lines[line].insert(edit.get_caret_column(), MARK)
	return "\n".join(lines)


func names(marked: String, explicit: bool = false) -> PackedStringArray:
	put(scratch, marked)
	var out := PackedStringArray()
	for entry: Dictionary in completion.entries(scratch, scratch.get_caret_line(), scratch.get_caret_column(), explicit):
		out.append(entry["name"])
	return out


# `wanted` must be offered and `unwanted` not. With nothing wanted and nothing
# unwanted, nothing at all may be offered.
func offers(marked: String, wanted: Array, unwanted: Array = [], explicit: bool = false) -> void:
	var got := names(marked, explicit)
	var wrong: Array[String] = []
	for name: String in wanted:
		if not name in got:
			wrong.append("no " + name)
	for name: String in unwanted:
		if name in got:
			wrong.append("offers " + name)
	if wanted.is_empty() and unwanted.is_empty() and not got.is_empty():
		wrong.append("offers %s" % got)
	check("%s%s" % ["Ctrl+Space " if explicit else "", marked.c_escape()], wrong.is_empty(),
			", ".join(wrong) + " (got %s)" % got)


func test_places() -> void:
	var statements: Array = ["tempo", "seed", "let", "param", "state", "transition", "stinger", "bind"]
	# Statements, only in column 0.
	offers("¦", [])
	offers("¦", statements, ["on", "stack", "s"], true)
	offers("st¦", ["state", "stinger"], ["stack", "let"])
	offers("state¦", [])
	offers("tempo 100\nte¦", [])
	offers("te¦", ["tempo"])
	offers(TWO + "st¦", ["state", "stinger"], ["stack", "struct"])
	offers("state a:\n¦", ["state"], ["stack"], true)
	offers("state a:\n¦  s(\"a\")", [], [], true)
	# Layers, at two spaces in a state.
	offers("state a:\n  st¦", ["stack"], ["state", "stinger", "struct"])
	offers("state a:\n  ¦", ["s", "stack", "silence", "sine"], ["state", "fast", "rev"], true)
	offers("state a:\n  ¦", [])
	offers("state a:\n    st¦", [])
	offers("let x = 1\n  st¦", [])
	offers("state a:\n  s(\"kick\")\n\n  // more\n  si¦", ["sine", "silence"])
	offers("state a:\n  stack(s(\"kick\"),\n    si¦", ["sine", "silence"])
	offers("state a:\n  stack(\n  si¦", ["sine"])
	offers("stack(s(\"a\"),\nsi¦", ["sine", "silence"])
	offers("stack(s(\"a\"))\nsi¦", [])
	# Broken lines above do not matter.
	offers("state a:\n  s(\"kick\"\n  sta¦", ["stack"])
	offers("state a:\n  s(\"kick).fast(\nstate b:\n  sa¦", ["saw"])
	offers("state a:\n  ((((( ]] \"\n  sa¦", ["saw"])
	offers("@@ ?? !!\nstate a:\n  sa¦", ["saw"])
	# Methods after a dot.
	offers("state a:\n  s(\"kick\").¦", ["fast", "every", "gain", "s", "n", "note"], ["stack", "sine", "silence"])
	offers("state a:\n  s(\"kick\").ev¦", ["every"], ["euclid"])
	offers("state a:\n  s(\"kick\")\n  .fa¦", ["fast"], ["stack"])
	offers("state a:\n  s(\"kick\")\n  .¦", ["fast", "rev"], ["stack"])
	offers("state a:\n  sine.ra¦", ["range", "rarely"], ["rand"])
	offers("state a:\n  stack(s(\"a\"), s(\"b\")).¦", ["slow"])
	offers("state a:\n  s(\"a\").every(4, rev().¦", ["fast"], ["stack"])
	offers("state a:\n  1.¦", [])
	offers("state a:\n  .¦", [])
	offers(".¦", [])
	offers(")))).¦", [])
	offers("state a:\n  s(\"a\") ¦", [], [], true)
	offers("state a:\n  s(\"a\") fa¦", [])
	# Arguments.
	offers("state a:\n  s(\"x\").every(4, ¦", ["rev", "fast"], ["stack", "sine"], true)
	offers("state a:\n  s(\"x\").every(4, ¦", [])
	offers("state a:\n  s(\"x\").every(4, re¦", ["rev", "release"], ["rand"])
	offers("state a:\n  s(\"x\").sometimes(de¦", ["degrade", "decay"])
	offers("state a:\n  s(\"x\").gain(si¦", ["sine"])
	offers("state a:\n  s(\"x\").fast(¦", ["sine", "game", "run"], ["rev", "gain"], true)
	offers("state a:\n  cat(s(\"a\"), ¦", ["s", "silence"], ["fast"], true)
	offers("state a:\n  s(\"x\").every(¦, rev())", ["sine"], ["rev"], true)
	# Lets: the ones above, of the right sort.
	offers("let bass = s(\"bass\")\nstate x:\n  ba¦", ["bass"])
	offers("state x:\n  ba¦\nlet bass = s(\"bass\")", [], ["bass"])
	offers("let soft = gain(0.5)\nstate x:\n  so¦", [], ["soft"])
	offers("let soft = gain(0.5)\nlet tune = s(\"pad\")\nstate x:\n  s(\"a\").every(2, ¦", ["soft"], ["tune"], true)
	offers("let soft = gain(0.5)\nlet softer = soft\nstate x:\n  s(\"a\").off(1, so¦", ["soft", "softer"])
	# A let cannot use itself.
	offers("let bass = ba¦", [], ["bass"])
	offers("let bass = s(\"a\")\nlet bus = b¦", ["bass"], ["bus"])
	offers("let t = (fast(2))\nstate x:\n  s(\"a\").every(4, ¦", ["t"], [], true)
	offers("let p = (s(\"a\")).fast(2)\nstate x:\n  s(\"a\").every(4, ¦", ["rev"], ["p"], true)
	offers("let x = lp¦", ["lpf", "lpq"])
	offers("let x = ¦", ["s", "sine", "rev"], [], true)
	offers("let x = s(\"a\").¦", ["rev"])
	# Instruments in s(), mini-notation otherwise left alone.
	offers("state a:\n  s(\"¦", ["bass", "kick", "snare", "hat", "pad", "lead", "arp"], ["stack"])
	offers("state a:\n  s(\"ki¦", ["kick"], ["bass"])
	offers("state a:\n  s(\"kick¦", [])
	offers("state a:\n  s(\"kick ¦", [])
	offers("state a:\n  s(\"kick ha¦\")", ["hat"])
	offers("state a:\n  s(\"<kick [sn¦", ["snare"])
	offers("state a:\n  s(\"é🎵 ki¦", ["kick"])
	offers("state a:\n  s(\"bass:¦", [])
	offers("state a:\n  s(\"bass:k¦", [])
	offers("state a:\n  s(\"kick(3,¦", [])
	offers("state a:\n  s(\"kick*2¦", [])
	offers("state a:\n  n(\"0 2\").s(\"pa¦", ["pad"])
	offers("state a:\n  s(ki¦", ["kick"])
	offers("state a:\n  n(\"0 ki¦", [])
	offers("state a:\n  fill(\"ki¦", [])
	offers("\"ki¦", [])
	# Scales and notes.
	offers("state a:\n  n(\"0\").scale(\"D:¦", ["major", "dorian"], ["kick"])
	offers("state a:\n  n(\"0\").scale(\"D:mi¦", ["minor", "mixolydian", "minPent"], ["major"])
	offers("state a:\n  n(\"0\").scale(\"<C:major A:m¦", ["minor"])
	offers("state a:\n  n(\"0\").scale(\"c¦", [])
	offers("state a:\n  n(\"0\").scale(\"¦", ["c", "f#", "bb"], ["major", "h"], true)
	offers("state a:\n  note(\"c#¦", ["c#3", "c#4"], ["d3"], true)
	offers("state a:\n  note(\"c4¦", [])
	offers("state a:\n  note(\"e¦", [])
	# Either case names a note, and the letter typed stays.
	offers("state a:\n  n(\"0\").scale(\"D¦", [])
	offers("state a:\n  n(\"0\").scale(\"D¦", ["D", "D#", "Db"], ["d", "d#"], true)
	offers("state a:\n  n(\"0\").scale(\"D4¦", [])
	offers("state a:\n  n(\"0\").scale(\"F#¦", [])
	offers("state a:\n  note(\"C#¦", [])
	offers("state a:\n  note(\"Eb¦", [])
	offers("state a:\n  note(\"C#¦", ["C#3", "C#4"], ["c#3"], true)
	offers("state a:\n  s(\"KI¦", ["kick"])
	# Declared names.
	offers(PARAM + "state a:\n  s(\"x\").gain(game(\"¦", ["danger"])
	offers(PARAM + "state a:\n  s(\"x\").gain(game(da¦", ["danger"])
	offers("state a:\n  s(\"x\").gain(game(\"da¦\nparam danger = 0", ["danger"])
	offers(TWO + "transition ¦", ["calm", "fight", "*"], ["stack"], true)
	offers(TWO + "transition ca¦", ["calm"], ["fight"])
	offers(TWO + "transition calm -> f¦", ["fight"], ["calm"])
	offers(TWO + "transition calm -> ¦", ["calm", "fight"], ["*"], true)
	offers(TWO + "transition * ->f¦", ["fight"])
	offers(TWO + "transition calm -> fight o¦", ["on"])
	offers(TWO + "transition calm -> fight ¦", ["on", "fade", "fill"], [], true)
	offers(TWO + "transition calm -> fight on ¦", ["now", "beat", "bar"], ["bars"], true)
	offers(TWO + "transition calm -> fight on 4 b¦", ["bars", "beats"])
	offers(TWO + "transition calm -> fight on bar f¦", ["fade", "fill"], ["on"])
	offers(TWO + "transition calm -> fight fade 2 f¦", ["fill"], ["fade"])
	offers(TWO + "transition calm -> fight fill st¦", ["stack"])
	offers(TWO + "transition calm -> fight fill s(\"sn¦", ["snare"])
	offers("transition ¦ -> ", ["*"], [], true)
	offers("transition -> ->¦ ->", [])
	offers("stinger win o¦", ["on"])
	offers("stinger win on ¦", ["beat", "bar"], [], true)
	offers("stinger win on beat l¦", ["len"])
	offers("stinger win len 2 o¦", [], ["on"])
	offers("stinger win: st¦", ["stack"])
	offers("stinger win on bar len 2: s(\"¦", ["kick"])
	offers("bind ¦", ["pad", "kick"], [], true)
	offers("bind pa¦", ["pad"])
	offers("bind pad.¦", ["lpf", "detune", "gain"], ["hpf", "fast"])
	offers("bind hat.¦", ["hpf"], ["lpf"])
	offers("bind nothing.¦", [])
	offers(PARAM + "bind pad.lpf <- da¦", ["danger"])
	offers(PARAM + "bind pad.lpf <- ¦", ["danger"], [], true)
	offers(PARAM + "bind pad.lpf <- danger ¦", [], [], true)
	# New names, numbers and comments.
	for marked: String in ["let st¦", "state st¦", "param da¦", "stinger st¦", "state a: st¦", "tempo 1¦", "seed ¦",
			"// st¦", "state a:\n  s(\"a\") // fa¦", "state a:\n  // s(\"ki¦", "state a:\n  s(\"x\").gain(0.¦",
			"state a:\n  s(\"x\").fast(2¦"]:
		offers(marked, [])
	for marked: String in ["// ¦", "state a:\n  s(\"a\") // ¦", "state a:\n  // s(\"¦", "state a:\n  s(\"a\"). // fa¦"]:
		offers(marked, [], [], true)
	offers("state\ta:\n  sta¦", ["stack"])


func entry_named(edit: CodeEdit, name: String) -> Dictionary:
	for entry: Dictionary in completion.entries(edit, edit.get_caret_line(), edit.get_caret_column(), true):
		if entry["name"] == name:
			return entry
	return {}


func accepts(before: String, name: String, after: String, replace: bool = false) -> void:
	var edit := EditScript.new()
	root.add_child(edit)
	put(edit, before)
	var entry := entry_named(edit, name)
	if entry.is_empty():
		check("accept %s in %s" % [name, before.c_escape()], false, "not offered")
	else:
		edit.accept(entry, replace)
		check("accept %s in %s%s" % [name, before.c_escape(), " (Tab)" if replace else ""],
				marked_text(edit) == after, marked_text(edit).c_escape())
	edit.free()


func test_accept() -> void:
	var a := "state a:\n  "
	accepts(a + "sta¦", "stack", a + "stack(¦)")
	accepts(a + "¦", "s", a + "s(\"¦\")")
	accepts(a + "s(\"a\").re¦", "rev", a + "s(\"a\").rev()¦")
	accepts(a + "sin¦", "sine", a + "sine¦")
	accepts(a + "s(\"a\").ev¦", "every", a + "s(\"a\").every(¦)")
	accepts(a + "s(\"a\").sc¦", "scale", a + "s(\"a\").scale(\"¦\")")
	accepts(a + "s(\"a\").cho¦", "chord", a + "s(\"a\").chord(¦)")
	accepts(a + "s(\"ki¦\")", "kick", a + "s(\"kick¦\")")
	accepts(a + "s(\"ki¦ck\")", "kick", a + "s(\"kick¦\")", true)
	accepts(a + "s(\"ki¦ck\")", "kick", a + "s(\"kick¦ck\")")
	accepts(a + "s(\"a\").fa¦(2)", "fast", a + "s(\"a\").fast¦(2)")
	accepts(a + "s(\"a\").fa¦st(2)", "fast", a + "s(\"a\").fast¦(2)", true)
	accepts(a + "n(\"0\").scale(\"c#¦\")", "c#", a + "n(\"0\").scale(\"c#:¦\")")
	accepts(a + "n(\"0\").scale(\"c¦:minor\")", "c", a + "n(\"0\").scale(\"c¦:minor\")")
	accepts(a + "n(\"0\").scale(\"D¦\")", "D", a + "n(\"0\").scale(\"D:¦\")")
	accepts(a + "note(\"C#¦\")", "C#4", a + "note(\"C#4¦\")")
	accepts(a + "s(ki¦", "kick", a + "s(\"kick\"¦")
	accepts("st¦", "state", "state ¦")
	accepts("st¦ a:", "state", "state¦ a:")
	accepts("bind pad.lp¦", "lpf", "bind pad.lpf¦")
	accepts(TWO + "transition calm -> fi¦", "fight", TWO + "transition calm -> fight¦")


# Every function, as completion inserts it and with its arguments filled in,
# gives a layer that parses.
func test_accepted_functions_parse() -> void:
	var arguments := {"numeric": "2", "pattern": "s(\"kick\")", "transform": "rev()", "string": "kick"}
	var broken: Array[String] = []
	var edit := EditScript.new()
	root.add_child(edit)
	for name: String in CueLib.FUNCTIONS:
		var function: Dictionary = CueLib.FUNCTIONS[name]
		var before := "state a:\n  ¦" if function["kind"] != "method" else "state a:\n  s(\"kick\").¦"
		put(edit, before)
		var entry := entry_named(edit, name)
		if entry.is_empty():
			broken.append(name + " is not offered")
			continue
		edit.accept(entry)
		var parts := PackedStringArray()
		# A string argument is inserted with its quotes, optional or not.
		for i: int in (1 if function["arg_kinds"] == ["string"] else int(function["min_args"])):
			var kinds: Array = function["arg_kinds"]
			parts.append(arguments[kinds[mini(i, kinds.size() - 1)]])
		var line := edit.get_caret_line()
		edit.insert_text(", ".join(parts), line, edit.get_caret_column())
		var parsed: Dictionary = ParserScript.parse(edit.text)
		if not parsed["ok"]:
			broken.append("%s: %s" % [edit.text.c_escape(), parsed["diagnostics"][0]["message"]])
	edit.free()
	check("every function inserted by completion parses", broken.is_empty(), str(broken))


func cue_paths() -> Array[String]:
	return CheckerScript.collect_files([ProjectSettings.globalize_path("res://") + "../tests/cue_corpus",
			"res://addons/godot_synth/cue/demo"])


# The time `what` takes. A slow try is repeated, with nothing remembered.
func quickest_msec(what: Callable, context: RefCounted) -> float:
	var best := INF
	for i: int in TRIES:
		var start := Time.get_ticks_usec()
		what.call()
		best = minf(best, (Time.get_ticks_usec() - start) / 1000.0)
		if best <= AGAIN_OVER_MSEC:
			break
		context.clear_cache()
	return best


# Asks everything at every caret place of every cue, and of every cue cut off
# there, as when it is being typed.
func test_every_position() -> void:
	var places := 0
	var worst := 0.0
	var worst_at := ""
	for path: String in cue_paths():
		var text := FileAccess.get_file_as_string(path).replace("\r\n", "\n")
		for cut: bool in [false, true]:
			scratch.text = text
			for line: int in scratch.get_line_count():
				var length := scratch.get_line(line).length()
				for column: int in length + 1:
					if cut:
						var lines := text.split("\n")
						var head := "\n".join(lines.slice(0, line))
						scratch.text = head + ("\n" if line > 0 else "") + lines[line].left(column)
					var msec := quickest_msec(func() -> void:
						completion.entries(scratch, line, column, false)
						completion.entries(scratch, line, column, true)
						completion.hint(scratch, line, column)
						completion.help(scratch, line, column), completion.context)
					places += 1
					if msec > worst:
						worst = msec
						worst_at = "%s %d:%d" % [path.get_file(), line + 1, column + 1]
					if cut:
						scratch.text = text
	# A script error here would fail the run in verify.sh.
	check("every caret place of every cue answers", places > 5000, "%d places" % places)
	check("and each within %d ms" % SLOWEST_MSEC, worst < SLOWEST_MSEC, "%.1f ms at %s" % [worst, worst_at])
	print("%d caret places, slowest %.2f ms" % [places, worst])


func test_project_catalog() -> void:
	var catalog := CueCatalog.load_default()
	var own := CueCatalog.from_dict({"version": 1, "instruments": {"choir": {"config": "res://sounds/choir.tres",
			"role": "pad", "description": "My choir.", "controls": {"release": {"target": "release", "lo": 0, "hi": 4}}}}})
	for name: String in own._inst:
		catalog._inst[name] = own._inst[name]
	var edit := EditScript.new()
	root.add_child(edit)
	edit.set_catalog(catalog)
	put(edit, "state a:\n  s(\"ch¦")
	var found: Array = edit.completion.entries(edit, 1, 7, false)
	check("an instrument of the project is offered", found.size() == 1 and found[0]["name"] == "choir", str(found))
	put(edit, "bind choir.re¦")
	found = edit.completion.entries(edit, 0, 13, false)
	check("with its controls", found.size() == 1 and found[0]["name"] == "release", str(found))
	var help: String = edit.completion.instrument_help("choir")
	check("and its help", help.contains("res://sounds/choir.tres") and help.contains("release 0..4")
			and help.contains("My choir."), help)
	edit.free()


func test_hints() -> void:
	var a := "state a:\n  s(\"a\")"
	var current := String.chr(0xFFFF)
	var cases := {
		a + ".every(¦": "every(%snumeric%s, transform)" % [current, current],
		a + ".every(4, ¦": "every(numeric, %stransform%s)" % [current, current],
		a + ".every(4, rev(¦": "every(numeric, %stransform%s)" % [current, current],
		a + ".every(4, fast(¦": "fast(%snumeric%s)" % [current, current],
		a + ".scale(\"D:¦": "scale(%s[string]%s)" % [current, current],
		"state a:\n  stack(s(\"a\"), s(\"b\"), ¦": "stack(%spattern...%s)" % [current, current],
		a + ".range(0, 1, 2, ¦": "range(numeric, %snumeric%s)" % [current, current],
		a + ".fast(2)¦": "",
		a + ".nothing(¦": "",
		"// fast(¦": "",
		"(¦": "",
		# An unclosed call in one layer does not reach into the next.
		"state a:\n  every(4, s(\"a\")\n  s(\"b\") ¦": "",
	}
	var wrong: Array[String] = []
	for marked: String in cases:
		put(scratch, marked)
		var got := completion.hint(scratch, scratch.get_caret_line(), scratch.get_caret_column())
		if got != cases[marked]:
			wrong.append("%s: %s" % [marked.c_escape(), got])
	check("the call hint marks the current argument", wrong.is_empty(), str(wrong))


func help_at(text: String, word: String, offset: int = 0) -> String:
	scratch.text = text
	for line: int in scratch.get_line_count():
		var column := scratch.get_line(line).find(word)
		if column >= 0:
			return completion.help(scratch, line, column + offset)
	return ""


func test_help() -> void:
	var missing: Array[String] = []
	for name: String in CueLib.FUNCTIONS:
		var function: Dictionary = CueLib.FUNCTIONS[name]
		var called := name + ("" if function["max_args"] == 0 and function["kind"] != "method" else "()")
		var text := "state a:\n  s(\"x\").%s" % called if function["kind"] == "method" else "state a:\n  %s" % called
		var help := help_at(text, called)
		if function["kind"] == "method":
			help = help_at(text, "." + called, 1)
		if not (help.begins_with(CueReference.signature(name, function)) and help.contains("Example: ")):
			missing.append(name)
		var example: String = function["example"]
		var layer := example if not example.begins_with("sine.") else "s(\"hat\").gain(%s)" % example
		var diagnostics: Array = CheckerScript.check_source("key C:major\nparam danger = 0\nstate a:\n  %s\n" % layer, "",
				example_catalog().validator_catalog())["diagnostics"]
		if not diagnostics.is_empty() or not example.contains(name):
			missing.append("example of %s: %s" % [name, diagnostics])
	check("every function and method has help with a working example", missing.is_empty(), str(missing))

	var base := "let a = gain(1)\nstate calm:\n  s(\"kick\")\n"
	var keyword_text := {
		"tempo": "tempo 90", "seed": "seed 1", "let": "let a = s(\"a\")", "param": "param p = 0",
		"state": "state a:", "transition": "transition a -> b", "stinger": "stinger x: s(\"a\")",
		"bind": "bind pad.lpf <- p", "on": "transition a -> b on bar", "fade": "transition a -> b fade 1",
		"fill": "transition a -> b fill s(\"a\")", "len": "stinger x len 2: s(\"a\")",
		"now": "transition a -> b on now", "beat": "transition a -> b on beat", "bar": "transition a -> b on bar",
		"bars": "transition a -> b on 2 bars", "beats": "transition a -> b on 2 beats",
	}
	missing.clear()
	var catalog := CueCatalog.load_default().validator_catalog()
	for word: String in CueValidator._Run.KEYWORDS:
		var text: String = keyword_text[word]
		var help := help_at(text, " " + word if text.find(" " + word) >= 0 else word, 1 if text.find(" " + word) >= 0 else 0)
		if not help.begins_with(CompletionScript.wrap_text(ReferenceScript.KEYWORDS[word]["form"])) or not help.contains("Example: "):
			missing.append(word)
		# The examples must be real cue text. Lets are read in order, so those come first.
		var example: String = ReferenceScript.KEYWORDS[word]["example"]
		var states := "state calm:\n" if word != "state" else ""
		var source := "%s%s\n%sstate fight:\n  s(\"kick\")\n" % ["param danger = 0\n" if word != "param" else "", example,
				"state calm:\n  s(\"kick\")\n" if word != "state" else "  s(\"kick\")\n"]
		var diagnostics: Array = CheckerScript.check_source(source, "", catalog)["diagnostics"]
		for d: Dictionary in diagnostics:
			if d["severity"] == "error":
				missing.append("example of %s: %s" % [word, d["message"]])
	check("every keyword has help with a working example", missing.is_empty(), str(missing))

	missing.clear()
	for name: String in CueCatalog.load_default().instrument_names():
		var help := help_at(base + "  s(\"%s bass\")" % name, "\"%s bass" % name, 1)
		var sound := "Silent: " if CueCatalog.load_default().is_silent(name) else "Preset: "
		if not (help.begins_with(name + ": instrument") and help.contains(sound) and help.contains("Controls: ")):
			missing.append(name)
	for name: String in CueTheory.SCALES:
		var help := help_at("state a:\n  n(\"0\").scale(\"D4:%s\")" % name, "D4:", 4)
		if not (help.begins_with("D4:%s: scale\nNotes: d" % name) and help.contains("Example: ")):
			missing.append(name + ": " + help)
	check("every instrument and scale has help", missing.is_empty(), str(missing))

	var cue := PARAM + base + "  n(\"0\").s(\"pad\").gain(game(\"danger\")).every(2, a)\nstinger hit: s(\"kick\")\n" \
			+ "transition * -> calm\nbind pad.lpf <- danger\nstate b:\n  note(\"c4\")\n"
	var cases := [
		["game(\"danger", 6, "param danger\nRange 0..1, default 0.25"],
		["param danger", 6, "param danger\nRange 0..1, default 0.25"],
		["<- danger", 3, "param danger"],
		["calm:", 0, "state calm\nDeclared on line 3, 2 layers."],
		["-> calm", 3, "state calm"],
		["pad.lpf <-", 0, "pad: instrument, pad"],
		["pad.lpf <-", 4, "lpf(numeric)"],
		["pad\")", 0, "pad: instrument"],
		["hit:", 0, "stinger hit"],
		["a)", 0, "let a = gain(1)"],
		["c4", 0, "c4: note, MIDI 60"],
	]
	missing.clear()
	for entry: Array in cases:
		var help := help_at(cue, entry[0], entry[1])
		if not help.begins_with(entry[2]):
			missing.append("%s+%d: %s" % [entry[0], entry[1], help.c_escape()])
	check("help for params, states, stingers, lets, notes and binds", missing.is_empty(), str(missing))
	var layered := help_at("state z:\n  stack(s(\"a\"),\n  s(\"b\"))\n  .fast(2)\n\n  // c\n  s(\"c\")\nstate y:\n  s(\"d\")", "z:")
	check("a state's layers are counted, not its lines", layered.contains(", 2 layers."), layered)
	check("a bind says the instrument's range", help_at(cue, "pad.lpf <-", 4).contains("On pad: 20..20000"))
	var silent: Array[String] = []
	for text: String in ["", "// state", "  // fast stack", "@ $ 12", "\"", "\"kick", "  xyz", "  \"zz:qq\""]:
		scratch.text = text
		for line: int in scratch.get_line_count():
			for column: int in range(-1, scratch.get_line(line).length() + 2):
				var help := completion.help(scratch, line, column)
				if not help.is_empty():
					silent.append("%s:%d %s" % [text.c_escape(), column, help.c_escape()])
	check("no help for comments and unknown words", silent.is_empty(), str(silent))
	var long_lines: Array[String] = []
	for name: String in CueLib.FUNCTIONS:
		for line: String in CompletionScript.function_help(name).split("\n"):
			if line.length() > CompletionScript.WRAP + 20:
				long_lines.append(line)
	check("help is wrapped", long_lines.is_empty(), str(long_lines))


# The events of the first eight cycles of a layer.
func events(layer: String) -> PackedStringArray:
	var parsed: Dictionary = ParserScript.parse("key C:major\nparam danger = 0.5\nstate a:\n  %s\n" % layer)
	var out := PackedStringArray()
	if not parsed["ok"]:
		return out
	var pattern: CuePattern = CueLib.compile(parsed["ast"], 1)["states"]["a"]
	for hap: CueHap in pattern.onsets_in(CueFrac.make(0), CueFrac.make(8)):
		out.append("%s %s %s" % [hap.whole.begin, hap.whole.end, hap.value])
	out.sort()
	return out


# The layer without its calls of one method.
func without(layer: String, method: String) -> String:
	var at := layer.find("." + method + "(")
	while at >= 0:
		var depth := 0
		var end := at + method.length() + 1
		while end < layer.length():
			depth += 1 if layer[end] == "(" else -1 if layer[end] == ")" else 0
			end += 1
			if depth == 0:
				break
		layer = layer.left(at) + layer.substr(end)
		at = layer.find("." + method + "(")
	return layer


# Controls only saved patches have (a built-in instrument has no mono voice to slide
# and no formant sound to sing a vowel).
const SAVED_PATCH_CONTROLS := ["glide", "vowel"]


# With the instrument the examples use for the controls no built-in one has.
static func example_catalog() -> CueCatalog:
	var controls := {}
	for name: String in ["attack", "decay", "sustain", "release", "pan"]:
		controls[name] = {"target": name, "lo": 0, "hi": 4}
	var own := CueCatalog.from_dict({"version": 1, "instruments": {"choir": {"preset": "PadSynthPreset", "role": "pad",
			"description": "My choir.", "controls": controls}}})
	var catalog := CueCatalog.load_default()
	for name: String in own._inst:
		catalog._inst[name] = own._inst[name]
	# As if "lead" were a saved patch with a mono formant voice, for SAVED_PATCH_CONTROLS.
	catalog._inst["lead"]["controls"]["vowel"] = {"target": "vowel", "lo": 0.0, "hi": 4.0, "curve": "linear", "out_lo": 0.0, "out_hi": 4.0}
	catalog._inst["lead"]["controls"]["glide"] = {"target": "glide", "lo": 0.0, "hi": 2.0, "curve": "linear", "out_lo": 0.0, "out_hi": 2.0}
	return catalog


# An example has to do what the help says, not only to check without errors.
func test_examples() -> void:
	var catalog := example_catalog()
	var wrong: Array[String] = []
	var instrument := RegEx.create_from_string("s\\(\"(\\w+)")
	var scale := RegEx.create_from_string("scale\\(\"([^\"]+)\"\\)")
	for name: String in CueLib.FUNCTIONS:
		var function: Dictionary = CueLib.FUNCTIONS[name]
		var example: String = function["example"]
		var layer := example if not example.begins_with("sine.") else "s(\"hat*8\").gain(%s)" % example
		if function["kind"] == "method" and events(layer) == events(without(layer, name)) and not name in CueLib.CONTROL_METHODS:
			wrong.append(name + " changes nothing")
		if name in CueLib.CONTROL_METHODS and name not in ["gain", "velocity", "legato"]:
			var used := instrument.search(example).get_string(1)
			if not name in catalog.control_names(used):
				wrong.append("%s: %s has no such control" % [name, used])
			var built_in := false
			for other: String in CueCatalog.load_default().instrument_names():
				built_in = built_in or name in CueCatalog.load_default().control_names(other)
			if not built_in and not name in SAVED_PATCH_CONTROLS:
				wrong.append(name + ": no built-in instrument has it")
		# Notes read from a scale stay in it, unless the example moves by semitones on purpose.
		var found := scale.search(example)
		if found != null and name != "transpose":
			var parsed := CueTheory.parse_scale(found.get_string(1))
			var allowed: Array = parsed["steps"].map(func(step: int) -> int: return posmod(parsed["root_midi"] + step, 12))
			for event: String in events(layer):
				var note := RegEx.create_from_string("\"note\": ([\\d.]+)").search(event)
				if note != null and not posmod(int(note.get_string(1).to_float()), 12) in allowed:
					wrong.append("%s leaves the scale: %s" % [name, event])
					break
	check("every example does what its help says", wrong.is_empty(), str(wrong))


func test_cache() -> void:
	put(scratch, "state a:\n  s(\"kick\").fa¦")
	var first: Dictionary = completion.context.analyze(scratch, 1, 14)
	var declared: Dictionary = completion.context.declarations(scratch)
	check("a place of one text is read once", is_same(first, completion.context.analyze(scratch, 1, 14))
			and is_same(declared, completion.context.declarations(scratch)))
	scratch.insert_text("let x = 1\n", 0, 0)
	check("and again after an edit", completion.context.declarations(scratch)["lets"].has("x")
			and completion.context.analyze(scratch, 1, 14)["place"] != first["place"])
	var other := CodeEdit.new()
	other.text = "let y = 1"
	check("and for another text", completion.context.declarations(other)["lets"].keys() == ["y"])
	other.free()


func key(keycode: Key, unicode: int = 0, ctrl: bool = false, alt: bool = false, shift: bool = false) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = keycode
		event.physical_keycode = keycode
		event.unicode = unicode if pressed else 0
		event.ctrl_pressed = ctrl
		event.alt_pressed = alt
		event.shift_pressed = shift
		event.pressed = pressed
		root.push_input(event)


func frames(count: int = 3) -> void:
	for i: int in count:
		await process_frame


func type_key(c: String) -> void:
	if c == "\n":
		key(KEY_ENTER)
	elif c == "\t":
		key(KEY_TAB)
	else:
		key(KEY_SPACE if c == " " else OS.find_keycode_from_string(c.to_upper()), c.unicode_at(0))


func type_text(text: String) -> void:
	for c: String in text:
		type_key(c)
		await frames()


# All the keys in one frame, as when the editor was busy while they were typed.
func burst(text: String) -> void:
	for c: String in text:
		type_key(c)
	await frames()


func click(at: Vector2, double: bool = false) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
		event.position = at
		event.global_position = at
		event.double_click = double and pressed
		event.pressed = pressed
		root.push_input(event)


func make_editor(size: Vector2 = Vector2(800, 500)) -> CodeScript:
	var editor := CodeScript.new()
	editor.size = size
	root.add_child(editor)
	return editor


func drop_editor(editor: CodeScript) -> void:
	editor.shutdown()
	editor.free()


func test_keys_in_one_frame() -> void:
	var editor := make_editor()
	var code := editor.code
	var a := "state a:\n  "
	# [before, typed with a frame after each key, then in one frame, expected]
	var cases := [
		[a + "s(\"a\")¦", ".re", "v\n", a + "s(\"a\").rev\n  ¦"],
		[a + "¦", "s(\"kic", "k\")\n", a + "s(\"kick\")\n  ¦"],
		[a + "s(\"a\")¦", ".ga", "x\n", a + "s(\"a\").gax\n  ¦"],
		[a + "s(\"kick\")¦", ".fas", "t(2)\n", a + "s(\"kick\").fast(2)\n  ¦"],
		[a + "s(\"a\")¦", ".re", "v\t", a + "s(\"a\").rev  ¦"],
		# Nothing was on screen yet, so nothing can have been chosen.
		[a + "¦", "", "sta\n", a + "sta\n  ¦"],
		# The list of ".r" is updated before Enter takes from it.
		[a + "s(\"a\")¦", ".r", "el\n", a + "s(\"a\").release(¦)"],
	]
	for entry: Array in cases:
		await start(editor, entry[0])
		await type_text(entry[1])
		await burst(entry[2])
		check("%s then %s in one frame" % [(entry[0] + entry[1]).c_escape(), entry[2].c_escape()],
				marked_text(code) == entry[3], marked_text(code).c_escape())

	await start(editor, a + "s(\"a\")¦")
	await burst(".every(4, ")
	check("the hint after keys in one frame", code.underlines.hint == "every(numeric, transform)", code.underlines.hint)
	key(KEY_ESCAPE)
	await frames()
	await start(editor, a + "s(\"a\")¦")
	for c: String in ".every(":
		type_key(c)
	key(KEY_ESCAPE)
	await frames()
	check("Escape in the same frame as the call leaves no hint", code.underlines.hint == "" and not code.is_completing(),
			code.underlines.hint)

	# Ctrl+Space in the same frame as the key before it keeps its list.
	await start(editor, a + "¦")
	type_key("s")
	key(KEY_SPACE, 0, true)
	await frames()
	check("Ctrl+Space right after a key leaves its list open", code.is_completing())
	await start(editor, a + "s(\"a\")¦")
	await type_text(".")
	type_key("r")
	key(KEY_DOWN)
	await frames()
	check("the arrows right after a key choose from the updated list", code.is_completing()
			and code.get_code_completion_selected_index() == 1, str(code.get_code_completion_selected_index()))
	# A modifier between two keys of one frame is not the last key typed.
	await start(editor, a + "¦")
	type_key("s")
	type_key("t")
	key(KEY_SHIFT)
	await frames()
	check("Shift does not stop the list from opening", code.is_completing())
	drop_editor(editor)


# Opens a list on "sta", does something to the text or caret and presses the key
# that takes an entry, all in one frame.
func left_behind(editor: CodeScript, what: String, change: Callable, keycode: Key, wait: bool = false) -> void:
	var code := editor.code
	editor.set_text("")
	await start(editor, "seed 1\nstate a:\n  s(\"gong\")\n  ¦")
	await type_text("sta")
	var open := code.is_completing()
	change.call()
	if wait:
		await frames()
	key(keycode)
	await frames()
	check("%s, then %s%s: nothing is taken" % [what, OS.get_keycode_string(keycode), " a frame later" if wait else ""],
			open and not code.text.contains("stack"), "%s open=%s" % [code.text.c_escape(), open])


func test_list_left_behind() -> void:
	var editor := make_editor()
	var code := editor.code
	var elsewhere := LineEdit.new()
	root.add_child(elsewhere)
	var changes := {
		"goto()": func() -> void: editor.goto(3, 6),
		"Ctrl+A": func() -> void: key(KEY_A, 0, true),
		"a click elsewhere": func() -> void:
			click(code.global_position + Vector2(code.get_rect_at_line_column(0, 3).get_center())),
		"text without a key": func() -> void: code.insert_text_at_caret("x"),
		"Ctrl+Z": func() -> void: key(KEY_Z, 0, true),
		"Ctrl+Z and Ctrl+Shift+Z": func() -> void:
			key(KEY_Z, 0, true)
			key(KEY_Z, 0, true, false, true),
		"Ctrl+K": func() -> void: key(KEY_K, 0, true),
		"a reload": func() -> void: editor.replace_text("state b:\n  s(\"kick\")\n  sta"),
		"set_text()": func() -> void: editor.set_text("state b:\n  s(\"kick\")\n  sta"),
		"focus lost, text changed, focus back": func() -> void:
			elsewhere.grab_focus()
			code.insert_text_at_caret("x")
			code.grab_focus(),
	}
	for what: String in changes:
		for keycode: Key in [KEY_ENTER, KEY_TAB]:
			for wait: bool in [false, true]:
				# Undo and redo leave the same text and caret, in two edits.
				if not (wait and what == "Ctrl+Z and Ctrl+Shift+Z"):
					await left_behind(editor, what, changes[what], keycode, wait)

	# goto() and Ctrl+A leave no list to be seen, and the key does what it does without one.
	for what: String in ["goto()", "Ctrl+A"]:
		var texts := PackedStringArray()
		for listed: bool in [true, false]:
			editor.set_text("")
			await start(editor, "state a:\n  s(\"gong\")\n  sta¦" if not listed else "state a:\n  s(\"gong\")\n  ¦")
			if listed:
				await type_text("sta")
			changes[what].call()
			await frames()
			check("%s closes the list" % what, not code.is_completing())
			key(KEY_ENTER)
			await frames()
			texts.append(marked_text(code))
		check("%s then Enter is as without a list" % what, texts[0] == texts[1], str(texts))

	# Typing over an automatic bracket moves the caret without an edit.
	await start(editor, "state a:\n  s(\"¦\")")
	await type_text("ki")
	var open := code.is_completing()
	await type_text("\"")
	check("typing over an automatic quote closes the list", open and not code.is_completing(), code.text.c_escape())

	# Entries only confirm for the place they were listed for.
	await start(editor, "state a:\n  ¦")
	await type_text("sta")
	code.insert_text_at_caret("x")
	code.confirm_code_completion()
	check("accepting refuses an entry of another text", code.text == "state a:\n  stax", code.text.c_escape())
	await start(editor, "state a:\n  ¦")
	await type_text("sta")
	code.set_caret_column(2)
	code.confirm_code_completion()
	check("or of another caret", code.text == "state a:\n  sta", code.text.c_escape())

	# Accepting a call with quotes goes on to their list, unless the text is undone first.
	await start(editor, "state a:\n  s(\"a\")¦")
	await type_text(".sca")
	key(KEY_ENTER)
	key(KEY_Z, 0, true)
	await frames()
	check("undo in the same frame as an accept opens nothing", not code.is_completing(), code.text.c_escape())

	# What was typed before a jump opens nothing where the caret lands.
	await start(editor, "state a:\n  si\n  ¦")
	type_key("s")
	editor.goto(2, 5)
	await frames()
	check("a key and goto() in one frame open nothing", not code.is_completing())

	elsewhere.free()
	drop_editor(editor)


# The first row of the list, where CodeEdit puts it below the caret.
func list_row(code: CodeEdit, row: int) -> Vector2:
	var caret := Rect2(code.get_rect_at_line_column(code.get_caret_line(), code.get_caret_column()))
	return code.global_position + Vector2(caret.end.x, caret.end.y + code.get_line_height() * (row + 0.6))


func test_list_on_screen() -> void:
	var editor := make_editor()
	var code := editor.code
	var a := "state a:\n  "

	# The mouse.
	await start(editor, a + "¦")
	await type_text("si")
	click(list_row(code, 1))
	await frames()
	var index := code.get_code_completion_selected_index()
	check("a click in the list marks an entry", index == 1, str(index))
	var chosen: String = code.get_code_completion_option(maxi(index, 0))["default_value"]["name"]
	click(list_row(code, 1), true)
	await frames()
	check("a double click takes it", code.text == a + chosen, code.text.c_escape())
	await start(editor, a + "¦")
	await type_text("si")
	var at := list_row(code, 1)
	code.insert_text_at_caret("x")
	click(at, true)
	await frames()
	check("a double click on a list of another text takes nothing", not code.text.contains("(")
			and not code.is_completing(), code.text.c_escape())

	# Enter and Tab put the entry in front of the rest of a word, with Shift over it.
	for entry: Array in [[KEY_ENTER, false, "kick¦ck"], [KEY_TAB, false, "kick¦ck"], [KEY_ENTER, true, "kick¦"],
			[KEY_TAB, true, "kick¦"], [KEY_KP_ENTER, false, "kick¦ck"]]:
		await start(editor, a + "s(\"k¦ck\")")
		await type_text("i")
		key(entry[0], 0, false, false, entry[1])
		await frames()
		check("%s%s in the middle of a word" % ["Shift+" if entry[1] else "", OS.get_keycode_string(entry[0])],
				marked_text(code) == a + "s(\"%s\")" % entry[2], marked_text(code).c_escape())
		code.undo()
		check("one undo takes it back", code.text == a + "s(\"kick\")", code.text.c_escape())

	await start(editor, a + "n(\"0\").scale(\"¦\")")
	await type_text("D4")
	key(KEY_ENTER)
	await frames()
	check("an upper-case root that is complete stays as typed", code.text.contains("scale(\"D4\n"), code.text.c_escape())

	await start(editor, a + "s¦")
	code.add_caret(0, 0)
	key(KEY_SPACE, 0, true)
	await frames()
	check("nothing is offered with several carets", not code.is_completing())
	code.remove_secondary_carets()

	# The catalog.
	await start(editor, a + "s(\"¦\")")
	await type_text("k")
	code.set_catalog(CueCatalog.load_default())
	check("a new catalog closes the list", not code.is_completing())
	var path := "user://test_cue_completion_catalog.json"
	FileAccess.open(path, FileAccess.WRITE).store_string(JSON.stringify({"version": 1, "instruments": {"choir":
			{"preset": "PadSynthPreset", "role": "pad", "description": "My choir.", "controls": {}}}}))
	var before: Variant = ProjectSettings.get_setting(CueCatalog.PROJECT_SETTING, "")
	ProjectSettings.set_setting(CueCatalog.PROJECT_SETTING, path)
	editor.reload_catalog()
	await start(editor, a + "s(\"¦\")")
	await type_text("ch")
	check("completion offers the instruments of a reloaded catalog", code.is_completing()
			and code.get_code_completion_option(0)["default_value"]["name"] == "choir", code.text.c_escape())
	ProjectSettings.set_setting(CueCatalog.PROJECT_SETTING, before)
	DirAccess.remove_absolute(path)
	drop_editor(editor)

	await test_low_dock()


func test_low_dock() -> void:
	var editor := make_editor()
	var scaled := Theme.new()
	scaled.default_base_scale = 2.0
	editor.theme = scaled
	check("the text area's least height grows with the editor scale", editor.code.custom_minimum_size.y == 120.0,
			str(editor.code.custom_minimum_size.y))
	drop_editor(editor)

	var code := EditScript.new()
	root.add_child(code)
	var row := float(code.get_line_height())
	for entry: Array in [[row + 8.0, false, "one row high"], [row * 2.0 + 20.0, true, "with a row below the caret"]]:
		code.size = Vector2(500, entry[0])
		code.text = ""
		code.grab_focus()
		await frames()
		await type_text("st")
		check("a text area %s %s the list" % [entry[2], "shows" if entry[1] else "does not open"],
				code.is_completing() == entry[1], str(code.size.y))
	code.size.y = row + 8.0
	await frames()
	check("a list that loses its room closes", not code.is_completing())
	key(KEY_ENTER)
	await frames()
	check("and Enter is a new line", code.text == "st\n", code.text.c_escape())
	code.free()


func start(editor: CodeScript, marked: String) -> void:
	put(editor.code, marked)
	editor.code.grab_focus()
	await frames()


# Real key events through the viewport.
func test_typing() -> void:
	var editor := CodeScript.new()
	editor.size = Vector2(800, 500)
	root.add_child(editor)
	var code := editor.code
	var a := "state a:\n  "

	await start(editor, a + "¦")
	await type_text("sta")
	check("typing opens the list", code.is_completing())
	key(KEY_ENTER)
	await frames()
	check("Enter takes the entry", marked_text(code) == a + "stack(¦)" and not code.is_completing(), marked_text(code).c_escape())
	await type_text("s(\"")
	check("new quotes offer the instruments", code.is_completing() and code.get_code_completion_options().size() == CueCatalog.load_default().instrument_names().size(),
			marked_text(code).c_escape())
	key(KEY_ENTER)
	await frames()
	check("with nothing chosen Enter is a new line", code.text.contains("s(\"\n") and not code.is_completing(),
			code.text.c_escape())

	await start(editor, a + "s(\"a\")¦")
	await type_text(".")
	check("a dot offers the methods", code.is_completing())
	key(KEY_TAB)
	await frames()
	check("with nothing chosen Tab is a tab", code.text == a + "s(\"a\"). " and not code.is_completing(), code.text.c_escape())

	await start(editor, a + "s(\"a\")¦")
	await type_text(".")
	key(KEY_DOWN)
	await frames()
	var chosen: String = code.get_code_completion_option(code.get_code_completion_selected_index())["default_value"]["name"]
	key(KEY_ENTER)
	await frames()
	check("after the arrows Enter takes the chosen one",
			code.text.begins_with(a + "s(\"a\")." + chosen) and code.get_line_count() == 2, code.text.c_escape())

	await start(editor, a + "¦")
	await type_text("sin")
	check("a part of a word offers it", code.is_completing())
	await type_text("e")
	check("a complete word does not", not code.is_completing())
	key(KEY_ENTER)
	await frames()
	check("and Enter is a new line", code.text.begins_with(a + "sine\n"), code.text.c_escape())

	await start(editor, a + "s(\"a\") // ¦")
	await type_text("sta.")
	check("nothing opens in a comment", not code.is_completing())
	key(KEY_SPACE, 0, true)
	await frames()
	check("not even on Ctrl+Space", not code.is_completing())

	await start(editor, a + "¦")
	key(KEY_SPACE, 0, true)
	await frames()
	check("Ctrl+Space opens the list with nothing typed", code.is_completing() and marked_text(code) == a + "¦")
	key(KEY_ENTER)
	await frames()
	check("and Enter takes from it", code.text != a and code.get_line_count() == 2, code.text.c_escape())

	await start(editor, a + "¦")
	await type_text("stax")
	check("the list closes when nothing matches", not code.is_completing())
	key(KEY_BACKSPACE)
	await frames()
	check("Backspace does not open it", not code.is_completing())
	await start(editor, a + "¦")
	await type_text("st")
	var two := code.get_code_completion_options().size()
	await type_text("a")
	key(KEY_BACKSPACE)
	await frames()
	check("but updates an open one", code.is_completing() and code.get_code_completion_options().size() == two,
			"%d" % code.get_code_completion_options().size())
	editor.open_find()
	code.grab_focus()
	await frames()
	key(KEY_ESCAPE)
	await frames()
	check("Escape closes the list before the find bar", not code.is_completing() and editor.find_bar.visible)
	key(KEY_ESCAPE)
	await frames()
	check("and then the find bar", not editor.find_bar.visible)

	await start(editor, a + "¦")
	code.insert_text_at_caret("sta")
	await frames()
	check("a paste opens nothing", not code.is_completing())
	code.undo()
	await frames()
	check("nor does undo", not code.is_completing())
	editor.set_read_only(true)
	key(KEY_SPACE, 0, true)
	await frames()
	check("nothing is offered in a read-only text", not code.is_completing())
	editor.set_read_only(false)

	var saved := [0]
	editor.save_requested.connect(func() -> void: saved[0] += 1)
	await start(editor, a + "¦")
	await type_text("sta")
	key(KEY_S, 0, true)
	await frames()
	check("Ctrl+S saves with the list open", saved[0] == 1 and marked_text(code) == a + "sta¦", marked_text(code).c_escape())

	await start(editor, a + "s(\"a\")¦")
	await type_text(".every(")
	check("typing a call shows its arguments", code.underlines.hint == "every(numeric, transform)", code.underlines.hint)
	await type_text("4, ")
	check("the hint stays with the next argument", code.underlines.hint == "every(numeric, transform)", code.underlines.hint)
	key(KEY_END)
	await frames()
	check("and goes when the caret leaves the call", code.underlines.hint == "", code.underlines.hint)
	await start(editor, a + "s(\"a\").fast(¦2)")
	check("clicking into a call shows no hint", code.underlines.hint == "")

	editor.shutdown()
	editor.free()


# The expected rectangle of the characters [from, to) on one row.
func cells(code: CodeEdit, line: int, from: int, to: int) -> Rect2:
	var out := Rect2(code.get_rect_at_line_column(line, from + 1))
	for column: int in range(from + 1, to):
		out = out.merge(Rect2(code.get_rect_at_line_column(line, column + 1)))
	return out


func diagnostic(line: int, col: int, severity: String = "error", code: String = "E_TEST") -> Dictionary:
	return {"line": line, "col": col, "severity": severity, "code": code, "message": "%d:%d" % [line, col]}


func test_underlines() -> void:
	var editor := CodeScript.new()
	editor.size = Vector2(800, 500)
	root.add_child(editor)
	var code := editor.code
	var underlines := code.underlines

	# The end of the word is found from the text.
	var spans := [
		["  s(\"gong\")", 5, Vector2i(5, 9)], ["  s(\"kick gong!3\")", 10, Vector2i(10, 14)],
		["  gonk(2)", 2, Vector2i(2, 6)], ["tempp 100", 4, Vector2i(0, 5)],
		["  s(\"x\").scale(\"D:foo\")", 16, Vector2i(16, 21)], ["  s(12345)", 4, Vector2i(4, 9)],
		["  s(\"a\")", 4, Vector2i(4, 7)], ["transition a -> b", 13, Vector2i(13, 15)],
		["  s(\"a\"", 7, Vector2i(7, 8)], ["", 0, Vector2i(0, 1)], ["a  b", 1, Vector2i(1, 2)],
		["  s(\"bd [\")", 9, Vector2i(9, 10)],
	]
	var wrong: Array[String] = []
	for entry: Array in spans:
		var got := underlines.span(entry[0], entry[1])
		if got != entry[2]:
			wrong.append("%s at %d: %s" % [entry[0], entry[1], got])
	check("a diagnostic's end is found from the text", wrong.is_empty(), str(wrong))

	# Real diagnostics: tabs and wide characters before the word.
	editor.set_text("state a:\n  stack(\ts(\"kick\"),\tgonk(1))\n  stack(\ts(\"x\"),\t\tfats)\n")
	await wait_checked(editor)
	await frames()
	var found := underlines.rects()
	var expected: Array[Rect2] = []
	for word: Array in [[1, "gonk"], [2, "x"], [2, "fats"]]:
		var column := code.get_line(word[0]).find(word[1])
		expected.append(cells(code, word[0], column, column + word[1].length()))
	var rects: Array = found.map(func(e: Dictionary) -> Rect2: return e["rect"])
	check("underlines sit under the wrong words, after tabs too",
			expected.all(func(r: Rect2) -> bool: return r in rects) and found.size() == 3, "%s, not %s" % [rects, expected])
	hold_checks(editor, true)
	underlines.set_diagnostics([diagnostic(2, 6)])
	code.text = "state a:\n  s(\"漢字 gong\")\n"
	underlines.set_diagnostics([diagnostic(2, 9)])
	await frames()
	found = underlines.rects()
	check("and after wide characters", found.size() == 1 and found[0]["rect"] == cells(code, 1, 8, 12)
			and found[0]["rect"].position.x > cells(code, 1, 6, 7).position.x, str(found))
	code.insert_text("x", 1, 0)
	check("an edited line loses its underline until the next check", underlines.rects().is_empty())

	underlines.set_diagnostics([diagnostic(1, 1, "error", "E_NO_STATE"), diagnostic(0, 0),
			diagnostic(99, 7, "warning")])
	await frames()
	found = underlines.rects()
	check("a file-wide one has no underline, one past the end is at the end",
			found.size() == 1 and found[0]["line"] == code.get_line_count() - 1 and not found[0]["error"], str(found))

	# Scrolling.
	var lines := PackedStringArray()
	for i: int in 200:
		lines.append("  gonk%d(1)" % i)
	code.text = "\n".join(lines)
	underlines.set_diagnostics([diagnostic(3, 3), diagnostic(150, 3)])
	await frames()
	var top: Rect2 = underlines.rects()[0]["rect"]
	check("only the lines on screen have rectangles", underlines.rects().size() == 1)
	code.scroll_vertical = 1
	await frames()
	check("underlines follow scrolling",
			underlines.rects()[0]["rect"].position.y == top.position.y - code.get_line_height(), str(underlines.rects()))
	code.set_line_as_first_visible(140)
	await frames()
	found = underlines.rects()
	check("to lines far down", found.size() == 1 and found[0]["line"] == 149, str(found))
	code.scroll_vertical = 0
	code.text = "  gonk(1)" + " ".repeat(300) + "far"
	underlines.set_diagnostics([diagnostic(1, 3)])
	await frames()
	code.scroll_horizontal = 800
	await frames()
	check("a word scrolled out sideways has none", underlines.rects().is_empty(), str(underlines.rects()))
	code.scroll_horizontal = 0

	# Folding.
	code.line_folding = true
	code.gutters_draw_fold_gutter = true
	code.text = "state a:\n  gonk(1)\n  gonk(2)\nstate b:\n  gonk(3)"
	underlines.set_diagnostics([diagnostic(2, 3), diagnostic(3, 3), diagnostic(5, 3)])
	await frames()
	var unfolded := underlines.rects()
	code.fold_line(0)
	await frames()
	found = underlines.rects()
	check("folded lines have no underline, those below move up", unfolded.size() == 3 and found.size() == 1
			and found[0]["line"] == 4 and found[0]["rect"].position.y < unfolded[2]["rect"].position.y, str(found))
	code.unfold_all_lines()
	code.text = "state a:\n" + "  s(\"kick\")\n".repeat(100) + "state b:\n  gonk(1)"
	underlines.set_diagnostics([diagnostic(103, 3)])
	await frames()
	code.fold_line(0)
	await frames()
	found = underlines.rects()
	check("a line below a long folded block keeps its underline", found.size() == 1 and found[0]["line"] == 102, str(found))
	code.unfold_all_lines()

	# Wrapped lines.
	code.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	code.text = "  s(\"" + "kick ".repeat(40) + "gong\")\n  gonk(1)"
	underlines.set_diagnostics([diagnostic(1, 206), diagnostic(2, 3)])
	await frames()
	found = underlines.rects()
	for i: int in 200: # The wrapped layout may take more frames on a busy machine.
		if found.size() == 2:
			break
		await frames(1)
		found = underlines.rects()
	check("underlines follow wrapped lines", found.size() == 2 and found[0]["rect"] == cells(code, 0, 205, 209)
			and found[0]["rect"].position.y > code.get_rect_at_line_column(0, 1).position.y
			and found[1]["rect"].position.y > found[0]["rect"].position.y, str(found))
	underlines.set_diagnostics([{"line": 1, "col": 6, "severity": "error", "code": "E_X", "message": "long"}])
	code.wrap_mode = TextEdit.LINE_WRAPPING_NONE

	# The font size, which the editor scale sets.
	var thin := underlines.thickness()
	code.add_theme_font_size_override("font_size", 40)
	await frames()
	code.text = "  gonk(1)"
	underlines.set_diagnostics([diagnostic(1, 3)])
	await frames()
	found = underlines.rects()
	check("underlines grow with the font", underlines.thickness() > thin
			and found[0]["rect"] == cells(code, 0, 2, 6), "%s %s" % [underlines.thickness(), found])
	code.remove_theme_font_size_override("font_size")

	# Hover.
	hold_checks(editor, false)
	editor.set_text("state a:\n  s(\"gong\").fast(2)\n")
	await wait_checked(editor)
	await frames()
	var hover := func(column: int, line: int = 1) -> String:
		return code.get_tooltip(Vector2(code.get_rect_at_line_column(line, column + 1).get_center()))
	var tip: String = hover.call(6)
	check("hovering an error shows its message", tip.contains("E_UNKNOWN_INSTRUMENT: unknown instrument 'gong'"), tip)
	tip = hover.call(13)
	check("hovering a method shows its help", tip.begins_with("fast(numeric)\n") and tip.contains("Example: "), tip)
	check("hovering nothing shows nothing", code.get_tooltip(Vector2(700, 300)) == "" and hover.call(1) == "")
	editor.set_text("state a:\n  s(\"kick\"")
	await wait_checked(editor)
	await frames()
	var end := code.get_rect_at_line_column(1, code.get_line(1).length())
	tip = code.get_tooltip(Vector2(end.end.x + 3, end.get_center().y))
	check("an error past the end of a line can be hovered", tip.begins_with("E_SYNTAX: "), tip)

	# Many errors: only the screen is looked at.
	var many := "state a:\n" + "  s(\"gong gang gung\")\n".repeat(1200)
	editor.set_text(many)
	await wait_checked(editor)
	await frames()
	var msec := quickest_msec(func() -> void: found = underlines.rects(), code.completion.context)
	found = underlines.rects()
	check("with %d errors drawing looks only at the screen" % editor.diagnostics.size(),
			editor.diagnostics.size() > 3000 and found.size() < 100 and msec < 30.0,
			"%d rects, %.1f ms" % [found.size(), msec])
	print("%d errors: %d rectangles in %.2f ms" % [editor.diagnostics.size(), found.size(), msec])
	hold_checks(editor, true)
	code.text = "  s(\"" + "x ".repeat(1500) + "\")"
	var diagnostics: Array = []
	for i: int in 1500:
		diagnostics.append(diagnostic(1, 6 + i * 2))
	underlines.set_diagnostics(diagnostics)
	await frames()
	check("and at most %d of one line" % underlines.MAX_PER_LINE, underlines.spans(0).size() == underlines.MAX_PER_LINE)

	# Every diagnostic of the corpus gets a span inside its line.
	wrong.clear()
	for path: String in cue_paths():
		var text := FileAccess.get_file_as_string(path).replace("\r\n", "\n")
		code.text = text
		for d: Dictionary in CheckerScript.check_source(text, "", CueCatalog.load_default().validator_catalog())["diagnostics"]:
			var line := mini(d["line"] - 1, code.get_line_count() - 1)
			if line < 0:
				continue
			var row := code.get_line(line)
			var got := underlines.span(row, d["col"] - 1)
			if got.x < 0 or got.y <= got.x or got.y > row.length() + 1:
				wrong.append("%s %d:%d %s" % [path.get_file(), d["line"], d["col"], got])
	check("every diagnostic of the corpus has a sound underline", wrong.is_empty(), str(wrong))
	editor.shutdown()
	check("nothing is left running", not editor.is_checking())
	editor.free()


# Every character of a wrapped line, from the first of a row to the last.
func test_wrapped_lines() -> void:
	var editor := make_editor()
	var code := editor.code
	code.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	var wrong: Array[String] = []
	var rows_seen := 0
	for indented: bool in [false, true]:
		code.indent_wrapped_lines = indented
		for width: int in [150, 260, 370]:
			for text: String in ["  s(\"kick ~ snare ~ kick ~ snare ~ kick ~ snare ~ kick ~ snare\")",
					"  s(\"" + "abcdegh".repeat(12) + "\")"]:
				editor.size = Vector2(width, 600)
				code.text = text
				await frames(2)
				var first := 0
				var rows := code.get_line_wrapped_text(0)
				for k: int in rows.size():
					var y := Rect2(code.get_rect_at_line_column(0, 1)).get_center().y + k * code.get_line_height()
					var got: Array[int] = []
					for x: int in int(code.size.x):
						var at := code.char_at(Vector2(x + 0.5, y))
						if at.y == 0 and at.x < text.length() and (got.is_empty() or got[-1] != at.x):
							got.append(at.x)
					var expected: Array[int] = []
					for column: int in range(first, first + rows[k].length()):
						if text[column] != " " or column in got:
							expected.append(column)
					if got != expected:
						wrong.append("width %d row %d: %s not %s" % [width, k, got, expected])
					first += rows[k].length()
					rows_seen += 1
	check("hover finds every character of wrapped rows", rows_seen > 30 and wrong.is_empty(), str(wrong.slice(0, 3)))

	# A word that is broken over rows is underlined on each, up to the row's end.
	code.indent_wrapped_lines = false
	editor.size = Vector2(200, 600)
	hold_checks(editor, true)
	code.text = "gong".repeat(20)
	code.underlines.set_diagnostics([diagnostic(1, 1)])
	await frames()
	var rows := code.get_line_wrapped_text(0)
	var found := code.underlines.rects()
	var font := code.get_theme_font("font")
	var font_size := code.get_theme_font_size("font_size")
	wrong.clear()
	for k: int in mini(rows.size(), found.size()):
		var wide := font.get_string_size(rows[k], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var rect: Rect2 = found[k]["rect"]
		if absf(rect.size.x - wide) > 3.0 or absf(rect.position.x - found[0]["rect"].position.x) > 1.0:
			wrong.append("row %d: %s for %s" % [k, rect, wide])
	check("a broken word is underlined on every row", rows.size() > 2 and found.size() == rows.size() and wrong.is_empty(),
			"%d rows, %d rects %s" % [rows.size(), found.size(), wrong])
	drop_editor(editor)


func test_off_the_list_and_hint() -> void:
	var editor := make_editor()
	var code := editor.code
	var underlines := code.underlines
	hold_checks(editor, true)
	await start(editor, "  gonk(1)     gang(2)\n  s(\"a\").every¦")
	await type_text("(")
	underlines.set_diagnostics([diagnostic(1, 3), diagnostic(1, 15)])
	await frames()
	var all := underlines.rects()
	var box := underlines.hint_rect()
	var drawn := underlines.drawn()
	check("the lines keep off the code hint, and only off it", all.size() == 2 and drawn.size() == 1
			and drawn[0] == all[0] and box.intersects(all[1]["rect"]) and not box.intersects(all[0]["rect"]),
			"hint %s, drawn %s of %s" % [box, drawn, all])
	await start(editor, "  gonk(1)\n  s(\"a\")¦")
	await type_text(".")
	underlines.set_diagnostics([diagnostic(1, 3)])
	await frames()
	check("and none are drawn over the list", code.is_completing() and underlines.rects().size() == 1
			and underlines.drawn().is_empty(), str(underlines.drawn()))
	code.cancel_code_completion()
	check("and they come back", underlines.drawn().size() == 1)
	drop_editor(editor)


# Holds the check that follows a change of the text. On a slow machine it ends in the middle of
# a test, and its result takes the place of the diagnostics that the test has set itself.
func hold_checks(editor: CodeScript, held: bool) -> void:
	if held:
		editor.shutdown()
		editor._timer.timeout.disconnect(editor.check_now)
	else:
		editor._timer.timeout.connect(editor.check_now)


func wait_checked(editor: CodeScript) -> void:
	for i: int in 3000:
		if not editor.is_checking():
			return
		await process_frame
		OS.delay_msec(2)
	check("a check finishes", false, "still checking")
