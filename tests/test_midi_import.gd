extends SceneTree
# MIDI files in: the reader, the cue the importer writes (and that it plays the file's notes), what
# it refuses, the command line and the dialog of the Cue dock.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_midi_import.gd

const Reader = preload("res://addons/godot_synth/midi/synth_midi_reader.gd")
const MidiFile = preload("res://addons/godot_synth/midi/synth_midi_file.gd")
const Import = preload("res://addons/godot_synth/cue/cue_midi_import.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const SchedulerScript = preload("res://addons/godot_synth/cue/cue_scheduler.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const MidiExportScript = preload("res://addons/godot_synth/cue/cue_midi_export.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")

const DIR := "user://test_midi_import"
const PPQ := 960
const BAR := 3840
const RANDOM_SONGS := 40

var failures: Array[String] = []
var catalog: CueCatalog


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	catalog = CatalogScript.load_default()
	clean()
	DirAccess.make_dir_recursive_absolute(DIR)
	test_reader()
	test_broken_files()
	test_four_on_the_floor()
	test_cases()
	test_sections()
	test_long_lines()
	test_full_band()
	test_drum_keys_and_options()
	test_refusals()
	test_length()
	test_drum_tracks()
	test_long_song()
	test_instruments_and_limits()
	test_random_songs()
	test_round_trip()
	test_command_line()
	await test_dialog()
	await test_big_dialog()
	clean()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func clean(folder: String = DIR) -> void:
	if not DirAccess.dir_exists_absolute(folder):
		return
	for inner: String in DirAccess.get_directories_at(folder):
		clean(folder.path_join(inner))
	for file: String in DirAccess.get_files_at(folder):
		DirAccess.remove_absolute(folder.path_join(file))
	var directory := DirAccess.open(folder)
	directory.include_hidden = true
	for file: String in directory.get_files():
		DirAccess.remove_absolute(folder.path_join(file))
	DirAccess.remove_absolute(folder)


# A file of tracks {name: [[key, on, off, velocity], ...]}; "drums" is on channel 10.
func midi(tracks: Dictionary, extra: Callable = Callable()) -> PackedByteArray:
	var file := MidiFile.new()
	file.ticks_per_quarter = PPQ
	var channel := 0
	for name: String in tracks:
		var index := file.add_track(name)
		for note: Array in tracks[name]:
			file.add_note(index, 9 if name == "drums" else channel, note[0],
					note[3] if note.size() > 3 else 102, note[1], note[2])
		channel = (channel + 1) % 16
		if channel == 9:
			channel = 10
	if extra.is_valid():
		extra.call(file)
	return file.to_bytes()


# What a state plays over `bars` bars: [instrument, key, onset, length, velocity], times in ticks of
# a 4/4 file (`bar` ticks to the cycle).
func played(source: String, state: String, bars: int, bar: int = BAR) -> Array:
	var parsed: Dictionary = ParserScript.parse(source)
	if not parsed["ok"]:
		return [["parse error", str(parsed["diagnostics"])]]
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0)
	if not compiled["states"].has(state):
		return [["no state", state]]
	var out: Array = []
	var pattern: CuePattern = compiled["states"][state]
	for hap: CueHap in pattern.onsets_in(CueFrac.from_float(0.0), CueFrac.from_float(float(bars))):
		var value: Dictionary = hap.value
		var instrument: String = value.get("s", "?")
		var on: float = hap.whole.begin.to_float()
		var length: float = (hap.whole.end.to_float() - on) * float(value.get("legato", 1.0))
		var drums := catalog.role(instrument) == "drums"
		out.append([instrument, -1 if drums else roundi(SchedulerScript.pitch_of(catalog, instrument, value)),
				roundi(on * bar), -1 if drums else roundi(length * bar),
				roundi(SchedulerScript.velocity_of(value) * 127.0)])
	out.sort()
	return out


# The same list for notes {instrument: [[key, on, off, velocity], ...]} from tick `from` on.
func wanted(tracks: Dictionary, from: int = 0, to: int = 1 << 30) -> Array:
	var out: Array = []
	for instrument: String in tracks:
		var drums := catalog.role(instrument) == "drums"
		for note: Array in tracks[instrument]:
			if note[1] >= from and note[1] < to:
				out.append([instrument, -1 if drums else note[0], note[1] - from,
						-1 if drums else mini(note[2], to) - note[1], note[3] if note.size() > 3 else 102])
	out.sort()
	return out


# "" or what differs: onsets and lengths within `slack` ticks, velocities within 5 of 127.
func difference(got: Array, want: Array, slack: int = 2) -> String:
	if got.size() != want.size():
		return "%d notes for %d: %s for %s" % [got.size(), want.size(), str(got).left(600), str(want).left(600)]
	var rest := got.duplicate()
	for note: Array in want:
		var found := -1
		for i in rest.size():
			var other: Array = rest[i]
			if other[0] == note[0] and other[1] == note[1] and absi(other[2] - note[2]) <= slack \
					and absi(other[3] - note[3]) <= slack and absi(other[4] - note[4]) <= 5:
				found = i
				break
		if found < 0:
			return "no %s among %s" % [note, str(rest).left(600)]
		rest.remove_at(found)
	return ""


# Imports, and checks that the state "main" plays the tracks' notes. The result.
func same_music(name: String, tracks: Dictionary, bars: int, options: Dictionary = {}, bar: int = BAR,
		extra: Callable = Callable()) -> Dictionary:
	var by_instrument := {}
	var file_tracks := {}
	for instrument: String in tracks:
		if catalog.role(instrument) == "drums":
			var key: int = {"kick": 36, "snare": 38, "hat": 42}[instrument]
			(file_tracks.get_or_add("drums", []) as Array).append_array(tracks[instrument].map(
					func(note: Array) -> Array: return [key] + note.slice(1)))
		else:
			file_tracks[instrument] = tracks[instrument]
	var result := Import.convert(midi(file_tracks, extra), options.merged({"catalog": catalog}))
	var detail: String = result["error"]
	if result["ok"]:
		detail = difference(played(result["source"], "main", bars, bar), wanted(tracks))
		if not detail.is_empty():
			detail += "\n" + result["source"]
	check(name, detail.is_empty(), detail)
	return result


func lines_of(result: Dictionary) -> Array:
	var out: Array = []
	for line: String in String(result["source"]).split("\n"):
		if line.begins_with("  "):
			out.append(line.substr(2))
	return out


func test_reader() -> void:
	var bytes := midi({"lead": [[60, 0, 480, 90], [64, 480, 960]]}, func(file: MidiFile) -> void:
		file.title = "song"
		file.add_tempo(0, 428571)
		file.add_time_signature(0, 3, 4)
		file.add_marker(960, "Zwölf"))
	var read := Reader.read(bytes)
	var track: Dictionary = read["tracks"][1] if read["ok"] else {}
	check("reader: reads what the writer wrote", read["ok"] and read["format"] == 1 and read["ticks_per_quarter"] == PPQ
			and read["tempos"] == [{"tick": 0, "usec": 428571}] and read["signatures"][0]["numerator"] == 3
			and read["markers"] == [{"tick": 960, "text": "Zwölf"}] and track["name"] == "lead"
			and track["notes"] == [{"channel": 0, "key": 60, "velocity": 90, "on": 0, "off": 480},
			{"channel": 0, "key": 64, "velocity": 102, "on": 480, "off": 960}], str(read))

	# Format 0 by hand: running status, note on with velocity 0, SysEx, a chunk of another kind.
	var events := PackedByteArray([
			0x00, 0xFF, 0x03, 0x02, 0x68, 0x69, # name "hi"
			0x00, 0xF0, 0x02, 0x7E, 0xF7,       # sysex
			0x00, 0xC1, 0x21,                   # program 33 on channel 2
			0x00, 0x91, 0x24, 0x64,             # note on
			0x87, 0x40, 0x24, 0x00,             # running status, velocity 0: off at 960
			0x00, 0x26, 0x40,                   # running status: on
			0x00, 0xB1, 0x40, 0x7F,             # pedal
			0x00, 0xE1, 0x00, 0x50,             # bend
			0x87, 0x40, 0x81, 0x26, 0x00,       # note off
			0x00, 0xFF, 0x59, 0x02, 0xFD, 0x00, # three flats
			0x00, 0xFF, 0x2F, 0x00])
	var raw := "MThd".to_ascii_buffer() + PackedByteArray([0, 0, 0, 6, 0, 0, 0, 1, 0x03, 0xC0])
	raw += "XFIH".to_ascii_buffer() + PackedByteArray([0, 0, 0, 2, 1, 2])
	raw += "MTrk".to_ascii_buffer() + PackedByteArray([0, 0, 0, events.size()]) + events
	read = Reader.read(raw)
	track = read["tracks"][0] if read["ok"] else {}
	check("reader: format 0, running status, velocity 0, skipped chunks", read["ok"] and track["name"] == "hi"
			and track["notes"] == [{"channel": 1, "key": 36, "velocity": 100, "on": 0, "off": 960},
			{"channel": 1, "key": 38, "velocity": 64, "on": 960, "off": 1920}]
			and track["programs"] == {1: 33} and track["bends"] == 1 and track["controllers"] == {64: 1}
			and read["keys"][0]["sharps"] == -3, str(read))
	var result := Import.convert(raw, {"catalog": catalog})
	check("import: says what it leaves out, a program picks the instrument", result["ok"]
			and result["parts"][0]["instrument"] == "bass" and "pitch bend is left out" in result["warnings"]
			and str(result["warnings"]).contains("sustain pedal"), str(result))

	var header := "MThd".to_ascii_buffer()
	check("reader: refuses format 2 and SMPTE time",
			String(Reader.read(header + PackedByteArray([0, 0, 0, 6, 0, 2, 0, 1, 1, 0]))["error"]).contains("format 2")
			and String(Reader.read(header + PackedByteArray([0, 0, 0, 6, 0, 1, 0, 1, 0xE7, 0x28]))["error"]).contains("SMPTE"))
	var lying := raw.duplicate()
	lying[raw.size() - events.size() - 1] = 0xF0
	var error: String = Reader.read(lying)["error"]
	check("reader: a lying length names the byte", error.begins_with("byte ") and error.contains("chunk"), error)
	var many := PackedByteArray()
	for i in Reader.MAX_EVENTS + 1:
		many.append_array(PackedByteArray([0x00, 0x90, 0x3C, 0x40]))
	var big := "MThd".to_ascii_buffer() + PackedByteArray([0, 0, 0, 6, 0, 0, 0, 1, 1, 0]) + "MTrk".to_ascii_buffer()
	big += PackedByteArray([0, (many.size() >> 16) & 0xFF, (many.size() >> 8) & 0xFF, many.size() & 0xFF]) + many
	error = Reader.read(big)["error"]
	check("reader: the event limit is said", error.contains(str(Reader.MAX_EVENTS)), error)


# Cut and flipped copies of a good file: always an answer. A script error would fail the run.
func test_broken_files() -> void:
	var good := midi({"drums": [[36, 0, 100], [38, 960, 1000]], "lead": [[60, 0, 480], [64, 480, 960]]},
			func(file: MidiFile) -> void:
				file.add_tempo(0, 500000)
				file.add_marker(0, "é ü"))
	var bad := 0
	var total := 0
	for size in good.size():
		var result := Import.convert(good.slice(0, size), {"catalog": catalog})
		total += 1
		bad += 0 if not result["ok"] and result["error"] != "" else 1
	check("broken: every cut file is refused with a message", bad == 0, "%d of %d" % [bad, total])
	var random := RandomNumberGenerator.new()
	random.seed = 11
	bad = 0
	var started := Time.get_ticks_msec()
	for i in 1500:
		var bytes := good.duplicate()
		for flip in random.randi_range(1, 4):
			bytes[random.randi_range(8, bytes.size() - 1)] = random.randi_range(0, 255)
		var result := Import.convert(bytes, {"catalog": catalog})
		if not result.has("ok") or (not result["ok"] and String(result["error"]).is_empty()):
			bad += 1
	check("broken: flipped bytes give an answer", bad == 0 and Time.get_ticks_msec() - started < 120000,
			"%d bad, %d ms" % [bad, Time.get_ticks_msec() - started])


func test_four_on_the_floor() -> void:
	var drums := {"kick": [], "snare": [], "hat": []}
	for bar in 4:
		for i in 4:
			drums["kick"].append([0, bar * BAR + i * 960, bar * BAR + i * 960 + 120])
		for i in 8:
			drums["hat"].append([0, bar * BAR + i * 480, bar * BAR + i * 480 + 60, 100 if i % 2 == 0 else 50])
		for i: int in [1, 3]:
			drums["snare"].append([0, bar * BAR + i * 960, bar * BAR + i * 960 + 120])
	var result := same_music("four on the floor: the same hits", drums, 4)
	var lines := lines_of(result)
	lines.sort()
	check("four on the floor: reads like a cue", lines == [
			"s(\"[~ snare]*2\")", "s(\"hat*8\").velocity(\"[0.787 0.394]*4\")", "s(\"kick*4\")"], str(lines))


func test_cases() -> void:
	var lead: Array = []
	for i in 12:
		lead.append([60 + i % 3, i * 320, (i + 1) * 320])
	var result := same_music("triplets", {"lead": lead}, 1)
	check("triplets: written as such", lines_of(result) == ["note(\"[c4 c#4 d4]*4\").s(\"lead\")"], str(lines_of(result)))

	var pad: Array = []
	for i in 2:
		for key: int in [[48, 52, 55], [53, 57, 60]][i]:
			pad.append([key, i * 2 * BAR, (i * 2 + 2) * BAR])
	result = same_music("held chords over two bars each", {"pad": pad}, 4)
	check("held chords: a chord each, slowed", lines_of(result) == ["note(\"[[c3,e3,g3] [f3,a3,c4]]/4\").s(\"pad\")"],
			str(lines_of(result)))

	result = same_music("a melody over the bar line", {"lead": [[67, 0, 2880], [69, 2880, 4800], [71, 4800, 5760],
			[72, 5760, 7680], [74, 7680, 11520]]}, 3)
	check("a melody over the bar line: one sequence", lines_of(result)
			== ["note(\"[[g4@3 a4@2 b4 c5@2]@2 d5]/3\").s(\"lead\")"], str(lines_of(result)))

	var waltz: Array = []
	for bar in 4:
		for i in 3:
			waltz.append([48 if i == 0 else 55, bar * 2880 + i * 960, bar * 2880 + i * 960 + 960])
	result = same_music("3/4", {"bass": waltz}, 4, {}, 2880,
			func(file: MidiFile) -> void: file.add_time_signature(0, 3, 4))
	check("3/4: the meter is in the tempo line", String(result["source"]).contains("tempo 120 3/4\n")
			and lines_of(result) == ["note(\"c3 g3 g3\").s(\"bass\")"], str(result["source"]))

	var six: Array = []
	for i in 6:
		six.append([60 + i, i * 480, i * 480 + 480])
	result = same_music("6/8", {"lead": six}, 1, {}, 2880,
			func(file: MidiFile) -> void:
				file.add_time_signature(0, 6, 8)
				file.add_tempo(0, 500000))
	check("6/8: the beats are eighths", String(result["source"]).contains("tempo 240 6/8\n"), str(result["source"]))

	same_music("overlapping voices", {"lead": [[72, 0, 3840], [60, 0, 960], [62, 960, 1920], [64, 1920, 2880],
			[65, 2880, 4800], [67, 4800, 7680]]}, 2)

	var stabs: Array = []
	for i in 8:
		stabs.append([36, i * 480, i * 480 + 240])
	result = same_music("staccato", {"bass": stabs}, 1)
	check("staccato: legato() and no rests", lines_of(result) == ["note(\"c2*8\").legato(0.5).s(\"bass\")"],
			str(lines_of(result)))

	var accents: Array = []
	for bar in 4:
		for i in 4:
			accents.append([60, bar * BAR + i * 960, bar * BAR + i * 960 + 960, 30 + bar * 20 + i * 5])
	same_music("velocities that change", {"lead": accents}, 4)

	# A DAW ends notes a few ticks early and a recording starts them a little late.
	var loose: Array = []
	for i in 16:
		loose.append([60 + i % 4, i * 480 + (i % 3) * 4, i * 480 + 470])
	var out := Import.convert(midi({"lead": loose}), {"catalog": catalog})
	check("nearly on the grid is on it", out["ok"] and lines_of(out) == ["note(\"<[c4 c#4 d4 d#4]*2>\").s(\"lead\")"]
			or lines_of(out) == ["note(\"[c4 c#4 d4 d#4]*2\").s(\"lead\")"], str(out["error"]) + str(lines_of(out)))


func test_sections() -> void:
	var lead: Array = []
	for bar in 8:
		lead.append([60 + bar % 2 if bar < 4 else 72, bar * BAR, bar * BAR + 1920])
	var bytes := midi({"lead": lead}, func(file: MidiFile) -> void:
		file.add_tempo(0, 600000)
		file.add_marker(0, "Explore the Cave!")
		file.add_marker(4 * BAR, "state")
		file.add_tempo(4 * BAR, 428571)
		file.add_tempo(7 * BAR + 960, 300000))
	var result := Import.convert(bytes, {"catalog": catalog})
	var source: String = result["source"]
	check("sections: states, names, tempos, transitions", result["ok"] and source.contains("\ntempo 100\n")
			and source.contains("state explore_the_cave:\n") and source.contains("state state_part tempo 140:\n")
			and source.contains("transition explore_the_cave -> state_part on bar\n")
			and source.contains("transition state_part -> explore_the_cave on bar\n"), str(result))
	check("sections: a change of tempo inside one is said", "\n".join(PackedStringArray(result["warnings"])).contains("tempo changes inside state 'state_part'"),
			str(result["warnings"]))
	var want := {"lead": lead}
	var detail := difference(played(source, "explore_the_cave", 4), wanted(want, 0, 4 * BAR)) \
			+ difference(played(source, "state_part", 4), wanted(want, 4 * BAR, 8 * BAR))
	check("sections: each state has its own bars", detail.is_empty(), detail + source)
	check("sections: bars that repeat are written once", source.contains("note(\"<c4 c#4>\").legato(0.5)")
			and source.contains("note(\"c5\").legato(0.5)"), source)

	# A glide into a tempo: the tempo that holds longest wins.
	var glided := Import.convert(midi({"lead": lead}, func(file: MidiFile) -> void:
			file.add_tempo(0, 500000)
			for i in 8:
				file.add_tempo(i * 480, 500000 - i * 8000)
			file.add_tempo(BAR, 428571)), {"catalog": catalog})
	check("sections: a glide ends on its tempo", String(glided["source"]).contains("\ntempo 140\n"), str(glided["source"]).left(300))

	# A marker off the bar line, one name twice, a note over the section's end, bars before the first.
	bytes = midi({"pad": [[60, 0, 3 * BAR]]}, func(file: MidiFile) -> void:
		file.add_marker(BAR + 100, "loop")
		file.add_marker(2 * BAR, "loop"))
	result = Import.convert(bytes, {"catalog": catalog})
	source = result["source"]
	var said := str(result["warnings"])
	check("sections: odd markers", result["ok"] and source.contains("state start:") and source.contains("state loop:")
			and source.contains("state loop_2:") and source.contains("silence") and said.contains("not at a bar line")
			and said.contains("cut there"), source + said)


# A full loop as a DAW has it: must come out exactly, within the cue's limits.
func test_full_band() -> void:
	var tracks := {"kick": [], "snare": [], "hat": [], "bass": [], "pad": [], "lead": []}
	for bar in 8:
		var t := bar * BAR
		var root_key: int = [36, 41, 43, 36][bar % 4]
		for i in 4:
			tracks["kick"].append([0, t + i * 960, t + i * 960 + 60])
		for i in 16:
			tracks["hat"].append([0, t + i * 240, t + i * 240 + 60, 100 if i % 4 == 0 else 70])
		for i: int in [1, 3]:
			tracks["snare"].append([0, t + i * 960, t + i * 960 + 60])
		for i in 8:
			tracks["bass"].append([root_key, t + i * 480, t + i * 480 + 480])
		for key: int in [root_key + 24, root_key + 28, root_key + 31]:
			tracks["pad"].append([key, t, t + BAR, 80])
		for i in 8:
			tracks["lead"].append([root_key + 36 + [0, 3, 7, 10, 12, 10, 7, 3][(i + bar) % 8], t + i * 480, t + i * 480 + 480])
	var result := same_music("a full band over eight bars", tracks, 8)
	check("a full band: nothing is simplified", result["ok"] and not str(result["warnings"]).contains("evened"), str(result["warnings"]))


func test_long_lines() -> void:
	# Sixteen different bars: a line for each.
	var notes: Array = []
	for i in 64:
		notes.append([48 + i % 37, i * 960, (i + 1) * 960])
	var result := same_music("16 different bars", {"lead": notes}, 16)
	check("16 different bars: cat() with a bar to a line", String(result["source"]).contains("cat(\n    note(\""), result["source"])
	# The same with a note over every other bar line, four bars at a time.
	notes = []
	for i in 32:
		var on := i * 1920 + (960 if i % 2 == 1 else 0)
		notes.append([48 + i, on, on + (2880 if i % 4 == 1 else 960)])
	result = same_music("16 bars with ties", {"lead": notes}, 16)
	var longest := 0
	for line: String in String(result["source"]).split("\n"):
		longest = maxi(longest, line.length())
	check("16 bars with ties: seq() of four bars to a line", String(result["source"]).contains("seq(\n    note(\"")
			and String(result["source"]).contains(".slow(16)") and longest < 140, result["source"])


func test_drum_keys_and_options() -> void:
	var bytes := midi({"drums": [[36, 0, 9], [46, 960, 999], [49, 1920, 1999], [45, 2880, 2999], [70, 3000, 3009]]})
	var result := Import.convert(bytes, {"catalog": catalog})
	var said := str(result["warnings"])
	check("drums: open hat rings, others go to the nearest and are said", result["ok"]
			and "s(\"~ hat ~ ~\").decay(0.4)" in lines_of(result) and said.contains("key 49") and said.contains("key 45")
			and said.contains("key 70"), str(lines_of(result)) + said + result["error"])

	bytes = midi({"Synth A": [[60, 0, BAR]], "Synth B": [[40, 0, BAR]]})
	result = Import.convert(bytes, {"catalog": catalog, "map": {"Synth A": "arp"}})
	check("options: map, and register for the rest", result["ok"] and "note(\"c4\").s(\"arp\")" in lines_of(result)
			and "note(\"e2\").s(\"bass\")" in lines_of(result), str(lines_of(result)))
	result = Import.convert(bytes, {"catalog": catalog, "map": {"Synth B": ""}})
	check("options: a track left out", result["ok"] and lines_of(result).size() == 1, str(lines_of(result)))
	result = Import.convert(bytes, {"catalog": catalog, "tracks": ["Synth B"]})
	check("options: only these tracks", result["ok"] and lines_of(result) == ["note(\"e2\").s(\"bass\")"], str(lines_of(result)))
	result = Import.convert(bytes, {"catalog": catalog, "map": {"Synth C": "arp"}})
	var other := Import.convert(bytes, {"catalog": catalog, "map": {"Synth A": "gong"}})
	check("options: unknown names are errors", not result["ok"] and String(result["error"]).contains("Synth A, Synth B")
			and not other["ok"] and String(other["error"]).contains("gong"), result["error"] + other["error"])

	var chord: Array = []
	for key in range(60, 67):
		chord.append([key, 0, BAR])
	result = Import.convert(midi({"pad": chord}), {"catalog": catalog})
	check("more notes than voices is said", result["ok"] and str(result["warnings"]).contains("voices"), str(result["warnings"]))
	result = Import.convert(midi({"drums": [[36, 0, 9]], "lead": [[1, 0, BAR]]}), {"catalog": catalog})
	check("keys below the first octave are numbers", "note(\"1\").s(\"lead\")" in lines_of(result), str(lines_of(result)))


func test_refusals() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 3
	var loose: Array = []
	for i in 64:
		var on := i * 960 + random.randi_range(0, 900)
		loose.append([60 + i % 12, on, on + 30])
	var result := Import.convert(midi({"lead": loose}), {"catalog": catalog})
	var error: String = result["error"]
	check("refuses free playing, saying where and what to do", not result["ok"] and result["source"] == ""
			and error.contains("off the grid") and error.contains("bar ") and error.contains("'lead'")
			and error.contains("Quantize"), error)

	var triplets := midi({"lead": [[60, 0, 320], [62, 320, 640], [64, 640, 960]]})
	result = Import.convert(triplets, {"catalog": catalog, "grid": "straight"})
	var free := Import.convert(triplets, {"catalog": catalog, "grid": 12})
	var wrong := Import.convert(triplets, {"catalog": catalog, "grid": "swing"})
	check("grid: straight refuses triplets, 12 steps takes them", not result["ok"] and free["ok"] and not wrong["ok"]
			and String(wrong["error"]).contains("swing"), str([result["error"], free["error"], wrong["error"]]))

	var stray: Array = [[60, 1150, 1200]]
	for i in 40:
		stray.append([62, BAR + i * 480, BAR + i * 480 + 480])
	result = Import.convert(midi({"lead": stray}), {"catalog": catalog})
	check("a stray note is moved and said", result["ok"] and str(result["warnings"]).contains("moved onto it"), str(result["warnings"]) + result["error"])

	result = Import.convert(midi({"lead": [[60, 0, BAR], [62, BAR, BAR * 2]]}, func(file: MidiFile) -> void:
		file.add_time_signature(0, 4, 4)
		file.add_time_signature(BAR, 3, 4)), {"catalog": catalog})
	check("refuses a change of meter", not result["ok"] and String(result["error"]).contains("3/4 at bar 2"), result["error"])
	var piles: Array = []
	for i in 60:
		piles.append([30 + i, 0, BAR + i * 240])
	result = Import.convert(midi({"lead": piles}), {"catalog": catalog, "grid": 16})
	check("refuses more overlapping notes than a cue holds", result["ok"] or String(result["error"]) != "", str(result))

	# Past the limits as it reads best: written with legato() instead, the same music.
	var heavy: Array = []
	for bar in 4:
		for i in 12:
			var on := bar * BAR + i * 240
			heavy.append([40 + i + bar, on, mini(on + 240 * (5 + i % 4), 4 * BAR)])
	result = same_music("a heavy part is written compactly, the same notes", {"lead": heavy}, 4)
	check("a heavy part says how it was written", str(result["warnings"]).contains("legato()"), str(result["warnings"]))
	result = Import.convert(midi({"lead": []}), {"catalog": catalog})
	check("refuses a file without notes", not result["ok"] and String(result["error"]).contains("no notes"), result["error"])


# How many bars the states of an import have, from the comment over the last.
func bars_of(result: Dictionary) -> int:
	var last := 0
	for line: String in String(result["source"]).split("\n"):
		if line.begins_with("// bar"):
			var words := line.split(" ")
			last = words[words.size() - 1].to_int()
	return last


func test_length() -> void:
	var held: Array = [[60, 0, 2 * BAR], [62, 2 * BAR, 4 * BAR + 30]]
	var result := Import.convert(midi({"pad": held}), {"catalog": catalog})
	check("length: a note ringing just past the last bar line adds no bar", bars_of(result) == 4
			and "note(\"[c4 d4]/4\").s(\"pad\")" in lines_of(result) and not str(result["warnings"]).contains("cut"),
			str(result))
	var kicks: Array = []
	for i in 16:
		kicks.append([36, i * 960, i * 960 + 100])
	kicks.append([46, 4 * BAR - 240, 4 * BAR + 480])
	result = Import.convert(midi({"drums": kicks}), {"catalog": catalog})
	check("length: the length of a drum note adds no bar", bars_of(result) == 4, str(result))
	# A 16th of a beat further than the grid takes away: the length rule has to see it.
	result = Import.convert(midi({"pad": [[60, 0, 2 * BAR], [62, 2 * BAR, 4 * BAR + 160]]}), {"catalog": catalog})
	check("length: a tail under a 16th is cut without a word", bars_of(result) == 4
			and not str(result["warnings"]).contains("cut"), str(result))
	# A drum note held to the end of the clip does not hide where the clip ends.
	result = Import.convert(midi({"drums": [[36, 0, 60], [36, BAR, BAR + 60], [49, 2 * BAR, 4 * BAR]]}), {"catalog": catalog})
	check("length: a held drum note leaves the end of the track its say", bars_of(result) == 4
			and str(result["warnings"]).contains("bar 4 is empty"), str(result))
	# A 16th is a 16th in any meter: 1/12 of a bar of 3/4, 1/24 of one of 12/8.
	for meter: Array in [[3, 4, 2880, 240, 320], [12, 8, 5760, 240, 320]]:
		var ends: Array = []
		for over: int in [meter[3], meter[4]]:
			result = Import.convert(midi({"pad": [[60, 0, meter[2]], [62, meter[2], 2 * meter[2] + over]]},
					func(file: MidiFile) -> void: file.add_time_signature(0, meter[0], meter[1])), {"catalog": catalog})
			ends.append(bars_of(result))
		check("length: the tail in %d/%d is a 16th note" % [meter[0], meter[1]], ends == [2, 3], str(ends))
	result = Import.convert(midi({"pad": [[60, 0, BAR], [62, BAR, 2 * BAR + BAR / 2]]}), {"catalog": catalog})
	check("length: a note half way into a bar keeps it", bars_of(result) == 3, str(result))
	# The end of the track beyond the notes is a length of its own.
	result = Import.convert(midi({"lead": [[60, 0, BAR]]}, func(file: MidiFile) -> void:
		file.end_tick = 4 * BAR), {"catalog": catalog})
	check("length: the end of the track counts, and empty bars are named", bars_of(result) == 4
			and str(result["warnings"]).contains("bars 2 to 4 are empty"), str(result))
	result = Import.convert(midi({"lead": [[60, 0, BAR]]}, func(file: MidiFile) -> void:
		file.end_tick = 600 * BAR), {"catalog": catalog})
	check("length: more than 512 bars is refused", not result["ok"] and String(result["error"]).contains("512"), str(result["error"]))


func test_drum_tracks() -> void:
	# A drum clip saved on channel 1.
	var file := MidiFile.new()
	file.ticks_per_quarter = PPQ
	var drums := file.add_track("Drum Kit")
	var other := file.add_track("Groove")
	for i in 4:
		file.add_note(drums, 0, [36, 38][i % 2], 102, i * 960, i * 960 + 60)
		file.add_note(other, 1, 42, 102, i * 960, i * 960 + 60)
	var bytes := file.to_bytes()
	var result := Import.convert(bytes, {"catalog": catalog})
	check("drums: a track named like a kit is read by key, and said", result["ok"]
			and "s(\"kick*2\")" in lines_of(result) and "s(\"[~ snare]*2\")" in lines_of(result)
			and "\n".join(PackedStringArray(result["warnings"])).contains("'Drum Kit'") and result["parts"][1]["instrument"] != "drums", str(result))
	result = Import.convert(bytes, {"catalog": catalog, "map": {"Groove": "drums"}})
	check("drums: any track can be mapped to drums", result["ok"] and "s(\"hat*4\")" in lines_of(result), str(result))
	result = Import.convert(midi({"Kick": [[60, 0, 60]]}), {"catalog": catalog})
	check("drums: a track called like a drum instrument gets it", result["ok"] and lines_of(result) == ["s(\"kick\")"], str(result))
	var high: Array = [[60, 0, 60]]
	var names := {"Kick Drum": "kick", "Bass Drum": "kick", "Snare Drum 2": "snare", "HiHat": "hat", "Steel Drums": "lead",
			"DrumKit": "drums", "Kick and Snare Drums": "drums", "Kick Bass": "bass"}
	for track_name: String in names:
		var got: Array = part_instruments({track_name: high})
		check("drums: '%s' is %s" % [track_name, names[track_name]], got == [names[track_name]], str(got))


# Six minutes of six parts with velocities as played: far too long as written, fine evened out.
func test_long_song() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var tracks := {"drums": [], "bass": [], "pad": [], "lead": [], "arp": [], "counter": []}
	var loud := func() -> int: return 90 + random.randi_range(0, 12)
	for bar in 192:
		var t := bar * BAR
		var base: int = [36, 41, 43, 38][bar % 4]
		for i in 4:
			tracks["drums"].append([36, t + i * 960, t + i * 960 + 60, loud.call()])
		for i in 8:
			tracks["drums"].append([42, t + i * 480 + 240, t + i * 480 + 300, loud.call()])
			tracks["bass"].append([base, t + i * 480, t + i * 480 + 480, loud.call()])
			tracks["lead"].append([base + 36 + [0, 3, 5, 7, 10][random.randi_range(0, 4)], t + i * 480, t + i * 480 + 480, loud.call()])
		for i in 16:
			tracks["arp"].append([base + 24 + [0, 7, 12, 3][i % 4], t + i * 240, t + i * 240 + 240, loud.call()])
		for key: int in [base + 24, base + 27, base + 31]:
			tracks["pad"].append([key, t, t + BAR, 80])
		for i in 4:
			tracks["counter"].append([base + 31 + i, t + i * 960, t + i * 960 + 960, loud.call()])
	var bytes := midi(tracks, func(file: MidiFile) -> void:
		file.add_tempo(0, 468750)
		for i in 12:
			file.add_marker(i * 16 * BAR, "part %d" % i))
	var result := Import.convert(bytes, {"catalog": catalog})
	check("a long song with played velocities imports, evened out", result["ok"]
			and str(result["warnings"]).contains("evened out") and String(result["source"]).contains("state part_11:"),
			str(result["error"]))


func part_instruments(tracks: Dictionary, extra: Callable = Callable()) -> Array:
	var result := Import.convert(midi(tracks, extra), {"catalog": catalog})
	return result["parts"].map(func(part: Dictionary) -> String: return part["instrument"])


func test_instruments_and_limits() -> void:
	var high: Array = [[84, 0, BAR]]
	check("instruments: whole words of a name", part_instruments({"Bassoon": high, "Synth Bass 2": high, "Strings": high})
			== ["lead", "bass", "pad"], str(part_instruments({"Bassoon": high, "Synth Bass 2": high, "Strings": high})))
	# Format 0: the title is not the name of every channel.
	var events := PackedByteArray([0x00, 0xFF, 0x03, 0x08]) + "Bassline".to_ascii_buffer() + PackedByteArray([
			0x00, 0xC0, 0x51, 0x00, 0x90, 0x54, 0x64, 0x00, 0x91, 0x56, 0x64,
			0x87, 0x40, 0x80, 0x54, 0x00, 0x00, 0x81, 0x56, 0x00, 0x00, 0xFF, 0x2F, 0x00])
	var raw := "MThd".to_ascii_buffer() + PackedByteArray([0, 0, 0, 6, 0, 0, 0, 1, 0x03, 0xC0])
	raw += "MTrk".to_ascii_buffer() + PackedByteArray([0, 0, 0, events.size()]) + events
	var result := Import.convert(raw, {"catalog": catalog})
	check("instruments: a format 0 title does not decide for its channels", result["ok"]
			and result["parts"].map(func(part: Dictionary) -> String: return part["instrument"]) == ["lead", "lead"], str(result))
	var camel := {"SubBass": "bass", "SynthBass": "bass", "Arpeggio": "arp", "WarmPad": "pad"}
	for track_name: String in camel:
		var got: Array = part_instruments({track_name: high})
		check("instruments: '%s' is %s" % [track_name, camel[track_name]], got == [camel[track_name]], str(got))
	var pad: Array = part_instruments({"x": high}, Callable())
	var file := MidiFile.new()
	file.add_note(file.add_track("x"), 0, 84, 100, 0, 960)
	var bytes := file.to_bytes()
	# A program change in front of the track's first note.
	var at := bytes.size()
	for i in bytes.size() - 2:
		if bytes[i] == 0x90 and bytes[i + 1] == 84:
			at = i
			break
	var changed := bytes.slice(0, at) + PackedByteArray([0xC0, 89, 0x00]) + bytes.slice(at)
	var mtrk := 0
	for i in at:
		if changed.slice(i, i + 4) == "MTrk".to_ascii_buffer():
			mtrk = i
	changed[mtrk + 7] += 3
	result = Import.convert(changed, {"catalog": catalog})
	check("instruments: a pad program is a pad", pad == ["lead"] and result["ok"] and result["parts"][0]["instrument"] == "pad", str(result))

	var twice := MidiFile.new()
	for key: int in [60, 40]:
		twice.add_note(twice.add_track("Synth"), 0 if key == 60 else 1, key, 100, 0, 960)
	result = Import.convert(twice.to_bytes(), {"catalog": catalog, "map": {"Synth 2": "arp"}})
	check("instruments: two tracks of one name", result["ok"] and result["parts"][1]["name"] == "Synth 2"
			and result["parts"][1]["instrument"] == "arp" and result["parts"][0]["instrument"] == "lead", str(result["parts"]))

	var own: CueCatalog = CatalogScript.load_default()
	var with_clap: CueCatalog = CatalogScript.from_dict({"version": 1, "instruments": {
			"clap": {"preset": "SnareDrumPreset", "role": "drums"}, "snare": {"preset": "SnareDrumPreset", "role": "drums"}}})
	result = Import.convert(midi({"drums": [[39, 0, 60]]}), {"catalog": with_clap})
	check("drums: an instrument of the catalog named for the key gets it", own != null and result["ok"]
			and lines_of(result) == ["s(\"clap\")"], str(result))

	var line: Array = [[61, 0, 960], [63, 960, 1920]]
	result = Import.convert(midi({"lead": line}, func(made: MidiFile) -> void:
		made._add_meta(0, 0x59, PackedByteArray([0xFB, 0]))), {"catalog": catalog})
	check("names: flats in a flat key", result["ok"] and String(result["source"]).contains("db4 eb4"), str(result))

	var soft: Array = [[60, 0, 960, 100], [62, 960, 1920, 104]]
	result = Import.convert(midi({"lead": soft}), {"catalog": catalog})
	var far := Import.convert(midi({"lead": [[60, 0, 960, 100], [62, 960, 1920, 108]]}), {"catalog": catalog})
	check("velocity: 4 apart is one value, 8 apart is a pattern", not String(result["source"]).contains(".velocity(\"")
			and String(far["source"]).contains(".velocity(\""), str([result["source"], far["source"]]))
	var played_parts: Array = []
	for i in 16:
		played_parts.append([60 + i % 3, i * 960, (i + 1) * 960, 60 + (i % 5) * 12])
	result = Import.convert(midi({"lead": played_parts}), {"catalog": catalog, "even_velocities": true})
	check("velocity: can be evened out", result["ok"] and not String(result["source"]).contains(".velocity(\""), str(result["source"]))

	for stray: int in [1, 4]:
		var notes: Array = []
		for i in 40:
			var on := i * 960 + (200 if i < stray else 0)
			notes.append([60, on, on + 480])
		result = Import.convert(midi({"lead": notes}), {"catalog": catalog})
		check("off the grid: %d of 40 %s" % [stray, "pass" if stray == 1 else "are refused"], result["ok"] == (stray == 1), str(result["error"]))

	# 80 ticks over: the grid keeps it, so only the trim makes one voice of it.
	var legato: Array = [[60, 0, 1040], [62, 960, 2000], [64, 1920, 2880]]
	result = Import.convert(midi({"lead": legato}), {"catalog": catalog})
	check("legato playing is one voice", result["ok"] and lines_of(result).size() == 1, str(lines_of(result)))

	# The oldest of two notes of one key ends first.
	events = PackedByteArray([0x00, 0x90, 60, 100, 0x10, 0x90, 60, 90, 0x10, 0x80, 60, 0, 0x10, 0x80, 60, 0, 0x00, 0xFF, 0x2F, 0x00])
	var header := "MThd".to_ascii_buffer() + PackedByteArray([0, 0, 0, 6, 0, 0, 0, 1, 0x03, 0xC0])
	var read := Reader.read(header + "MTrk".to_ascii_buffer() + PackedByteArray([0, 0, 0, events.size()]) + events)
	check("reader: a note-off ends the oldest note", read["ok"] and read["tracks"][0]["notes"][0]["off"] == 32
			and read["tracks"][0]["notes"][1]["off"] == 48, str(read))
	events = PackedByteArray([0xFF, 0xFF, 0xFF, 0x7F, 0x90, 60, 100, 0xFF, 0xFF, 0xFF, 0x7F, 0x80, 60, 0])
	var error: String = Reader.read(header + "MTrk".to_ascii_buffer() + PackedByteArray([0, 0, 0, events.size()]) + events)["error"]
	check("reader: the tick limit", error.contains("ticks"), error)
	var huge := header.duplicate()
	huge.resize(Reader.MAX_BYTES + 1)
	error = Reader.read(huge)["error"]
	check("reader: the size limit", error.contains("larger than"), error)

	var many: Array = []
	for i in 6000:
		many.append([40 + i * 7 % 41, i * 240, i * 240 + 240 * (1 + i % 3)])
	var started := Time.get_ticks_msec()
	result = Import.convert(midi({"lead": many}), {"catalog": catalog})
	check("a heavy file is refused quickly", not result["ok"] and Time.get_ticks_msec() - started < 4000,
			"%d ms %s" % [Time.get_ticks_msec() - started, result["error"]])
	many.clear()
	for i in 18600:
		many.append([40 + i * 7 % 41, i * 120, i * 120 + 120 * (1 + i % 3), 60 + i % 50])
	started = Time.get_ticks_msec()
	result = Import.convert(midi({"lead": many}), {"catalog": catalog})
	check("a file of 18600 notes is refused quickly", not result["ok"] and Time.get_ticks_msec() - started < 12000,
			"%d ms %s" % [Time.get_ticks_msec() - started, result["error"]])


func test_random_songs() -> void:
	var random := RandomNumberGenerator.new()
	var bad := ""
	var evened := 0
	var heavy := 0
	for song in RANDOM_SONGS:
		random.seed = 1000 + song
		var bars: int = [1, 2, 3, 4, 8, 12][random.randi_range(0, 5)]
		var tracks := {}
		var names: Array = ["kick", "hat", "bass", "lead", "pad"]
		for i in random.randi_range(1, 3):
			var instrument: String = names.pop_at(random.randi() % names.size())
			var steps: Array = [[4, 8, 16], [3, 6, 12]][random.randi_range(0, 1)]
			var notes: Array = []
			var busy := {}   # key -> where it is free again
			# A few bars that repeat, or all different.
			var period := bars if random.randf() < 0.5 else 1 + random.randi() % bars
			var seeds := random.randi()
			for bar in bars:
				var local := RandomNumberGenerator.new()
				local.seed = seeds + bar % period
				var step: int = BAR / steps[local.randi_range(0, 2)]
				for at in range(bar * BAR, (bar + 1) * BAR, step):
					if local.randf() > 0.45:
						continue
					var drums := catalog.role(instrument) == "drums"
					var velocity: int = 102 if local.randf() < 0.7 else [40, 70, 127][local.randi_range(0, 2)]
					var length: int = step * int([1, 1, 2, 3, 7][local.randi_range(0, 4)])
					for n in (1 if drums or local.randf() < 0.8 else 3):
						var key := 36 if drums else 48 + local.randi_range(0, 11) + n * 12
						if drums:
							length = 60
						var off := mini(at + length, bars * BAR)
						if int(busy.get(key, 0)) <= at:
							busy[key] = off
							notes.append([key, at, off, velocity])
			if not notes.is_empty():
				tracks[instrument] = notes
		if tracks.is_empty():
			continue
		var file_tracks := {}
		for instrument: String in tracks:
			if catalog.role(instrument) == "drums":
				(file_tracks.get_or_add("drums", []) as Array).append_array(tracks[instrument].map(
						func(note: Array) -> Array: return [36 if instrument == "kick" else 42] + note.slice(1)))
			else:
				file_tracks[instrument] = tracks[instrument]
		var result := Import.convert(midi(file_tracks), {"catalog": catalog})
		# A song too busy for the cue's limits is refused with that said, which a few may be.
		if not result["ok"] and String(result["error"]).contains("E_LIMIT"):
			heavy += 1
			continue
		var detail: String = result["error"]
		if result["ok"]:
			# The file ends with its last note, so the last bars can be fewer than were drawn.
			var got := played(result["source"], "main", _bars(tracks))
			var want := wanted(tracks)
			if "\n".join(PackedStringArray(result["warnings"])).contains("evened out"):
				evened += 1
				for note: Array in got + want:
					note[4] = 0
			detail = difference(got, want)
		if not detail.is_empty():
			bad = "song %d: %s\n%s" % [song, detail, result["source"]]
			break
	check("%d random songs play their notes" % RANDOM_SONGS, bad.is_empty(), bad)
	check("random songs keep their velocities and fit a cue but for the heaviest", evened <= RANDOM_SONGS / 5
			and heavy <= RANDOM_SONGS / 10, "%d evened out, %d too heavy" % [evened, heavy])
	print("random songs: %d evened out, %d too heavy" % [evened, heavy])


# The bars an import of these notes has.
func _bars(tracks: Dictionary) -> int:
	var end := 0
	for instrument: String in tracks:
		for note: Array in tracks[instrument]:
			end = maxi(end, note[1] + 1 if catalog.role(instrument) == "drums" else note[2])
	return ceili(float(end) / BAR)


# A cue, rendered to a MIDI file, imported again.
func test_round_trip() -> void:
	var source := """tempo 120
state calm:
  s("kick*4")
  s("hat*8").velocity(0.5)
  s("~ snare ~ snare")
  note("40 43 40 [45 47]").s("bass")
state tense tempo 140:
  s("kick*4")
  n("0 3 7 12").s("lead").legato(0.5)
  note("[c4,e4,g4]").s("pad")
"""
	var scenario := {"duration_cycles": 4, "tail_sec": 0, "sample_rate": 8000,
			"events": [{"at": 1, "set_state": "tense"}]}
	var first: Dictionary = RendererScript.render(source, scenario, catalog)
	var file: MidiFile = MidiExportScript.build(first, catalog, "trip")["file"]
	var result := Import.convert(file.to_bytes(), {"catalog": catalog})
	check("round trip: imports", result["ok"], result["error"])
	if not result["ok"]:
		return
	var detail := ""
	for state: Array in [["calm", "calm", 2], ["tense", "tense", 2]]:
		var original := played(source, state[0], state[2])
		# The export cuts a note where the same key starts again, and a render stops at its end.
		detail += difference(played(result["source"], state[1], state[2]), original, 3)
	check("round trip: the same notes and states", detail.is_empty()
			and String(result["source"]).contains("state tense tempo 140:"), detail + "\n" + result["source"])


func test_command_line() -> void:
	var midi_path := DIR.path_join("in.mid")
	var file := FileAccess.open(midi_path, FileAccess.WRITE)
	file.store_buffer(midi({"Low": [[36, 0, BAR]]}))
	file.close()
	var out := DIR.path_join("out.cue")
	var done: Dictionary = Import.run(PackedStringArray([midi_path, "--out", out, "--map", "Low=pad", "--grid", "straight"]))
	var line: Variant = JSON.parse_string(done["lines"][0]) if done["lines"].size() == 1 else null
	check("command line: writes the cue and one JSON line", done["exit_code"] == 0 and line is Dictionary and line["ok"]
			and FileAccess.get_file_as_string(out).contains("note(\"c2\").s(\"pad\")"), str(done))
	done = Import.run(PackedStringArray([midi_path, "--out", out]))
	var forced: Dictionary = Import.run(PackedStringArray([midi_path, "--out", out, "--force"]))
	check("command line: keeps an existing file unless told", done["exit_code"] == 2 and String(done["error"]).contains("--force")
			and forced["exit_code"] == 0 and FileAccess.get_file_as_string(out).contains(".s(\"bass\")"), str([done, forced]))
	done = Import.run(PackedStringArray([midi_path]))
	var usage := 0
	for bad: PackedStringArray in [["--grid", "swing"], ["--map", "Low=gong"], ["--map", "Nothing=pad"]]:
		usage += 1 if Import.run(PackedStringArray([midi_path, "--out", DIR.path_join("y.cue")]) + bad)["exit_code"] == 2 else 0
	check("command line: bad usage exits with 2", usage == 3 and not FileAccess.file_exists(DIR.path_join("y.cue")), str(usage))
	DirAccess.make_dir_recursive_absolute(DIR.path_join("sub"))
	var folder: Dictionary = Import.run(PackedStringArray([midi_path, "--out", DIR.path_join("sub") + "/"]))
	check("command line: a folder is not a file name", folder["exit_code"] == 2
			and not FileAccess.file_exists(DIR.path_join("sub/.cue")), str(folder))
	var catalog_path := DIR.path_join("catalog.json")
	var written := FileAccess.open(catalog_path, FileAccess.WRITE)
	written.store_string(JSON.stringify({"version": 1, "instruments": {"tuba": {"preset": "BassPreset", "role": "bass"}}}))
	written.close()
	var own: Dictionary = Import.run(PackedStringArray([midi_path, "--out", DIR.path_join("tuba.cue"), "--catalog", catalog_path]))
	check("command line: --catalog", own["exit_code"] == 0
			and FileAccess.get_file_as_string(DIR.path_join("tuba.cue")).contains(".s(\"tuba\")"), str(own))
	var evened: Dictionary = Import.run(PackedStringArray([midi_path, "--out", DIR.path_join("z.cue"), "--even-velocities"]))
	check("command line: --even-velocities", evened["exit_code"] == 0, str(evened))
	written = FileAccess.open(DIR.path_join("loud.mid"), FileAccess.WRITE)
	written.store_buffer(midi({"lead": [[60, 0, 960, 40], [62, 960, 1920, 120]]}))
	written.close()
	Import.run(PackedStringArray([DIR.path_join("loud.mid"), "--out", DIR.path_join("loud.cue")]))
	Import.run(PackedStringArray([DIR.path_join("loud.mid"), "--out", DIR.path_join("even.cue"), "--even-velocities"]))
	check("command line: --even-velocities writes one value",
			FileAccess.get_file_as_string(DIR.path_join("loud.cue")).contains(".velocity(\"")
			and FileAccess.get_file_as_string(DIR.path_join("even.cue")).contains(".velocity(0.63)"),
			FileAccess.get_file_as_string(DIR.path_join("even.cue")))
	var missing: Dictionary = Import.run(PackedStringArray([DIR.path_join("no.mid"), "--out", out]))
	var refused: Dictionary = Import.run(PackedStringArray([midi_path, "--out", DIR.path_join("x.cue"), "--map", "Low=none"]))
	check("command line: exit codes", done["exit_code"] == 2 and missing["exit_code"] == 2 and refused["exit_code"] == 1
			and JSON.parse_string(refused["lines"][0])["ok"] == false and not FileAccess.file_exists(DIR.path_join("x.cue")),
			str([done, missing, refused]))


func test_dialog() -> void:
	var midi_path := DIR.path_join("dock.mid")
	var file := FileAccess.open(midi_path, FileAccess.WRITE)
	file.store_buffer(midi({"Low": [[36, 0, BAR]], "drums": [[36, 0, 9]]}))
	file.close()
	var panel := PanelScript.new()
	panel.recovery_dir = DIR.path_join("recovery")
	root.add_child(panel)
	var button: Button = null
	for child: Node in panel.get_child(0).get_children():
		if child is Button and child.text == "Import MIDI...":
			button = child
	check("dock: has Import MIDI...", button != null)
	if button == null:
		panel.free()
		return
	button.pressed.emit()
	var dialog: Node = panel.midi_import
	check("dock: asks for a .mid file", dialog != null and dialog.open_dialog != null and dialog.open_dialog.visible)
	dialog.open_dialog.hide()
	dialog.load_midi(midi_path)
	check("dock: shows tracks, preview and grid", dialog.choices.size() == 2 and dialog.preview.text.contains("s(\"kick\")")
			and not dialog.dialog.get_ok_button().disabled and dialog.choices[0].get_item_text(dialog.choices[0].selected) == "bass",
			dialog.preview.text)
	choose(dialog.choices[0], "pad")
	check("dock: the preview follows the instrument", dialog.preview.text.contains(".s(\"pad\")"), dialog.preview.text)
	var offered: Array = []
	for i in dialog.choices[0].item_count:
		offered.append(dialog.choices[0].get_item_text(i))
	check("dock: drums can be chosen for any track", "drums" in offered, str(offered))
	choose(dialog.choices[0], "(leave out)")
	check("dock: (leave out) leaves the track out", not dialog.preview.text.contains("note("), dialog.preview.text)
	choose(dialog.choices[0], "pad")
	for i in dialog.grid.item_count:
		if dialog.grid.get_item_text(i) == "triplet":
			dialog.grid.select(i)
			dialog.grid.item_selected.emit(i)
	var triplet := FileAccess.open(DIR.path_join("t.mid"), FileAccess.WRITE)
	triplet.store_buffer(midi({"Low": [[36, 0, 480], [38, 480, 960]]}))
	triplet.close()
	var kept: String = dialog.preview.text
	dialog.load_midi(DIR.path_join("t.mid"))
	for i in dialog.grid.item_count:
		if dialog.grid.get_item_text(i) == "4":
			dialog.grid.select(i)
			dialog.grid.item_selected.emit(i)
	check("dock: the grid choice is used", dialog.preview.text == "" and dialog.message.text.contains("off the grid")
			and kept != "", dialog.message.text)
	var loud := FileAccess.open(DIR.path_join("loud.mid"), FileAccess.WRITE)
	loud.store_buffer(midi({"lead": [[60, 0, 960, 40], [62, 960, 1920, 120]]}))
	loud.close()
	dialog.load_midi(DIR.path_join("loud.mid"))
	var varied: String = dialog.preview.text
	dialog.even.button_pressed = true
	check("dock: Even out velocities is used", varied.contains(".velocity(\"")
			and dialog.preview.text.contains(".velocity(0.63)"), dialog.preview.text)
	dialog.load_midi(midi_path)
	choose(dialog.choices[0], "pad")
	var saved: Array = []
	panel.file_saved.connect(func(path: String) -> void: saved.append(path))
	var out := DIR.path_join("dock.cue")
	dialog._ask_save()
	check("dock: the save dialog belongs to the import dialog", dialog.save_dialog.get_parent() == dialog.dialog)
	dialog.save_dialog.hide()
	dialog.save_to(out)
	check("dock: saves and opens the cue", saved == [out] and panel.current_entry() != null
			and panel.current_entry().doc.path == out and FileAccess.get_file_as_string(out) == dialog.preview.text)
	panel.current_entry().editor.code.insert_text_at_caret("// mine\n")
	var before := FileAccess.get_file_as_string(out)
	dialog.save_to(out)
	check("dock: unsaved work is not replaced", FileAccess.get_file_as_string(out) == before
			and panel.current_entry().editor.get_text().contains("// mine") and saved.size() == 1
			and dialog.message.text.contains("unsaved"), dialog.message.text)

	var broken := FileAccess.open(midi_path, FileAccess.WRITE)
	broken.store_string("no midi")
	broken.close()
	dialog.load_midi(midi_path)
	check("dock: a refusal is shown and cannot be saved", dialog.dialog.get_ok_button().disabled
			and dialog.message.text.contains("MThd") and dialog.preview.text == "", dialog.message.text)
	panel.shutdown()
	panel.queue_free()
	await process_frame
	await process_frame


func choose(choice: OptionButton, text: String) -> void:
	for i in choice.item_count:
		if choice.get_item_text(i) == text:
			choice.select(i)
			choice.item_selected.emit(i)
			return


func test_big_dialog() -> void:
	var tracks := {}
	for i in 30:
		tracks["track %d" % i] = [[50 + i, 0, BAR]]
	var midi_path := DIR.path_join("big.mid")
	var file := FileAccess.open(midi_path, FileAccess.WRITE)
	file.store_buffer(midi(tracks))
	file.close()
	var panel := PanelScript.new()
	panel.recovery_dir = DIR.path_join("recovery_big")
	root.add_child(panel)
	panel._ask_import_midi()
	var dialog: Node = panel.midi_import
	dialog.open_dialog.hide()
	dialog.load_midi(midi_path)
	await process_frame
	await process_frame
	var tall: float = dialog.dialog.get_contents_minimum_size().y
	check("dock: the dialog of 30 tracks fits on a screen", dialog.choices.size() == 30 and tall < 680.0, "%d px high" % tall)
	dialog.dialog.hide()
	panel.shutdown()
	panel.queue_free()
	await process_frame
	await process_frame
