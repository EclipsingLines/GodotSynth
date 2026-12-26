extends SceneTree
# The map of a cue's states in the Cue dock: the model, the layout, clicks, what is lit while the
# dock's player or a game plays, and that a hidden map does nothing.
# Writes to user://test_cue_state_map and removes it again.
# Run: bash tests/verify.sh --no-build tests/test_cue_state_map.gd

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const GameScript = preload("res://addons/godot_synth/live/synth_live_music_view.gd")
const MapScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_panel.gd")
const ModelScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_model.gd")
const LayoutScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_layout.gd")
const ViewScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_view.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const DIR := "user://test_cue_state_map"

# The line numbers below are those of this text.
const CUE := """tempo 120
param danger 0..1 = 0
param health 0..1 = 1
state calm:
  s("kick ~ snare ~")
  layer more when danger > 0.5:
    s("hat*4")
state fight tempo 140 hold 4:
  key F:minor
  intro 1:
    s("snare*4")
  s("kick*4")
  outro 1:
    s("kick")
state boss:
  s("kick*8")
state rest:
  s("kick ~ ~ ~")
transition calm -> fight on bar fade 1
transition * -> fight on beat
transition * -> calm on 4 bars fade 2
transition fight -> boss on bar sync skip outro
when danger > 0.7 for 2: calm -> fight
when health < 0.2: * -> rest
after 8: boss -> fight | rest@3
"""

var failures: Array[String] = []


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
	test_every_way()
	test_outros()
	test_odd_cues()
	test_layout()
	test_large()
	await test_view()
	await test_panel()
	await test_countdown()
	cleanup()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func cleanup() -> void:
	for folder: String in [DIR + "/recovery", DIR]:
		for file: String in DirAccess.get_files_at(folder) if DirAccess.dir_exists_absolute(folder) else PackedStringArray():
			DirAccess.remove_absolute(folder.path_join(file))
		DirAccess.remove_absolute(folder)


func frames(count: int) -> void:
	for i: int in count:
		await process_frame


# The edge from one state to another, or the "any" entry of `to` where from is "*".
func edge(model: Dictionary, from: String, to: String) -> Dictionary:
	for found: Dictionary in model["any" if from == "*" else "edges"]:
		if model["nodes"][found["to"]]["name"] == to and (from == "*" or model["nodes"][found["from"]]["name"] == from):
			return found
	return {}


func shorts(found: Dictionary) -> Array:
	return found.get("reasons", []).map(func(r: Dictionary) -> String: return r["short"])


func test_model() -> void:
	var checked := CheckerScript.check_source(CUE, "map.cue", CatalogScript.load_default().validator_catalog())
	check("the test cue is valid", checked["ok"], str(checked["diagnostics"]))
	var model := ModelScript.of_source(CUE)
	var nodes: Array = model["nodes"]
	check("a node per state, the first one starts", nodes.map(func(n: Dictionary) -> String: return n["name"]) == ["calm", "fight", "boss", "rest"]
			and nodes[0]["initial"] and not nodes[1]["initial"], str(nodes))
	var fight: Dictionary = nodes[1]
	check("a node has its line, tempo, key, intro, outro and hold", fight["line"] == 8 and fight["tempo"] == 140.0
			and fight["key"] == "F:minor" and fight["intro"] == 1 and fight["outro"] == 1 and fight["hold"] == 4.0, str(fight))
	check("a node names its layers", Array(nodes[0]["layers"]) == ["more"], str(nodes[0]))
	var pairs: Array = model["edges"].map(func(e: Dictionary) -> String: return "%s>%s" % [nodes[e["from"]]["name"], nodes[e["to"]]["name"]])
	pairs.sort()
	check("one arrow per pair that is named", pairs == ["boss>fight", "boss>rest", "calm>fight", "fight>boss"], str(pairs))
	var up := edge(model, "calm", "fight")
	check("a rule's arrow says the condition", shorts(up) == ["danger > 0.7 for 2"] and up["line"] == 19, str(up))
	check("the sentence of an arrow", ModelScript.edge_text(model, up)
			== "calm to fight: when danger > 0.7 for 2 bars, on the next bar, fading over 1 bar, through the intro of 1 bar", ModelScript.edge_text(model, up))
	var sync := edge(model, "fight", "boss")
	check("a transition alone is the game's request", shorts(sync) == ["set_state"] and sync["reasons"][0]["line"] == 22, str(sync))
	check("sync and a skipped outro", sync["how"]["short"] == "on bar · no outro · sync", str(sync["how"]))
	check("after with weights", shorts(edge(model, "boss", "rest")) == ["after 8 · 75%"] and shorts(edge(model, "boss", "fight")) == ["after 8 · 25%"],
			str(model["edges"]))
	check("a wildcard transition takes a rule's switch", edge(model, "boss", "fight")["how"]["short"] == "on beat",
			str(edge(model, "boss", "fight")))
	var any_fight := edge(model, "*", "fight")
	var any_rest := edge(model, "*", "rest")
	check("wildcards are shown once, at the state they lead to", model["any"].size() == 3
			and shorts(any_fight) == ["set_state"] and shorts(any_rest) == ["health < 0.2"] and any_rest["line"] == 24, str(model["any"]))
	check("an own way is named as the exception", Array(any_fight["except"]) == ["calm"]
			and ModelScript.edge_text(model, any_fight).begins_with("Any state to fight (calm: see the arrow)"), ModelScript.edge_text(model, any_fight))
	check("the default switch is said once, with the outro", model["note"]
			== ModelScript.DEFAULT_NOTE + ModelScript.OUTRO_NOTE + ".", model["note"])
	var full := ModelScript.of_source("state a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\ntransition * -> a on bar\ntransition * -> b on bar\n")
	check("and not where every pair has a transition", full["note"] == "" and full["edges"].is_empty() and full["any"].size() == 2, str(full))
	var how := ModelScript.of_source("state a:\n  s(\"kick\")\n  outro 2:\n    s(\"kick\")\nstate b:\n  s(\"hat\")\n"
			+ "transition a -> b on 2 beats tempo 2 stutter 1 into 8 fill s(\"snare*8\")\ntransition b -> a on now stop 1\n")
	check("stutter, glide, fill and outro", edge(how, "a", "b")["how"]["text"]
			== "on the next line of 2 beats, after the outro of 2 bars, stuttering over the last 1 bar in 8 repeats, the tempo gliding over 2 bars, with a fill",
			str(edge(how, "a", "b")))
	check("stutter in the label", edge(how, "a", "b")["how"]["short"] == "on 2 beats · stutter 1 · glide 2 · fill", str(edge(how, "a", "b")["how"]))
	var single := ModelScript.of_source("state a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\ntransition a -> b on 1 bars\ntransition b -> a on 1 beats\n")
	check("one bar is the next bar", edge(single, "a", "b")["how"]["text"] == "on the next bar"
			and edge(single, "b", "a")["how"]["short"] == "on beat", str(single["edges"]))
	check("stop and now", edge(how, "b", "a")["how"]["short"] == "now · stop 1", str(edge(how, "b", "a")))


func test_every_way() -> void:
	var model := ModelScript.of_source("""param hp 0..1 = 1
state calm:
  s("kick ~ ~ ~")
state rest:
  s("kick")
transition calm -> rest on 4 bars fade 2
transition * -> rest on beat
when hp < 0.2: * -> rest
""")
	var own := edge(model, "calm", "rest")
	check("an exception's arrow says the rules for any state too", shorts(own) == ["set_state", "hp < 0.2"]
			and own["line"] == 6 and own["reasons"][1]["line"] == 8, str(own))
	check("and how they switch there", ModelScript.edge_text(model, own).contains(
			"calm to rest: when hp < 0.2, on the next line of 4 bars, fading over 2 bars"), ModelScript.edge_text(model, own))


func test_outros() -> void:
	var model := ModelScript.of_source("""state calm:
  s("kick ~ ~ ~")
  outro 2:
    s("kick")
state rest:
  s("kick")
state boss:
  s("kick")
state idle:
  s("kick")
transition * -> rest on beat
transition * -> boss on beat skip outro
""")
	var rest := edge(model, "*", "rest")
	var boss := edge(model, "*", "boss")
	check("a badge says that an outro comes first", rest["how"]["short"] == "on beat · outro first"
			and rest["how"]["text"] == "on the next beat, after the outro of the state it leaves, if it has one", str(rest["how"]))
	check("and that one is skipped", boss["how"]["short"] == "on beat · no outro"
			and boss["how"]["text"] == "on the next beat, skipping the outro", str(boss["how"]))
	check("so does the line about the other pairs", model["note"].ends_with(ModelScript.OUTRO_NOTE + "."), model["note"])


	var excepted := ModelScript.of_source("""state calm:
  s("kick")
  outro 2:
    s("kick")
state rest:
  s("kick")
state boss:
  s("kick")
transition calm -> rest on bar
transition * -> rest on beat
""")
	check("a badge leaves out the outro of a state with its own arrow", edge(excepted, "*", "rest")["how"]["short"] == "on beat",
			str(edge(excepted, "*", "rest")["how"]))


func test_odd_cues() -> void:
	var one := ModelScript.of_source("state only:\n  s(\"kick\")\n")
	check("a cue with one state", one["nodes"].size() == 1 and one["edges"].is_empty() and one["any"].is_empty() and one["note"] == "", str(one))
	var long := "a_very_long_state_name_that_goes_on_and_on_and_on_2"
	var named := ModelScript.of_source("state %s:\n  s(\"kick\")\nstate _x9:\n  s(\"hat\")\ntransition %s -> _x9 on bar\n" % [long, long])
	var layout := lay(named)
	check("a long name is cut in the box and whole on hover", named["nodes"].size() == 2
			and String(layout["nodes"][0]["rows"][0]).ends_with("…") and ModelScript.node_text(named["nodes"][0]).begins_with(long),
			str(layout["nodes"][0]["rows"]))
	var missing := "state a:\n  s(\"kick\")\ntransition a -> gone on bar\nwhen x > 1: gone -> a\n"
	var checked := CheckerScript.check_source(missing, "m.cue", CatalogScript.load_default().validator_catalog())
	check("the validator reports a missing state", checked["diagnostics"].any(func(d: Dictionary) -> bool: return d["code"] == "E_UNKNOWN_STATE"),
			str(checked["diagnostics"]))
	var broken := ModelScript.of_source(missing)
	check("the model leaves out what leads to it", broken["edges"].is_empty() and broken["errors"].size() == 2, str(broken))
	check("a syntax error gives no states", ModelScript.of_source("state :\n")["nodes"].is_empty()
			and not ModelScript.of_source("state :\n")["errors"].is_empty())


func lay(model: Dictionary) -> Dictionary:
	return LayoutScript.make(model, ThemeDB.fallback_font, 14, 1.0)


# `count` states with arrows both ways, a chord across, a badge and a long label.
func ring(count: int) -> String:
	var source := "param p 0..1 = 0\n"
	for i: int in count:
		source += "state s%d:\n  s(\"kick\")\n" % i
	for i: int in count - 1:
		source += "transition s%d -> s%d on bar fade 1\n" % [i, i + 1]
		source += "when p > 0.5 for 2: s%d -> s%d\n" % [i + 1, i]
	if count > 2:
		source += "transition s0 -> s%d on 4 bars fade 2 sync\ntransition * -> s0 on bar\n" % (count / 2 + 1 if count > 3 else 2)
	return source


func test_layout() -> void:
	var overlaps: Array[String] = []
	var outside: Array[String] = []
	var differs: Array[int] = []
	var covered := 0
	var labels := 0
	for count: int in range(1, 13):
		var model := ModelScript.of_source(ring(count))
		var layout := lay(model)
		if layout != lay(ModelScript.of_source(ring(count))):
			differs.append(count)
		var all := Rect2(Vector2.ZERO, layout["size"])
		var boxes: Array = layout["nodes"].map(func(n: Dictionary) -> Rect2: return n["area"])
		for i: int in boxes.size():
			if not all.encloses(boxes[i]):
				outside.append("%d: box %d" % [count, i])
			for k: int in range(i + 1, boxes.size()):
				if (boxes[i] as Rect2).intersects(boxes[k]):
					overlaps.append("%d: %d and %d" % [count, i, k])
		for found: Dictionary in layout["edges"]:
			labels += 1
			if not all.encloses(found["label"]):
				outside.append("%d: a label" % count)
			if boxes.any(func(box: Rect2) -> bool: return box.intersects(found["label"])):
				covered += 1
	check("no two boxes overlap, 1 to 12 states", overlaps.is_empty(), str(overlaps))
	check("everything is inside the map", outside.is_empty(), str(outside))
	check("labels keep off the boxes", covered * 20 <= labels, "%d of %d" % [covered, labels])
	check("the same cue gives the same picture", differs.is_empty(), str(differs))
	var two := lay(ModelScript.of_source(ring(2)))
	var first: PackedVector2Array = two["edges"][0]["points"]
	var back: PackedVector2Array = two["edges"][1]["points"]
	check("an arrow and the one back stay apart", absf(first[first.size() / 2].y - back[back.size() / 2].y) > 10.0
			and not (two["edges"][0]["label"] as Rect2).intersects(two["edges"][1]["label"]), str(two["edges"]))
	check("an empty cue has an empty map", lay(ModelScript.of_source(""))["nodes"].is_empty())


func test_large() -> void:
	var source := "param p 0..1 = 0\n"
	for i: int in 12:
		source += "state s%d:\n  s(\"kick\")\n" % i
	for i: int in 12:
		source += "transition s%d -> s%d on bar fade 1\ntransition s%d -> s%d on beat\n" % [i, (i + 1) % 12, i, (i + 4) % 12]
	var model := ModelScript.of_source(source)
	var sizes := LayoutScript.measure(model, ThemeDB.fallback_font, 14, 1.0)
	var started := Time.get_ticks_msec()
	LayoutScript.place(model, sizes, 1.0)
	var took := Time.get_ticks_msec() - started
	# Generous, for a loaded machine: it was 300 ms before arrows were two points.
	check("12 states and 24 arrows are laid out quickly", took < 200, "%d ms" % took)

	var most := ""
	for i: int in ModelScript.MAX_STATES:
		most += "state s%d:\n  s(\"kick\")\n" % i
	for i: int in ModelScript.MAX_STATES:
		most += "transition s%d -> s%d\ntransition s%d -> s%d\n" % [i, (i + 1) % 100, i, (i + 7) % 100]
	model = ModelScript.of_source(most)
	started = Time.get_ticks_msec()
	var layout := lay(model)
	took = Time.get_ticks_msec() - started
	var boxes: Array = layout["nodes"].map(func(n: Dictionary) -> Rect2: return n["area"])
	var overlapping := 0
	for i: int in boxes.size():
		for k: int in range(i + 1, boxes.size()):
			overlapping += int((boxes[i] as Rect2).intersects(boxes[k]))
	check("the largest map that is drawn has no boxes on each other", boxes.size() == 100 and model["edges"].size() == 200
			and overlapping == 0, "%d %d %d" % [boxes.size(), model["edges"].size(), overlapping])
	check("and is laid out in bounded time", took < 4000, "%d ms" % took)
	var over := ModelScript.of_source(most + "state one_more:\n  s(\"kick\")\n")
	check("more is not drawn, and the map says so", over["nodes"].is_empty() and over["errors"].is_empty()
			and over["note"].begins_with("This cue is too large"), str(over["note"]))


func press(view: ViewScript, point: Vector2, double: bool = false) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = true
	event.double_click = double
	event.position = point
	view._gui_input(event)


func test_view() -> void:
	var view := ViewScript.new()
	root.add_child(view)
	view.show_model(ModelScript.of_source(CUE))
	view.size = view.custom_minimum_size + Vector2(40.0, 20.0)
	await frames(2)
	var lines: Array[int] = []
	var states: Array[String] = []
	view.line_requested.connect(func(line: int) -> void: lines.append(line))
	view.state_requested.connect(func(state: String) -> void: states.append(state))
	var origin := ((view.size - (view.layout["size"] as Vector2) * view.zoom) / 2.0).max(Vector2.ZERO).floor()
	var at := func(rect: Rect2, row: int = -1) -> Vector2:
		var point := rect.get_center()
		if row >= 0:
			point.y = rect.position.y + view.layout["line_height"] * (row + 0.5)
		return origin + point * view.zoom
	press(view, at.call(view.layout["nodes"][1]["rect"]))
	check("a click on a state goes to its line", lines == [8], str(lines))
	lines.clear()
	var model := view.model
	var up := (model["edges"] as Array).find(edge(model, "calm", "fight"))
	press(view, at.call(view.layout["edges"][up]["label"], 0))
	press(view, at.call(view.layout["edges"][up]["label"], 1))
	check("a click on a row of a label goes to that line", lines == [23, 19], str(lines))
	lines.clear()
	var badge := (model["any"] as Array).find(edge(model, "*", "rest"))
	press(view, at.call(view.layout["any"][badge]["rect"], 0))
	check("a click on a badge goes to its rule", lines == [24], str(lines))
	var points: PackedVector2Array = view.layout["edges"][up]["points"]
	var on_line := view.at(origin + points[points.size() - 2].lerp(points[points.size() - 1], 0.85) * view.zoom)
	check("the arrow itself can be clicked", on_line.get("kind") == "edge" and on_line.get("index") == up, str(on_line))
	check("hover says the sentence", view._get_tooltip(at.call(view.layout["edges"][up]["label"])).begins_with("calm to fight: when danger"),
			view._get_tooltip(at.call(view.layout["edges"][up]["label"])))
	check("nothing under the pointer", view.at(Vector2(1, 1)).is_empty() and view._get_tooltip(Vector2(1, 1)) == "")
	press(view, at.call(view.layout["nodes"][3]["rect"]), true)
	check("a double click on a state asks for it", states == ["rest"], str(states))
	view.room = (view.layout["size"] as Vector2) * 0.85
	check("zoomed out to fit", is_equal_approx(view.zoom, 0.85), str(view.zoom))
	states.clear()
	view.size = view.custom_minimum_size
	origin = Vector2.ZERO
	press(view, at.call(view.layout["nodes"][3]["rect"]), true)
	check("clicks hit what is seen when zoomed out", states == ["rest"], str(states))
	view.room = Vector2(100, 100)
	check("but not so far that it cannot be read", view.zoom == ViewScript.MIN_FIT
			and view.custom_minimum_size.x > 100.0, str(view.zoom))
	view.queue_free()
	await frames(1)


func checked(entry: PanelScript.Entry) -> void:
	var end := Time.get_ticks_msec() + 20000
	while entry.editor.is_checking() and Time.get_ticks_msec() < end:
		await process_frame
		OS.delay_msec(2)
	await frames(2)
	while map_busy() and Time.get_ticks_msec() < end:
		await process_frame
		OS.delay_msec(2)
	await frames(2)


var shown_map: MapScript


func map_busy() -> bool:
	return shown_map != null and shown_map.is_busy()


class Link:
	extends RefCounted
	signal music_received(id: int, message: String, data: Array)
	var sent: Array = []

	func active_sessions() -> Array:
		return [0]

	func is_breaked(_id: int) -> bool:
		return false

	func send_to(_id: int, message: String, data: Array) -> void:
		sent.append([message, data[0]])


func test_panel() -> void:
	var path := DIR.path_join("map.cue")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(CUE)
	file.close()
	var box := VBoxContainer.new()
	box.size = Vector2(1400, 600)
	root.add_child(box)
	var player := PlayerScript.new()
	root.add_child(player)
	var panel := PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	var audition := AuditionScript.new(panel, player)
	var game := GameScript.new()
	var link := Link.new()
	var map := MapScript.new(panel, audition, game)
	shown_map = map
	var map_button := panel.set_beside("Map", map)
	var game_button := panel.set_alternate("Game", game)
	game.set_link(link)
	box.add_child(panel)
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.open_file(path)
	var entry := panel.current_entry()
	await checked(entry)
	check("a hidden map does no work", map.builds == 0 and not map.is_processing() and not game.watched and link.sent.is_empty(),
			"%d %s %d" % [map.builds, map.is_processing(), link.sent.size()])
	entry.editor.replace_text(CUE + "// a comment\n")
	await checked(entry)
	check("nor when the text changes", map.builds == 0, str(map.builds))

	map_button.button_pressed = true
	await checked(entry)
	check("shown, it draws the open cue beside the text", map.builds == 1 and map.view.model["nodes"].size() == 4
			and entry.editor.is_visible_in_tree() and map.is_visible_in_tree(), str(map.builds))
	map.view.line_requested.emit(8)
	check("a click puts the caret on the line", entry.editor.code.get_caret_line() == 7, str(entry.editor.code.get_caret_line()))

	var laid := map.layouts
	var built_before := map.builds
	entry.editor.replace_text("\n\n" + CUE)
	await checked(entry)
	check("lines that move are not laid out again", map.builds == built_before + 1 and map.layouts == laid, "%d %d" % [map.builds, map.layouts])
	var box_of_fight: Rect2 = map.view.layout["nodes"][1]["rect"]
	check("but clicks take the new lines", map.view.at((box_of_fight.get_center() * map.view.zoom)
			+ map.view._origin()).get("line") == 10, str(map.view.model["nodes"][1]))

	laid = map.layouts
	entry.editor.replace_text(CUE.replace("tempo 140", "tempo 150"))
	await checked(entry)
	check("what a box shows is laid out again", map.layouts == laid + 1
			and Array(map.view.layout["nodes"][1]["rows"]).has("150 BPM · F:minor"), str(map.view.layout["nodes"][1]["rows"]))

	entry.editor.replace_text(CUE + "state extra:\n  s(\"hat\")\n")
	await checked(entry)
	check("it follows the text", map.view.model["nodes"].size() == 5 and map.view.modulate.a == 1.0, str(map.builds))
	entry.editor.replace_text(CUE + "state :\n")
	await checked(entry)
	check("a broken text keeps the last map, dimmed", map.view.model["nodes"].size() == 5 and map.view.modulate.a < 1.0
			and map.status_label.text == MapScript.BROKEN, map.status_label.text)
	entry.editor.replace_text(CUE)
	await checked(entry)
	check("and takes the next good one", map.view.model["nodes"].size() == 4 and map.view.modulate.a == 1.0 and map.status_label.text == "")

	var laid_before := map.layouts
	map.view.notification(Control.NOTIFICATION_THEME_CHANGED)
	await checked(entry)
	check("another theme or scale lays it out again", map.layouts == laid_before + 1, "%d %d" % [map.layouts, laid_before])

	# The dock's player.
	audition.play()
	await frames(10)
	check("the state that plays is lit", player.is_active() and map.view.lit == "calm" and map.view.waiting == "",
			"'%s' '%s'" % [map.view.lit, map.view.waiting])
	var other_path := DIR.path_join("other.cue")
	file = FileAccess.open(other_path, FileAccess.WRITE)
	file.store_string("state calm:\n  s(\"kick\")\nstate other:\n  s(\"hat\")\n")
	file.close()
	panel.open_file(other_path)
	check("another tab does not keep the old map", map.view.model.is_empty(), str(map.view.model.get("nodes", [])))
	var other := panel.current_entry()
	await checked(other)
	check("the dock's playback lights only its own tab", player.is_active() and map.view.model["nodes"].size() == 2
			and map.view.lit == "", "'%s'" % map.view.lit)
	panel.tabs.current_tab = 0
	await checked(entry)
	other.editor.replace_text(other.editor.get_text() + "state :\n")
	panel.tabs.current_tab = 1
	await checked(other)
	panel.tabs.current_tab = 0
	await checked(entry)
	map.view.notification(Control.NOTIFICATION_THEME_CHANGED)
	await checked(entry)
	panel.tabs.current_tab = 1
	check("a broken tab shows its own map after a theme change, at once", map.view.model.get("nodes", []).size() == 2, str(map.view.model.get("nodes", [])))
	await checked(other)
	check("dimmed, with its message", map.view.model.get("nodes", []).size() == 2 and map.view.modulate.a < 1.0
			and map.status_label.text == MapScript.BROKEN, "'%s'" % map.status_label.text)
	panel.close(other)
	await checked(entry)
	check("back on the tab that plays", map.view.lit == "calm" and map.view.model["nodes"].size() == 4, map.view.lit)

	map.view.state_requested.emit("boss")
	await frames(2)
	check("a double click asks the player for the state", player.get_pending_state() == "boss", player.get_pending_state())
	check("the switch that waits is marked and counted", map.view.lit == "calm" and map.view.waiting == "boss" and map.view.bars >= 0.0,
			"'%s' '%s' %f" % [map.view.lit, map.view.waiting, map.view.bars])
	var end := Time.get_ticks_msec() + 10000
	while map.view.lit != "boss" and Time.get_ticks_msec() < end:
		await process_frame
		OS.delay_msec(5)
	check("then the new state is lit", map.view.lit == "boss" and map.view.waiting == "", "'%s' '%s'" % [map.view.lit, map.view.waiting])
	check("as the player says", player.player._heard_state()["state"] == "boss")
	audition.stop()
	await frames(2)
	check("nothing is lit when it stops", map.view.lit == "")

	# A running game.
	check("a shown map watches the game", game.watched and not game.is_visible_in_tree() and not link.sent.is_empty(), str(link.sent.size()))
	var static_data := {"cue": path, "states": PackedStringArray(["calm", "fight"]), "stingers": PackedStringArray(),
			"params": [], "beats": 4}
	var live := {"playing": true, "paused": false, "position": 1.0, "tempo": 120.0, "state": "fight", "section": "body",
			"pending": "calm", "due": 2.0, "entry": 4.0, "key": "", "values": []}
	game.target.take(1, static_data, live)
	await frames(2)
	check("the game's state is lit", map.view.lit == "fight" and map.view.waiting == "calm", "'%s' '%s'" % [map.view.lit, map.view.waiting])
	check("counting to where the new state is heard", map.view.bars > 2.0, str(map.view.bars))
	link.sent.clear()
	game._shown = [0, "/root/Music"]
	map.view.state_requested.emit("calm")
	check("a double click asks the game", link.sent.any(func(m: Array) -> bool: return m[0] == "music_do" and m[1]["name"] == "calm"), str(link.sent))
	static_data["cue"] = "res://another.cue"
	game.target.take(2, static_data, live)
	await frames(2)
	check("another cue in the game lights nothing", map.view.lit == "" and map.view.waiting == "", map.view.lit)

	game_button.button_pressed = true
	await frames(2)
	check("another view takes its place", not map.is_visible_in_tree() and not map.is_processing() and not game.watched
			and not map_button.button_pressed)
	var hidden_path := DIR.path_join("hidden.cue")
	file = FileAccess.open(hidden_path, FileAccess.WRITE)
	file.store_string("state alone:\n  s(\"kick\")\n")
	file.close()
	panel.open_file(hidden_path)
	check("a tab changed while hidden leaves no other tab's map", map.view.model.is_empty(), str(map.view.model.get("nodes", [])))
	panel.close(panel.current_entry())
	var built := map.builds
	map_button.button_pressed = true
	await frames(2)
	check("and back, without building again", map.is_visible_in_tree() and map.builds == built and not game_button.button_pressed
			and map.view.model["nodes"].size() == 4, "%d %d" % [map.builds, built])
	panel.visible = false
	await frames(2)
	check("a hidden dock costs nothing", not map.is_processing() and not game.watched)
	panel.visible = true
	await frames(2)

	panel.close(entry)
	await frames(2)
	check("no tab, no map", map.view.model.is_empty())
	game.set_link(null)
	map.shutdown()
	panel.shutdown()
	box.queue_free()
	player.queue_free()
	await frames(3)


# A 2-bar outro stands between asking and hearing.
func test_countdown() -> void:
	var player := PlayerScript.new()
	root.add_child(player)
	player.play("""tempo 240
state calm:
  s("kick*4")
  outro 2:
    s("snare*4")
state rest:
  s("hat*4")
transition calm -> rest on beat
""")
	await frames(5)
	player.set_state("rest")
	var seen: Array[float] = []
	var end := Time.get_ticks_msec() + 15000
	var in_outro := 0.0
	var heard: Dictionary = player.get_heard()
	while heard["state"] != "rest" and Time.get_ticks_msec() < end:
		seen.append(heard["bars"])
		if player.player._heard_state()["section"] == "outro":
			in_outro = maxf(in_outro, heard["bars"])
			if heard["pending"] != "rest":
				seen.append(-100.0)
		await process_frame
		OS.delay_msec(5)
		heard = player.get_heard()
	var falls := true
	for i: int in range(1, seen.size()):
		falls = falls and seen[i] <= seen[i - 1] + 0.01 and seen[i] >= 0.0
	check("the countdown includes the outro", heard["state"] == "rest" and seen.size() > 20 and seen[0] > 2.0 and in_outro > 1.0,
			"%s %f %f" % [heard, seen[0] if not seen.is_empty() else -1.0, in_outro])
	check("and runs down to the new state", falls, str(seen.slice(-10)))
	var game: Dictionary = preload("res://addons/godot_synth/live/synth_live_music.gd")._live(player.player, {"params": []})
	check("the game link says where a state is heard", game.has("entry") and game["entry"] == -1.0, str(game))
	player.set_state("calm")
	game = preload("res://addons/godot_synth/live/synth_live_music.gd")._live(player.player, {"params": []})
	check("as the dock's player does", game["entry"] >= 0.0 and is_equal_approx(game["entry"], player.player._heard_state()["entry"]), str(game))
	player.stop()
	player.queue_free()
	await frames(3)
