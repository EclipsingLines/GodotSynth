extends SceneTree
# CueMixCheck (cue/cue_mix_check.gd), its command line, and "Check mix" in the Cue dock.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_mix_check.gd

const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const MixScript = preload("res://addons/godot_synth/cue/editor/cue_mix_panel.gd")

const SR := 22050
const FOREST := "res://addons/godot_synth/cue/demo/forest_demo.cue"

var failures := 0
var checks := 0


func check(name: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if ok:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, ": ", detail)


# The built-in catalog, with "trim_db" (and other keys) of some instruments replaced.
func catalog_with(changes: Dictionary) -> CueCatalog:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(CatalogScript.DEFAULT_PATH))
	for name: String in changes:
		(data["instruments"][name] as Dictionary).merge(changes[name], true)
	return CatalogScript.from_dict(data)


func run_cue(lines: Array, catalog: CueCatalog = null, options: Dictionary = {}) -> Dictionary:
	var all := {"sample_rate": SR, "bars": 2, "max_bars": 8}
	all.merge(options, true)
	return MixCheckScript.run("\n".join(PackedStringArray(lines)) + "\n",
			catalog if catalog != null else CatalogScript.load_default(), all)


func found(result: Dictionary, code: String) -> Array:
	return (result["findings"] as Array).filter(func(f: Dictionary) -> bool: return f["code"] == code)


func describe(result: Dictionary) -> String:
	return str(result["findings"]) + str(result["diagnostics"])


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	test_clipping()
	test_layer_clipping()
	test_single_instrument()
	test_stinger()
	test_silent()
	test_voices()
	test_rules_and_errors()
	test_options()
	test_demo_and_command()
	await test_dock()
	print("%d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)


# Kick, snare, bass and lead on the same beat.
const LOUD := [
	"tempo 120",
	"state calm:",
	"  s(\"hat*4\")",
	"state loud:",
	"  s(\"kick*4\")",
	"  s(\"snare*4\")",
	"  n(\"0\").scale(\"D2:minor\").s(\"bass\")",
	"  note(\"[60,64,67,72]\").s(\"lead\")",
]


func test_clipping() -> void:
	var hot := {"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "bass": {"trim_db": -2.8}, "lead": {"trim_db": -9.5}}
	var result := run_cue(LOUD, catalog_with(hot))
	var clipping := found(result, "clipping")
	check("a loud state clips, the quiet one does not",
			result["ok"] and clipping.size() == 1 and clipping[0]["state"] == "loud" and clipping[0]["severity"] == "warning",
			describe(result))
	if clipping.is_empty():
		return
	var message: String = clipping[0]["message"]
	var rx := RegEx.create_from_string('Turn (.+?) down by ([0-9.]+) dB( each)? \\("trim_db"')
	var m := rx.search(message)
	check("the finding says what to turn down and by how much", m != null and "dB over full scale" in message, message)
	if m == null:
		return
	var names: Array = []
	for quoted: RegExMatch in RegEx.create_from_string('"([a-z]+)"').search_all(m.get_string(1)):
		names.append(quoted.get_string(1))
	check("it names the instrument it starts with", clipping[0]["instrument"] in names, message)
	check("its line is that instrument's line", clipping[0]["line"] == {"kick": 5, "snare": 6, "bass": 7, "lead": 8}.get(names[0]),
			str(clipping[0]))
	for name: String in names:
		hot[name]["trim_db"] = float(hot[name]["trim_db"]) - float(m.get_string(2))
	var after := run_cue(LOUD, catalog_with(hot))
	check("turned down as said, it no longer clips", found(after, "clipping").is_empty(), describe(after))
	# Far too hot for one or two instruments: everything has to come down.
	var all_hot := {"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "bass": {"trim_db": 0}, "lead": {"trim_db": 0}}
	var very := found(run_cue(LOUD, catalog_with(all_hot)), "clipping")
	var every := RegEx.create_from_string("every instrument, down by ([0-9.]+) dB")
	check("far over, it says to turn everything down", very.size() == 1
			and every.search(very[0]["message"]) != null, str(very))
	if very.size() == 1 and every.search(very[0]["message"]) != null:
		var cut := float(every.search(very[0]["message"]).get_string(1))
		for name: String in all_hot:
			all_hot[name]["trim_db"] = -cut
		var quiet := run_cue(LOUD, catalog_with(all_hot))
		check("and then it fits", found(quiet, "clipping").is_empty(), describe(quiet))


func test_layer_clipping() -> void:
	var cue := [
		"tempo 120",
		"param danger 0..1 = 0",
		"state a:",
		"  s(\"kick*4\")",
		"  layer more when danger > 0.5 fade 1:",
		"    s(\"snare*4\")",
		"    note(\"[60,64,67,72]\").s(\"lead\")",
	]
	var hot := catalog_with({"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "lead": {"trim_db": -2}})
	var result := run_cue(cue, hot)
	var clipping := found(result, "clipping")
	check("a layer that clips is found, and only with it on",
			clipping.size() == 1 and "with its layers on" in String(clipping[0]["message"]), describe(result))
	check("a state with layers has both loudness values",
			result["states"].size() == 1 and result["states"][0].has("lufs_layers")
			and result["states"][0]["lufs_layers"] > result["states"][0]["lufs"], str(result["states"]))


func test_single_instrument() -> void:
	var cue := ["tempo 120", "state a:", "  note(\"[48,52,55,60]\").s(\"kick\")"]
	var result := run_cue(cue, catalog_with({"kick": {"trim_db": 0, "polyphony": 8}}))
	var over := found(result, "instrument_clip")
	check("one instrument over full scale by itself is found",
			over.size() == 1 and over[0]["instrument"] == "kick" and over[0]["line"] == 3, describe(result))
	var said := RegEx.create_from_string("down by ([0-9.]+) dB").search(over[0]["message"] if over.size() == 1 else "")
	var quieter := run_cue(cue, catalog_with({"kick": {"trim_db": -float(said.get_string(1)) if said else 0.0, "polyphony": 8}}))
	check("turned down, it is not", found(quieter, "instrument_clip").is_empty(), describe(quieter))


func test_stinger() -> void:
	var cue := [
		"tempo 120",
		"state a:",
		"  s(\"kick*4\")",
		"stinger boom on beat: stack(s(\"kick\"), s(\"snare\"), note(\"[60,64,67]\").s(\"lead\"))",
		"stinger nothing on beat: s(\"hat\").gain(0)",
	]
	var result := run_cue(cue, catalog_with({"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "lead": {"trim_db": -3}}))
	var clipping := found(result, "clipping")
	check("a stinger that clips over the first state is found",
			clipping.size() == 1 and "Stinger \"boom\" over state \"a\"" in String(clipping[0]["message"]), describe(result))


func test_silent() -> void:
	var result := run_cue([
		"state muted:",
		"  s(\"kick*4\").gain(0)",
		"state masked:",
		"  s(\"hat*4\").mask(\"0\")",
		"state quiet:",
		"  silence",
		"state heard:",
		"  s(\"kick*4\")",
	])
	var silent := found(result, "silent_state")
	var names: Array = silent.map(func(f: Dictionary) -> String: return f["state"])
	names.sort()
	check("a gain of 0 and a mask make a state silent, silence does not", names == ["masked", "muted"], describe(result))
	check("its line is the state's line",
			silent.any(func(f: Dictionary) -> bool: return f["state"] == "muted" and f["line"] == 1), str(silent))
	var by_game := run_cue(["param danger 0..1 = 0", "state a:", "  s(\"hat*4\").gain(game(\"danger\"))"])
	check("a state a param turns up is not silent", found(by_game, "silent_state").is_empty(), describe(by_game))


func test_voices() -> void:
	var cue := ["tempo 120", "state a:", "  s(\"kick*4\")", "  note(\"[60,64,67,72]\").s(\"lead\")"]
	var result := run_cue(cue, catalog_with({"lead": {"polyphony": 2}}))
	var cut := found(result, "voices")
	check("too few voices are found, for the right instrument",
			cut.size() == 1 and cut[0]["instrument"] == "lead" and cut[0]["line"] == 4
			and "2 voices" in String(cut[0]["message"]), describe(result))
	var lead: Array = result["instruments"].filter(func(e: Dictionary) -> bool: return e["instrument"] == "lead")
	check("the instrument says its voices and its cost",
			lead.size() == 1 and lead[0]["polyphony"] == 2 and lead[0]["cut"] > 0 and lead[0]["held"] == 4
			and lead[0]["cost_percent"] > 0.0, str(lead))
	check("enough voices, no finding", found(run_cue(cue, catalog_with({"lead": {"polyphony": 32}})), "voices").is_empty())


func test_rules_and_errors() -> void:
	var result := run_cue([
		"param danger 0..1 = 1",
		"state a:",
		"  s(\"kick*4\")",
		"state b:",
		"  s(\"hat*4\")",
		"when danger > 0.5: a -> b",
	])
	check("a rule does not take the check out of a state", result["ok"]
			and result["states"][0]["peak_dbfs"] > result["states"][1]["peak_dbfs"] - 30.0
			and result["instruments"].size() == 2 and found(result, "silent_state").is_empty(), describe(result))
	var bad := run_cue(["state a:", "  s(\"nothing_of_the_kind\")"])
	check("a wrong cue gives diagnostics", not bad["ok"] and not bad["diagnostics"].is_empty()
			and bad["diagnostics"][0]["line"] == 2 and bad["findings"].is_empty(), describe(bad))
	var stopped := MixCheckScript.run("state a:\n  s(\"kick*4\")\n", CatalogScript.load_default(), {},
			func() -> bool: return true)
	check("a cancelled check says so", stopped["cancelled"] and not stopped["ok"], describe(stopped))


func test_options() -> void:
	var cue := ["state soft:", "  s(\"hat*4\").gain(0.2)", "state hard:", "  s(\"kick*4\")"]
	var plain := run_cue(cue)
	var spread := found(plain, "spread")
	check("the spread is information by default", spread.size() == 1 and spread[0]["severity"] == "info"
			and not MixCheckScript.has_warnings(plain), describe(plain))
	var strict := run_cue(cue, null, {"max_spread_lu": 1.0, "cost": false})
	check("max_spread_lu makes it a warning", found(strict, "spread")[0]["severity"] == "warning", describe(strict))
	check("cost can be left out", not strict["instruments"][0].has("cost_percent"), str(strict["instruments"]))
	var target := run_cue(cue, null, {"target_lufs": -5.0})
	check("target_lufs warns about states away from it", found(target, "target").size() == 2, describe(target))
	var slow := run_cue(["state a:", "  s(\"kick*4\").slow(4)", "state b:", "  n(\"<0 1 2 3 4 5>\").scale(\"C:major\").s(\"bass\")"])
	check("a slow line is heard out", slow["states"][0]["bars"] == 4 and slow["states"][1]["bars"] == 6, str(slow["states"]))


func test_demo_and_command() -> void:
	var forest := MixCheckScript.run(FileAccess.get_file_as_string(FOREST), CatalogScript.load_default(), {"sample_rate": SR})
	check("the forest demo has no warnings", forest["ok"] and not MixCheckScript.has_warnings(forest), describe(forest))

	var dir := "user://mix_check_test"
	DirAccess.make_dir_recursive_absolute(dir)
	write(dir + "/fine.cue", "state a:\n  s(\"kick*4\")\n")
	write(dir + "/silent.cue", "state a:\n  s(\"kick*4\").gain(0)\n")
	write(dir + "/wrong.cue", "state a:\n  s(\"nothing_of_the_kind\")\n")
	var rate := ["--sample-rate", str(SR), "--bars", "1"]
	var fine := MixCheckScript.command(PackedStringArray([dir + "/fine.cue"] + rate))
	check("command: exit 0 without warnings", fine["exit_code"] == 0 and "no warnings" in String(fine["lines"][0]), str(fine))
	var silent := MixCheckScript.command(PackedStringArray([dir + "/silent.cue", "--json"] + rate))
	var line: Variant = JSON.parse_string(silent["lines"][0])
	check("command: exit 1 with warnings, one JSON line", silent["exit_code"] == 1 and silent["lines"].size() == 1
			and line is Dictionary and line["ok"] and line["findings"][0]["code"] == "silent_state", str(silent))
	var all := MixCheckScript.command(PackedStringArray([dir] + rate))
	check("command: exit 2 for a cue with errors in a folder", all["exit_code"] == 2, str(all))
	check("command: exit 2 for wrong usage", MixCheckScript.command(PackedStringArray())["exit_code"] == 2
			and MixCheckScript.command(PackedStringArray(["x.cue", "--bars"]))["exit_code"] == 2
			and MixCheckScript.command(PackedStringArray(["x.cue", "--nope"]))["exit_code"] == 2)
	for name: String in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir + "/" + name)
	DirAccess.remove_absolute(dir)


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func wait_for(mix: Node) -> bool:
	var until := Time.get_ticks_msec() + 60000
	while mix.is_checking() and Time.get_ticks_msec() < until:
		await process_frame
	return not mix.is_checking()


# The dock itself (an EditorDock) only exists in the editor, so this puts "Check mix" on a panel
# as cue_editor_dock.gd does.
func test_dock() -> void:
	var path := "user://mix_check_dock.cue"
	write(path, "state a:\n  s(\"kick*4\")\n")
	var panel := PanelScript.new()
	panel.recovery_dir = "user://mix_check_recovery"
	root.add_child(panel)
	var mix := MixScript.new(panel)
	var jumps: Array[int] = [0]
	mix.line_requested.connect(func() -> void: jumps[0] += 1)
	check("dock: the button waits for a tab", mix.button.disabled and not mix.visible)
	panel.open_file(path)
	var entry = panel.current_entry()
	# Not saved: what is checked is what is typed.
	entry.editor.replace_text("state a:\n  s(\"kick*4\").gain(0)\n")
	mix.button.pressed.emit()
	check("dock: the check runs beside the editor", mix.is_checking() and mix.visible and mix.cancel_button.visible)
	var done: bool = await wait_for(mix)
	check("dock: the result is listed", done and mix.list.item_count > 0 and "silent" in mix.list.get_item_text(0)
			and "warnings" in mix.status.text, mix.status.text)
	entry.editor.code.set_caret_line(1)
	mix.list.item_selected.emit(0)
	check("dock: a click goes to the line", entry.editor.code.get_caret_line() == 0 and jumps[0] == 1,
			str(entry.editor.code.get_caret_line()))
	entry.editor.code.set_caret_line(1)
	entry.editor.code.insert_text_at_caret("// more\n")
	await process_frame
	check("dock: a result for older text is marked", "changed since" in mix.status.text, mix.status.text)

	entry.editor.replace_text("state a:\n  s(\"nothing_of_the_kind\")\n")
	mix.button.pressed.emit()
	await wait_for(mix)
	check("dock: errors of the cue are listed", "has errors" in mix.status.text
			and mix.list.get_item_text(0).begins_with("line 2:"), mix.status.text)

	entry.editor.replace_text("state a:\n  s(\"kick*4\")\n")
	mix.button.pressed.emit()
	mix.cancel_button.pressed.emit()
	check("dock: cancel", not mix.is_checking() and "cancelled" in mix.status.text and mix.list.item_count == 0, mix.status.text)

	mix.button.pressed.emit()
	entry.editor.set_saved_text(entry.editor.get_text())
	panel.close(entry)
	check("dock: closing the tab during a check", not mix.is_checking() and not mix.visible)

	panel.open_file(path)
	mix.button.pressed.emit()
	mix.shutdown()
	check("dock: shutting down during a check", not mix.is_checking())
	mix.button.pressed.emit()
	panel.shutdown()
	root.remove_child(panel)
	panel.free()   # with a check running
	DirAccess.remove_absolute(path)
