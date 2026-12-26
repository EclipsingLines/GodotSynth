extends SceneTree
# Recording notes into a cue: the take put on a grid and written as lines, where the lines go in the
# text, and the record strip of the Cue dock played with key and MIDI events under a fake clock.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_note_recording.gd

const Take = preload("res://addons/godot_synth/cue/editor/cue_take.gd")
const Insert = preload("res://addons/godot_synth/cue/editor/cue_take_insert.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const RecordScript = preload("res://addons/godot_synth/cue/editor/cue_record_panel.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const SchedulerScript = preload("res://addons/godot_synth/cue/cue_scheduler.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const DIR := "user://test_cue_note_recording"
const RANDOM_TAKES := 250

var failures: Array[String] = []
var catalog: CueCatalog
var fake_now: float = 0.0


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	catalog = CatalogScript.load_default()
	test_exact()
	test_jitter()
	test_edges()
	test_grids_and_meters()
	test_refusals()
	test_random_takes()
	test_insert_places()
	await test_strip()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


# [[key, on, off], ...] with times in beats of 4 per bar.
func notes_of(spec: Array, velocity: float = 0.8, beats: int = 4) -> Array:
	return spec.map(func(n: Array) -> Dictionary:
		return {"note": n[0], "on": float(n[1]) / beats, "off": float(n[2]) / beats, "velocity": velocity})


func build(take: Array, more: Dictionary = {}) -> Dictionary:
	var options := {"instrument": "bass", "catalog": catalog, "bars": 1}
	options.merge(more, true)
	return Take.build(take, options)


func test_exact() -> void:
	var made := build(notes_of([[48, 0, 1], [51, 2, 3], [55, 3, 4], [58, 3, 4]]))
	check("exact take", made["ok"] and made["moved"] == 0 and made["notes"].size() == 4
			and made["text"].contains("note(\"c3 ~ eb3 [g3,bb3]\")") and made["text"].contains("s(\"bass\")"), str(made))
	made = build(notes_of([[36, 0, 0.5], [36, 2, 2.1]]), {"instrument": "kick"})
	check("drum take", made["ok"] and made["text"] == "s(\"kick*2\")", made["text"])
	made = build(notes_of([[60, 0, 1]], 0.3) + notes_of([[62, 1, 2]], 1.0))
	check("velocities kept", made["ok"] and made["text"].contains(".velocity(") and absf(made["notes"][0]["velocity"] - 0.3) < 0.07
			and absf(made["notes"][1]["velocity"] - 1.0) < 0.01, str(made))
	made = build(notes_of([[60, 0, 1]], 0.62) + notes_of([[62, 1, 2]], 0.7))
	check("near velocities are one", made["ok"] and made["notes"][0]["velocity"] == made["notes"][1]["velocity"], str(made["notes"]))


func test_jitter() -> void:
	# 120 bpm in 4/4: a beat is 0.5 s, so 20 ms is 0.04 beats.
	var meant: Array = [[48, 0, 1], [50, 1, 1.5], [51, 1.5, 2], [53, 2, 2.25], [55, 2.25, 2.5],
			[56, 2.5, 2.75], [58, 2.75, 3], [60, 3, 4], [62, 4, 4.5], [63, 5.5, 6], [65, 6.75, 7], [67, 7, 8]]
	var expected := build(notes_of(meant), {"bars": 2})
	var random := RandomNumberGenerator.new()
	var bad := ""
	for seed_value in 100:
		random.seed = seed_value
		var loose: Array = meant.map(func(n: Array) -> Array:
			return [n[0], n[1] + random.randf_range(-0.04, 0.04), n[2] + random.randf_range(-0.04, 0.04)])
		var made := build(notes_of(loose), {"bars": 2})
		if made["text"] != expected["text"]:
			bad = "seed %d: %s / %s" % [seed_value, made["text"], expected["text"]]
			break
	check("20 ms of jitter at 120 bpm comes back as meant", expected["ok"] and bad == "", bad)


func test_edges() -> void:
	var made := build(notes_of([[48, -0.05, 1], [50, 2, 3]]))
	check("early downbeat", made["ok"] and made["notes"][0]["on"] == 0.0 and made["warnings"].is_empty(), str(made))
	made = build(notes_of([[48, 0, 1], [50, 3.97, 4]]))
	check("downbeat of the next pass wraps to the start", made["ok"] and made["notes"].all(
			func(n: Dictionary) -> bool: return n["on"] == 0.0), str(made["notes"]))
	made = build(notes_of([[48, 3, 9]]))
	check("held over the loop end", made["ok"] and made["notes"][0]["off"] == 1.0 and str(made["warnings"]).contains("cut"), str(made))
	made = build(notes_of([[48, 2, 6]]), {"bars": 2})
	check("held over a bar line", made["ok"] and made["notes"][0]["off"] == 1.5, str(made))
	made = build(notes_of([[48, 0, 4], [52, 0.03, 3.9], [55, 0.02, 4]]))
	check("chord", made["ok"] and made["text"].contains("note(\"[c3,e3,g3]\")"), made["text"])
	made = build(notes_of([[48, 0, 1], [50, 4, 5]]), {"bars": 2, "offset": 1})
	check("offset turns the loop", made["ok"] and made["notes"][0]["note"] == 50 and made["notes"][1]["on"] == 1.0, str(made["notes"]))
	made = build(notes_of([[48, -2, -1], [50, 0, 1]]))
	check("count-in practice is left out, and said", made["ok"] and made["notes"].size() == 1
			and str(made["warnings"]).contains("count-in"), str(made))
	made = build(notes_of([[48, 0, 1], [48, 0.02, 1]]))
	check("a double strike is said", made["notes"].size() == 1 and str(made["warnings"]).contains("written once"), str(made))


func test_grids_and_meters() -> void:
	var third := 1.0 / 3.0
	var triplets := notes_of([[60, 0, third], [62, third, 2 * third], [64, 2 * third, 1], [65, 1, 2]])
	var made := build(triplets)
	check("triplets on auto", made["ok"] and made["moved"] == 0, str(made))
	made = build(triplets, {"grid": "triplet"})
	check("triplet grid", made["ok"] and made["moved"] == 0, str(made))
	made = build(triplets, {"grid": "8"})
	check("eighth grid", made["ok"] and made["moved"] > 0 and made["notes"].all(
			func(n: Dictionary) -> bool: return is_equal_approx(n["on"] * 8.0, roundf(n["on"] * 8.0))), str(made))
	made = build(notes_of([[60, 0, 1], [62, 1, 2]]), {"grid": "6"})
	check("steps per bar", made["ok"] and made["notes"].size() == 2, str(made))
	for meter: Array in [[3, 4], [6, 8], [7, 8], [5, 4]]:
		var spec: Array = []
		for i in meter[0]:
			spec.append([60 + i, i, i + 1])
		made = build(notes_of(spec, 0.8, meter[0]), {"beats": meter[0], "beat_unit": meter[1]})
		var bad := mismatch(made, meter[0], meter[1], 1, "bass")
		check("meter %d/%d" % meter, made["ok"] and made["moved"] == 0 and bad == "", bad + str(made))
	var fast: Array = []
	for i in 128:
		fast.append([48 + i % 12, i * 0.125, i * 0.125 + 0.1])
	made = build(notes_of(fast), {"bars": 4})
	var bad := mismatch(made, 4, 4, 4, "bass")
	check("128 fast notes", made["ok"] and made["notes"].size() == 128 and bad == "", bad + str(made["warnings"]))


func test_refusals() -> void:
	var made := build([])
	check("empty take", not made["ok"] and made["error"].contains("nothing was played"), str(made))
	made = build(notes_of([[200, 0, 1], [-1, 1, 2]]))
	check("only notes out of range", not made["ok"] and str(made["warnings"]).contains("0 to 127"), str(made))
	made = build(notes_of([[200, 0, 1], [60, 1, 2]]))
	check("notes out of range are said", made["ok"] and made["notes"].size() == 1 and str(made["warnings"]).contains("0 to 127"), str(made))
	check("unknown grid", not build(notes_of([[60, 0, 1]]), {"grid": "swing"})["ok"])


# "" when a cue made of the take's lines checks and plays the notes the take says.
func mismatch(made: Dictionary, beats: int, beat_unit: int, bars: int, instrument: String) -> String:
	if not made["ok"]:
		return made["error"]
	var source := "tempo 120 %d/%d\nstate a:\n%s\n" % [beats, beat_unit, Take.indented(made["lines"])]
	var checked: Dictionary = CheckerScript.check_source(source, "a", catalog.validator_catalog())
	if not checked["ok"]:
		return "does not check: %s\n%s" % [checked["diagnostics"], source]
	var drums := catalog.role(instrument) == "drums"
	var compiled: Dictionary = LibScript.compile(ParserScript.parse(source)["ast"], 0)
	var pattern: CuePattern = compiled["states"]["a"]
	var played: Array = []
	for hap: CueHap in pattern.onsets_in(CueFrac.from_float(0.0), CueFrac.from_float(float(bars))):
		var value: Dictionary = hap.value
		var on: float = hap.whole.begin.to_float()
		var length: float = (hap.whole.end.to_float() - on) * float(value.get("legato", 1.0))
		played.append([roundi(on * 10000), -1 if drums else roundi(SchedulerScript.pitch_of(catalog, instrument, value)),
				-1 if drums else roundi(length * 10000), SchedulerScript.velocity_of(value)])
	var meant: Array = made["notes"].map(func(n: Dictionary) -> Array:
		return [roundi(n["on"] * 10000), -1 if drums else n["note"],
				-1 if drums else roundi((n["off"] - n["on"]) * 10000), n["velocity"]])
	played.sort()
	meant.sort()
	var same := played.size() == meant.size()
	for i in mini(played.size(), meant.size()):
		same = same and absi(played[i][0] - meant[i][0]) <= 2 and played[i][1] == meant[i][1] \
				and absi(played[i][2] - meant[i][2]) <= 3 and absf(played[i][3] - meant[i][3]) <= 0.06
	return "" if same else "plays %s, meant %s\n%s" % [played, meant, source]


func test_random_takes() -> void:
	var random := RandomNumberGenerator.new()
	var bad := ""
	var refused := 0
	for number in RANDOM_TAKES:
		random.seed = 7000 + number
		var beats: int = [4, 4, 4, 3, 6, 5][random.randi_range(0, 5)]
		var bars: int = [1, 2, 4, 8][random.randi_range(0, 3)]
		var instrument: String = ["bass", "lead", "pad", "kick"][random.randi_range(0, 3)]
		var grid: String = ["auto", "auto", "8", "16", "triplet"][random.randi_range(0, 4)]
		var take: Array = []
		var at := random.randf_range(-0.05, 1.0)
		while at < bars * beats and take.size() < 60:
			var length := random.randf_range(0.05, 3.0)
			for k in (1 if random.randf() < 0.8 else 3):
				take.append({"note": 40 + random.randi_range(0, 30) + k * 4, "on": (at + random.randf_range(-0.03, 0.03)) / beats,
						"off": (at + length) / beats, "velocity": random.randf_range(0.1, 1.0) if number % 2 == 0 else 0.8})
			at += [0.25, 0.5, 1.0 / 3.0, 1.0, 1.5, 2.0, 5.0][random.randi_range(0, 6)]
		if take.is_empty():
			continue
		var made := build(take, {"instrument": instrument, "bars": bars, "beats": beats, "grid": grid,
				"offset": random.randi_range(0, 7)})
		# More than a cue may cost to play is refused, and said; anything else is a fault.
		if not made["ok"] and made["error"].contains("cannot be written"):
			refused += 1
			continue
		var problem := mismatch(made, beats, 4, bars, instrument)
		if problem != "":
			bad = "take %d (%s, %d bars, %d beats, %s): %s" % [number, instrument, bars, beats, grid, problem]
			break
	check("random takes check and play what they say", bad == "", bad)
	check("hardly any take is too much for a cue", refused <= RANDOM_TAKES / 50, str(refused))


func test_insert_places() -> void:
	var source := """// A song.
tempo 100

state calm:
  s("kick ~ snare ~")   // beat
  // still calm

  layer high when danger > 0.5:
    s("hat*8")

// The second state.
state fight:
  intro 1:
    s("snare*4")
  s("kick*4")

transition calm -> fight on bar
param danger 0..1 = 0
"""
	var lines := PackedStringArray(["note(\"c3\").s(\"bass\")"])
	var count := source.split("\n").size()
	var bad := ""
	for caret in range(-1, count + 1):
		var placed := Insert.insert(source, lines, caret, "fight")
		var wanted := "calm" if caret >= 3 and caret <= 9 else "fight"
		if not placed["ok"] or placed["state"] != wanted:
			bad = "caret %d: %s" % [caret, placed]
			break
		var checked: Dictionary = CheckerScript.check_source(placed["source"], "a", catalog.validator_catalog())
		if not checked["ok"]:
			bad = "caret %d: %s\n%s" % [caret, checked["diagnostics"], placed["source"]]
			break
		var state: Dictionary = {}
		for item: Dictionary in ParserScript.parse(placed["source"])["ast"]["items"]:
			if item["type"] == "state" and item["name"] == wanted:
				state = item
		if state["layers"].size() != 2:
			bad = "caret %d: not a line of the state itself\n%s" % [caret, placed["source"]]
			break
	check("every caret place gives a valid cue with a new line of the state", bad == "", bad)
	var tail := "tempo 90\nstate a:\n  s(\"kick\")"
	var placed := Insert.insert(tail, lines, 1)
	check("end of file without a line break", placed["ok"] and placed["source"] == tail + "\n  " + lines[0], str(placed))
	placed = Insert.insert(tail.replace("\n", "\r\n") + "\r\n", lines, 2)
	check("CRLF stays CRLF", placed["ok"] and placed["source"] == "tempo 90\r\nstate a:\r\n  s(\"kick\")\r\n  " + lines[0] + "\r\n",
			str(placed).c_escape())
	placed = Insert.insert("state a:\n\ts(\"kick\")\n", lines, 1)
	check("tab indentation is a syntax error and is refused", not placed["ok"] and placed["error"].contains("syntax"), str(placed))
	check("no state", not Insert.insert("tempo 90\n", lines, 0)["ok"])
	check("no way to choose a state", not Insert.insert("state a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\n", lines, -1)["ok"])


func press(code: Key, down: bool, echo: bool = false) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.keycode = code
	event.unicode = String.chr(code).to_lower().unicode_at(0) if down and code < KEY_SPECIAL else 0
	event.pressed = down
	event.echo = echo
	root.push_input(event)


func midi(message: MIDIMessage, pitch: int, velocity: int) -> void:
	var event := InputEventMIDI.new()
	event.message = message
	event.pitch = pitch
	event.velocity = velocity
	root.push_input(event)


func at(cycle: float) -> void:
	fake_now = cycle
	await process_frame
	await process_frame


func test_strip() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	var path := DIR.path_join("take.cue")
	var text := "tempo 240\n\nstate main:\n  s(\"kick*4\")\n"
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
	var panel := PanelScript.new()
	panel.recovery_dir = DIR.path_join("recovery")
	panel.size = Vector2(900, 700)
	root.add_child(panel)
	var player := PlayerScript.new()
	root.add_child(player)
	var audition := AuditionScript.new(panel, player)
	var strip := RecordScript.new(panel, audition)
	var toggle := panel.set_strip("Record", strip)
	toggle.button_pressed = true
	await process_frame
	panel.open_file(path)
	var code := panel.current_entry().editor.code
	code.grab_focus()
	code.set_caret_line(2)
	strip.load_instruments()
	for i in strip.instrument_box.item_count:
		if strip.instrument_box.get_item_text(i) == "bass":
			strip.instrument_box.select(i)
	strip._choose_instrument()
	strip.bars_box.select(0)
	strip.clock_source = func() -> float: return fake_now
	check("idle does not process", not strip.is_processing() and not strip.is_processing_input()
			and not strip.notes_player.is_processing())

	fake_now = 0.0
	strip.record()
	await at(0.5)
	check("count-in", strip.mode == RecordScript.Mode.COUNT_IN and strip.status.text.begins_with("Count-in"), strip.status.text)
	press(KEY_S, true)          # practice
	press(KEY_S, false)
	await at(1.0)
	check("recording", strip.mode == RecordScript.Mode.RECORDING, strip.status.text)
	press(KEY_A, true)          # c3 on the first beat
	press(KEY_A, true, true)
	press(KEY_B, true)          # no note, and not typed either
	press(KEY_B, false)
	await at(1.25)
	press(KEY_A, false)
	await at(1.5)
	midi(MIDI_MESSAGE_NOTE_ON, 51, 102)
	await at(1.75)
	midi(MIDI_MESSAGE_NOTE_ON, 51, 0)
	press(KEY_G, true)          # held past the end
	await at(2.1)
	check("stops by itself", strip.mode == RecordScript.Mode.PREVIEW and not strip.is_processing(), strip.status.text)
	check("nothing typed", code.text == text, code.text)
	var notes: Array = strip.result.get("notes", [])
	check("the played notes on the beats", notes.size() == 3 and notes[0]["note"] == 48 and notes[0]["on"] == 0.0
			and notes[1]["note"] == 51 and notes[1]["on"] == 0.5 and notes[2]["note"] == 55 and notes[2]["off"] == 1.0, str(notes))
	press(KEY_G, true, true)
	press(KEY_G, false)
	check("a key held over the end types nothing and is let go", code.text == text and not strip.is_processing_input()
			and strip.notes_player.lit_notes().is_empty(), code.text)
	var before: String = strip.preview.text
	strip.grid_box.select(1)
	strip.grid_box.item_selected.emit(1)
	check("another grid rewrites the same take", strip.mode == RecordScript.Mode.PREVIEW and strip.result["ok"]
			and not before.is_empty(), strip.status.text)
	strip.listen()
	check("listen plays the cue with the lines, the text unchanged", player.is_active() and player.get_state() == "main" and code.text == text,
			player.get_state())
	player.stop()
	check("insert", strip.insert() and code.text.begins_with(text) and code.text.length() > text.length(), code.text)
	code.undo()
	check("one undo", code.text == text, code.text)

	fake_now = 4.0
	strip.record()
	await at(5.0)
	press(KEY_A, true)
	strip.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	check("focus loss lets go", strip.notes_player.lit_notes().is_empty())
	press(KEY_D, true)
	strip.visible = false
	await process_frame
	await process_frame
	check("hidden: the take ends and no note sticks", not strip.is_taking() and not strip.is_processing()
			and strip.notes_player.lit_notes().is_empty() and strip.take.size() == 2, str(strip.take))
	strip.visible = true
	strip.discard()
	press(KEY_D, false)
	strip.bars_box.select(1)
	fake_now = 0.0
	strip.record()
	await at(1.0)
	press(KEY_A, true)
	await at(1.25)
	press(KEY_A, false)
	await at(3.1)
	check("alone, the first bar of the take is the first of the loop", strip.result.get("ok", false)
			and strip.result["notes"][0]["on"] == 0.0, str(strip.result))
	strip.discard()
	strip.bars_box.select(0)
	fake_now = 8.0
	strip.record()
	strip.stop()
	check("stop in the count-in keeps nothing", strip.mode == RecordScript.Mode.IDLE and strip.insert_button.disabled)
	strip.record()
	await at(9.0)
	await at(10.5)
	check("an empty take says so", strip.mode == RecordScript.Mode.IDLE and strip.status.text.contains("nothing was played")
			and strip.insert_button.disabled, strip.status.text)

	# The real clocks: the click, and the cue that plays.
	strip.clock_source = Callable()
	strip.record()
	for i in 30:
		await process_frame
	check("the click keeps time", strip.is_taking() and strip._click.is_active() and float(strip.clock.call()) >= 0.0, strip.status.text)
	strip.stop()
	check("the click stops with the take", not strip._click.is_active())
	audition.play()
	for i in 30:
		await process_frame
	strip.record()
	check("along with the cue", strip.is_taking() and not strip._click.is_active()
			and strip.clock.get_object() == player.player, strip.status.text)
	audition.stop()
	await process_frame
	await process_frame
	check("the cue stopping ends the take", not strip.is_taking())
	var click := RecordScript.click_source({"bpm": 90.0, "beats": 3, "unit": 4}, true)
	check("the click is a valid cue", CheckerScript.check_source(click, "c", catalog.validator_catalog())["ok"], click)

	strip.shutdown()
	panel.shutdown()
	strip.queue_free()
	panel.queue_free()
	player.stop()
	player.queue_free()
	await process_frame
	DirAccess.remove_absolute(path)
