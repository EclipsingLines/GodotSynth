extends SceneTree
# Usage: godot --headless --path project -s ../tools/cue_mix_check.gd -- <file|dir>... [--catalog <path>]
#        [--json] [--bars <n>] [--sample-rate <hz>] [--no-cost] [--max-spread <lu>] [--target <lufs>]
# Renders every state of each cue and says what clips, what is silent, where notes are cut off, how
# loud the states are and what each instrument costs. See CueMixCheck and docs/adaptive-music.md.
# Exit 0: no warnings. 1: warnings. 2: wrong usage or a cue with errors.
# Relative paths resolve against project/. With --json, one line per file; consumers read the lines
# that start with `{`.
const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")

func _initialize() -> void:
	var result: Dictionary = MixCheckScript.command(OS.get_cmdline_user_args())
	for line: String in result.lines:
		print(line)
	if result.error != "":
		printerr(result.error)
	quit(result.exit_code)
