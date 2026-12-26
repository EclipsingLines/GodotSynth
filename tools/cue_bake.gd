extends SceneTree
# Usage: godot --headless --path project -s ../tools/cue_bake.gd -- <cue-file> [--out <res:// folder>] [--bars <n>] [--sample-rate <hz>] [--param <name>=<value>]... [--catalog <instruments.json>]
# Bakes a cue to ready-rendered loops and a new cue that plays them (see docs/adaptive-music.md).
# The default folder is <cue>_baked beside the cue. Prints one JSON line; exit 1 when the cue cannot
# be baked, 2 on bad usage.
const BakeScript = preload("res://addons/godot_synth/cue/cue_bake.gd")

func _initialize() -> void:
	var result: Dictionary = BakeScript.run(OS.get_cmdline_user_args())
	for line: String in result.lines:
		print(line)
	if result.error != "":
		printerr(result.error)
	quit(result.exit_code)
