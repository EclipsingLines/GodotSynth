# Run by tools/rt_check.sh with SYNTH_RT_SELFTEST set, before anything else: the
# watcher must see the mix on this thread and on the audio thread, and the
# allocation that the first mix then makes.
extends SceneTree


func _initialize() -> void:
	_run()


func _run() -> void:
	var player: AudioSynthPlayer = AudioSynthPlayer.new()
	player.configuration = VASynthConfiguration.new()
	root.add_child(player)
	await process_frame
	player.play()
	var context: SynthNoteContext = player.get_context()
	if context == null:
		print("FAIL rt selftest: the player gave no note")
		quit(1)
		return
	context.note_on(60.0, 0.5)
	# The Dummy driver mixes on a thread of its own.
	var until: int = Time.get_ticks_msec() + 500
	while Time.get_ticks_msec() < until:
		await process_frame
	var playback: SynthAudioStreamPlayback = SynthAudioStreamPlayback.new()
	playback.render_offline(64)
	player.stop()
	player.free()
	print("PASS rt selftest ran")
	quit(0)
