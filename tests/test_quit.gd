extends SceneTree
# Quits while a note sounds, at the worst moment: the AudioServer drops the playback after its
# last update, so it frees it only when the extension's classes are gone. A crash shows as the
# exit code, which verify.sh checks.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_quit.gd

const CatalogScript := preload("res://addons/godot_synth/cue/cue_catalog.gd")

var player: AudioSynthPlayer

func _initialize() -> void:
	player = AudioSynthPlayer.new()
	player.configuration = CatalogScript.load_default().create_configuration("bass")
	root.add_child(player)

func _process(_delta: float) -> bool:
	if player.get_mixed_frames() == 0 and Time.get_ticks_msec() < 15000:
		return false
	var context := player.get_context()
	context.note_on(60, 1.0)
	var playing := player.get_mixed_frames() > 0 and context.is_note_on()
	print("PASS a note sounds at quit" if playing else "FAIL a note sounds at quit")
	quit(0 if playing else 1)
	return true

func _finalize() -> void:
	# The player is gone. Long enough for the audio thread to fade its playback out and drop it.
	OS.delay_msec(200)
