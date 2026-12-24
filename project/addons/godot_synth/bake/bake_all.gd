extends SceneTree
# Bakes every saved SynthBake whose files are not up to date.
#
#   godot --headless --path <project> -s res://addons/godot_synth/bake/bake_all.gd -- [--check] [--force] [paths]
#
# Paths are SynthBake files or folders to search, res:// if none. --check writes nothing
# and exits 1 if anything is not up to date. --force bakes what is up to date too.
# Exit code 0: all is well; 1: something is stale (--check) or failed; 2: unknown option.
# A fresh clone needs "godot --headless --path <project> --import" first.


func _initialize() -> void:
	# Loaded here and not preloaded: without the native library they do not parse.
	if not ClassDB.class_exists("SynthOfflineMixer"):
		printerr("Bake: the Godot Synth native library is not loaded.")
		quit(1)
		return
	var run: GDScript = load("res://addons/godot_synth/bake/bake_run.gd")
	var bakes: GDScript = load("res://addons/godot_synth/bake/synth_bake.gd")
	var check := false
	var force := false
	var places := PackedStringArray()
	for argument: String in OS.get_cmdline_user_args():
		if argument == "--check":
			check = true
		elif argument == "--force":
			force = true
		elif argument.begins_with("--"):
			printerr("Bake: unknown option %s. The options are --check and --force." % argument)
			quit(2)
			return
		else:
			places.append(argument if argument.contains("://") or argument.is_absolute_path() else "res://" + argument)
	if places.is_empty():
		places.append("res://")

	var files := PackedStringArray()
	var failed := 0
	for place: String in places:
		if DirAccess.dir_exists_absolute(place):
			files.append_array(bakes.find_all(place))
		elif FileAccess.file_exists(place):
			files.append(place)
		else:
			print("Bake: %s: there is no such file or folder" % place)
			failed += 1
	var counts := [0, 0, 0, 0]
	for path: String in files:
		var done: Dictionary = run.one(path, check, force)
		counts[done.result] += 1
		print("Bake: " + done.line)
	failed += counts[run.Result.FAILED]
	print("Bake: %d found, %d up to date, %d baked, %d stale, %d failed" % [files.size(),
			counts[run.Result.CURRENT], counts[run.Result.BAKED], counts[run.Result.STALE], failed])
	quit(1 if failed > 0 or counts[run.Result.STALE] > 0 else 0)
