extends SceneTree
# The game of test_live_music.gd's debugger link check: a CuePlayer and nothing else. The test
# kills it; by itself it ends after 30 seconds.

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

var _wall := 0.0

func _initialize() -> void:
	var music: CuePlayer = PlayerScript.new()
	music.name = "Music"
	root.add_child.call_deferred(music)
	await music.ready
	music.load_source("tempo 240\nstate calm:\n  note(\"48\").s(\"pad\")\nstate combat:\n  note(\"36\").s(\"bass\")\n")
	music.play()

func _process(delta: float) -> bool:
	_wall += delta
	return _wall > 30.0
