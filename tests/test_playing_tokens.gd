extends SceneTree
# Words that light up in the Cue dock as their notes are heard: where the events of a compiled cue
# come from, when they are reported as heard, and what the editor makes of it.
# Writes to user://test_playing_tokens and removes it again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_playing_tokens.gd

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const CodeEditScript = preload("res://addons/godot_synth/cue/editor/cue_code_edit.gd")
const CuePlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const ViewScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_view.gd")
const ModelScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")
const TimelineScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_panel.gd")

const DIR := "user://test_playing_tokens"
const RATE := 44100

var failures: Array[String] = []
var clock := 0
var now_ms := 1000


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	DirAccess.make_dir_recursive_absolute(DIR)
	test_positions()
	test_same_with_and_without()
	test_render_sources()
	await test_heard_timing()
	await test_editor_lights()
	await test_overlay()
	await test_edits()
	await test_random_edits()
	await test_dock()
	await test_timeline()
	for file: String in DirAccess.get_files_at(DIR):
		DirAccess.remove_absolute(DIR + "/" + file)
	DirAccess.remove_absolute(DIR)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


# --- where events come from ---

func _compile(source: String, sources: bool) -> Dictionary:
	var parsed: Dictionary = CueParser.parse(source)
	if not parsed["ok"]:
		check("parses", false, str(parsed["diagnostics"]) + "\n" + source)
		return {}
	var compiled: Dictionary = CueLib.compile(parsed["ast"], 3, false, sources)
	if not (compiled["errors"] as Array).is_empty():
		check("compiles", false, str(compiled["errors"]) + "\n" + source)
	return compiled


# The words of the text a hap comes from, each as "line:column:word".
func _words(source: String, hap: CueHap) -> PackedStringArray:
	var out := PackedStringArray()
	if hap.from == null:
		return out
	var lines := source.split("\n")
	var from: PackedInt32Array = hap.from
	for i in range(0, from.size(), 3):
		out.append(lines[from[i] - 1].substr(from[i + 1] - 1, from[i + 2]))
	return out


# The distinct sets of words of the events of the first state over `cycles`, sorted, "a+b".
func _sets(source: String, cycles: int = 8, params: Dictionary = {}) -> Array:
	var compiled := _compile(source, true)
	if compiled.is_empty():
		return []
	var pattern: CuePattern = (compiled["states"] as Dictionary).values()[0]
	var seen: Dictionary = {}
	for c in cycles:
		for hap: CueHap in pattern.onsets_in(CueFrac.make(c), CueFrac.make(c + 1), {"params": params}):
			seen["+".join(_words(source, hap))] = true
	var out := seen.keys()
	out.sort()
	return out


func _expect(name: String, body: String, expected: Array, cycles: int = 8) -> void:
	var found := _sets("state a:\n" + body + "\n", cycles)
	expected.sort()
	check("words: " + name, found == expected, "%s, not %s" % [found, expected])


func test_positions() -> void:
	_expect("sounds and rests", "  s(\"kick ~ snare:2 ~\")", ["kick", "snare:2"])
	_expect("alternation, repeat, degrade", "  note(\"<c4 e4>*2 g4?\").s(\"lead\")", ["c4", "e4", "g4"])
	_expect("groups and replicas", "  s(\"[kick snare]/2 hat!3 bass@2 crash*<2 3>\")",
			["kick", "snare", "hat", "bass", "crash"])
	_expect("choice and stack", "  s(\"kick | snare, hat\")", ["kick", "snare", "hat"])
	_expect("euclid in the string", "  s(\"kick(3,8)\")", ["kick"])
	_expect("both sides of a join", "  n(\"0 2\").s(\"<lead bass>\")", ["0+lead", "0+bass", "2+lead", "2+bass"])
	_expect("a constant argument is not lit", "  n(\"0 2\").s(\"lead\")", ["0", "2"])
	_expect("a control with a pattern", "  s(\"hat\").gain(\"0.5 1\")", ["hat+0.5"])
	_expect("struct and mask", "  s(\"hat\").struct(\"x ~ x\").mask(\"<1 1>\")", ["x+hat"])
	_expect("struct on notes", "  n(\"0 4\").s(\"lead\").struct(\"t t\")", ["t+0", "t+4"])
	_expect("euclid, ply, segment, rev, compress, iter, palindrome",
			"  s(\"kick snare\").euclid(3, 8).ply(2).rev().iter(2).palindrome().early(0.25).slow(2)",
			["kick", "snare"])
	_expect("segment of a patterned pattern", "  n(\"0 7\").s(\"lead\").segment(4)", ["0", "7"])
	_expect("off and every", "  n(\"0 2\").s(\"lead\").off(0.25, add(7)).every(2, fast(2))", ["0", "2"])
	_expect("a patterned amount", "  n(\"0 2\").s(\"lead\").add(\"<0 7>\")", ["0+0", "0+7", "2+0", "2+7"])
	_expect("a patterned factor keeps the words", "  s(\"kick snare\").fast(\"<1 2>\")", ["kick", "snare"])
	_expect("a generator lights its argument", "  n(run(\"<2 3>\")).s(\"lead\")", ["2", "3"])
	_expect("sometimes and degrade", "  s(\"kick snare\").sometimes(fast(2)).degradeBy(0.2)", ["kick", "snare"], 16)
	_expect("scale alternating", "  n(\"0\").scale(\"<D:minor C:major>\").s(\"lead\")", ["0+D:minor", "0+C:major"])
	var chord := "key C:major\nstate a:\n  n(\"0 1\").chord(\"<2 3>\").s(\"pad\")\n"
	check("words: chord argument", _sets(chord) == ["0+2", "0+3", "1+2", "1+3"], str(_sets(chord)))

	# Where the words are written: a let used twice, two states, tabs after code, wide characters.
	var source := "// ünï 𝄞\nlet riff = n(\"0 4\").s(\"lead\")\n\nstate a:\n  riff\n  riff.fast(2)\n  s(\"kick\")  // tail\n"
	var compiled := _compile(source, true)
	var at: Dictionary = {}
	for hap: CueHap in (compiled["states"]["a"] as CuePattern).onsets_in(CueFrac.make(0), CueFrac.make(1)):
		var from: PackedInt32Array = hap.from
		at["%d:%d:%d" % [from[0], from[1], from[2]]] = true
	var lines := source.split("\n")
	var expected := ["2:%d:1" % (lines[1].find("\"0") + 2), "2:%d:1" % (lines[1].find("4\"") + 1),
			"7:%d:4" % (lines[6].find("kick") + 1)]
	var keys := at.keys()
	keys.sort()
	expected.sort()
	check("words: a let lights up where it is written", keys == expected, "%s, not %s" % [keys, expected])
	var chords := "key C:major\nchords \"<1 4>\"\nstate a:\n  n(\"0\").chord().s(\"pad\")\n"
	check("words: the chords line lights with chord()", _sets(chords) == ["0+1", "0+4"], str(_sets(chords)))


# Every pattern of a compiled cue.
func _patterns(compiled: Dictionary) -> Array:
	var out: Array = []
	out.append_array((compiled["states"] as Dictionary).values())
	for blocks: Array in (compiled["layers"] as Dictionary).values():
		for block: Dictionary in blocks:
			out.append(block["pattern"])
	for of: Dictionary in (compiled["sections"] as Dictionary).values():
		for section: Dictionary in of.values():
			out.append(section["pattern"])
	for stinger: Dictionary in (compiled["stingers"] as Dictionary).values():
		out.append(stinger["pattern"])
	for rule: Dictionary in compiled["transitions"]:
		if rule["fill"] != null:
			out.append(rule["fill"])
	return out


# The events of a compiled cue, with the windows the scheduler uses, and how many say their source.
func _events(compiled: Dictionary) -> Array:
	var text := PackedStringArray()
	var sourced := 0
	var params: Dictionary = {}
	for name: String in compiled["params"]:
		params[name] = compiled["params"][name]["default"]
	for pattern: CuePattern in _patterns(compiled):
		for i in 256:
			for hap: CueHap in pattern.query_arc(CueFrac.make(i, 32), CueFrac.make(i + 1, 32), {"params": params, "t0": 0.0, "count": []}):
				text.append(str(hap))
				sourced += int(hap.from != null)
	return ["\n".join(text), sourced, text.size()]


func test_same_with_and_without() -> void:
	var files := PackedStringArray()
	for dir: String in ["res://addons/godot_synth/cue/demo", ProjectSettings.globalize_path("res://").path_join("../tests/cue_corpus/valid")]:
		for file: String in DirAccess.get_files_at(dir):
			if file.ends_with(".cue"):
				files.append(dir.path_join(file))
	check("the demo and corpus cues are there", files.size() >= 12, str(files.size()))
	var differ := PackedStringArray()
	var stray := PackedStringArray()
	var bare := PackedStringArray()
	var wrong := PackedStringArray()
	for path: String in files:
		var source := FileAccess.get_file_as_string(path)
		var plain := _events(_compile(source, false))
		var traced := _events(_compile(source, true))
		if plain[0] != traced[0]:
			differ.append(path.get_file())
		if plain[1] != 0:
			stray.append(path.get_file())
		if traced[1] == 0:
			bare.append(path.get_file())
		# Every source is a word of the text: nothing of spaces, quotes or brackets.
		var lines := source.split("\n")
		for pattern: CuePattern in _patterns(_compile(source, true)):
			for hap: CueHap in pattern.query_arc(CueFrac.make(0), CueFrac.make(4), {"params": {}, "t0": 0.0, "count": []}):
				for word: String in _words(source, hap):
					if word.is_empty() or word.contains(" ") or word.contains("\"") or word.contains("<") \
							or word.contains("[") or word.contains("*") or word.contains("("):
						wrong.append("%s: '%s'" % [path.get_file(), word])
	check("the events are the same with sources", differ.is_empty(), str(differ))
	check("without sources no event has one", stray.is_empty(), str(stray))
	check("with sources the cues' events have them", bare.is_empty(), str(bare))
	check("every source is a word of the text", wrong.is_empty(), str(wrong.slice(0, 8)))


func test_render_sources() -> void:
	var source := "tempo 240\nstate a:\n  n(\"0 4\").s(\"lead\")\n  s(\"kick\")\n"
	var catalog := CueCatalog.load_default()
	var scenario := {"duration_cycles": 1.0, "tail_sec": 0.1}
	var plain := CueRenderer.render(source, scenario, catalog)
	var traced := CueRenderer.render(source, scenario, catalog, Callable(), {"sources": true})
	check("a render with sources sounds the same", plain["ok"] and plain["frames"] == traced["frames"]
			and str(plain["events"]) == str(traced["events"]) and not plain.has("sources"), str(traced.get("diagnostics")))
	var model := ModelScript.build(traced, {"lead": {"role": "lead"}, "kick": {"role": "drums"}})
	var found: Dictionary = {}
	for lane: Dictionary in model["lanes"]:
		for note: Dictionary in lane["notes"]:
			if note.has("from"):
				var from: PackedInt32Array = note["from"]
				found[source.split("\n")[from[0] - 1].substr(from[1] - 1, from[2])] = note["start"]
	check("the timeline's notes know their words", found.get("0") == 0.0 and found.get("4") == 0.5
			and found.has("kick"), str(found))


# --- when a note counts as heard ---

func _fake_mix_times() -> Vector2:
	return Vector2.ZERO


func _player(source: String, trace: bool) -> CuePlayerScript:
	var cp := CuePlayerScript.new()
	cp._trace_sources = trace
	root.add_child(cp)
	cp.set_process(false)
	var diagnostics := cp.load_source(source)
	if not cp.is_loaded():
		check("cue loads", false, str(diagnostics))
		return cp
	clock = 0
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = _fake_mix_times
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / RATE)
	cp.play()
	cp._music.latency_sec = 0.0
	return cp


# Runs the clock to `frame` of the music and returns what was heard on the way, with its frame.
func _run_to(cp: CuePlayerScript, frame: int) -> Array:
	var out: Array = []
	var target: int = cp.transport.origin_frame + frame
	while clock < target:
		clock = mini(clock + 441, target)
		cp._process(0.0)
		for note: Dictionary in cp._heard_sources():
			note["frame"] = clock - cp.transport.origin_frame
			out.append(note)
	return out


func test_heard_timing() -> void:
	# 240 bpm: a bar is a second.
	var source := "tempo 240\nparam danger 0..1 = 0\nstate a:\n  s(\"kick ~ snare ~\")\n" \
			+ "  layer extra when danger > 0.5:\n    s(\"hat*4\")\n"
	var lines := source.split("\n")
	var cp := _player(source, true)
	var heard := _run_to(cp, RATE * 2 - 100)
	var got: Array = []
	var late := 0
	for note: Dictionary in heard:
		var from: PackedInt32Array = note["from"]
		var word := lines[from[0] - 1].substr(from[1] - 1, from[2])
		got.append(word)
		# The note is due at bar 0 or 1, at its half for the snare.
		var due := int(got.size() - 1) * RATE / 2
		late = maxi(late, absi(int(note["frame"]) - due))
	check("each note is heard once, in order", got == ["kick", "snare", "kick", "snare"], str(got))
	check("a word lights when its note is heard, not when it is scheduled", late <= 900, "%d frames off" % late)
	check("a note says how long it is", not heard.is_empty() and absf(float(heard[0]["seconds"]) - 0.25) < 0.01,
			str(heard.slice(0, 1)))
	# The layer is off: its hits are muted. Once it is on they are reported.
	check("muted notes are left out", not got.has("hat"), str(got))
	cp.set_param("danger", 1.0)
	var with_layer := _run_to(cp, RATE * 4).filter(func(n: Dictionary) -> bool: return n["from"][0] == 6)
	check("a layer that is on lights up", not with_layer.is_empty(), "")
	# After a long stop of the game, what was heard long ago is not reported.
	clock += RATE * 3
	cp._process(0.0)
	var after := cp._heard_sources()
	check("a backlog is dropped, not flashed at once", after.size() <= 8, str(after.size()))
	cp.stop()
	check("a stopped player hears nothing", cp._heard_sources().is_empty())
	cp.free()

	# Not read, so that whatever was kept is still there.
	var quiet := _player(source, false)
	clock = quiet.transport.origin_frame + RATE / 2
	quiet._process(0.0)
	var sourced := 0
	var scheduled := 0
	for window: Dictionary in quiet._music._windows:
		for entry: Dictionary in window["entries"]:
			scheduled += 1
			sourced += int((entry["hap"] as CueHap).from != null)
	check("without tracing nothing is kept", scheduled > 0 and quiet._music._unheard.is_empty()
			and not quiet._music.keep_heard, "%d windows, %d notes" % [quiet._music._unheard.size(), scheduled])
	check("without tracing a game's notes have no source", sourced == 0, "%d of %d" % [sourced, scheduled])
	quiet.free()

	# Another seed compiles the cue anew, and a change of cue hands the notes over.
	var reseeded := _player(source, true)
	reseeded.stop()
	reseeded._use_seed(reseeded._deck.seed + 7)
	clock = 0
	reseeded.transport.start(0.0)
	reseeded.conductor.start("")
	reseeded.conductor.scheduler.on_window = reseeded._music.add_window
	reseeded._music.reset()
	reseeded._playing = true
	check("after another seed the words are still known", not _run_to(reseeded, RATE).is_empty())
	reseeded.free()
	var music := CueMusicClock.new()
	var windows: Array[Dictionary] = [{"to": 1.0, "entries": [] as Array[Dictionary]}]
	music.keep_heard = true
	music.hand_over(0, windows)
	check("hand_over() takes the waiting notes along", music._unheard.size() == 1)
	music.keep_heard = false
	music.hand_over(0, windows)
	check("hand_over() keeps none without tracing", music._unheard.is_empty())

	# A stutter repeats the notes, and their words with them.
	var stuttered := _player("tempo 240\nstate a:\n  s(\"kick ~ snare ~\")\n", true)
	_run_to(stuttered, RATE / 4)
	stuttered.stutter(1.0, 4)
	var repeats := _run_to(stuttered, RATE * 3 / 2)
	check("the repeats of a stutter light up", repeats.size() >= 4, str(repeats.size()))
	stuttered.free()

	# Intro, outro, fill and stinger.
	var parts := "tempo 240\nstate a:\n  intro 1:\n    s(\"pad\")\n  s(\"kick\")\n  outro 1:\n    s(\"snare\")\n" \
			+ "state b:\n  s(\"hat\")\ntransition a -> b on bar\nstinger hit: s(\"bass\")\n"
	var sectioned := _player(parts, true)
	var words: Dictionary = {}
	var collect := func(notes: Array) -> void:
		for note: Dictionary in notes:
			var from: PackedInt32Array = note["from"]
			words[parts.split("\n")[from[0] - 1].substr(from[1] - 1, from[2])] = true
	collect.call(_run_to(sectioned, RATE * 3 / 2))
	sectioned.stinger("hit")
	sectioned.set_state("b")
	collect.call(_run_to(sectioned, RATE * 5))
	check("intro, body, outro, stinger and the next state light up",
			words.has("pad") and words.has("kick") and words.has("snare") and words.has("bass") and words.has("hat"),
			str(words.keys()))
	sectioned.free()
	await process_frame


# --- the editor ---

func _frames(count: int) -> void:
	for i: int in count:
		await process_frame
		OS.delay_msec(5)


func _until(condition: Callable, seconds: float = 8.0) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while true:
		await process_frame
		if condition.call():
			return true
		if Time.get_ticks_msec() > end:
			return false
		OS.delay_msec(5)
	return false


func _lit_words(code: CodeEditScript) -> Array:
	var out: Array = []
	for word: Dictionary in code.playing.lit():
		out.append(code.get_line(word["line"]).substr(word["column"], word["length"]))
	return out


func test_editor_lights() -> void:
	var box := VBoxContainer.new()
	box.size = Vector2(1000, 500)
	root.add_child(box)
	var player := PlayerScript.new()
	root.add_child(player)
	var panel := PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var audition := AuditionScript.new(panel, player)
	box.add_child(panel)
	await _frames(2)
	var path := DIR + "/lights.cue"
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("tempo 240\nstate a:\n  s(\"kick snare\")\n")
	file.close()
	panel.open_file(path)
	var entry := panel.current_entry()
	var code := entry.editor.code
	var text := code.text
	var undo := code.has_undo()
	check("the switch is on by default", audition.lights_box.button_pressed)
	audition.play()
	check("nothing glows before a note is heard", code.playing.lit().is_empty())
	var both: Dictionary = {}
	var saw := await _until(func() -> bool:
		for word: String in _lit_words(code):
			both[word] = true
		return both.has("kick") and both.has("snare"))
	check("the words light up while it plays", saw, str(both.keys()))
	check("lighting changes nothing of the text", code.text == text and code.has_undo() == undo
			and not entry.editor.is_modified())

	# Lines added above are followed, a changed line stops lighting.
	code.insert_line_at(1, "// new")
	var moved := await _until(func() -> bool: return _lit_words(code).has("kick"))
	var on_line: Array = code.playing.lit().map(func(w: Dictionary) -> int: return w["line"])
	check("a line that moved down still lights up", moved and on_line.all(func(l: int) -> bool: return l == 3), str(on_line))
	code.set_line(3, "  s(\"hat snare\")")
	await _frames(3)
	var wrong := false
	for i: int in 40:
		await _frames(1)
		wrong = wrong or not code.playing.lit().is_empty()
	check("a changed line does not light up", not wrong, str(_lit_words(code)))

	# An update stamps the new text.
	audition.update()
	check("after an update the new words light up", await _until(func() -> bool: return _lit_words(code).has("hat")))

	# The switch.
	audition.lights_box.button_pressed = false
	var off := code.playing.lit().is_empty()
	# Longer than a bar, which is a second.
	var until := Time.get_ticks_msec() + 1600
	while Time.get_ticks_msec() < until:
		await _frames(1)
		off = off and code.playing.lit().is_empty()
	check("switched off, nothing lights up", off and player.is_active())
	audition.lights_box.button_pressed = true
	check("switched on again, they do", await _until(func() -> bool: return not code.playing.lit().is_empty()))

	# Another tab: nothing lights in it.
	var other := DIR + "/other.cue"
	file = FileAccess.open(other, FileAccess.WRITE)
	file.store_string("tempo 240\nstate a:\n  s(\"kick snare\")\n")
	file.close()
	panel.open_file(other)
	var elsewhere := panel.current_entry().editor.code
	var clean := true
	for i: int in 60:
		await _frames(1)
		clean = clean and elsewhere.playing.lit().is_empty()
	check("nothing lights in another file", clean)

	code.playing.light([{"from": PackedInt32Array([3, 6, 3]), "seconds": 100.0}])
	check("a long note glows before stop", not code.playing.lit().is_empty())
	audition.stop()
	check("stop puts every light out at once", code.playing.lit().is_empty() and code.playing.rects().is_empty())
	panel.shutdown()
	box.queue_free()
	player.queue_free()
	await _frames(5)


func test_overlay() -> void:
	var code := CodeEditScript.new(CueCatalog.load_default())
	code.size = Vector2(500, 120)
	code.gutters_draw_line_numbers = true
	root.add_child(code)
	code.text = "\ts(\"kick snare\")\n\ts(\"kick snare\")\n" + "\n".repeat(60) + "s(\"hat\")"
	var lights := code.playing
	now_ms = 1000
	lights.ticks_source = func() -> int: return now_ms
	lights.load_text()
	await _frames(3)
	var note := func(line: int, column: int, length: int, seconds: float = 0.05) -> Dictionary:
		return {"from": PackedInt32Array([line, column, length]), "seconds": seconds}
	lights.light([note.call(2, 10, 5)])
	var rects := lights.rects()
	var expected := Rect2(code.underlines.char_rect(1, 9))
	for column: int in range(10, 14):
		expected = expected.merge(code.underlines.char_rect(1, column))
	check("the box is over the word, after a tab", rects.size() == 1 and rects[0]["rect"].is_equal_approx(expected),
			"%s, not %s" % [rects, expected])
	check("it redraws while something glows", lights.is_processing())
	now_ms += 260
	await _frames(3)
	check("it fades and then rests", lights.lit().is_empty() and not lights.is_processing())
	lights.light([note.call(1, 5, 4, 1.0)])
	now_ms += 600
	check("a long note glows for its length", not lights.lit().is_empty())
	lights.light([note.call(1, 5, 4, 100.0)])
	now_ms += 2100
	check("but not for longer than the limit", lights.lit().is_empty())
	lights.light([note.call(1, 5, 4)])
	now_ms += 200
	var dim: float = lights.lit()[0]["strength"]
	lights.light([note.call(1, 5, 4)])
	check("a second note on the word lights it again", lights.lit().size() == 1 and lights.lit()[0]["strength"] > dim + 0.3)
	lights.clear()
	var many: Array = []
	for i: int in 500:
		many.append(note.call(1, i + 1, 1))
	lights.light(many)
	check("the glowing words are capped", lights.lit().size() == lights.MAX_WORDS, str(lights.lit().size()))
	lights.clear()
	lights.light([note.call(63, 4, 3)])
	check("a word below the view has no box", lights.rects().is_empty() and not lights.lit().is_empty())
	code.scroll_vertical = 62
	await _frames(3)
	check("scrolled to, it has one", lights.rects().size() == 1, str(lights.rects()))
	code.scroll_vertical = 0

	# Lines added and removed by typing.
	lights.load_text()
	code.set_caret_line(0)
	code.set_caret_column(0)
	code.insert_text_at_caret("\n")
	lights.light([note.call(1, 5, 4), note.call(2, 10, 5)])
	var at: Array = lights.lit().map(func(w: Dictionary) -> int: return w["line"])
	check("Enter before a line moves its light with it", at == [1, 2], str(at))
	code.remove_line_at(0)
	at = lights.lit().map(func(w: Dictionary) -> int: return w["line"])
	check("removing the line brings it back", at == [0, 1], str(at))
	code.remove_line_at(0)
	check("of two lines alike where one is removed, neither lights", lights.lit().is_empty(), str(lights.lit()))

	# A folded line has no box.
	code.line_folding = true
	code.text = "s(\"hat\")\nif x:\n\ts(\"kick\")\ns(\"snare\")"
	lights.load_text()
	await _frames(3)
	lights.light([note.call(3, 5, 4), note.call(4, 4, 5)])
	check("both words have a box", lights.rects().size() == 2, str(lights.rects()))
	code.fold_line(1)
	await _frames(3)
	check("a folded line has none", code.is_line_folded(1) and lights.rects().size() == 1, str(lights.rects()))
	code.queue_free()
	await _frames(2)


const TWINS := "tempo 240\nstate calm:\n  s(\"kick snare\")\nstate fight:\n  s(\"kick snare\")\n  s(\"hat\")\n"


func _editor_with(text: String) -> CodeEditScript:
	var code := CodeEditScript.new(CueCatalog.load_default())
	code.size = Vector2(500, 400)
	code.indent_use_spaces = true
	code.indent_size = 2
	code.indent_automatic = true
	root.add_child(code)
	code.text = text
	code.clear_undo_history()
	code.playing.load_text()
	return code


# The lines (from 0) on which the words of `loaded` lines (from 1) light up.
func _lines_lit(code: CodeEditScript, loaded: Array) -> Array:
	code.playing.clear()
	code.playing.light(loaded.map(func(line: int) -> Dictionary:
		return {"from": PackedInt32Array([line, 6, 4]), "seconds": 1.0}))
	return code.playing.lit().map(func(w: Dictionary) -> int: return w["line"])


func test_edits() -> void:
	# State fight moved above calm, which still plays.
	var code := _editor_with(TWINS)
	code.select(3, 0, 5, code.get_line(5).length())
	code.move_lines_up()
	code.move_lines_up()
	check("Alt+Up moved the state", code.get_line(1) == "state fight:", code.text)
	var lit := _lines_lit(code, [3])
	check("after Alt+Up no word of calm lights in fight", lit.is_empty() or lit == [5], str(lit))
	code.queue_free()

	# The calm line and fight's header deleted and brought back.
	code = _editor_with(TWINS)
	code.select(2, 0, 4, 0)
	code.delete_selection()
	code.undo()
	check("undo brought the text back", code.text == TWINS, code.text)
	lit = _lines_lit(code, [5])
	check("after delete and undo no word of fight lights in calm", lit.is_empty() or lit == [4], str(lit))
	code.queue_free()

	# Ordinary edits leave the lights on.
	code = _editor_with(TWINS)
	code.set_caret_line(0)
	code.set_caret_column(code.get_line(0).length())
	code.insert_text_at_caret(" 4/4")
	code.set_caret_column(0)
	code.insert_text_at_caret("// new\n")
	code.set_caret_line(3)
	code.set_caret_column(code.get_line(3).length())
	code.insert_text_at_caret("\n  s(\"bass\")")
	lit = _lines_lit(code, [3, 5, 6])
	check("typing and new lines keep the lights, on lines alike too", lit == [3, 6, 7], str(lit))
	code.undo()
	code.undo()
	lit = _lines_lit(code, [3, 5, 6])
	check("and so does their undo", lit.size() == 3, str(lit))
	code.queue_free()
	await process_frame


# Random edits, with the truth kept beside them: per line of the editor, which loaded lines it may
# be. A light elsewhere is a failure; a dark line is not.
func test_random_edits() -> void:
	var source := TWINS + "state more:\n  s(\"hat\")\n  s(\"bass pad\")\n\n  s(\"lead\")\n"
	var loaded := source.split("\n")
	var words: Array = []   # the loaded lines (from 1) that have a word
	for i: int in loaded.size():
		if loaded[i].begins_with("  s("):
			words.append(i + 1)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261226
	var wrong := PackedStringArray()
	var looked := 0
	var right := 0
	var code := _editor_with(source)
	for run: int in 1500:
		code.text = source
		code.clear_undo_history()
		code.playing.load_text()
		var truth: Array = []
		for i: int in loaded.size():
			truth.append([i])
		var history: Array = []
		var did := PackedStringArray()
		for step: int in rng.randi_range(1, 4):
			var kind := rng.randi_range(0, 6)
			if kind == 6:
				if history.is_empty():
					continue
				code.undo()
				truth = history.pop_back()
				did.append("undo")
			else:
				var before := truth.duplicate(true)
				var version := code.get_version()
				var edit := _random_edit(code, rng, kind, truth)
				if edit.is_empty() or code.get_version() == version:
					truth = before
					continue   # nothing to undo
				history.append(before)
				did.append(edit)
			if truth.size() != code.get_line_count():
				wrong.append("the test lost track: " + " ".join(did))
				break
			for word: int in words:
				looked += 1
				for line: int in _lines_lit(code, [word]):
					if word - 1 in truth[line]:
						right += 1
					else:
						wrong.append("%d: loaded line %d on line %d after %s" % [run, word, line + 1, " ".join(did)])
	check("after random edits no word lights on a wrong line", wrong.is_empty(),
			"%d of %d: %s" % [wrong.size(), looked, "; ".join(wrong.slice(0, 5))])
	check("after random edits most words still light", right > looked / 3, "%d of %d" % [right, looked])
	code.queue_free()
	await process_frame


# One edit of the kind, and what it does to `truth`.
func _random_edit(code: CodeEditScript, rng: RandomNumberGenerator, kind: int, truth: Array) -> String:
	var line := rng.randi_range(0, code.get_line_count() - 1)
	var length := code.get_line(line).length()
	code.deselect()
	match kind:
		0, 1:   # Alt+Up, Alt+Down
			var other := line + (-1 if kind == 0 else 1)
			if other < 0 or other >= code.get_line_count():
				return ""
			code.set_caret_line(line)
			if kind == 0:
				code.move_lines_up()
			else:
				code.move_lines_down()
			var kept: Array = truth[line]
			truth[line] = truth[other]
			truth[other] = kept
			return "move%s(%d)" % ["up" if kind == 0 else "down", line + 1]
		2:   # a copy of a line pasted above or below one
			var copy := code.get_line(rng.randi_range(0, code.get_line_count() - 1))
			if rng.randf() < 0.5:
				code.insert_text(copy + "\n", line, 0)
				truth.insert(line, [])
				return "paste_above(%d)" % (line + 1)
			code.insert_text("\n" + copy, line, length)
			truth.insert(line + 1, [])
			return "paste_below(%d)" % (line + 1)
		3:   # Enter, anywhere
			var column: int = [0, length, rng.randi_range(0, length)][rng.randi_range(0, 2)]
			var was: Array = truth[line]
			code.set_caret_line(line)
			code.set_caret_column(column)
			code.insert_text("\n", line, column)
			truth[line] = was if column > 0 else []
			truth.insert(line + 1, was if column < length else [])
			return "enter(%d,%d)" % [line + 1, column]
		4:   # a selection deleted: to a line's start, to its end, or anywhere
			var last := mini(line + rng.randi_range(1, 3), code.get_line_count() - 1)
			if last == line:
				return ""
			var end := code.get_line(last).length()
			var how := rng.randi_range(0, 2)
			var a: int = [0, length, rng.randi_range(0, length)][how]
			var b: int = [0, end, rng.randi_range(0, end)][how]
			var may: Array = []
			if a > 0:
				may.append_array(truth[line])
			if b < end:
				may.append_array(truth[last])
			code.remove_text(line, a, last, b)
			for i: int in last - line:
				truth.remove_at(line + 1)
			truth[line] = may
			return "delete(%d,%d-%d,%d)" % [line + 1, a, last + 1, b]
		_:   # typing
			code.insert_text("x", line, rng.randi_range(0, length))
			return "type(%d)" % (line + 1)


func test_dock() -> void:
	var player := PlayerScript.new()
	root.add_child(player)
	var panel := PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	var audition := AuditionScript.new(panel, player)
	var said: Array = []
	audition.lights_committed.connect(func(on: bool) -> void: said.append(on))
	audition.set_lights(false)
	check("a stored choice is not reported as the user's", said.is_empty() and not audition.lights_box.button_pressed)
	audition.lights_box.button_pressed = true
	check("the user's choice is reported, to be remembered", said == [true], str(said))
	panel.shutdown()
	panel.free()
	player.free()
	await process_frame


func test_timeline() -> void:
	var box := VBoxContainer.new()
	box.size = Vector2(900, 500)
	root.add_child(box)
	var panel := PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var timeline := TimelineScript.new(panel)
	panel.set_alternate("Timeline", timeline).button_pressed = true
	box.add_child(panel)
	var path := DIR + "/timeline.cue"
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("tempo 240\nstate a:\n  s(\"kick snare\")\n")
	file.close()
	panel.open_file(path)
	await _frames(2)
	timeline.set_bars(1)
	timeline.preview()
	await _until(func() -> bool: return not timeline.is_rendering() and not timeline.model().is_empty(), 20.0)
	await _frames(2)
	var view: ViewScript = timeline.view
	var shown := [0]
	timeline.text_requested.connect(func() -> void: shown[0] += 1)
	var lanes: Array = timeline.model().get("lanes", [])
	var point := Vector2(-1, -1)
	for i: int in lanes.size():
		if lanes[i]["name"] == "snare":
			point = view.note_rect(i, lanes[i]["notes"][0]).get_center()
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.double_click = true
	click.position = point
	view._gui_input(click)
	var code := panel.current_entry().editor.code
	check("a double click on a note puts the caret on its word", shown[0] == 1 and code.get_caret_line() == 2
			and code.get_line(2).substr(code.get_caret_column(), 5) == "snare",
			"%d %d:%d %s" % [shown[0], code.get_caret_line(), code.get_caret_column(), point])
	code.set_caret_line(0)
	code.insert_line_at(0, "// new")
	view._gui_input(click)
	check("not once the text has moved", shown[0] == 1)
	await _frames(3)
	timeline.shutdown()
	panel.shutdown()
	box.queue_free()
	await _frames(3)
