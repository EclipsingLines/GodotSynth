extends SceneTree
# Usage: godot --headless --path project -s ../tools/cue_import_midi.gd -- <file.mid> --out <file.cue> [--grid auto|straight|triplet|<steps>] [--map <track>=<instrument|none>]... [--catalog <instruments.json>] [--force]
# (relative paths resolve against project/; prints one JSON line; exit 1 when the music cannot be written as a cue, 2 on bad usage or an existing --out)
const ImportScript = preload("res://addons/godot_synth/cue/cue_midi_import.gd")

func _initialize() -> void:
	var result: Dictionary = ImportScript.run(OS.get_cmdline_user_args())
	for line: String in result.lines:
		print(line)
	if result.error != "":
		printerr(result.error)
	quit(result.exit_code)
