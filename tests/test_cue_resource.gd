extends SceneTree
# .cue files as resources: ResourceLoader, CuePlayer.cue and cue_path, user:// and
# absolute paths, and the editor's error lines.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_resource.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const DEMO := "res://addons/godot_synth/cue/demo/forest_demo.cue"
const GOOD := "tempo 480\nstate from_user:\n  s(\"kick\")\n"
const BAD := "state a:\n  s(\"kick\")\n  s(\"crash\")\n"
const USER_GOOD := "user://test_cue_resource_good.cue"
const USER_BAD := "user://test_cue_resource_bad.cue"

var failures: Array[String] = []
var frames := 0

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func finish() -> void:
	for path: String in [USER_GOOD, USER_BAD]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func write(path: String, text: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(text)
	file.close()
	return true

func _initialize() -> void:
	if not write(USER_GOOD, GOOD) or not write(USER_BAD, BAD):
		check("test files written", false, str(FileAccess.get_open_error()))
		finish()

func _process(_delta: float) -> bool:
	frames += 1
	if frames != 2:
		return frames > 2
	test_loader()
	test_player()
	test_diagnostics()
	finish()
	return true

func test_loader() -> void:
	var res: Resource = ResourceLoader.load(DEMO)
	check("a .cue loads through ResourceLoader", res is CueFile, str(res))
	if res is CueFile:
		check("its text is the file's text", res.source == FileAccess.get_file_as_string(DEMO) and res.source != "", str(res.source.length()))
		check("it keeps its path", res.resource_path == DEMO, res.resource_path)
	check("the extension is recognized", "cue" in ResourceLoader.get_recognized_extensions_for_type("Resource") and ResourceLoader.exists(DEMO), "")
	var user: Resource = ResourceLoader.load(USER_GOOD)
	check("a user:// .cue loads as a resource", user is CueFile and user.source == GOOD, str(user))
	var bad: Resource = ResourceLoader.load(USER_BAD)
	check("a .cue with errors still loads as text", bad is CueFile and bad.source == BAD, str(bad))

# Loads through autoplay and returns the state the player is in.
func autoplayed(cue: CueFile, path: String) -> String:
	var p: PlayerScript = PlayerScript.new()
	p.cue = cue
	p.cue_path = path
	p.autoplay = true
	root.add_child(p)
	var state := p.get_state() if p.is_playing() else ""
	p.stop()
	p.free()
	return state

func test_player() -> void:
	var demo: CueFile = load(DEMO)
	check("plays from the cue property", autoplayed(demo, "") == "explore", "")
	check("plays from cue_path", autoplayed(null, USER_GOOD) == "from_user", "")
	check("cue wins over cue_path", autoplayed(demo, USER_GOOD) == "explore", "")

	var p: PlayerScript = PlayerScript.new()
	check("load_assigned with neither set does nothing", p.load_assigned().is_empty() and not p.is_loaded(), "")
	p.cue = load(USER_BAD)
	var ds := p.load_assigned()
	check("a bad cue property is refused with line and column",
			not p.is_loaded() and ds.size() == 1 and ds[0]["code"] == "E_UNKNOWN_INSTRUMENT" and ds[0]["line"] == 3 and int(ds[0]["col"]) > 0, str(ds))
	p.load_cue(USER_GOOD)
	check("load_cue reads user://", p.is_loaded() and p.get_state_names() == PackedStringArray(["from_user"]), str(p.diagnostics))
	p.load_cue(ProjectSettings.globalize_path(USER_GOOD))
	check("load_cue reads an absolute path", p.is_loaded(), str(p.diagnostics))
	p.load_cue(DEMO)
	check("load_cue reads res://", p.is_loaded(), str(p.diagnostics))
	p.free()

func test_diagnostics() -> void:
	var catalog: Dictionary = CatalogScript.load_default().validator_catalog()
	var lines: PackedStringArray = EditorCheckScript.error_lines(BAD, USER_BAD, catalog)
	check("an error line has file, line, column and code",
			lines.size() == 1 and lines[0].begins_with(USER_BAD + ":3:") and lines[0].contains("E_UNKNOWN_INSTRUMENT"), str(lines))
	check("warnings are not reported", EditorCheckScript.error_lines("state a:\n  n(\"0\").s(\"lead\")\n", DEMO, catalog).is_empty(), "")

	var editor_check: EditorCheckScript = EditorCheckScript.new()
	var paths := PackedStringArray([USER_GOOD, USER_BAD])
	check("a new file with errors is reported", editor_check.check_paths(paths).size() == 1, "")
	check("an unchanged file is not reported again", editor_check.check_paths(paths).is_empty(), "")
	check("the disk walk finds project cues", DEMO in EditorCheckScript.disk_cue_paths("res://"), "")
	write(USER_BAD, BAD + "  s(\"nope\")\n")
	check("a saved file is reported again", editor_check.check_paths(paths).size() == 2, "")
