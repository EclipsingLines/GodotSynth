extends SceneTree
# .cue files as resources: ResourceLoader, CuePlayer.cue and cue_path, user:// and
# absolute paths, the editor's error lines, and what an export of a never-imported
# project packs (runs the editor on a throwaway project under user://).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_resource.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const DEMO := "res://addons/godot_synth/cue/demo/forest_demo.cue"
const GOOD := "tempo 480\nstate from_user:\n  s(\"kick\")\n"
const BAD := "state a:\n  s(\"kick\")\n  s(\"crash\")\n"
const USER_GOOD := "user://test_cue_resource_good.cue"
const USER_BAD := "user://test_cue_resource_bad.cue"
const USER_TYPED := "user://test_cue_resource_typed.cue"
const ADDON := "res://addons/godot_synth"
const EXPORT_DIR := "user://test_cue_resource_export"

var failures: Array[String] = []
var frames := 0

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func finish() -> void:
	for path: String in [USER_GOOD, USER_BAD, USER_TYPED]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	remove_tree(EXPORT_DIR)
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
	test_export()
	finish()
	return true

func test_loader() -> void:
	var res: Resource = ResourceLoader.load(DEMO)
	check("a .cue loads through ResourceLoader", res is CueFile, str(res))
	if res is CueFile:
		check("its text is the file's text", res.source == FileAccess.get_file_as_string(DEMO) and res.source != "", str(res.source.length()))
		check("it keeps its path", res.resource_path == DEMO, res.resource_path)
	# A path that is not in the resource cache, so the loader has to answer
	write(USER_TYPED, GOOD)
	check("it can be asked for as a CueFile",
			ResourceLoader.exists(USER_TYPED, "CueFile") and ResourceLoader.load(USER_TYPED, "CueFile") is CueFile, "")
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
			lines.size() == 1 and lines[0].begins_with(USER_BAD + ":3:6: E_UNKNOWN_INSTRUMENT: "), str(lines))
	check("warnings are not reported", EditorCheckScript.error_lines("state a:\n  n(\"0\").s(\"lead\")\n", DEMO, catalog).is_empty(), "")

	var editor_check: EditorCheckScript = EditorCheckScript.new()
	var paths := PackedStringArray([USER_GOOD, USER_BAD])
	check("a new file with errors is reported", editor_check.check_paths(paths).size() == 1, "")
	check("an unchanged file is not reported again", editor_check.check_paths(paths).is_empty(), "")
	check("the disk walk finds project cues", DEMO in EditorCheckScript.disk_cue_paths("res://"), "")
	write(USER_BAD, BAD + "  s(\"nope\")\n")
	check("a saved file is reported again", editor_check.check_paths(paths).size() == 2, "")

func remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir := DirAccess.open(path)
	dir.include_hidden = true
	for name: String in dir.get_files():
		dir.remove(name)
	for name: String in dir.get_directories():
		remove_tree(path.path_join(name))
	DirAccess.remove_absolute(path)

func copy_tree(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to)
	for name: String in DirAccess.get_files_at(from):
		DirAccess.copy_absolute(from.path_join(name), to.path_join(name))
	for name: String in DirAccess.get_directories_at(from):
		copy_tree(from.path_join(name), to.path_join(name))

func preset(index: int, name: String, lines: String) -> String:
	return "[preset.%d]\nname=\"%s\"\nplatform=\"Linux\"\nexport_path=\"\"\n%s\n[preset.%d.options]\n" % [index, name, lines, index]

# The .cue entries of a pack's directory (format 3 or later), sorted, duplicates kept.
func packed_cues(pack: String) -> Array[String]:
	var out: Array[String] = []
	out.assign(packed_files(pack).filter(func(path: String) -> bool: return path.ends_with(".cue")))
	return out

func packed_files(pack: String) -> Array[String]:
	var out: Array[String] = []
	var file := FileAccess.open(pack, FileAccess.READ)
	if file == null or file.get_buffer(4).get_string_from_ascii() != "GDPC" or file.get_32() < 3:
		return out
	file.seek(32)
	file.seek(file.get_64())
	for i: int in file.get_32():
		var path := file.get_buffer(file.get_32()).get_string_from_utf8().trim_prefix("res://")
		file.seek(file.get_position() + 36)   # offset, size, MD5, flags
		out.append(path)
	out.sort()
	return out

var packed_sounds: Array[String] = []

# Exports a fresh copy of a small project (no .godot/) and returns its cues.
func export_cues(preset_name: String) -> Array[String]:
	remove_tree(EXPORT_DIR)
	var project := EXPORT_DIR.path_join("project")
	copy_tree(ADDON, project.path_join("addons/godot_synth"))
	for sub: String in ["sub", "secret"]:
		DirAccess.make_dir_recursive_absolute(project.path_join(sub))
	for path: String in ["sub/c.cue", "secret/s.cue"]:
		write(project.path_join(path), GOOD)
	# Two cues with sounds of their own, as a bake writes them: only a.cue is in the scene.
	for pair: Array in [["a.cue", "used"], ["b.cue", "unused"]]:
		write(project.path_join(pair[1] + ".tres"), "[gd_resource type=\"Resource\" format=3]\n\n[resource]\n")
		write(project.path_join(pair[0]), "//@baked {\"version\":1,\"instruments\":{\"%s\":{\"config\":\"res://%s.tres\"}}}\n" % [pair[1], pair[1]] + GOOD)
	write(project.path_join("main.tscn"), "[gd_scene format=3]\n\n[ext_resource type=\"Resource\" path=\"res://a.cue\" id=\"1\"]\n\n[node name=\"Main\" type=\"Node\"]\nmetadata/cue = ExtResource(\"1\")\n")
	write(project.path_join("project.godot"), "config_version=5\n\n[editor_plugins]\n\nenabled=PackedStringArray(\"res://addons/godot_synth/plugin.cfg\")\n")
	write(project.path_join("export_presets.cfg"),
			preset(0, "all", "export_filter=\"all_resources\"\ninclude_filter=\"\"\nexclude_filter=\"secret/*\"\n")
			+ preset(1, "scenes", "export_filter=\"scenes\"\nexport_files=PackedStringArray(\"res://main.tscn\")\ninclude_filter=\"\"\nexclude_filter=\"\"\n"))
	var pack := ProjectSettings.globalize_path(EXPORT_DIR.path_join("game.pck"))
	var output: Array = []
	# The exit code is not checked: the headless editor can abort on exit after a
	# first import, with the pack already written.
	OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path(project),
			"--export-pack", preset_name, pack], output, true)
	packed_sounds = packed_files(pack).filter(func(path: String) -> bool: return path.get_file().begins_with("used.") or path.get_file().begins_with("unused."))
	return packed_cues(pack)

func test_export() -> void:
	var all := export_cues("all")
	check("a first-run export obeys the exclude filter and packs each cue once",
			all == ["a.cue", "addons/godot_synth/cue/demo/duck_demo.cue", "addons/godot_synth/cue/demo/forest_demo.cue", "addons/godot_synth/cue/demo/music_clock.cue", "addons/godot_synth/cue/demo/rules_demo.cue", "b.cue", "sub/c.cue"], str(all))
	var scenes := export_cues("scenes")
	check("a first-run export of selected scenes packs only their cue, once", scenes == ["a.cue"], str(scenes))
	check("and the sounds of the baked cues it packs, no others", packed_sounds.any(func(p: String) -> bool: return p.begins_with("used."))
			and not packed_sounds.any(func(p: String) -> bool: return p.begins_with("unused.")), str(packed_sounds))
