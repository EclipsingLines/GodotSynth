extends SceneTree
# The timeline of the Cue dock: the model of a render, the events and their scenario, the panel.
# Writes to user://test_cue_timeline and removes it again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_timeline.gd

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const TimelineScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_panel.gd")
const ModelScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")

const DIR := "user://test_cue_timeline"

const CUE := """tempo 120
param danger 0..1 = 0

state calm:
  s("kick ~ snare ~")
  n("0 4").scale("C4:major").s("bass")
  s("marker")
  layer more when danger > 0.5:
    s("hat*4")

state fight tempo 240:
  intro 1:
    s("snare*4")
  s("kick*4")
  outro 1:
    s("kick")

stinger hit: s("snare kick")

transition * -> fight on bar fade 1
"""
const BAD := "state a:\n  s(\"gong\")\n"
const EMPTY := "state a:\n  s(\"~\")\n"

var failures: Array[String] = []
var box: VBoxContainer
var player: PlayerScript
var panel: PanelScript
var audition: AuditionScript
var timeline: TimelineScript


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	cleanup()
	DirAccess.make_dir_recursive_absolute(DIR)
	test_model()
	test_events()
	await test_panel()
	cleanup()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func cleanup() -> void:
	for folder: String in [DIR + "/recovery", DIR]:
		for file: String in DirAccess.get_files_at(folder) if DirAccess.dir_exists_absolute(folder) else PackedStringArray():
			DirAccess.remove_absolute(folder.path_join(file))
		DirAccess.remove_absolute(folder)


func compile(source: String) -> Dictionary:
	return LibScript.compile(ParserScript.parse(source)["ast"], 0)


func lane(model: Dictionary, name: String) -> Dictionary:
	for found: Dictionary in model["lanes"]:
		if found["name"] == name:
			return found
	return {}


func test_model() -> void:
	var scenario := {"duration_cycles": 8.0, "events": [{"at": 1.0, "set_param": "danger", "value": 1.0},
			{"at": 2.0, "set_state": "fight"}, {"at": 5.0, "stinger": "hit"}, {"at": 6.0, "set_state": "calm"}]}
	var result := RendererScript.render(CUE, scenario, CatalogScript.load_default())
	check("the test cue renders", result["ok"], str(result["diagnostics"]))
	var instruments := {}
	for name: String in ["bass", "hat", "kick", "snare", "marker"]:
		var catalog := CatalogScript.load_default()
		instruments[name] = {"role": catalog.role(name), "silent": catalog.is_silent(name)}
	var model := ModelScript.build(result, instruments)

	var notes := 0
	for found: Dictionary in model["lanes"]:
		notes += (found["notes"] as Array).size()
	var events := 0
	for event: Dictionary in result["events"]:
		events += int(event["type"] == "note" or event["type"] == "muted_note")
	check("every note of the render is in a lane", notes == events and notes > 20, "%d of %d" % [notes, events])

	var bass := lane(model, "bass")
	var first: Dictionary = bass["notes"][0]
	var second: Dictionary = bass["notes"][1]
	check("notes are placed in bars", is_equal_approx(first["start"], 0.0) and is_equal_approx(second["start"], 0.5)
			and is_equal_approx(second["end"], 1.0), "%s %s" % [first, second])
	check("a pitched lane has its range", bass["pitched"] and bass["lo"] == 60.0 and bass["hi"] == 67.0, str(bass["lo"], " ", bass["hi"]))
	check("a drum lane has no height for pitch", not lane(model, "kick")["pitched"])
	var marker := lane(model, "marker")
	check("a silent instrument has a lane of its own, last", marker["silent"] and marker["notes"].is_empty()
			and model["lanes"][-1]["name"] == "marker", str(model["lanes"].map(func(l: Dictionary) -> String: return l["name"])))
	check("the notes of a layer follow the param", not lane(model, "hat")["notes"].is_empty()
			and lane(model, "hat")["notes"][0]["start"] >= 1.0, str(lane(model, "hat")["notes"].slice(0, 1)))

	# The fight is twice as fast: its notes stay on the bars.
	var fast: Array = lane(model, "kick")["notes"].filter(func(n: Dictionary) -> bool:
		return n["group"] == "fight" and n["start"] >= 3.999 and n["start"] < 4.999)
	var places: Array = fast.map(func(n: Dictionary) -> float: return snappedf(n["start"], 0.001))
	check("after a change of tempo the notes stay on the bars", places == [4.0, 4.25, 4.5, 4.75], str(places))
	var rate: int = result["sample_rate"]
	var frame := ModelScript.cycle_to_frame(result["tempo_map"], rate, 4.0)
	check("frames and bars convert both ways across tempos",
			absf(ModelScript.frame_to_cycle(result["tempo_map"], rate, frame) - 4.0) < 1e-4 and result["tempo_map"].size() > 1,
			str(result["tempo_map"]))

	var parts: Array = model["sections"].map(func(s: Dictionary) -> String: return s["state"] + " " + s["part"])
	check("sections, intro and outro", parts == ["calm body", "fight intro", "fight body", "fight outro", "calm body"], str(parts))
	check("requests and switches", model["requests"].size() == 2 and model["switches"].size() == 2
			and model["switches"][0]["fade"] == 1.0 and model["switches"][0]["at"] >= model["requests"][0]["at"],
			str(model["requests"], model["switches"]))
	check("stingers and layers", model["stingers"].size() == 1 and model["layers"].size() == 1 and model["layers"][0]["on"],
			str(model["stingers"], model["layers"]))

	var found := ModelScript.visible_range(bass, 2.0, 3.0)
	check("only the notes near the view are looked at", found.y - found.x < bass["notes"].size() / 2, str(found))

	var empty := ModelScript.build(RendererScript.render(EMPTY, {"duration_cycles": 2.0}, CatalogScript.load_default()), {})
	check("an empty cue has no lanes", empty["lanes"].is_empty() and empty["length"] == 2.0, str(empty))
	check("note names", ModelScript.note_name(60) == "C4" and ModelScript.note_name(61) == "C#4" and ModelScript.note_name(47) == "B2")
	check("bar and beat", ModelScript.position_text(2.5, 4) == "3.3", ModelScript.position_text(2.5, 4))


func test_events() -> void:
	check("one state needs no event", ModelScript.default_markers(["a"], 16).is_empty()
			and ModelScript.default_markers([], 16).is_empty())
	var three := ModelScript.default_markers(["a", "b", "c"], 16)
	check("states are visited in turn, spread evenly", three.map(func(m: Dictionary) -> Array: return [m["at"], m["name"]])
			== [[5.0, "b"], [11.0, "c"]], str(three))
	var crowded := ModelScript.default_markers(["a", "b", "c", "d", "e"], 2)
	check("more states than bars gives one event a bar", crowded.size() == 1, str(crowded))

	var compiled := compile(CUE)
	var markers := [{"at": 1.25, "kind": "set_param", "name": "danger", "value": 0.75},
			{"at": 2.0, "kind": "set_state", "name": "fight", "value": 0.0},
			{"at": 3.0, "kind": "stinger", "name": "hit", "value": 0.0},
			{"at": 3.5, "kind": "set_state", "name": "gone", "value": 0.0},
			{"at": 20.0, "kind": "set_state", "name": "calm", "value": 0.0}]
	var scenario := ModelScript.scenario(markers, compiled, 8)
	var checked := RendererScript.validate_scenario(JSON.parse_string(JSON.stringify(scenario)), compiled)
	check("the events are a valid scenario, without what does not fit",
			checked["diagnostics"].is_empty() and scenario["events"].size() == 3, str(checked["diagnostics"], scenario))
	check("events and scenario round trip", ModelScript.markers_of(scenario) == markers.slice(0, 3), str(ModelScript.markers_of(scenario)))
	check("a name that is gone says why", ModelScript.marker_problem(markers[3], compiled, 8).contains("gone"))


func frames(count: int) -> void:
	for i: int in count:
		await process_frame


func rendered() -> void:
	var end := Time.get_ticks_msec() + 30000
	while (timeline.is_rendering() or timeline.is_exporting()) and Time.get_ticks_msec() < end:
		await process_frame
		OS.delay_msec(2)


func open_cue(name: String, text: String) -> PanelScript.Entry:
	var path := DIR.path_join(name + ".cue")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
	panel.open_file(path)
	return panel.current_entry()


func notes_of(model: Dictionary) -> int:
	var count := 0
	for found: Dictionary in model.get("lanes", []):
		count += (found["notes"] as Array).size()
	return count


func test_panel() -> void:
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	box = VBoxContainer.new()
	box.size = Vector2(1100, 320)
	root.add_child(box)
	player = PlayerScript.new()
	root.add_child(player)
	panel = PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	audition = AuditionScript.new(panel, player)
	timeline = TimelineScript.new(panel, audition)
	var toggle := panel.set_alternate("Timeline", timeline)
	box.add_child(panel)
	await frames(2)
	check("without a file there is nothing to preview", timeline.preview_button.disabled)
	toggle.button_pressed = true
	var entry := open_cue("a", CUE)
	await frames(2)
	check("the toggle shows the timeline in place of the text", timeline.is_visible_in_tree() and not entry.editor.is_visible_in_tree())

	timeline.preview_button.pressed.emit()
	await rendered()
	await frames(2)
	check("Preview shows the notes", notes_of(timeline.model()) > 20 and timeline.view.drawn_notes >= 0,
			timeline.status_label.text)
	check("the default events visit the second state", timeline.markers().size() == 1
			and timeline.markers()[0]["name"] == "fight" and timeline.markers()[0]["at"] == 8.0, str(timeline.markers()))
	check("it is up to date", not timeline.is_out_of_date())

	timeline.view.zoom(3.0, 400.0)
	var ppc := timeline.view.pixels_per_cycle
	var under := timeline.view.cycle_at(400.0)
	timeline.view.zoom(1.2, 400.0)
	check("zoom keeps the place under the pointer", absf(timeline.view.cycle_at(400.0) - under) < 0.01)
	ppc = timeline.view.pixels_per_cycle

	entry.editor.code.text = CUE.replace("state fight", "state battle").replace("-> fight", "-> battle")
	entry.editor.code.text_changed.emit()
	await frames(2)
	check("an edit marks the picture as out of date", timeline.is_out_of_date() and timeline.status_label.text.begins_with("Out of date")
			and notes_of(timeline.model()) > 20, timeline.status_label.text)
	timeline.add_marker("set_state", "fight", 3.0)
	timeline.preview()
	await rendered()
	check("an event that names something gone is left out and kept", timeline.current_scenario()["events"].is_empty()
			and timeline.markers().size() == 2 and timeline.status_label.text.contains("left out"), timeline.status_label.text)
	check("zoom survives a new render", timeline.view.pixels_per_cycle == ppc)
	timeline.remove_marker(0)
	timeline.remove_marker(0)
	timeline.add_marker("set_state", "battle", 2.0)
	timeline.move_marker(0, 4.0)
	check("events are added, moved and removed", timeline.current_scenario()["events"] == [{"at": 4.0, "set_state": "battle"}],
			str(timeline.current_scenario()))

	timeline.preview()
	timeline.set_bars(4)
	timeline.preview()
	await rendered()
	check("a newer render replaces the running one", timeline.model()["duration"] == 4.0 and not timeline.is_out_of_date(),
			str(timeline.model().get("duration")))

	timeline.seek(1.0)
	timeline.play()
	check("the preview plays", timeline.is_playing())
	audition.play()
	await frames(3)
	check("the live playback stops it", not timeline.is_playing())
	timeline.play()
	await frames(3)
	check("and it stops the live playback", not player.is_active() and timeline.is_playing())
	toggle.button_pressed = false
	await frames(3)
	check("hiding the timeline stops it", not timeline.is_playing())
	toggle.button_pressed = true

	timeline.export_wav(DIR + "/out")
	await rendered()
	await frames(2)
	var wav := AudioStreamWAV.load_from_file(DIR + "/out.wav")
	check("Export writes the WAV and shows the summary", wav != null and wav.get_length() > 7.9
			and timeline.summary_box.visible and timeline.summary_text.text.contains("LUFS"), timeline.status_label.text)

	var other := open_cue("b", BAD)
	await frames(2)
	check("another tab has its own picture", timeline.model().is_empty() and not timeline.summary_box.visible)
	timeline.preview()
	await frames(2)
	check("a cue with errors shows the first one", timeline.status_label.text.contains("line 2") and timeline.model().is_empty(),
			timeline.status_label.text)
	panel.close(other)
	check("the first tab has its picture still", notes_of(timeline.model()) > 0 and timeline.view.pixels_per_cycle == ppc)

	timeline.set_bars(128)
	timeline.preview()
	await frames(1)
	var before := Time.get_ticks_msec()
	timeline.shutdown()
	check("closing while rendering waits a short time only", Time.get_ticks_msec() - before < 15000
			and not timeline.is_rendering(), "%d ms" % (Time.get_ticks_msec() - before))
	panel.shutdown()
	box.queue_free()
	player.queue_free()
	await frames(5)
	check("no orphan node is left", Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) <= orphans,
			"%d -> %d" % [orphans, Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)])
