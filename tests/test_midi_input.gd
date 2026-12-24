extends SceneTree
# SynthMidiInput: MIDI events sent the way the driver sends them, checked on the notes of a
# player and on what comes out of it (through a capture bus).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_midi_input.gd

const Devices = preload("res://addons/godot_synth/midi/synth_midi_devices.gd")
const BUS := "MidiTest"
const DEADLINE_MSEC := 3000

var failures: Array[String] = []
var capture := AudioEffectCapture.new()
var started: Array = []
var stopped: Array = []


func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)


func _initialize() -> void:
	var bus := AudioServer.bus_count
	AudioServer.add_bus(bus)
	AudioServer.set_bus_name(bus, BUS)
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(bus, capture)
	await process_frame
	await test_notes()
	await test_pedal()
	await test_letting_go()
	await test_bend()
	await test_bend_kept()
	await test_mod_wheel()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)


func make_config(pitch := 0.0) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.waveform_modulation = ModulatedParameter.new()
	var amplitude := ModulatedParameter.new()
	amplitude.mod_amount = 0.5
	var adsr := ADSR.new()
	adsr.attack = 0.01
	adsr.decay = 0.02
	adsr.sustain_level = 1.0
	adsr.release = 0.05
	amplitude.source = adsr
	config.amplitude_modulation = amplitude
	var tune := ModulatedParameter.new()
	tune.mod_min = -24.0
	tune.mod_max = 24.0
	tune.base_value = pitch
	config.pitch_modulation = tune
	config.pulse_width_modulation = ModulatedParameter.new()
	config.pulse_width = 0.5
	config.output_bus = BUS
	return config


func make_player(config: SynthConfiguration = null) -> AudioSynthPlayer:
	var player := AudioSynthPlayer.new()
	player.configuration = config if config != null else make_config()
	root.add_child(player)
	return player


func make_input(player: Node) -> SynthMidiInput:
	var input := SynthMidiInput.new()
	input.note_started.connect(func(note: int, velocity: float) -> void: started.append([note, velocity]))
	input.note_stopped.connect(func(note: int) -> void: stopped.append(note))
	player.add_child(input)
	return input


func send(message: int, data: int = 0, value: int = 0, channel: int = 0) -> void:
	var event := InputEventMIDI.new()
	event.message = message
	event.channel = channel
	if message == MIDI_MESSAGE_CONTROL_CHANGE:
		event.controller_number = data
		event.controller_value = value
	else:
		event.pitch = data
		event.velocity = value
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func on(note: int, velocity: int = 100, channel: int = 0) -> void:
	send(MIDI_MESSAGE_NOTE_ON, note, velocity, channel)


func off(note: int, channel: int = 0) -> void:
	send(MIDI_MESSAGE_NOTE_OFF, note, 64, channel)


func cc(number: int, value: int, channel: int = 0) -> void:
	send(MIDI_MESSAGE_CONTROL_CHANGE, number, value, channel)


# The contexts the node holds, by note.
func voices(input: SynthMidiInput) -> Dictionary:
	var out := {}
	for entry: Dictionary in input._held.values():
		out[entry.note] = entry.voice
	return out


func wait_for(condition: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while not condition.call():
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return true


func released(context: SynthNoteContext) -> bool:
	return await wait_for(func() -> bool: return context.is_releasing() or context.get_note_state() >= 3)


# A context that stays held over some mixing.
func held(player: AudioSynthPlayer, context: SynthNoteContext) -> bool:
	var until := player.get_mixed_frames() + 4096
	await wait_for(func() -> bool: return player.get_mixed_frames() > until)
	return context.is_note_on() and not context.is_releasing()


# Captured samples from now on, as many as `duration` seconds.
func listen(duration: float) -> PackedVector2Array:
	var heard := PackedVector2Array()
	var needed := int(duration * AudioServer.get_mix_rate())
	capture.clear_buffer()
	await wait_for(func() -> bool:
		heard.append_array(capture.get_buffer(capture.get_frames_available()))
		return heard.size() >= needed)
	return heard


func silent() -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while Time.get_ticks_msec() < deadline:
		var loudest := 0.0
		for frame in await listen(0.15):
			loudest = maxf(loudest, absf(frame.x))
		if loudest < 0.001:
			return true
	return false


# The frequency of the sine that sounds, from its rising zero crossings.
func frequency() -> float:
	await listen(0.1)
	var samples := await listen(0.4)
	var first := -1
	var last := -1
	var periods := -1
	for i in range(1, samples.size()):
		if samples[i - 1].x <= 0.0 and samples[i].x > 0.0:
			if first < 0:
				first = i
			last = i
			periods += 1
	return 0.0 if periods < 1 else periods * AudioServer.get_mix_rate() / (last - first)


func near(measured: float, note: float) -> bool:
	var wanted := 440.0 * pow(2.0, (note - 69.0) / 12.0)
	return absf(measured - wanted) < wanted * 0.01


func test_notes() -> void:
	var player := make_player()
	var input := make_input(player)
	check("an enabled node keeps the inputs open", SynthMidiInput.get_user_count() == 1)
	check("inputs are not opened where that crashes", OS.get_name() != "Linux"
			or AudioServer.get_driver_name() != "Dummy" or not Devices.can_open())
	on(69, 100)
	check("note on starts a note", input.get_held_notes() == [69] and started.size() == 1 and started[0][0] == 69
			and is_equal_approx(started[0][1], 100 / 127.0), str(started))
	var first: SynthNoteContext = voices(input).get(69)
	check("it plays at that note and velocity", first != null and await wait_for(func() -> bool: return first.is_note_on())
			and first.get_note() == 69.0 and is_equal_approx(first.get_velocity(), 100 / 127.0))
	check("and is heard", near(await frequency(), 69))
	on(69, 0)
	check("note on with velocity 0 releases", input.get_held_notes().is_empty() and stopped == [69] and await released(first))
	check("and it falls silent", await silent())

	on(60)
	var one: SynthNoteContext = voices(input)[60]
	off(60)
	check("note off releases", await released(one) and input.get_held_notes().is_empty())

	on(60)
	one = voices(input)[60]
	on(60)
	var two: SynthNoteContext = voices(input)[60]
	check("the same note again releases the earlier", one != two and await released(one) and await held(player, two))
	off(60)

	input.channel = 3
	on(60, 100, 0)
	check("another channel is ignored", input.get_held_notes().is_empty())
	on(60, 100, 2)
	check("channel 3 is heard", input.get_held_notes() == [60])
	off(60, 2)
	input.channel = 0

	started.clear()
	input.transpose = 12
	on(60)
	check("transpose", input.get_held_notes() == [72] and voices(input)[72].get_note() >= 0.0 and started[0][0] == 72)
	var up: SynthNoteContext = voices(input)[72]
	input.transpose = 0
	off(60)
	check("a key let go after transpose changed", input.get_held_notes().is_empty() and await released(up))
	input.transpose = 12
	on(120)
	check("transposed past 127 is not played", input.get_held_notes().is_empty())
	input.transpose = 0

	input.velocity_scale = 0.5
	on(60, 127)
	check("velocity scale", is_equal_approx(started.back()[1], 0.5), str(started.back()))
	off(60)
	input.velocity_scale = 4.0
	on(60, 100)
	check("velocity stops at 1", started.back()[1] == 1.0)
	off(60)
	player.free()
	check("freeing gives the inputs back", SynthMidiInput.get_user_count() == 0)


func test_pedal() -> void:
	var player := make_player()
	var input := make_input(player)
	on(60)
	var note: SynthNoteContext = voices(input)[60]
	cc(64, 127)
	stopped.clear()
	off(60)
	check("the pedal holds a released key", input.get_held_notes() == [60] and stopped.is_empty() and await held(player, note))
	on(62)
	var soft: SynthNoteContext = voices(input)[62]
	on(62, 0)
	check("the pedal holds a key let go by velocity 0", input.get_held_notes() == [60, 62] and await held(player, soft))
	cc(64, 0)
	cc(64, 127)
	check("both released", input.get_held_notes().is_empty() and await released(soft))
	on(60)
	note = voices(input)[60]
	off(60)
	stopped.clear()
	on(64)
	var down: SynthNoteContext = voices(input)[64]
	cc(64, 0)
	check("pedal up releases it", await released(note) and stopped == [60])
	check("but not a key still down", input.get_held_notes() == [64] and await held(player, down))
	cc(64, 127, 1)
	off(64)
	check("the pedal of another channel holds nothing", await released(down) and input.get_held_notes().is_empty())
	cc(64, 0, 1)

	cc(64, 127)
	cc(64, 127, 1)
	on(60)
	on(62, 100, 1)
	off(60)
	off(62, 1)
	cc(64, 0)
	check("pedal up leaves what another channel's pedal holds", input.get_held_notes() == [62], str(input.get_held_notes()))
	cc(64, 0, 1)

	cc(64, 127)
	on(60)
	note = voices(input)[60]
	off(60)
	on(60)
	check("a sustained note struck again is released first", await released(note) and input.get_held_notes() == [60])
	cc(64, 0)
	check("and the new one is held by its key", await held(player, voices(input)[60]))
	off(60)

	for number: int in [123, 120]:
		cc(64, 127)
		on(60)
		on(62, 100, 1)
		note = voices(input)[60]
		cc(number, 0)
		check("CC %d releases the notes of its channel" % number, input.get_held_notes() == [62] and await released(note))
		off(62, 1)
		cc(64, 0)
	player.free()


func test_letting_go() -> void:
	var player := make_player()
	var input := make_input(player)
	on(60)
	var note: SynthNoteContext = voices(input)[60]
	input.enabled = false
	check("disabling releases", await released(note) and input.get_held_notes().is_empty())
	check("and gives the inputs back", SynthMidiInput.get_user_count() == 0)
	on(60)
	check("a disabled node plays nothing", input.get_held_notes().is_empty())
	input.enabled = true
	check("enabled again", SynthMidiInput.get_user_count() == 1)

	var other := make_input(player)
	check("two nodes are counted", SynthMidiInput.get_user_count() == 2)
	on(60)
	note = voices(input)[60]
	var twin: SynthNoteContext = voices(other)[60]
	check("two nodes each play", note != twin and await held(player, note) and await held(player, twin))
	stopped.clear()
	input.free()
	check("a freed node releases its notes", await released(note) and stopped == [60])
	check("the other keeps its own", SynthMidiInput.get_user_count() == 1 and await held(player, twin))

	stopped.clear()
	paused = true
	await process_frame
	check("pausing the tree releases", other.get_held_notes().is_empty() and stopped == [60], str(stopped))
	paused = false
	# A paused player may take the note off in only once it mixes again.
	check("and its voice is released", await released(twin))
	check("with nothing left sounding", await silent())

	on(60)
	note = voices(other)[60]
	player.configuration = make_config()
	await process_frame
	check("a new sound releases", other.get_held_notes().is_empty() and await released(note))

	on(60)
	player.stop()
	off(60)
	check("releasing does not start a stopped player", not player.playing and other.get_held_notes().is_empty())

	on(60)
	stopped.clear()
	player.remove_child(other)
	root.add_child(other)
	check("a node taken from its player releases", other.get_held_notes().is_empty() and stopped == [60])

	other.player_path = other.get_path_to(player)
	on(60)
	check("player_path", other.get_held_notes() == [60])
	stopped.clear()
	player.free()
	await process_frame
	await process_frame
	check("a player freed under it", other.get_held_notes().is_empty() and stopped == [60], str(stopped))
	on(62)
	off(62)
	check("without a player, keys do nothing", other.get_held_notes().is_empty())
	other.free()
	check("no users left", SynthMidiInput.get_user_count() == 0)
	check("silent in the end", await silent())


func bend(value: int) -> void:
	# The driver puts the 14 bits of the wheel in `pitch`.
	send(MIDI_MESSAGE_PITCH_BEND, value)


func test_bend() -> void:
	var config := make_config(3.0)
	var player := make_player(config)
	var input := make_input(player)
	bend(16383)
	on(69)
	check("a wheel pushed before the key bends it", near(await frequency(), 74), str(await frequency()))
	bend(0)
	await process_frame
	check("all the way down is the sound's own pitch less 2", near(await frequency(), 70), str(await frequency()))
	input.bend_range = 12.0
	await process_frame
	check("bend_range", near(await frequency(), 60), str(await frequency()))
	bend(8192)
	await process_frame
	check("the middle is no bend", near(await frequency(), 72), str(await frequency()))
	input.bend_range = 2.0
	bend(16383)
	await process_frame
	check("neither the sound nor pitch_scale is changed", config.pitch == 3.0 and player.pitch_scale == 1.0,
			"%f %f" % [config.pitch, player.pitch_scale])
	input.free()
	var voice := player.get_context()
	voice.note_on_deferred(69, 0.8)
	await silent_old_notes()
	check("the sound's own pitch is back", near(await frequency(), 72), str(await frequency()))
	voice.note_off_deferred()

	input = make_input(player)
	input.bend_range = 0.0
	bend(16383)
	on(69)
	await silent_old_notes()
	check("bend_range 0 ignores the wheel", near(await frequency(), 72), str(await frequency()))
	off(69)

	input.bend_range = 2.0
	on(69)
	await process_frame
	player.stop()
	input.free()
	voice = player.get_context()
	voice.note_on_deferred(69, 0.8)
	check("and back on a player that was stopped", near(await frequency(), 72), str(await frequency()))
	voice.note_off_deferred()

	input = make_input(player)
	bend(16383)
	await process_frame
	var other := make_player(make_config())
	input.player_path = input.get_path_to(other)
	on(69)
	await silent_old_notes()
	check("the bend goes along to another player", near(await frequency(), 71), str(await frequency()))
	off(69)
	input.free()
	other.free()
	player.free()


# The game's own note, heard after what sounded before has ended.
func own_note(player: AudioSynthPlayer) -> float:
	var voice := player.get_context()
	voice.note_on_deferred(69, 0.8)
	await silent_old_notes()
	var heard := await frequency()
	voice.note_off_deferred()
	return heard


func test_bend_kept() -> void:
	var player := make_player()
	var input := make_input(player)

	# The wheel is let go where the node cannot hear it.
	for how: String in ["a paused tree", "a disabled process_mode"]:
		bend(16383)
		await process_frame
		check("bent before " + how, near(await own_note(player), 71))
		if how == "a paused tree":
			paused = true
		else:
			input.process_mode = Node.PROCESS_MODE_DISABLED
		await process_frame
		bend(8192)
		await process_frame
		paused = false
		input.process_mode = Node.PROCESS_MODE_INHERIT
		var heard := await own_note(player)
		check("no bend left after " + how, near(heard, 69), str(heard))

	bend(16383)
	await process_frame
	player.play()
	await process_frame
	var again := await own_note(player)
	check("the bend stays over play()", near(again, 71), str(again))
	player.polyphony = 4
	await process_frame
	again = await own_note(player)
	check("and over another polyphony", near(again, 71), str(again))

	var other := make_input(player)
	bend(16383)
	await process_frame
	other.free()
	await process_frame
	again = await own_note(player)
	check("a freed node leaves the other's bend", near(again, 71), str(again))

	input.mod_wheel_target = &"amplitude"
	cc(64, 127)
	on(60)
	var note: SynthNoteContext = voices(input)[60]
	off(60)
	cc(121, 0)
	check("CC 121 lifts the pedal", input.get_held_notes().is_empty() and await released(note))
	await process_frame
	again = await own_note(player)
	check("CC 121 puts the pitch wheel back", near(again, 69), str(again))
	player.free()


# Gives notes let go time to end, so that one pitch is left.
func silent_old_notes() -> void:
	var until := Time.get_ticks_msec() + 500
	while Time.get_ticks_msec() < until:
		await process_frame


func test_mod_wheel() -> void:
	var config := make_config()
	var macro := SynthMacro.new()
	macro.name = "brightness"
	config.macros = [macro] as Array[SynthMacro]
	var player := make_player(config)
	var input := make_input(player)
	input.mod_wheel_target = &"brightness"
	player.set_macro("brightness", 0.5)
	cc(121, 0)
	await process_frame
	check("CC 121 leaves the target of an unused mod wheel", is_equal_approx(player.get_macro("brightness"), 0.5),
			str(player.get_macro("brightness")))
	player.set_macro("brightness", 0.0)
	input.mod_wheel_target = &""
	cc(1, 127)
	await process_frame
	check("no target, no change", player.get_macro("brightness") == 0.0)
	input.mod_wheel_target = &"brightness"
	cc(1, 127)
	await process_frame
	check("the mod wheel turns a macro", is_equal_approx(player.get_macro("brightness"), 1.0), str(player.get_macro("brightness")))
	cc(1, 0)
	await process_frame
	check("and back", player.get_macro("brightness") == 0.0)
	cc(1, 127)
	await process_frame
	cc(121, 0)
	await process_frame
	check("CC 121 puts the mod wheel back", player.get_macro("brightness") == 0.0, str(player.get_macro("brightness")))

	# A parameter: it reaches the note that sounds and leaves the sound itself alone.
	input.mod_wheel_target = &"amplitude"
	on(69)
	await frequency()
	var before := await loudness()
	cc(1, 127)
	await process_frame
	var after := await loudness()
	check("the mod wheel sets a parameter", after > before * 1.5 and config.amplitude_modulation.base_value == 0.0,
			"%f %f" % [before, after])
	off(69)
	player.free()


func loudness() -> float:
	await listen(0.1)
	var loudest := 0.0
	for frame in await listen(0.1):
		loudest = maxf(loudest, absf(frame.x))
	return loudest
