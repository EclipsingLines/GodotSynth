extends SceneTree
# Playback in the Cue dock: the player, the controls made from a cue, and what stops them.
# Writes to user://test_cue_audition and res://_tmp_cue_audition/ and removes them again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_audition.gd

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const ControlsScript = preload("res://addons/godot_synth/cue/controls/cue_controls.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const DIR := "user://test_cue_audition"
const RES_DIR := "res://_tmp_cue_audition"
const PATCH := RES_DIR + "/patch.tres"
const CHAIN := RES_DIR + "/chain.tres"
const CATALOG := RES_DIR + "/catalog.json"

const CUE := """tempo 300
param danger 0..1 = 0.25
param speed 2..8 = 4

state calm:
  s("kick ~ snare ~")

state tense:
  s("hat*8")

state combat:
  s("kick*4")

transition * -> tense on bar
transition * -> combat on 512 bars

stinger hit: s("snare kick")
stinger coin: s("hat*4")
"""
const EDITED := """tempo 300
param danger 0..1 = 0.25

state calm:
  s("kick*2")

state tense:
  s("hat*4")

state combat:
  s("kick*4")

state added:
  s("snare")

transition * -> tense on bar
transition * -> combat on 512 bars
"""
const BAD := "state a:\n  s(\"gong\")\n"
const PATCHED := "state a:\n  note(\"60\").s(\"mine\")\n"

var failures: Array[String] = []
var window_box: VBoxContainer
var player: PlayerScript
var panel: PanelScript
var audition: AuditionScript
var controls: ControlsScript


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
	# A first round, so that what is loaded once does not count as a leak.
	await setup()
	open_cue("warmup", CUE)
	audition.play()
	await frames(5)
	await teardown()
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	var nodes := Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	var objects := Performance.get_monitor(Performance.OBJECT_COUNT)

	await setup()
	await test_idle_and_unsaved_text()
	await test_errors()
	await test_states_and_stingers()
	await test_params_and_update()
	await test_tabs_and_closing()
	await test_hidden_and_moved()
	await test_keys()
	await test_volume()
	await test_many()
	await test_long_names()
	await test_heavy()
	await test_quick()
	await test_instruments()
	await test_freed_while_playing()
	await teardown()

	await frames(10)
	check("no orphan node is left", Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) == orphans,
			"%d -> %d" % [orphans, Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)])
	check("no node is left", Performance.get_monitor(Performance.OBJECT_NODE_COUNT) == nodes,
			"%d -> %d" % [nodes, Performance.get_monitor(Performance.OBJECT_NODE_COUNT)])
	var grown := Performance.get_monitor(Performance.OBJECT_COUNT) - objects
	check("no objects pile up", grown < 100, "%d more" % grown)
	cleanup()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func setup() -> void:
	window_box = VBoxContainer.new()
	window_box.size = Vector2(1000, 500)
	root.add_child(window_box)
	player = PlayerScript.new()
	root.add_child(player)
	panel = PanelScript.new()
	panel.recovery_dir = DIR + "/recovery"
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	audition = AuditionScript.new(panel, player)
	controls = audition.controls
	window_box.add_child(panel)
	await frames(2)


func teardown() -> void:
	panel.shutdown()
	window_box.queue_free()
	player.queue_free()
	await frames(5)


func frames(count: int) -> void:
	for i: int in count:
		await process_frame
		OS.delay_msec(2)


# Waits in real time: the audio clock of the Dummy driver runs on its own. It always runs some
# frames, so that a stall that uses up the time still lets the nodes catch up.
func until(condition: Callable, seconds: float = 8.0) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	var count := 0
	while Time.get_ticks_msec() < end or count < 10:
		count += 1
		if condition.call():
			return true
		await process_frame
		OS.delay_msec(2)
	return condition.call()


func checked() -> void:
	var entry := panel.current_entry()
	await until(func() -> bool: return not entry.editor.is_checking())


func open_cue(name: String, text: String) -> PanelScript.Entry:
	var path := DIR.path_join(name + ".cue")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
	panel.open_file(path)
	return panel.current_entry()


func type(text: String) -> void:
	panel.current_entry().editor.replace_text(text)
	await checked()


# How far a cue at 300 bpm can be, `msec` being the time just before it was started. The margin is
# for the clock of the driver.
func most_cycles(msec: int) -> float:
	return (Time.get_ticks_msec() - msec) * 300.0 / 240000.0 + 0.5


func close_all() -> void:
	for entry: PanelScript.Entry in panel.entries.duplicate():
		panel.close(entry)


func logged(kind: String, name: String) -> bool:
	for e: Dictionary in player.player.conductor.get_log():
		if e["type"] == kind and e.get("name", e.get("to", "")) == name:
			return true
	return false


func test_idle_and_unsaved_text() -> void:
	check("nothing exists while nothing plays",
			player.get_child_count() == 0 and not player.is_processing() and not controls.is_processing())
	check("without a file, Play cannot be pressed", controls.play_button.disabled)
	var entry := open_cue("unsaved", "state on_disk:\n  s(\"kick\")\n")
	check("with a file it can", not controls.play_button.disabled)
	await type(CUE)
	var started := Time.get_ticks_msec()
	controls.play_button.pressed.emit()
	var bar := int(controls.position_label.text.get_slice(" ", 1))
	check("the position starts at bar 1", bar >= 1 and bar <= 1 + int(most_cycles(started)),
			controls.position_label.text)
	await frames(5)
	check("the text of the editor plays, not the file",
			player.is_active() and player.get_state_names() == PackedStringArray(["calm", "tense", "combat"]),
			str(player.get_state_names()))
	check("the file is not written", FileAccess.get_file_as_string(entry.doc.path).begins_with("state on_disk"))
	check("a button per state and stinger", controls.state_buttons.keys() == ["calm", "tense", "combat"]
			and controls.stinger_buttons.keys() == ["hit", "coin"], str([controls.state_buttons.keys(), controls.stinger_buttons.keys()]))
	check("a slider per param, with its range and value",
			controls.param_sliders.keys() == ["danger", "speed"]
			and controls.param_sliders["speed"].min_value == 2.0 and controls.param_sliders["speed"].max_value == 8.0
			and absf(controls.param_sliders["speed"].value - 4.0) < 0.01
			and absf(controls.param_sliders["danger"].value - 0.25) < 0.01)
	check("the message names what plays", controls.message_label.text.begins_with("Playing unsaved.cue."),
			controls.message_label.text)
	check("the dummy driver is named", controls.message_label.text.contains("No audio device"))
	check("tempo and position are shown", controls.tempo_label.text == "300 bpm, 4/bar"
			and controls.position_label.text.begins_with("Bar ") and controls.position_label.text.contains(", beat "),
			controls.tempo_label.text + " " + controls.position_label.text)
	var moved := await until(func() -> bool: return not controls.position_label.text.begins_with("Bar 1,"))
	check("the position follows the audio clock", moved, controls.position_label.text)
	var tooltips_missing: Array[String] = []
	for control: Node in controls.find_children("*", "", true, false):
		if (control is BaseButton or control is Range) and not control is ScrollBar:
			var c := control as Control
			if c.tooltip_text == "" or c.focus_mode != Control.FOCUS_ALL:
				tooltips_missing.append(str(c))
	check("every control has a tooltip and takes the keyboard", tooltips_missing.is_empty(), str(tooltips_missing))
	controls.stop_button.pressed.emit()
	await frames(3)
	check("Stop ends it and leaves nothing", not player.is_active() and player.get_child_count() == 0
			and not controls.is_processing() and controls.stop_button.disabled and controls.state_buttons.is_empty()
			and controls.message_label.text == "", controls.message_label.text)
	close_all()


func test_errors() -> void:
	open_cue("bad", BAD)
	await checked()
	audition.play()
	await frames(3)
	check("with errors nothing plays", not player.is_active() and player.get_child_count() == 0)
	check("and it says why", controls.message_label.visible and controls.message_label.text.begins_with("Not played: 1 error. line 2: "),
			controls.message_label.text)
	await type("state a:\n  s(\"kick\"\n")
	audition.play()
	check("a syntax error too", not player.is_active() and controls.message_label.text.begins_with("Not played"),
			controls.message_label.text)
	await type("")
	audition.play()
	check("and an empty text", not player.is_active() and player.get_child_count() == 0, controls.message_label.text)
	await type(BAD)
	audition.play()
	await type(BAD.replace("gong", "gang"))
	check("the message stays while the text has errors", controls.message_label.text.begins_with("Not played"),
			controls.message_label.text)
	await type(CUE)
	check("and goes once the text is corrected", controls.message_label.text == "" and not player.is_active(),
			controls.message_label.text)
	await type(BAD)
	audition.play()
	open_cue("fine", CUE)
	await frames(2)
	check("another tab does not show that error", controls.message_label.text == "", controls.message_label.text)
	close_all()


func test_states_and_stingers() -> void:
	open_cue("states", CUE)
	audition.play()
	await frames(3)
	var buttons := controls.state_buttons
	check("the current state is marked", buttons["calm"].button_pressed and not buttons["tense"].button_pressed)
	(buttons["combat"] as Button).button_pressed = true
	buttons["combat"].pressed.emit()
	await frames(2)
	check("a pending state is shown as waiting", buttons["combat"].text == "combat (waiting)"
			and not buttons["combat"].button_pressed and buttons["calm"].button_pressed, buttons["combat"].text)
	buttons["calm"].pressed.emit()
	await frames(2)
	check("the current state's button cancels it", player.get_pending_state() == "" and buttons["combat"].text == "combat")
	buttons["tense"].pressed.emit()
	var switched := await until(func() -> bool: return player.get_state() == "tense" and buttons["tense"].button_pressed)
	check("the mark moves when the cue switches", switched and not buttons["calm"].button_pressed
			and buttons["tense"].text == "tense", buttons["tense"].text)
	controls.stinger_buttons["hit"].pressed.emit()
	check("a stinger button plays its stinger", logged("stinger", "hit") and not logged("stinger", "coin"))
	audition.stop()
	close_all()


func test_params_and_update() -> void:
	open_cue("update", CUE)
	audition.play()
	await frames(3)
	check("Update is hidden for an unchanged text", not controls.update_button.visible)
	check("it plays with 0.3 s of lookahead", is_equal_approx(player.player.lookahead, 0.3), str(player.player.lookahead))
	controls.param_sliders["danger"].value = 0.75
	controls.param_sliders["speed"].value = 8.0
	check("a slider sets its param", absf(player.get_param("danger") - 0.75) < 0.01 and is_equal_approx(player.get_param("speed"), 8.0))
	var button: Button = controls.state_buttons["tense"]
	var slider: HSlider = controls.param_sliders["speed"]
	button.grab_focus()
	await type(CUE.replace("hat*8", "hat*4"))
	audition.update()
	await frames(3)
	check("an update with the same names and ranges keeps the controls and the focus",
			controls.state_buttons["tense"] == button and controls.param_sliders["speed"] == slider
			and root.gui_get_focus_owner() == button, str(root.gui_get_focus_owner()))
	player.set_state("tense")
	await until(func() -> bool: return player.get_state() == "tense")
	player.set_state("combat")
	controls.state_buttons["calm"].grab_focus()
	var old := player.player

	panel.current_entry().editor.replace_text(BAD)
	check("Update waits for the check", controls.update_button.visible and controls.update_button.disabled)
	await checked()
	check("errors keep Update off and say so", controls.update_button.disabled
			and controls.message_label.text.contains("has errors"), controls.message_label.text)
	audition.update()
	check("a failed update leaves the old version playing", player.player == old and player.is_active()
			and player.get_child_count() == 1 and controls.message_label.text.begins_with("Not updated"),
			controls.message_label.text)

	await type(EDITED)
	check("a good changed text offers Update", controls.update_button.visible and not controls.update_button.disabled
			and controls.message_label.text.contains("text changed"), controls.message_label.text)
	controls.update_button.pressed.emit()
	await frames(3)
	check("Update plays the new version", player.player != old and player.get_state_names().has("added")
			and controls.state_buttons.has("added") and player.get_child_count() == 1, str(player.get_state_names()))
	check("from the same state, with the pending switch",
			player.get_state() == "tense" and player.get_pending_state() == "combat",
			"%s %s" % [player.get_state(), player.get_pending_state()])
	check("with the param values, without the removed param",
			absf(player.get_param("danger") - 0.75) < 0.01 and player.get_param_names() == PackedStringArray(["danger"])
			and absf(controls.param_sliders["danger"].value - 0.75) < 0.01, str(player.get_param_names()))
	check("Update is hidden again", not controls.update_button.visible)
	check("the focus stays on a state button through an update",
			root.gui_get_focus_owner() == controls.state_buttons["calm"] or root.gui_get_focus_owner() == controls.play_button,
			str(root.gui_get_focus_owner()))
	# Alt+Enter right after typing, before the text was checked.
	panel.current_entry().editor.replace_text(EDITED.replace("state added", "state quick"))
	panel.current_entry().editor.code.grab_focus()
	press(AuditionScript.PLAY_KEY)
	check("Alt+Enter right after an edit updates", player.get_state_names().has("quick"), str(player.get_state_names()))
	panel.current_entry().editor.replace_text(EDITED)
	audition.update()
	await checked()
	controls.update_button.visible = true
	controls.update_button.grab_focus()
	controls.set_update(false)
	check("a hidden Update button hands the focus on", root.gui_get_focus_owner() == controls.play_button,
			str(root.gui_get_focus_owner()))

	panel.current_entry().editor.replace_text(BAD)
	await checked()
	audition.update()
	audition.stop()
	check("after Stop nothing says that the old version plays on", controls.message_label.text == "",
			controls.message_label.text)
	audition.play()
	await type(CUE)
	audition.play()

	# A state that is gone: the first one plays.
	await type("tempo 300\nstate other:\n  s(\"kick\")\n")
	audition.update()
	await frames(3)
	check("a removed state falls back to the first", player.get_state() == "other" and player.get_pending_state() == "")
	await until(func() -> bool: return player.get_position_cycles() > 2.0)
	var started := Time.get_ticks_msec()
	audition.play()
	await frames(3)
	check("Play starts from the beginning", player.get_position_cycles() < most_cycles(started),
			str(player.get_position_cycles()))
	audition.stop()
	close_all()


func test_tabs_and_closing() -> void:
	var first := open_cue("first", CUE)
	audition.play()
	await frames(3)
	var second := open_cue("second", EDITED)
	await frames(3)
	check("another tab leaves it playing", player.is_active() and controls.message_label.text.begins_with("Playing first.cue"),
			controls.message_label.text)
	panel.close(second)
	check("closing another tab too", player.is_active())
	panel.close(first)
	check("closing the playing tab stops it", not player.is_active() and player.get_child_count() == 0
			and controls.message_label.text == "", controls.message_label.text)
	first = open_cue("first", CUE)
	audition.play()
	second = open_cue("second", EDITED)
	await checked()
	audition.play()
	await frames(3)
	check("Play takes over for another tab", player.get_state_names().has("added") and player.get_child_count() == 1
			and controls.message_label.text.begins_with("Playing second.cue"))
	panel.request_close(panel.entries.find(second))
	check("an unchanged tab closes at once and stops", not player.is_active())
	audition.play()
	panel.shutdown()
	check("shutdown() of the panel stops it", not player.is_active())
	close_all()


func test_hidden_and_moved() -> void:
	open_cue("hidden", CUE)
	audition.play()
	await frames(3)
	var elsewhere := VBoxContainer.new()
	root.add_child(elsewhere)
	panel.reparent(elsewhere)
	await frames(3)
	check("moving the dock keeps it playing", player.is_active())
	panel.reparent(window_box)
	panel.hide()
	await frames(3)
	check("hiding the dock stops it", not player.is_active())
	panel.show()
	audition.play()
	window_box.hide()
	await frames(3)
	check("so does hiding what holds it", not player.is_active())
	window_box.show()
	audition.play()
	window_box.remove_child(panel)
	await frames(3)
	check("and taking it out of the tree", not player.is_active())
	window_box.add_child(panel)
	elsewhere.queue_free()
	close_all()


func press(key: int, echo: bool = false, unicode: int = 0) -> void:
	var event := InputEventKey.new()
	event.keycode = key & KEY_CODE_MASK
	event.alt_pressed = key & KEY_MASK_ALT != 0
	event.shift_pressed = key & KEY_MASK_SHIFT != 0
	event.unicode = unicode
	event.echo = echo
	event.pressed = true
	root.push_input(event)


func release(key: int) -> void:
	var event := InputEventKey.new()
	event.keycode = key & KEY_CODE_MASK
	root.push_input(event)


func test_keys() -> void:
	var entry := open_cue("keys", CUE)
	await checked()
	var outside := Button.new()
	root.add_child(outside)
	outside.grab_focus()
	press(AuditionScript.PLAY_KEY)
	check("the keys do nothing outside the dock", not player.is_active())
	entry.editor.code.grab_focus()
	press(AuditionScript.PLAY_KEY)
	check("Alt+Enter plays", player.is_active())
	check("without typing into the text", entry.editor.get_text() == CUE)
	var old := player.player
	press(AuditionScript.PLAY_KEY)
	check("again, unchanged, starts over", player.is_active() and player.player != old)
	await frames(3)
	player.set_state("combat")
	await type(EDITED)
	press(AuditionScript.PLAY_KEY)
	check("after an edit it updates", player.get_state_names().has("added") and player.get_pending_state() == "combat",
			player.get_pending_state())
	press(AuditionScript.STOP_KEY)
	check("Alt+Period stops", not player.is_active() and entry.editor.get_text() == EDITED)
	release(AuditionScript.STOP_KEY)
	await test_held_keys(entry)
	outside.queue_free()
	close_all()


func test_held_keys(entry: PanelScript.Entry) -> void:
	var period := ".".unicode_at(0)
	var code := entry.editor.code
	var text := entry.editor.get_text()
	var other := LineEdit.new()
	root.add_child(other)

	code.grab_focus()
	audition.play()
	press(AuditionScript.STOP_KEY, false, period)
	for i: int in 3:
		press(AuditionScript.STOP_KEY, true, period)
	check("a held Alt+Period types nothing", not player.is_active() and entry.editor.get_text() == text,
			entry.editor.get_text().left(40))
	press(KEY_PERIOD, true, period)
	check("nor when Alt is let go first", entry.editor.get_text() == text, entry.editor.get_text().left(40))
	other.grab_focus()
	press(AuditionScript.STOP_KEY, true, period)
	check("nor elsewhere when the focus moves away", other.text == "", other.text)
	release(AuditionScript.STOP_KEY)

	code.grab_focus()
	press(AuditionScript.PLAY_KEY)
	var first := player.player
	for i: int in 3:
		press(AuditionScript.PLAY_KEY, true)
	check("a held Alt+Enter does not start again and again", player.is_active() and player.player == first
			and entry.editor.get_text() == text)
	release(AuditionScript.PLAY_KEY)
	audition.stop()

	# Held since before the focus came to the dock.
	other.grab_focus()
	press(AuditionScript.STOP_KEY, false, period)
	other.clear()
	press(AuditionScript.STOP_KEY, true, period)
	check("repeats outside the dock are left alone", other.text == ".", other.text)
	code.grab_focus()
	press(AuditionScript.STOP_KEY, true, period)
	press(AuditionScript.PLAY_KEY, true)
	check("repeats of a key held into the dock type nothing and play nothing",
			not player.is_active() and entry.editor.get_text() == text, entry.editor.get_text().left(40))
	release(AuditionScript.STOP_KEY)

	# A layout where the period needs Shift.
	var shifted := KEY_MASK_ALT | KEY_MASK_SHIFT
	audition.play()
	press(shifted | KEY_PERIOD, false, ">".unicode_at(0))
	check("Alt+Shift+Period of a US layout is not Stop", player.is_active())
	release(KEY_PERIOD)
	entry.editor.replace_text(text)
	code.grab_focus()
	press(shifted | KEY_SEMICOLON, false, period)
	press(shifted | KEY_SEMICOLON, true, period)
	check("Alt+Shift with the key that types a period stops", not player.is_active()
			and entry.editor.get_text() == text, entry.editor.get_text().left(40))
	release(KEY_SEMICOLON)

	# Ordinary typing.
	code.set_caret_line(0)
	code.set_caret_column(0)
	press(KEY_PERIOD, false, period)
	press(KEY_PERIOD, true, period)
	release(KEY_PERIOD)
	press(KEY_ENTER)
	press(KEY_ENTER, true)
	release(KEY_ENTER)
	check("a period and Enter type as ever, held too", entry.editor.get_text() == "..\n\n" + text,
			entry.editor.get_text().left(40))
	other.queue_free()


func test_volume() -> void:
	var committed: Array[float] = []
	var note := func(db: float) -> void: committed.append(db)
	controls.volume_committed.connect(note)
	check("the volume starts moderate", controls.volume_slider.value == ControlsScript.DEFAULT_VOLUME_DB
			and ControlsScript.DEFAULT_VOLUME_DB <= -6.0)
	controls.set_volume_db(-20.0)
	check("setting it is not a choice to remember", committed.is_empty())
	open_cue("volume", CUE)
	audition.play()
	await frames(3)
	check("it plays at that volume", player.player.volume_db == -20.0)
	controls.volume_slider.value = -6.0
	check("the slider changes it at once and is remembered", player.player.volume_db == -6.0 and committed == [-6.0],
			str(committed))
	audition.play()
	check("and the next play keeps it", player.player.volume_db == -6.0)
	controls.volume_slider.drag_started.emit()
	controls.volume_slider.value = -9.0
	controls.volume_slider.value = -10.0
	check("a drag is heard but not remembered", player.player.volume_db == -10.0 and committed == [-6.0], str(committed))
	controls.volume_slider.drag_ended.emit(true)
	check("until it ends", committed == [-6.0, -10.0], str(committed))
	for stored: Variant in [NAN, "loud"]:
		controls.set_volume_db(-20.0)
		controls.set_volume_db(stored)
		check("a broken stored value gives the default: %s" % str(stored),
				controls.volume_slider.value == ControlsScript.DEFAULT_VOLUME_DB, str(controls.volume_slider.value))
	controls.volume_committed.disconnect(note)
	audition.stop()
	close_all()


func test_many() -> void:
	var text := "tempo 200\n"
	for i: int in 40:
		text += "param a_rather_long_param_name_%d 0..1 = 0\n" % i
	for i: int in 60:
		text += "state a_rather_long_state_name_%d:\n  s(\"kick\")\n" % i
	for i: int in 30:
		text += "stinger stinger_%d: s(\"hat\")\n" % i
	open_cue("many", text)
	window_box.size = Vector2(300, 700)
	await checked()
	audition.play()
	await frames(5)
	check("many states, stingers and params all get a control", controls.state_buttons.size() == 60
			and controls.stinger_buttons.size() == 30 and controls.param_sliders.size() == 40,
			controls.message_label.text)
	check("the controls need little width", controls.get_combined_minimum_size().x <= 260.0,
			"%s %s" % [controls.size, controls.get_combined_minimum_size()])
	check("and scrolls", controls.body.size.y > (controls.body.get_parent() as Control).size.y)
	var inside := controls.get_global_rect().grow(1.0)
	check("states wrap inside it", inside.encloses(Rect2(controls.state_buttons.values()[59].global_position * Vector2(1, 0)
			+ Vector2(0, inside.position.y), controls.state_buttons.values()[59].size * Vector2(1, 0))),
			str(controls.state_buttons.values()[59].get_global_rect()))
	check("the narrow panel puts the controls below the text", audition.get_global_position().y > panel.current_entry().editor.global_position.y
			and audition.size.x > 250.0, str(audition.get_global_rect()))
	var scroll := controls.body.get_parent() as ScrollContainer
	var slider: HSlider = controls.param_sliders.values()[0]
	scroll.ensure_control_visible(slider)
	await frames(3)
	var at := scroll.scroll_vertical
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.factor = 1.0
	wheel.position = slider.get_global_rect().get_center()
	wheel.global_position = wheel.position
	root.push_input(wheel)
	await frames(3)
	check("the wheel over a slider scrolls the list and leaves the value", scroll.scroll_vertical < at
			and slider.value == 0.0, "%d -> %d, %s" % [at, scroll.scroll_vertical, slider.value])
	window_box.size = Vector2(1200, 500)
	await frames(3)
	check("a wide one beside it", audition.global_position.x > panel.current_entry().editor.global_position.x + 300.0,
			str(audition.get_global_rect()))
	audition.stop()
	window_box.size = Vector2(1000, 500)
	close_all()


func test_long_names() -> void:
	var first := "a".repeat(65)
	var second := "b".repeat(65)
	var hit := "c".repeat(65)
	open_cue("long", "state %s:\n  s(\"kick\")\nstate %s:\n  s(\"hat\")\ntransition * -> %s on 512 bars\nstinger %s: s(\"snare\")\n"
			% [first, second, second, hit])
	window_box.size = Vector2(300, 700)
	await checked()
	audition.play()
	await frames(5)
	check("long names play", player.is_active(), controls.message_label.text)
	if player.is_active():
		var button: Button = controls.state_buttons[second]
		var stinger: Button = controls.stinger_buttons[hit]
		button.pressed.emit()
		await frames(3)
		check("are cut on the buttons, also while waiting", button.text == "b".repeat(15) + "… (waiting)"
				and stinger.text == "c".repeat(15) + "…", button.text + " " + stinger.text)
		check("are whole in the tooltips", button.tooltip_text.contains(second) and stinger.tooltip_text.contains(hit))
		check("and do not widen the dock", controls.get_combined_minimum_size().x <= 260.0,
				str(controls.get_combined_minimum_size()))
	audition.stop()
	window_box.size = Vector2(1000, 500)
	close_all()


func test_heavy() -> void:
	open_cue("heavy", "state a:\n  s(\"kick*100000\")\n")
	await checked()
	var start := Time.get_ticks_msec()
	audition.play()
	var took := Time.get_ticks_msec() - start
	check("a cue over the limits plays nothing and says so", not player.is_active() and player.get_child_count() == 0
			and controls.message_label.text.begins_with("Not played"), controls.message_label.text)
	check("without holding up the editor", took < 2000, "%d ms" % took)
	close_all()


func test_quick() -> void:
	open_cue("quick", CUE)
	var slowest := 0
	for i: int in 40:
		audition.play()
		if i % 3 == 0:
			await process_frame
		if i % 7 == 0:
			audition.play()
			controls.stinger_buttons["hit"].pressed.emit()
		var start := Time.get_ticks_msec()
		audition.stop()
		slowest = maxi(slowest, Time.get_ticks_msec() - start)
	await frames(3)
	check("quick play and stop leave nothing", not player.is_active() and player.get_child_count() == 0)
	# One mix step normally; CuePlayer gives up after 250 ms.
	check("a stop returns soon", slowest < 600, "%d ms" % slowest)
	audition.play()
	for i: int in 20:
		audition.play()
	await frames(3)
	check("many plays leave one player", player.is_active() and player.get_child_count() == 1,
			str(player.get_child_count()))
	audition.stop()
	close_all()


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func catalog_json(extra: Dictionary) -> String:
	var mine := {"config": PATCH, "role": "pad", "description": "Mine."}
	mine.merge(extra)
	return JSON.stringify({"version": 1, "instruments": {"mine": mine}})


func save_patch(headroom: float, effects: EffectChain = null) -> void:
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(PadSynthPreset.new())
	cfg.headroom_db = headroom
	cfg.effect_chain = effects
	ResourceSaver.save(cfg, PATCH)


func playing_headroom() -> float:
	return (player.player.players.values()[0] as AudioSynthPlayer).configuration.headroom_db


func test_instruments() -> void:
	DirAccess.make_dir_recursive_absolute(RES_DIR)
	var before: Variant = ProjectSettings.get_setting(CatalogScript.PROJECT_SETTING, "")
	save_patch(3.0)
	write(CATALOG, catalog_json({}))
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, CATALOG)
	open_cue("patched", PATCHED)
	panel.refresh_catalog()
	await checked()
	audition.play()
	await frames(3)
	check("the project's catalog and saved patch are used", player.is_active() and is_equal_approx(playing_headroom(), 3.0),
			controls.message_label.text)
	audition.check_instruments()
	check("unchanged instruments offer no Update", not controls.update_button.visible)

	save_patch(9.0)
	audition.check_instruments()
	check("a saved patch offers Update", controls.update_button.visible and not controls.update_button.disabled
			and controls.message_label.text.contains("instruments changed"), controls.message_label.text)
	audition.update()
	await frames(3)
	check("which plays the new patch", is_equal_approx(playing_headroom(), 9.0) and not controls.update_button.visible,
			str(playing_headroom()))

	write(CATALOG, catalog_json({"trim_db": -6}))
	audition.check_instruments()
	check("a changed catalog offers Update", controls.update_button.visible)
	audition.update()
	await frames(3)
	check("which uses it", is_equal_approx(playing_headroom(), 15.0), str(playing_headroom()))

	ResourceSaver.save(EffectChain.new(), CHAIN)
	save_patch(9.0, load(CHAIN) as EffectChain)
	audition.update()
	await frames(3)
	audition.check_instruments()
	check("a patch with its own effect chain plays", player.is_active() and not controls.update_button.visible,
			controls.message_label.text)
	write(CHAIN, FileAccess.get_file_as_string(CHAIN) + "\n")
	audition.check_instruments()
	check("a change to what a patch loads offers Update", controls.update_button.visible)

	audition.update()
	await frames(3)
	write(CHAIN, FileAccess.get_file_as_string(CHAIN) + "\n")
	audition.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	await frames(3)
	check("coming back to the editor looks for changes", controls.update_button.visible)

	DirAccess.remove_absolute(PATCH)
	audition.check_instruments()
	audition.update()
	check("a patch that is gone leaves the old sound playing and says so",
			player.is_active() and controls.message_label.text.begins_with("Not updated"), controls.message_label.text)
	audition.stop()
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, before)
	close_all()


func test_freed_while_playing() -> void:
	open_cue("freed", CUE)
	audition.play()
	await frames(3)
	# As on plugin removal and editor quit: the player goes while it plays.
	player.queue_free()
	await frames(5)
	check("freeing the player while it plays is safe", not is_instance_valid(player))
	check("and the controls go idle", controls.stop_button.disabled and not controls.is_processing())
	player = PlayerScript.new()
	root.add_child(player)


func cleanup() -> void:
	remove_tree(DIR)
	remove_tree(RES_DIR)


func remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for name: String in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(name))
	for name: String in DirAccess.get_directories_at(path):
		remove_tree(path.path_join(name))
	DirAccess.remove_absolute(path)
