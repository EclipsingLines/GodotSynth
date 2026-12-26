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
const OVERLAP := "state a:\n  stack(s(\"hat\"), s(\"hat*8\"))\n  n(\"0\").s(\"pad\")\n  n(\"0 ~ 0 4\").s(\"pad\")\n"
const KICKS := "state a:\n  s(\"kick*2\")\n  s(\"kick(3,8)\")\n"
const LAYER := "param p 0..1 = 0\nstate a:\n  s(\"kick\")\n  layer l when p > 0.5:\n    n(\"0 1\").s(\"bass\")\n"
const HELD := "state a:\n  n(\"0\").s(\"pad\").slow(16)\nstate b:\n  s(\"kick\")\ntransition a -> b on bar fade 1\n"
const BACK := "state a:\n  n(\"0\").s(\"pad\").slow(8)\nstate b:\n  s(\"kick*4\")\ntransition a -> b on bar fade 4\ntransition b -> a on bar fade 1\n"
const DENSE := "state a:\n  s(\"hat*16\")\n  stack(s(\"kick\"), s(\"kick*8\"))\n"
const WALTZ := "tempo 120 3/4\nstate a:\n  s(\"kick\")\n"
# No noise in these sounds, so that two renders are alike to the sample.
const STEADY := "state a:\n  s(\"kick*4\")\n  n(\"0 3\").s(\"bass\")\n  n(\"0 2 4\").s(\"pad\")\n"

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
	await test_drawing()
	await test_clicks()
	await test_cancelling()
	cleanup()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func cleanup() -> void:
	for folder: String in [DIR + "/recovery", DIR + "/baked", DIR]:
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


func setup() -> void:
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
	panel.set_alternate("Timeline", timeline).button_pressed = true
	box.add_child(panel)
	await frames(2)


func teardown() -> void:
	timeline.shutdown()
	panel.shutdown()
	box.queue_free()
	player.queue_free()
	await frames(5)


func shown(name: String, text: String, bars: int) -> void:
	open_cue(name, text)
	await frames(2)
	timeline.set_bars(bars)
	timeline.preview()
	await rendered()
	await frames(2)


# How many notes of the model in view differ on screen: those of one pitch, place and length are one.
static func columns(rect: Rect2) -> Array:
	return range(ceili(rect.position.x - 0.5), ceili(rect.end.x - 0.5))


func unlike(model: Dictionary) -> int:
	var found := {}
	for row: Dictionary in model["lanes"]:
		for note: Dictionary in row["notes"]:
			if timeline.view.x_of(note["start"]) < timeline.view.size.x:
				found[[row["name"], note["start"], note["end"], note["pitch"], note["muted"]]] = true
	return found.size()


func drawn_of(name: String) -> Array:
	return timeline.view.drawn.filter(func(d: Dictionary) -> bool:
		return timeline.model()["lanes"][d["lane"]]["name"] == name)


func test_drawing() -> void:
	await setup()
	for case: Array in [["overlap", OVERLAP], ["kicks", KICKS], ["layer", LAYER]]:
		await shown(case[0], case[1], 2)
		for ppc: float in [0.0, 300.0]:
			timeline.view.pixels_per_cycle = ppc
			timeline.view.queue_redraw()
			await frames(2)
			var wanted := 0
			for found: Dictionary in timeline.model()["lanes"]:
				for note: Dictionary in found["notes"]:
					wanted += int(timeline.view.x_of(note["start"]) < timeline.view.size.x)
			check("%s at %d px: what is drawn is what the model has" % [case[0], ppc],
					timeline.view.drawn.size() == unlike(timeline.model()) and wanted > 2,
					"%d of %d" % [timeline.view.drawn.size(), unlike(timeline.model())])
	await shown("overlap", OVERLAP, 2)
	timeline.view.pixels_per_cycle = 300.0
	timeline.view.queue_redraw()
	await frames(2)
	var starts := {}
	for d: Dictionary in drawn_of("hat") + drawn_of("pad"):
		starts[[d["lane"], d["rect"].position.y, floori(d["rect"].position.x)]] = true
	# hat*8 has 8 starts a bar, the pads 2 at one pitch and 1 at the other.
	check("a note inside a longer one shows where it starts", drawn_of("hat").size() == 18 and starts.size() == 22,
			"%d hats, %d starts" % [drawn_of("hat").size(), starts.size()])
	await shown("layer", LAYER, 2)
	check("notes of a layer that is off are outlines, the others not", not drawn_of("bass").is_empty()
			and drawn_of("bass").all(func(d: Dictionary) -> bool: return d["outlined"])
			and drawn_of("kick").all(func(d: Dictionary) -> bool: return not d["outlined"]), str(timeline.view.drawn.size()))

	await shown("held", HELD, 8)
	var held: Array = lane(timeline.model(), "pad")["notes"]
	var faded: float = timeline.model()["switches"][0]["at"] + 1.0
	check("a note ends where its state has faded out", is_equal_approx(held[0]["end"], faded), "%s, not %s" % [held[0]["end"], faded])

	await shown("back", BACK, 20)
	timeline.remove_marker(0)
	timeline.add_marker("set_state", "b", 4.0)
	timeline.add_marker("set_state", "a", 6.0)
	timeline.preview()
	await rendered()
	var heard: Array = lane(timeline.model(), "pad")["notes"].filter(func(n: Dictionary) -> bool:
		return absf(n["start"] - 6.0) < 0.01)
	check("a state that comes back during its fade keeps its notes", heard.size() == 1
			and is_equal_approx(heard[0]["end"], 14.0), str(lane(timeline.model(), "pad")["notes"]))

	await shown("dense", DENSE, 64)
	var view := timeline.view
	for ppc: float in [0.0, 8.0, 17.0, 40.0, 130.0, 600.0]:
		view.pixels_per_cycle = ppc
		view.queue_redraw()
		await frames(2)
		# Pixel columns by row: those the notes cover, and what colour each has in the end.
		var wanted := {}
		for d: Dictionary in view.drawn:
			for x: int in columns(d["rect"]):
				wanted[Vector2i(x, roundi(d["rect"].position.y))] = true
		var shade := {}
		for p: Array in view.painted:
			for x: int in columns(p[0]):
				shade[Vector2i(x, roundi(p[0].position.y))] = p[1]
		var background: Color = view._colors()["background"]
		var lost := wanted.keys().filter(func(at: Vector2i) -> bool:
			return not shade.has(at) or Color(shade[at], 1.0).is_equal_approx(Color(background, 1.0)))
		check("no note is painted out at %d px a bar" % ppc, lost.is_empty() and not wanted.is_empty(),
				"%d of %d columns" % [lost.size(), wanted.size()])
		if ppc < 100.0:
			continue
		var unmarked := view.drawn.filter(func(d: Dictionary) -> bool:
			return not view.painted.any(func(p: Array) -> bool:
				return p[0].size.x == 1.0 and p[0].position == d["rect"].position and p[1] != background))
		check("each start is marked at %d px a bar" % ppc, unmarked.is_empty(), "%d of %d" % [unmarked.size(), view.drawn.size()])

	await shown("states", CUE, 16)
	# Calm (2 s a bar) until bar 9, then the fight at twice the tempo.
	check("the playhead follows a change of tempo", is_equal_approx(timeline.cycle_at_seconds(2.0), 1.0)
			and absf(timeline.cycle_at_seconds(20.0) - timeline.cycle_at_seconds(19.0) - 1.0) < 1e-3,
			"%s %s %s" % [timeline.cycle_at_seconds(2.0), timeline.cycle_at_seconds(19.0), timeline.cycle_at_seconds(20.0)])
	timeline.view.pixels_per_cycle = 200.0
	timeline.view.scroll.x = 12.0
	timeline.view.queue_redraw()
	await frames(2)
	check("only the states in view are named", Array(timeline.view.drawn_states) == ["calm"]
			or timeline.view.drawn_states.size() == 1, str(timeline.view.drawn_states))
	await teardown()


func click(at: Vector2, index: MouseButton = MOUSE_BUTTON_LEFT) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = index
		event.pressed = pressed
		event.position = at
		timeline.view._gui_input(event)


func test_clicks() -> void:
	await setup()
	await shown("clicks", CUE, 16)
	var view := timeline.view
	var asked: Array = []
	view.add_requested.connect(func(at: float, _where: Vector2) -> void: asked.append(at))
	var row := view.header() - 8.0
	click(Vector2(view.x_of(2.3), row))
	check("a click in the Events row asks for an event on a beat", asked == [2.25], str(asked))
	var count := timeline.markers().size()
	click(view.marker_rect(0).get_center(), MOUSE_BUTTON_RIGHT)
	check("a right click removes an event", timeline.markers().size() == count - 1, str(timeline.markers()))
	click(Vector2(view.x_of(3.0), view.size.y - 4.0))
	check("a click in the notes moves the playhead", absf(view.playhead - 3.0) < 0.01, str(view.playhead))
	await teardown()


func test_cancelling() -> void:
	var catalog := CatalogScript.load_default()
	var whole := RendererScript.render(STEADY, {"duration_cycles": 4.0}, catalog)
	var pieces := RendererScript.render(STEADY, {"duration_cycles": 4.0}, CatalogScript.load_default(),
			func() -> bool: return false)
	check("rendering in pieces gives the same samples", whole["ok"] and whole["frames"].size() > 100000
			and whole["frames"] == pieces["frames"], "%d %d" % [whole["frames"].size(), pieces["frames"].size()])
	var asked := [0]
	var stopped := RendererScript.render(STEADY, {"duration_cycles": 4.0}, CatalogScript.load_default(),
			func() -> bool:
				asked[0] += 1
				return asked[0] > 3)
	check("a render that is told to stop fails", not stopped["ok"] and stopped["frames"].is_empty())

	var prepared: RefCounted = load("res://addons/godot_synth/cue/editor/timeline/cue_timeline_catalog.gd").new()
	prepared.prepare(CatalogScript.load_default(), {"a": PackedStringArray(["bass"])})
	var one: Variant = prepared.create_configuration("bass")
	check("the render is handed configurations made before, and makes none",
			one != null and prepared.create_configuration("bass") == null)

	await setup()
	var entry := open_cue("long", CUE)
	await frames(2)
	timeline.set_bars(128)
	timeline.preview()
	await create_timer(0.3).timeout
	var before := Time.get_ticks_msec()
	panel.close(entry)
	var took := Time.get_ticks_msec() - before
	check("closing a tab does not wait for its render", took < 200, "%d ms" % took)
	while timeline.is_rendering() and Time.get_ticks_msec() - before < 30000:
		await process_frame
	took = Time.get_ticks_msec() - before
	check("the cancelled render ends soon", took < 2500, "%d ms" % took)

	open_cue("long", CUE)
	await frames(2)
	timeline.set_bars(128)
	timeline.preview()
	await create_timer(1.0).timeout
	before = Time.get_ticks_msec()
	timeline.shutdown()
	took = Time.get_ticks_msec() - before
	check("closing the dock during a render waits a moment only", took < 1000 and not timeline.is_rendering(), "%d ms" % took)

	# The task by itself: what is cancelled is not reported.
	var task: RefCounted = load("res://addons/godot_synth/cue/editor/timeline/cue_timeline_task.gd").new()
	var reported := [0]
	task.finished.connect(func(_job: RefCounted) -> void: reported[0] += 1)
	var TaskScript: GDScript = task.get_script()
	var job: RefCounted = TaskScript.Job.new()
	task.request(job)
	task.cancel()
	while task.is_busy():
		task.poll()
		await process_frame
	check("a cancelled job's result is not reported", reported[0] == 0, str(reported))
	await teardown()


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
	check("Preview draws every note", notes_of(timeline.model()) > 20 and timeline.view.drawn.size() == unlike(timeline.model()),
			"%d drawn of %d: %s" % [timeline.view.drawn.size(), notes_of(timeline.model()), timeline.status_label.text])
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

	timeline.seek(2.0)
	timeline.play()
	check("the preview plays", timeline.is_playing())
	await frames(3)
	# 120 BPM: bar 3 is 4 s in.
	check("Play starts at the playhead", timeline.speaker.get_playback_position() >= 3.9
			and timeline.speaker.get_playback_position() < 6.0 and timeline.view.playhead >= 1.9 and timeline.view.playhead < 3.0,
			"%s s, bar %s" % [timeline.speaker.get_playback_position(), timeline.view.playhead])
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
			and timeline.summary_box.visible and timeline.summary_text.text.contains("LUFS")
			and timeline.summary_text.text.begins_with("a.cue"), timeline.status_label.text)
	var exported: Dictionary = timeline._state.result
	var expected := RendererScript.to_wav(exported["frames"], exported["sample_rate"]).data
	check("the WAV holds every frame of the render", wav != null and wav.data == expected,
			"%d of %d bytes" % [0 if wav == null else wav.data.size(), expected.size()])

	for old: String in DirAccess.get_files_at(DIR + "/stems"):
		DirAccess.remove_absolute(DIR + "/stems/" + old) # of an earlier run
	timeline.export_stems(DIR + "/stems")
	await rendered()
	await frames(2)
	var stem_files := DirAccess.get_files_at(DIR + "/stems")
	check("Export stems writes a file per instrument", not stem_files.is_empty() and timeline.summary_text.text.contains("stems written"),
			"%s: %s" % [stem_files, timeline.status_label.text])
	if not stem_files.is_empty():
		var stem := AudioStreamWAV.load_from_file(DIR + "/stems/" + stem_files[0])
		check("a stem is as long as the preview", stem.data.size() == expected.size(), str(stem.data.size()))
	var mix_path := ""
	for file: String in stem_files:
		if file.ends_with("_mix.wav"):
			mix_path = DIR + "/stems/" + file
	check("Export stems writes their mix beside them", mix_path != "", str(stem_files))
	if mix_path != "":
		var mixed := AudioStreamWAV.load_from_file(mix_path).data
		var sums := PackedInt32Array()
		sums.resize(mixed.size() / 2)
		for file: String in stem_files:
			if not file.ends_with("_mix.wav"):
				var data := AudioStreamWAV.load_from_file(DIR + "/stems/" + file).data
				for i: int in sums.size():
					sums[i] += data.decode_s16(i * 2)
		var worst := 0
		for i: int in sums.size():
			worst = maxi(worst, absi(sums[i] - mixed.decode_s16(i * 2)))
		check("the stems add up to that mix", worst <= stem_files.size(), str(worst))
	timeline._ask_loop()
	check("the loop dialog offers the states", timeline.loop_state_box.item_count > 0)
	timeline.loop_dialog.hide()
	timeline.loop_bars_box.value = 3
	for child: Node in timeline.loop_params_box.get_children():
		if child is SpinBox:
			(child as SpinBox).value = 0.9
	timeline._on_loop_file(DIR + "/chosen")
	var asked: Dictionary = timeline._export._running.options
	check("the loop dialog's state, bars and params reach the render",
			asked == {"state": "calm", "bars": 3, "params": {"danger": 0.9}}, str(asked))
	await rendered()
	await frames(2)
	var chosen := AudioStreamWAV.load_from_file(DIR + "/chosen.wav")
	check("and its bars set the length", chosen != null and chosen.loop_end == 3 * 88200, str(0 if chosen == null else chosen.loop_end))
	timeline.export_loop(DIR + "/loop", timeline.loop_state_box.get_item_text(0), 2)
	await rendered()
	await frames(2)
	var loop := AudioStreamWAV.load_from_file(DIR + "/loop.wav")
	check("Export loop writes a looping WAV", loop != null and loop.loop_mode == AudioStreamWAV.LOOP_FORWARD
			and loop.loop_end > 0 and timeline.summary_text.text.contains("as a loop"), timeline.status_label.text)

	timeline.bake(DIR + "/baked")
	check("Bake offers to cancel while it works", timeline.bake_button.text == "Cancel bake" and not timeline.bake_button.disabled)
	await rendered()
	await frames(2)
	check("Bake writes the baked cue and lists what differs", FileAccess.file_exists(DIR + "/baked/a.cue")
			and timeline.summary_text.text.contains("note_played") and timeline.bake_button.text == "Bake...",
			timeline.status_label.text + " / " + timeline.summary_text.text)
	timeline.bake(DIR + "/not_baked")
	timeline.bake_button.pressed.emit()
	await rendered()
	await frames(2)
	check("and a cancelled bake writes nothing", not DirAccess.dir_exists_absolute(DIR + "/not_baked")
			and timeline.status_label.text.contains("cancelled"), timeline.status_label.text)

	var other := open_cue("b", BAD)
	await frames(2)
	check("another tab has its own picture", timeline.model().is_empty() and not timeline.summary_box.visible)
	timeline.preview()
	await frames(2)
	check("a cue with errors shows the first one", timeline.status_label.text.contains("line 2") and timeline.model().is_empty(),
			timeline.status_label.text)
	panel.close(other)
	check("the summary comes back with its tab", timeline.summary_box.visible)
	timeline._close_summary()
	check("the first tab has its picture still", notes_of(timeline.model()) > 0 and timeline.view.pixels_per_cycle == ppc)

	var away := open_cue("away", CUE)
	await frames(2)
	timeline.preview()
	await rendered()
	timeline.export_wav(DIR + "/away")
	var elsewhere := open_cue("elsewhere", CUE)
	await rendered()
	await frames(2)
	check("a summary stays with its tab", not timeline.summary_box.visible)
	timeline.set_bars(128)
	timeline.preview()
	open_cue("away", CUE)
	await frames(2)
	timeline.preview()
	await rendered()
	open_cue("elsewhere", CUE)
	await frames(3)
	check("a render that gave way is said so on its tab", timeline.status_label.text.contains("gave way"),
			timeline.status_label.text)
	elsewhere.editor.code.text = BAD
	elsewhere.editor.code.text_changed.emit()
	timeline.copy_scenario()
	check("copying from a text with errors says so", timeline.status_label.text.contains("not copied"),
			timeline.status_label.text)
	panel.close(elsewhere)
	panel.close(away)
	var quiet := open_cue("quiet", EMPTY)
	await frames(2)
	timeline.preview()
	await rendered()
	check("a cue with nothing to hear has nothing to play", timeline.play_button.disabled and timeline.export_button.disabled
			and timeline.status_label.text.begins_with("Nothing to hear"), timeline.status_label.text)
	open_cue("waltz", WALTZ)
	await frames(2)
	check("events snap to the meter before the first Preview",
			is_equal_approx(timeline.view.snapped_to_beat(1.35), 4.0 / 3.0), str(timeline.view.snapped_to_beat(1.35)))
	open_cue("slow", "tempo 20\n" + WALTZ.get_slice("\n", 1) + "\n  s(\"kick\")\n")
	timeline.set_bars(128)
	timeline.preview()
	await rendered()
	check("too long is said in bars", timeline.status_label.text.contains("bars are too long"), timeline.status_label.text)
	var fixed := open_cue("late", CUE)
	timeline.set_bars(64)
	timeline.preview()
	fixed.editor.code.text = BAD
	timeline.preview()
	await frames(2)
	var limit := Time.get_ticks_msec() + 20000
	while timeline.is_rendering() and Time.get_ticks_msec() < limit:
		await process_frame
	check("an older render does not hide a newer error", timeline.status_label.text.contains("line 2")
			and timeline.model().is_empty(), timeline.status_label.text)
	panel.close(quiet)
	timeline.shutdown()
	panel.shutdown()
	box.queue_free()
	player.queue_free()
	await frames(5)
	check("no orphan node is left", Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) <= orphans,
			"%d -> %d" % [orphans, Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)])
