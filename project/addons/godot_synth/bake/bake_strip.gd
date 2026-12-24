@tool
extends VBoxContainer
# On top of a SynthBake in the inspector: Bake, Play, and what state the files are in.

const Bake := preload("res://addons/godot_synth/bake/synth_bake.gd")

var bake: Bake
var state_line := Label.new()
var message := Label.new()
var bake_button := Button.new()
var play_button := Button.new()
var player := AudioStreamPlayer.new()
var baking := false


func _init(p_bake: Bake) -> void:
	bake = p_bake
	for label: Label in [state_line, message]:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var buttons := HBoxContainer.new()
	bake_button.text = "Bake"
	play_button.text = "Play"
	play_button.tooltip_text = "Play one of the baked takes, at random."
	for button: Button in [bake_button, play_button]:
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		buttons.add_child(button)
	bake_button.pressed.connect(start_bake)
	play_button.pressed.connect(play)
	# Edits inside the sound raise no signal, so the state is looked at now and then.
	var timer := Timer.new()
	timer.wait_time = 1.0
	timer.autostart = true
	timer.timeout.connect(refresh)
	for child: Node in [state_line, buttons, message, player, timer]:
		add_child(child)
	message.visible = false
	refresh()


func refresh() -> void:
	if baking:
		return
	var state := bake.get_bake_state()
	var files := bake.get_baked_files()
	var text: String = {"never": "Never baked.", "stale": "The sound has changed since the last bake.",
			"missing": "Baked files are missing.", "current": "Up to date."}[state]
	if state != "never" and not files.is_empty():
		var bytes := 0
		for path: String in files:
			bytes += Bake.Files.size_of(path)
		var seconds: float = Bake.Files.record(bake.get_output_base()).get("seconds", 0.0)
		text += "\n%d WAV, %s, up to %.2f s: %s" % [files.size(), String.humanize_size(bytes), seconds, files[0]]
	state_line.text = text
	play_button.disabled = files.is_empty()


func start_bake() -> void:
	if baking:
		return
	player.stop()
	if bake.begin_bake() != OK:
		_say(bake.last_message)
		return
	baking = true
	bake_button.disabled = true
	play_button.disabled = true
	var more := true
	while more:
		var progress := bake.get_bake_progress()
		_say("Rendering %d of %d..." % [progress.x + 1, progress.y])
		# A frame between takes, for the editor to draw. A strip that is gone by then
		# leaves the bake unfinished, and nothing is written.
		if is_inside_tree():
			await get_tree().process_frame
		if not is_inside_tree():
			baking = false
			bake_button.disabled = false
			return
		more = bake.bake_step()
	bake.finish_bake()
	_say(bake.last_message)
	baking = false
	bake_button.disabled = false
	refresh()


func play() -> void:
	var files := bake.get_baked_files()
	if files.is_empty():
		return
	# From the file itself: that works before and without an import.
	player.stream = AudioStreamWAV.load_from_file(files[randi() % files.size()])
	if player.stream != null and player.is_inside_tree():
		player.play()


func _say(text: String) -> void:
	message.text = text
	message.visible = not text.is_empty()
