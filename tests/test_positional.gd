extends SceneTree
# AudioSynthPlayer heard through a 2D or 3D player (host_path, set_host), and
# CuePlayer.set_track_emitter(). Every wait is counted on the audio clock, so the
# checks do not depend on the machine's speed.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_positional.gd

const BLOCK := 512
const SINE := 0
const SQUARE := 1

var failures: Array[String] = []
var reference: AudioSynthPlayer      # the audio clock: a player that stays silent
var captures: Dictionary = {}        # bus name -> AudioEffectCapture
var camera: Camera3D
var listener: AudioListener2D
var wall_start := 0

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _initialize() -> void:
	wall_start = Time.get_ticks_msec()
	_run.call_deferred()

func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - wall_start > 280000:
		check("test finished in time", false, "timeout")
		quit(1)
	return false

# ---------------------------------------------------------------------------

func make_config(waveform: int = SINE) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.4
	amp.mod_amount = 0.0
	sound.amplitude_modulation = amp
	sound.waveform_modulation = ModulatedParameter.new()
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	sound.pulse_width_modulation = width
	sound.top_waveform = waveform
	sound.middle_waveform = waveform
	sound.bottom_waveform = waveform
	return sound

func add_bus(name: String) -> void:
	AudioServer.add_bus()
	var index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(index, name)
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 8.0
	AudioServer.add_bus_effect(index, capture)
	captures[name] = capture

func make_synth(bus: String, waveform: int = SINE) -> AudioSynthPlayer:
	var synth := AudioSynthPlayer.new()
	synth.configuration = make_config(waveform)
	synth.bus = bus
	root.add_child(synth)
	return synth

func host_2d(bus: String, x: float = 0.0) -> AudioStreamPlayer2D:
	var host := AudioStreamPlayer2D.new()
	host.bus = bus
	host.max_distance = 2000.0
	host.position = Vector2(x, 0)
	root.add_child(host)
	return host

func host_3d(bus: String, at: Vector3 = Vector3(0, 0, -2)) -> AudioStreamPlayer3D:
	var host := AudioStreamPlayer3D.new()
	host.bus = bus
	host.position = at
	root.add_child(host)
	return host

# Frames of the game and ticks of the physics (where the positional players start
# and pan), then p_blocks mix steps.
func wait(p_blocks: int = 16) -> void:
	for i in 3:
		await physics_frame
		await process_frame
	var until := reference.get_mixed_frames() + p_blocks * BLOCK
	while reference.get_mixed_frames() < until:
		await process_frame

func clear_captures() -> void:
	for name: String in captures:
		(captures[name] as AudioEffectCapture).clear_buffer()

# What every bus puts out over the next p_blocks mix steps, from the same step on.
func listen(p_blocks: int = 8, at_start: Callable = Callable()) -> Dictionary:
	AudioServer.lock()
	clear_captures()
	var start := reference.get_mixed_frames()
	if at_start.is_valid():
		at_start.call(start)
	AudioServer.unlock()
	while reference.get_mixed_frames() < start + p_blocks * BLOCK:
		await process_frame
	var out := {}
	AudioServer.lock()
	var count := 1 << 30
	for name: String in captures:
		count = mini(count, (captures[name] as AudioEffectCapture).get_frames_available())
	for name: String in captures:
		out[name] = (captures[name] as AudioEffectCapture).get_buffer(count)
	AudioServer.unlock()
	return out

func peak(data: PackedVector2Array, side: int = -1) -> float:
	var highest := 0.0
	for v: Vector2 in data:
		if side != 1:
			highest = maxf(highest, absf(v.x))
		if side != 0:
			highest = maxf(highest, absf(v.y))
	return highest

# Frequency of the left channel, from the rising zero crossings.
func frequency(data: PackedVector2Array) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i in range(1, data.size()):
		if data[i - 1].x <= 0.0 and data[i].x > 0.0:
			var at := i - 1 + data[i - 1].x / (data[i - 1].x - data[i].x)
			if first < 0.0:
				first = at
			else:
				count += 1
			last = at
	if count == 0:
		return 0.0
	return count * AudioServer.get_mix_rate() / (last - first)

# The largest difference between a and b scaled to the same peak, relative to
# that peak: 0 when one is the other at another volume, sample for sample.
func mismatch(a: PackedVector2Array, b: PackedVector2Array) -> float:
	var peak_a := peak(a, 0)
	var peak_b := peak(b, 0)
	if peak_a < 0.001 or peak_b < 0.001 or a.size() != b.size():
		return INF
	var worst := 0.0
	for i in a.size():
		worst = maxf(worst, absf(a[i].x / peak_a - b[i].x / peak_b))
	return worst

func hold(synth: AudioSynthPlayer, note: int = 69) -> SynthNoteContext:
	var context := synth.get_context()
	context.note_on(note, 1.0)
	return context

func remove(nodes: Array) -> void:
	for node: Variant in nodes:
		if is_instance_valid(node):
			(node as Node).free()

# The largest change of slope between neighbouring samples. A held 110 Hz sine
# gives 0.0001, a fade over one mix block under 0.005; a click 0.03 and more.
const CLICK := 0.01

func bend(data: PackedVector2Array) -> float:
	var worst := 0.0
	for i in range(2, data.size()):
		var change := data[i] - 2.0 * data[i - 1] + data[i - 2]
		worst = maxf(worst, maxf(absf(change.x), absf(change.y)))
	return worst

func until_blocks(p_blocks: int) -> void:
	var until := reference.get_mixed_frames() + p_blocks * BLOCK
	while reference.get_mixed_frames() < until:
		await process_frame

# Runs action while the buses are captured: the largest step on any of them.
# Between two mixes: a stop or a pause that arrives while Godot mixes that player is
# cut off instead of faded (AudioServer::_mix_step reads the state twice).
func step_around(action: Callable, p_blocks: int = 20) -> float:
	AudioServer.lock()
	clear_captures()
	AudioServer.unlock()
	await until_blocks(4)
	AudioServer.lock()
	action.call()
	AudioServer.unlock()
	await wait(p_blocks)
	var worst := 0.0
	AudioServer.lock()
	for name: String in captures:
		var capture := captures[name] as AudioEffectCapture
		worst = maxf(worst, bend(capture.get_buffer(capture.get_frames_available())))
	AudioServer.unlock()
	return worst

func smooth(name: String, action: Callable) -> void:
	var step := await step_around(action)
	check("no click: " + name, step < CLICK, str(step))

func test_steps_when_hosts_change() -> void:
	var first := host_2d("Host")
	var second := host_2d("Other")
	var synth := make_synth("Own")
	hold(synth, 45)
	await wait()
	var steady := await step_around(func() -> void: pass)
	check("a held note has no steps", steady < 0.001, str(steady))
	for i in 3:
		await smooth("attach a host %d" % i, synth.set_host.bind(first))
		await smooth("swap the host %d" % i, synth.set_host.bind(second))
		await smooth("clear the host %d" % i, synth.set_host.bind(null))
	synth.set_host(first)
	await wait()
	await smooth("clear and set the host in one frame", func() -> void:
		synth.set_host(null)
		synth.set_host(first))
	var heard := await listen()
	check("after all the changes it is heard through the host", peak(heard.Host) > 0.02 and peak(heard.Own) == 0.0,
			"%f %f" % [peak(heard.Host), peak(heard.Own)])

	var joining := make_synth("Own")
	hold(joining, 52)
	await wait()
	await smooth("a second synth joins a running host", joining.set_host.bind(first))
	await smooth("one of two synths leaves", joining.set_host.bind(null))
	joining.set_host(first)
	await wait()
	await smooth("one leaves and another joins in the same frame", func() -> void:
		joining.set_host(null)
		var third := make_synth("Own")
		third.set_host(first)
		hold(third, 57)
		third.name = "Third")
	await smooth("one of two synths is freed", joining.free)
	remove([synth, root.get_node_or_null(^"Third"), first, second])
	await wait()

func test_steps_of_synth_and_host() -> void:
	var host := host_2d("Host")
	var synth := make_synth("Own")
	synth.set_host(host)
	hold(synth, 45)
	await wait()
	for i in 3:
		await smooth("pause the synth %d" % i, synth.set_stream_paused.bind(true))
		await smooth("resume the synth %d" % i, synth.set_stream_paused.bind(false))
		await smooth("play() on the host %d" % i, host.play)
		await smooth("stop() on the host %d" % i, host.stop)
		await wait(32)
		await smooth("restart_stream() %d" % i, synth.restart_stream)
		hold(synth, 45)
		await wait()
		await smooth("stop() the synth %d" % i, synth.stop)
		await create_timer(0.3).timeout
		hold(synth, 45)
		await wait()
	# A pause of the host is not stopped by the engine's 64 frames of lookahead on resume
	# (docs/positional-audio.md); only the pause itself is checked.
	await smooth("pause the host", host.set_stream_paused.bind(true))
	await smooth("resume the host", host.set_stream_paused.bind(false))
	# Paused for different lengths, so that the wave comes back at different places.
	for i in 4:
		host.stream_paused = true
		await wait(3 + i)
		await smooth("resume the host again %d" % i, host.set_stream_paused.bind(false))
	await smooth("pause the tree", func() -> void: paused = true)
	await smooth("unpause the tree", func() -> void: paused = false)

	# play() on the synth while a note sounds: a new playback, which later notes use.
	for stops: bool in [false, true]:
		var old := hold(synth, 45)
		await wait()
		await smooth("%splay() on the synth" % ("stop() and " if stops else ""), func() -> void:
			if stops:
				synth.stop()
			synth.play())
		hold(synth, 45)
		await wait(32)
		var after := await listen()
		check("a note after %splay() on the synth sounds" % ("stop() and " if stops else ""),
				peak(after.Host) > 0.02 and peak(after.Own) == 0.0, "%f %f" % [peak(after.Host), peak(after.Own)])
		await create_timer(0.3).timeout
		check("the note from before it reads as finished", old.is_note_finished(), "")

	# play() twice over, as a game that restarts "the sound" every frame would.
	for i in 6:
		host.play()
		await process_frame
	await wait(32)
	var heard := await listen()
	check("after many play() calls on the host it sounds", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	await smooth("the host is given another stream", host.set_stream.bind(AudioStreamWAV.new()))
	synth.set_host(host)
	await wait()
	heard = await listen()
	check("setting the same host again takes it back", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# A copy of the host alone plays the synth's stream: the original comes back.
	var copy := host.duplicate() as AudioStreamPlayer2D
	copy.bus = "Other"
	root.add_child(copy)
	copy.play()
	await wait(48)
	copy.free()
	await wait(32)
	heard = await listen()
	check("a copy of the host does not silence the original for good", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	remove([synth, host])
	await wait()

	var music := CuePlayer.new()
	music.catalog = CueCatalog.from_dict({"version": 1, "instruments": {"radio": {"preset": "BassPreset"}}})
	music.bus = &"Own"
	root.add_child(music)
	music.load_source("""tempo 120
state one:
  n("0").scale("C:major").s("radio").sustain(1)
""")
	var radio := host_2d("Host")
	music.set_track_emitter("radio", radio)
	for i in 3:
		music.play()
		await wait(64)   # past the preset's attack
		var step := await step_around(music.stop)
		check("no click: CuePlayer.stop() with an emitter %d" % i, step < 0.003, str(step))
	remove([music, radio])
	await wait()

func test_steps_of_nodes_and_volume() -> void:
	var bare := make_synth("Own")
	hold(bare, 45)
	await wait()
	bare.play()
	var note := hold(bare, 45)
	await wait(32)
	var sounds := await listen()
	check("without a host, a note after play() sounds", peak(sounds.Own) > 0.1 and not note.is_note_finished(), str(peak(sounds.Own)))
	bare.play()
	var between := hold(bare, 45)
	bare.play()
	var last_note := hold(bare, 45)
	await create_timer(0.3).timeout
	await wait()
	check("after two play() in a row the earlier notes read as finished",
			note.is_note_finished() and between.is_note_finished() and not last_note.is_note_finished(),
			"%s %s %s" % [note.is_note_finished(), between.is_note_finished(), last_note.is_note_finished()])
	bare.free()
	await wait()

	var holder := Node2D.new()
	var other_holder := Node2D.new()
	root.add_child(holder)
	root.add_child(other_holder)
	var host := host_2d("Host")
	host.reparent(holder)
	var synth := make_synth("Own")
	synth.set_host(host)
	hold(synth, 45)
	await wait()
	await smooth("volume_db of the synth down", synth.set_volume_db.bind(-40.0))
	await smooth("volume_db of the synth up", synth.set_volume_db.bind(0.0))
	await smooth("volume_db of the synth to silence", synth.set_volume_db.bind(-200.0))
	await smooth("volume_db of the synth back", synth.set_volume_db.bind(0.0))
	await smooth("volume_db of the host down", host.set_volume_db.bind(-40.0))
	await smooth("volume_db of the host up", host.set_volume_db.bind(0.0))
	await smooth("the host's bus is muted", AudioServer.set_bus_mute.bind(AudioServer.get_bus_index("Host"), true))
	await smooth("the host's bus is unmuted", AudioServer.set_bus_mute.bind(AudioServer.get_bus_index("Host"), false))
	await smooth("the host is reparented", host.reparent.bind(other_holder))
	await wait(32)
	var heard := await listen()
	check("after reparenting the host it sounds", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	# Its note goes on. A second one of the same pitch would cancel it out in some phases.
	var level := peak(heard.Host)
	await smooth("the synth is reparented", synth.reparent.bind(holder))
	await wait(32)
	heard = await listen()
	check("after reparenting the synth its note sounds on", absf(peak(heard.Host) - level) < 0.01 and peak(heard.Own) == 0.0,
			"%f, before %f, on its own bus %f" % [peak(heard.Host), level, peak(heard.Own)])
	# As a scene change does: everything goes at once.
	await smooth("synth and host are freed with their scene", func() -> void:
		synth.queue_free()
		holder.queue_free()
		other_holder.queue_free())
	await wait()

# The audio thread is kept from mixing for longer than a stopped stream keeps
# its playback, as on a machine that stalls. The playback is then still mixed
# once more, to fade it out, and has to have its note until then.
func test_steps_when_the_mix_stalls() -> void:
	for hosted: bool in [true, false]:
		var host := host_2d("Host") if hosted else null
		var synth := make_synth("Own")
		if hosted:
			synth.set_host(host)
		for replay: bool in [false, true]:
			var note := hold(synth, 45)
			await wait()
			var name := "%s() %s while the mix stalls" % ["play" if replay else "stop", "with a host" if hosted else "without a host"]
			await smooth(name, func() -> void:
				AudioServer.lock()
				if replay:
					synth.play()
				else:
					synth.stop()
				# The synth sees what happened, and then more than its grace passes.
				await process_frame
				await process_frame
				OS.delay_msec(150)
				await process_frame
				await process_frame
				AudioServer.unlock())
			await create_timer(0.3).timeout
			check("the note reads as finished after " + name, note.is_note_finished(), "")
		remove([synth, host])
		await wait()

# The frequency of each cycle of the left channel from the first sound on.
func cycles(data: PackedVector2Array) -> Array[float]:
	var from := 0
	while from < data.size() and absf(data[from].x) < 0.001:
		from += 1
	var out: Array[float] = []
	var last := -1.0
	for i in range(from + 1, mini(from + 2000, data.size())):
		if data[i - 1].x <= 0.0 and data[i].x > 0.0:
			var at := i - 1 + data[i - 1].x / (data[i - 1].x - data[i].x)
			if last >= 0.0:
				out.append(AudioServer.get_mix_rate() / (at - last))
			last = at
	return out

func first_cycle(name: String, bus: String, expected: float, action: Callable) -> void:
	var heard := await listen(8, action)
	var found := cycles(heard[bus])
	var measured := found[0] if not found.is_empty() else 0.0
	check("first cycle at its pitch: " + name, absf(measured - expected) < expected * 0.02, str(measured))

func test_first_cycle() -> void:
	var host := host_2d("Host")
	var synth := make_synth("Own")
	# So that only the calls that queue a note can have passed a pitch on: _process()
	# would too, or not, as the frames and the mix happen to fall.
	synth.set_process(false)
	var hush := func() -> void:
		synth.stop_all_notes()
		synth.pitch_scale = 1.0
		host.pitch_scale = 1.0
		await wait()

	synth.pitch_scale = 2.0
	await first_cycle("a note after pitch_scale", "Own", 880.0, func(_start: int) -> void: hold(synth))
	await hush.call()
	await first_cycle("a note scheduled inside a block", "Own", 880.0, func(_start: int) -> void:
		synth.pitch_scale = 2.0
		synth.schedule_note(69, 1.0, synth.get_mixed_frames() + BLOCK + 137, -1))
	await hush.call()
	var heard := await listen(8, func(_start: int) -> void:
		synth.pitch_scale = 2.0
		var at := synth.get_mixed_frames() + BLOCK
		synth.schedule_note(69, 1.0, at + 10, -1)
		synth.schedule_note(69, 1.0, at + 300, -1))
	var found := cycles(heard.Own)
	check("first cycle at its pitch: two notes in one block",
			found.size() > 12 and absf(found[0] - 880.0) < 18.0 and absf(found[10] - 880.0) < 18.0, str(found.slice(0, 12)))
	await hush.call()

	synth.set_process(true)
	synth.set_host(host)
	await wait()
	synth.set_process(false)
	await first_cycle("through a host, after its pitch_scale", "Host", 880.0, func(_start: int) -> void:
		host.pitch_scale = 2.0
		hold(synth))
	await hush.call()
	var early := synth.get_context()
	await wait()
	await first_cycle("through a host, a context from before with play_note_on_context()", "Host", 880.0, func(_start: int) -> void:
		host.pitch_scale = 2.0
		synth.play_note_on_context(early, 69, 1.0))
	await hush.call()
	await first_cycle("through a host, after the synth's pitch_scale", "Host", 880.0, func(_start: int) -> void:
		synth.pitch_scale = 2.0
		hold(synth))
	await hush.call()
	await first_cycle("through a host, scheduled", "Host", 880.0, func(_start: int) -> void:
		host.pitch_scale = 2.0
		synth.schedule_note(69, 1.0, synth.get_mixed_frames() + BLOCK + 137, -1))
	await hush.call()
	host.pitch_scale = 2.0
	await wait()
	await first_cycle("through a pitched host, after restart_stream()", "Host", 880.0, func(_start: int) -> void:
		synth.restart_stream()
		hold(synth))
	await hush.call()

	# A voice that only rings out in its effects does not make a new note glide.
	var delayed := make_config()
	var echo := DelayEffect.new()
	echo.delay_time = 0.6
	var chain := EffectChain.new()
	chain.add_effect(echo)
	delayed.effect_chain = chain
	synth.configuration = delayed
	for player_pitch: bool in [false, true]:
		var context := hold(synth)
		await wait(2)
		synth.play_note_off_context(context)
		await wait(8)
		var bus := "Host"
		await first_cycle("while a voice rings out, %s pitch_scale" % ("the synth's" if player_pitch else "the host's"), bus, 880.0,
				func(_start: int) -> void:
					if player_pitch:
						synth.pitch_scale = 2.0
					else:
						host.pitch_scale = 2.0
					hold(synth))
		synth.configuration = delayed   # drops the notes of the pool
		synth.restart_stream()
		await hush.call()
	remove([synth, host])
	await wait()

func test_glide_and_paused_swap() -> void:
	var synth := make_synth("Own")
	hold(synth)
	await wait()
	var rate := AudioServer.get_mix_rate()
	var heard := await listen(16, func(_start: int) -> void: synth.pitch_scale = 2.0)
	var found := cycles(heard.Own)
	check("a sounding note glides to a new pitch_scale",
			found.size() > 20 and found[0] < 620.0 and found[found.size() - 1] > 780.0,
			"%s .. %s at %d Hz" % [found.slice(0, 2), found.slice(-1), rate])

	var first := host_2d("Host")
	var second := host_2d("Other")
	synth.set_host(first)
	await wait(32)
	synth.stream_paused = true
	await wait()
	var frozen := synth.get_mixed_frames()
	synth.set_host(second)
	await wait(32)
	heard = await listen()
	check("a paused synth that changes hosts stays paused",
			synth.get_mixed_frames() == frozen and peak(heard.Other) == 0.0 and synth.stream_paused,
			"%d frames, %f" % [synth.get_mixed_frames() - frozen, peak(heard.Other)])
	synth.stream_paused = false
	await wait(32)
	heard = await listen()
	check("and sounds through the new host when resumed", peak(heard.Other) > 0.02 and peak(heard.Own) == 0.0,
			"%f %f" % [peak(heard.Other), peak(heard.Own)])
	remove([synth, first, second])
	await wait()

# Amplitude of a Hann-windowed DFT of the left channel at one frequency.
func partial(data: PackedVector2Array, hertz: float) -> float:
	var step := TAU * hertz / AudioServer.get_mix_rate()
	var window := TAU / data.size()
	var re := 0.0
	var im := 0.0
	for i in data.size():
		var v := data[i].x * (0.5 - 0.5 * cos(window * i))
		re += v * cos(step * i)
		im += v * sin(step * i)
	return 4.0 * sqrt(re * re + im * im) / data.size()

# The engines scripts can reach, besides the VA engine of the other checks. The chord
# engine has no registered configuration.
func test_engine_rates() -> void:
	var host := host_2d("Host")
	var synth := make_synth("Own")
	var string := ResonatorSynthConfiguration.new()
	string.mode = 0
	synth.configuration = string
	for hosted: bool in [false, true]:
		var bus := "Host" if hosted else "Own"
		synth.set_host(host if hosted else null)
		synth.pitch_scale = 1.5
		await wait()
		var heard := await listen(16, func(_start: int) -> void: hold(synth))
		var scaled := partial(heard[bus], 660.0)
		var plain := partial(heard[bus], 440.0)
		check("resonator engine follows the rate, " + ("hosted" if hosted else "not hosted"),
				scaled > 0.005 and scaled > 4.0 * plain, "%f at 660 Hz, %f at 440 Hz" % [scaled, plain])
		synth.stop_all_notes()
		await wait(32)
	remove([synth, host])
	await wait()

func test_duplicate() -> void:
	var car := Node2D.new()
	var speaker := AudioStreamPlayer2D.new()
	speaker.name = "Speaker"
	speaker.bus = "Host"
	var synth := AudioSynthPlayer.new()
	synth.name = "Synth"
	synth.configuration = make_config()
	synth.host_path = ^"../Speaker"
	car.add_child(speaker)
	car.add_child(synth)
	root.add_child(car)
	await wait()
	hold(synth, 45)
	await wait()
	var copy := car.duplicate() as Node2D
	(copy.get_node(^"Speaker") as AudioStreamPlayer2D).bus = "Other"
	root.add_child(copy)
	await wait(32)
	var heard := await listen()
	check("duplicate(): the original goes on sounding", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	check("duplicate(): the copy is not heard without a note", peak(heard.Other) == 0.0, str(peak(heard.Other)))
	hold(copy.get_node(^"Synth") as AudioSynthPlayer, 57)
	await wait()
	heard = await listen(16)
	check("duplicate(): both sound, each through its own host",
			absf(frequency(heard.Host) - 110.0) < 2.0 and absf(frequency(heard.Other) - 220.0) < 4.0,
			"%f %f" % [frequency(heard.Host), frequency(heard.Other)])
	copy.free()
	await wait()
	heard = await listen()
	check("duplicate(): the original sounds after the copy is freed", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	car.free()
	await wait()

# A generated stream cannot be played as a sample, which is a web export's
# default: with it Godot warns on every play(). The host streams only while it
# has a synth's stream.
func test_playback_type() -> void:
	const STREAM := AudioServer.PLAYBACK_TYPE_STREAM
	const SAMPLE := AudioServer.PLAYBACK_TYPE_SAMPLE
	const DEFAULT := AudioServer.PLAYBACK_TYPE_DEFAULT
	var car := typed_car(SAMPLE)
	var speaker: AudioStreamPlayer2D = car.get_node(^"Speaker")
	var synth: AudioSynthPlayer = car.get_node(^"Synth")
	check("playback_type: the synth streams", synth.playback_type == STREAM, str(synth.playback_type))
	root.add_child(car)
	await wait()
	check("playback_type: the host streams while it has the synth", speaker.playback_type == STREAM, str(speaker.playback_type))
	var copy := car.duplicate() as Node2D
	root.add_child(copy)
	await wait()
	var copy_speaker: AudioStreamPlayer2D = copy.get_node(^"Speaker")
	check("playback_type: a duplicated host streams", copy_speaker.playback_type == STREAM, str(copy_speaker.playback_type))
	copy.get_node(^"Synth").free()
	check("playback_type: a duplicated host gets the original's", copy_speaker.playback_type == SAMPLE, str(copy_speaker.playback_type))
	copy.free()
	synth.free()
	await wait()
	check("playback_type: the host gets its own back", speaker.playback_type == SAMPLE, str(speaker.playback_type))
	car.free()
	await wait()

	for freed_at_once: bool in [false, true]:
		var label := "playback_type: a host given another stream gets its own back%s" % (", synth freed at once" if freed_at_once else "")
		car = typed_car(SAMPLE)
		speaker = car.get_node(^"Speaker")
		synth = car.get_node(^"Synth")
		root.add_child(car)
		await wait()
		speaker.stream = AudioStreamWAV.new()
		if freed_at_once:
			synth.free()
		else:
			await wait()
		check(label, speaker.playback_type == SAMPLE, str(speaker.playback_type))
		car.free()
		await wait()

	car = typed_car(SAMPLE)
	speaker = car.get_node(^"Speaker")
	root.add_child(car)
	await wait()
	speaker.playback_type = DEFAULT
	car.get_node(^"Synth").free()
	check("playback_type: a value set while the synth is attached is kept", speaker.playback_type == DEFAULT, str(speaker.playback_type))
	car.free()
	await wait()

	for type: int in [DEFAULT, STREAM, SAMPLE]:
		var host := await reload_packed(type, false)
		check("playback_type: a scene packed with a synth attached keeps %d" % type, host.playback_type == type, str(host.playback_type))
		host.get_parent().free()
		await wait()
	# Such a scene saved before the host was made to stream: no recorded value,
	# and the host's own in the file.
	var old_host := await reload_packed(SAMPLE, true)
	check("playback_type: a scene saved before keeps the host's", old_host.playback_type == SAMPLE, str(old_host.playback_type))
	old_host.get_parent().free()
	await wait()

# A node with a host of this playback_type and a synth on it, not yet in the tree.
func typed_car(type: int) -> Node2D:
	var car := Node2D.new()
	var speaker := AudioStreamPlayer2D.new()
	speaker.name = "Speaker"
	speaker.playback_type = type as AudioServer.PlaybackType
	var synth := AudioSynthPlayer.new()
	synth.name = "Synth"
	synth.host_path = ^"../Speaker"
	car.add_child(speaker)
	car.add_child(synth)
	speaker.owner = car
	synth.owner = car
	return car

# Packs a running typed_car, loads it, frees its synth and returns its host.
func reload_packed(type: int, as_saved_before: bool) -> AudioStreamPlayer2D:
	const PATH := "user://positional_type.tscn"
	var car := typed_car(type)
	root.add_child(car)
	await wait()
	var scene := PackedScene.new()
	scene.pack(car)
	ResourceSaver.save(scene, PATH)
	car.free()
	await wait()
	if as_saved_before:
		var text := FileAccess.get_file_as_string(PATH)
		var old := text.replace("previous_playback_type = %d\n" % type, "").replace("\nplayback_type = 1\n", "\nplayback_type = %d\n" % type)
		check("playback_type: the old scene is made", old != text and not old.contains("previous_playback_type"), old)
		FileAccess.open(PATH, FileAccess.WRITE).store_string(old)
	var copy := (ResourceLoader.load(PATH, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene).instantiate()
	root.add_child(copy)
	await wait()
	copy.get_node(^"Synth").free()
	DirAccess.remove_absolute(PATH)
	return copy.get_node(^"Speaker")

func test_packed_while_running() -> void:
	var own_stream := AudioStreamWAV.new()
	own_stream.mix_rate = 12345
	var car := Node2D.new()
	var speaker := AudioStreamPlayer2D.new()
	speaker.name = "Speaker"
	speaker.bus = "Host"
	speaker.stream = own_stream
	var synth := AudioSynthPlayer.new()
	synth.name = "Synth"
	synth.configuration = make_config()
	synth.host_path = ^"../Speaker"
	car.add_child(speaker)
	car.add_child(synth)
	root.add_child(car)
	speaker.owner = car
	synth.owner = car
	await wait()
	var scene := PackedScene.new()
	scene.pack(car)
	check("pack() of a running scene", ResourceSaver.save(scene, "user://positional_packed.tscn") == OK, "save")
	car.free()
	await wait()
	var loaded := ResourceLoader.load("user://positional_packed.tscn", "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var copy := loaded.instantiate()
	root.add_child(copy)
	await wait()
	var copied: AudioSynthPlayer = copy.get_node(^"Synth")
	var host: AudioStreamPlayer2D = copy.get_node(^"Speaker")
	hold(copied)
	await wait()
	var heard := await listen()
	check("a scene packed while running sounds", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	copied.free()
	await wait()
	var kept := host.stream as AudioStreamWAV
	check("a scene packed while running keeps the host's own stream", kept != null and kept.mix_rate == 12345, str(host.stream))
	copy.free()
	DirAccess.remove_absolute("user://positional_packed.tscn")
	await wait()

func test_places() -> void:
	var host := host_2d("Host")
	var synths: Array[AudioSynthPlayer] = []
	print("(expected: one warning that the host already plays 16 synths)")
	for i in 17:
		var synth := make_synth("Own")
		synth.polyphony = 1
		synth.set_host(host)
		synths.append(synth)
	await wait()
	hold(synths[15], 57)
	await wait()
	var heard := await listen()
	check("the 16th synth of a host is heard", absf(frequency(heard.Host) - 220.0) < 4.0, str(frequency(heard.Host)))
	synths[15].stop_all_notes()
	hold(synths[16], 69)
	await wait()
	heard = await listen()
	check("the 17th synth of a host is silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, str(peak(heard.Host)))
	synths[0].set_host(null)
	await wait()
	heard = await listen()
	check("the 17th synth gets a place that becomes free", absf(frequency(heard.Host) - 440.0) < 4.0, str(frequency(heard.Host)))
	for synth: AudioSynthPlayer in synths:
		synth.free()
	await wait()

	# A place that has faded out lets go of the synth's playback.
	var stays := make_synth("Own")
	stays.set_host(host)
	await wait(32)
	var before := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var passing := make_synth("Own")
	passing.set_host(host)
	hold(passing)
	await wait(32)
	passing.free()
	await wait(32)
	var after := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	check("a place left by a freed synth keeps none of its objects", after - before <= 2, "%d -> %d" % [before, after])
	remove([stays, host])
	await wait()

# ---------------------------------------------------------------------------

func _run() -> void:
	for name: String in ["Host", "Own", "Other"]:
		add_bus(name)
	reference = AudioSynthPlayer.new()
	reference.configuration = make_config()
	reference.process_mode = Node.PROCESS_MODE_ALWAYS
	root.add_child(reference)
	camera = Camera3D.new()
	root.add_child(camera)
	camera.current = true
	root.audio_listener_enable_2d = true
	listener = AudioListener2D.new()
	root.add_child(listener)
	listener.make_current()
	await wait()

	await test_arrives_and_pans()
	await test_clock_and_notes()
	await test_out_of_range()
	await test_changing_hosts()
	await test_host_lifetime()
	await test_pause_and_stop()
	await test_shared_host()
	await test_pitch()
	await test_mono()
	await test_warnings_and_scene()
	await test_cue_emitter()
	await test_demo()
	await test_steps_when_hosts_change()
	await test_steps_of_synth_and_host()
	await test_steps_of_nodes_and_volume()
	await test_steps_when_the_mix_stalls()
	await test_first_cycle()
	await test_glide_and_paused_swap()
	await test_engine_rates()
	await test_duplicate()
	await test_playback_type()
	await test_packed_while_running()
	await test_places()
	await test_no_leaks()

	# A hosted synth still sounds at quit: no crash, which verify.sh reads from the exit code.
	var last_host := host_2d("Host")
	var last := make_synth("Own")
	last.set_host(last_host)
	hold(last)
	await wait()

	reference.stop()
	await create_timer(0.3).timeout
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func test_arrives_and_pans() -> void:
	for kind: String in ["2D", "3D"]:
		var host: Node = host_2d("Host", -600.0) if kind == "2D" else host_3d("Host", Vector3(-3, 0, -1))
		var synth := make_synth("Own")
		synth.set_host(host)
		check(kind + " get_host", synth.get_host() == host, str(synth.get_host()))
		await wait()
		hold(synth)
		await wait()
		var heard := await listen()
		check(kind + " sound arrives through the host", peak(heard.Host) > 0.02, str(peak(heard.Host)))
		check(kind + " nothing from the synth's own node", peak(heard.Own) == 0.0, str(peak(heard.Own)))
		check(kind + " left of the listener is louder left", peak(heard.Host, 0) > 1.2 * peak(heard.Host, 1),
				"%f %f" % [peak(heard.Host, 0), peak(heard.Host, 1)])
		if kind == "2D":
			(host as AudioStreamPlayer2D).position.x = 600.0
		else:
			(host as AudioStreamPlayer3D).position.x = 3.0
		await wait()
		heard = await listen()
		check(kind + " right of the listener is louder right", peak(heard.Host, 1) > 1.2 * peak(heard.Host, 0),
				"%f %f" % [peak(heard.Host, 0), peak(heard.Host, 1)])
		remove([synth, host])
		await wait()

# The synth's frames and scheduled notes are those of a player without a host.
func test_clock_and_notes() -> void:
	var host := host_2d("Host")
	var hosted := make_synth("Own", SQUARE)
	var plain := make_synth("Other", SQUARE)
	hosted.set_host(host)
	await wait()

	# Twice: as attached, and after both restarted in one step, as a transport does.
	for round_name: String in ["attached", "restarted"]:
		if round_name == "restarted":
			AudioServer.lock()
			hosted.restart_stream()
			plain.restart_stream()
			AudioServer.unlock()
			await wait()
		var counts := [0, 0]
		var schedule := func(_start: int) -> void:
			for i in 2:
				var synth: AudioSynthPlayer = [hosted, plain][i]
				counts[i] = synth.get_mixed_frames()
				synth.schedule_note(69, 1.0, counts[i] + 5 * BLOCK + 137, counts[i] + 9 * BLOCK)
		var heard := await listen(12, schedule)
		if round_name == "restarted":
			check("restart_stream keeps a hosted player on the same frame", counts[0] == counts[1], str(counts))
		var difference := mismatch(heard.Host, heard.Other)
		check(round_name + ": scheduled note on the same sample as without a host", difference < 0.002, str(difference))
		check(round_name + ": no late events", hosted.get_late_event_count() == 0, str(hosted.get_late_event_count()))

	# A note scheduled right after attaching, before the host has started, is not lost.
	var other_host := host_2d("Host")
	hosted.set_host(other_host)
	var heard := await listen(16, func(_start: int) -> void:
		hosted.schedule_note(69, 1.0, hosted.get_mixed_frames() + 6 * BLOCK, -1))
	check("a note scheduled while the host starts is heard", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	remove([hosted, plain, host, other_host])
	await wait()

func test_out_of_range() -> void:
	for kind: String in ["2D", "3D"]:
		var host: Node = host_2d("Host", 5000.0) if kind == "2D" else host_3d("Host", Vector3(0, 0, -100))
		if kind == "3D":
			(host as AudioStreamPlayer3D).max_distance = 20.0
		var synth := make_synth("Own")
		synth.set_host(host)
		await wait()
		var before := synth.get_mixed_frames()
		var clock_before := reference.get_mixed_frames()
		synth.schedule_note(69, 1.0, before + 4 * BLOCK, -1)
		await wait(12)
		var heard := await listen()
		check(kind + " out of range is silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0,
				"%f %f" % [peak(heard.Host), peak(heard.Own)])
		var advanced := synth.get_mixed_frames() - before
		var expected := reference.get_mixed_frames() - clock_before
		check(kind + " out of range the clock goes on", absi(advanced - expected) <= BLOCK, "%d of %d" % [advanced, expected])
		if kind == "2D":
			(host as AudioStreamPlayer2D).position.x = 0.0
		else:
			(host as AudioStreamPlayer3D).position.z = -2.0
		await wait()
		heard = await listen()
		check(kind + " back in range the note still sounds", peak(heard.Host) > 0.02, str(peak(heard.Host)))
		remove([synth, host])
		await wait()

func test_changing_hosts() -> void:
	var first := host_2d("Host")
	var second := host_3d("Other")
	var synth := make_synth("Own")
	hold(synth)
	await wait()
	var heard := await listen()
	var alone := peak(heard.Own)
	check("without a host the player's own node sounds", alone > 0.1 and peak(heard.Host) == 0.0, str(alone))
	var start := synth.get_mixed_frames()
	var clock_start := reference.get_mixed_frames()

	synth.set_host(first)
	await wait()
	heard = await listen()
	check("host set with a note sounding: the host takes it over",
			peak(heard.Host) > 0.02 and peak(heard.Own) == 0.0, "%f %f" % [peak(heard.Host), peak(heard.Own)])
	synth.set_host(second)
	await wait()
	heard = await listen()
	check("host swapped with a note sounding",
			peak(heard.Other) > 0.02 and peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0,
			"%f %f %f" % [peak(heard.Other), peak(heard.Host), peak(heard.Own)])
	check("the old host got its stream back", first.stream == null, str(first.stream))
	synth.set_host(null)
	await wait()
	heard = await listen()
	check("host cleared with a note sounding: back on the player's node",
			absf(peak(heard.Own) - alone) < 0.001 and peak(heard.Other) == 0.0, "%f %f" % [peak(heard.Own), peak(heard.Other)])
	var drift := (synth.get_mixed_frames() - start) - (reference.get_mixed_frames() - clock_start)
	check("the clock ran through all of it", absi(drift) <= BLOCK, str(drift))

	# A player whose host was cleared puts out what one that never had one does.
	var plain := make_synth("Other")
	await wait()
	var cleared := make_synth("Own")
	cleared.set_host(first)
	await wait()
	cleared.set_host(null)
	synth.stop_all_notes()
	await wait(16)
	AudioServer.lock()
	cleared.restart_stream()
	plain.restart_stream()
	AudioServer.unlock()
	await wait()
	heard = await listen(10, func(_start: int) -> void:
		for player: AudioSynthPlayer in [cleared, plain]:
			player.schedule_note(57, 0.7, player.get_mixed_frames() + 2 * BLOCK + 11, -1))
	check("cleared host: output identical to a player without one",
			peak(heard.Own) > 0.1 and heard.Own == heard.Other, "%f %f" % [peak(heard.Own), peak(heard.Other)])

	# volume_db of the player still counts.
	synth.set_host(first)
	await wait()
	hold(synth)
	cleared.stop_all_notes()
	plain.stop_all_notes()
	await wait(16)
	heard = await listen()
	var loud := peak(heard.Host)
	synth.volume_db = -12.0
	await wait()
	heard = await listen()
	var ratio := peak(heard.Host) / maxf(loud, 0.0001)
	check("volume_db applies through the host", absf(ratio - db_to_linear(-12.0)) < 0.02, str(ratio))
	remove([synth, cleared, plain, first, second])
	await wait()

func test_host_lifetime() -> void:
	var own_stream := AudioStreamWAV.new()
	var host := host_2d("Host")
	host.stream = own_stream
	var synth := make_synth("Own")
	synth.set_host(host)
	var note := hold(synth)
	await wait()

	# Host out of the tree and back.
	root.remove_child(host)
	await wait()
	var heard := await listen()
	check("host out of the tree: silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, str(peak(heard.Host)))
	root.add_child(host)
	await wait()
	heard = await listen()
	check("host back in the tree: the note sounds again", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# The synth out of the tree and back.
	root.remove_child(synth)
	await wait()
	check("synth out of the tree: host has its stream back", host.stream == own_stream, str(host.stream))
	root.add_child(synth)
	await wait()
	heard = await listen()
	check("synth back in the tree: heard through the host again", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# stop() on the host is undone while the synth plays.
	host.stop()
	await wait(32)
	heard = await listen()
	check("a stopped host plays again while the synth does", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# The host freed first: silence, never the non-positional output.
	print("(expected: one warning that the host node is missing)")
	host.free()
	await wait()
	heard = await listen()
	check("host freed first: silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, "%f %f" % [peak(heard.Host), peak(heard.Own)])
	check("host freed first: the note is still held", not note.is_note_finished(), "")
	synth.set_host(null)
	await wait()
	heard = await listen()
	check("then cleared: heard again", peak(heard.Own) > 0.1, str(peak(heard.Own)))
	synth.free()

	# The synth freed first gives the host its stream back.
	host = host_2d("Host")
	host.stream = own_stream
	synth = make_synth("Own")
	synth.set_host(host)
	hold(synth)
	await wait()
	synth.free()
	await wait()
	check("synth freed first: host has its stream back and is not playing",
			host.stream == own_stream and not host.playing, "%s %s" % [host.stream, host.playing])

	# Freed in the same frame, both ways round.
	for host_first: bool in [true, false]:
		host = host_2d("Host")
		synth = make_synth("Own")
		synth.set_host(host)
		hold(synth)
		await wait()
		var order: Array = [host, synth] if host_first else [synth, host]
		for node: Node in order:
			node.queue_free()
		await wait()
		check("queue_free, host %s: both gone" % ("first" if host_first else "last"),
				not is_instance_valid(host) and not is_instance_valid(synth), "")

	# Another stream put on the host by the game stays.
	host = host_2d("Host")
	synth = make_synth("Own")
	synth.set_host(host)
	await wait()
	print("(expected: one warning that the host was given another stream)")
	host.stream = own_stream
	await wait()
	check("a stream the game gives the host is left alone", host.stream == own_stream, str(host.stream))
	synth.set_host(host)
	remove([synth, host])
	await wait()

func test_pause_and_stop() -> void:
	var host := host_3d("Host")
	var synth := make_synth("Own")
	synth.set_host(host)
	hold(synth)
	await wait()

	synth.stream_paused = true
	await wait()
	var frozen := synth.get_mixed_frames()
	var heard := await listen()
	check("paused synth: silent and the clock stands", peak(heard.Host) == 0.0 and synth.get_mixed_frames() == frozen,
			"%f %d" % [peak(heard.Host), synth.get_mixed_frames() - frozen])
	synth.stream_paused = false
	await wait()
	heard = await listen()
	check("unpaused: sounds again", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# The tree pauses both; the note goes on afterwards.
	paused = true
	await wait()
	heard = await listen()
	check("paused tree: silent", peak(heard.Host) == 0.0, str(peak(heard.Host)))
	paused = false
	await wait()
	heard = await listen()
	check("unpaused tree: sounds again", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# A paused host is silent and leaves the synth's clock alone.
	var clock_before := reference.get_mixed_frames()
	frozen = synth.get_mixed_frames()
	host.stream_paused = true
	await wait()
	heard = await listen()
	var drift := (synth.get_mixed_frames() - frozen) - (reference.get_mixed_frames() - clock_before)
	check("paused host: silent, the synth's clock goes on", peak(heard.Host) == 0.0 and absi(drift) <= BLOCK,
			"%f %d" % [peak(heard.Host), drift])
	host.stream_paused = false

	# stop() and play again.
	synth.stop()
	await create_timer(0.3).timeout
	await wait()
	heard = await listen()
	check("stopped synth: silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, str(peak(heard.Host)))
	hold(synth)
	await wait()
	heard = await listen()
	check("a note after stop() is heard through the host",
			peak(heard.Host) > 0.02 and peak(heard.Own) == 0.0, "%f %f" % [peak(heard.Host), peak(heard.Own)])

	# A new configuration while hosted.
	synth.configuration = make_config(SQUARE)
	hold(synth)
	await wait()
	heard = await listen()
	check("a new configuration is heard through the host",
			peak(heard.Host) > 0.02 and peak(heard.Own) == 0.0, "%f %f" % [peak(heard.Host), peak(heard.Own)])
	remove([synth, host])
	await wait()

func test_shared_host() -> void:
	var host := host_2d("Host")
	var low := make_synth("Own")
	var high := make_synth("Own")
	low.set_host(host)
	high.set_host(host)
	hold(low, 45)
	await wait()
	var heard := await listen()
	var one := frequency(heard.Host)
	check("two synths, one host: the first is heard", absf(one - 110.0) < 2.0, str(one))
	var high_note := hold(high, 81)
	await wait()
	low.stop_all_notes()
	await wait()
	heard = await listen()
	one = frequency(heard.Host)
	check("two synths, one host: the second is heard", absf(one - 880.0) < 5.0, str(one))
	low.free()
	await wait()
	heard = await listen()
	check("one leaves: the other stays", peak(heard.Host) > 0.02 and not high_note.is_note_finished(), str(peak(heard.Host)))
	high.free()
	await wait()
	check("both gone: the host has no stream", host.stream == null, str(host.stream))
	remove([host])

func test_pitch() -> void:
	var host := host_2d("Host")
	var synth := make_synth("Own")
	synth.set_host(host)
	hold(synth)
	await wait()
	var heard := await listen(16)
	var base := frequency(heard.Host)
	check("pitch: the note as played", absf(base - 440.0) < 1.0, str(base))
	host.pitch_scale = 1.5
	await wait(16)
	var clock_before := reference.get_mixed_frames()
	var frames_before := synth.get_mixed_frames()
	heard = await listen(16)
	var scaled := frequency(heard.Host)
	check("pitch: host pitch_scale", absf(scaled / base - 1.5) < 0.005, str(scaled / base))
	var drift := (synth.get_mixed_frames() - frames_before) - (reference.get_mixed_frames() - clock_before)
	check("pitch: the frame clock does not change", absi(drift) <= BLOCK, str(drift))
	host.pitch_scale = 1.0
	synth.pitch_scale = 0.5
	await wait(16)
	heard = await listen(16)
	scaled = frequency(heard.Host)
	check("pitch: the synth's own pitch_scale", absf(scaled / base - 0.5) < 0.005, str(scaled / base))
	synth.set_host(null)
	await wait(16)
	heard = await listen(16)
	scaled = frequency(heard.Own)
	check("pitch: pitch_scale without a host", absf(scaled / base - 0.5) < 0.005, str(scaled / base))
	synth.pitch_scale = 1.0
	await wait(16)
	heard = await listen(16)
	check("pitch: back to 1", absf(frequency(heard.Own) - base) < 1.0, str(frequency(heard.Own)))
	remove([synth, host])

	# Doppler: a host that approaches at a fixed 20 m per second of physics time.
	var car := host_3d("Host", Vector3(0, 0, -400))
	car.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
	car.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP
	synth = make_synth("Own")
	synth.set_host(car)
	hold(synth)
	var drive := func() -> void: car.position.z += 20.0 / Engine.physics_ticks_per_second
	physics_frame.connect(drive)
	await wait(32)
	heard = await listen(16)
	physics_frame.disconnect(drive)
	scaled = frequency(heard.Host) / base
	check("pitch: Doppler of an approaching host", absf(scaled - 343.0 / 323.0) < 0.012, str(scaled))
	remove([synth, car])

# The positional players pan each channel for itself, so the host is given mono.
func test_mono() -> void:
	var host := host_2d("Host")
	var config := make_config(SQUARE)
	var chain := EffectChain.new()
	chain.add_effect(PingPongDelay.new())
	config.master_effect_chain = chain
	var hosted := make_synth("Own", SQUARE)
	var plain := make_synth("Other", SQUARE)
	hosted.configuration = config
	plain.configuration = config
	hosted.set_host(host)
	await wait()
	var heard := await listen(96, func(_start: int) -> void:
		for player: AudioSynthPlayer in [hosted, plain]:
			var now := player.get_mixed_frames()
			player.schedule_note(69, 1.0, now + BLOCK, now + 3 * BLOCK))
	var stereo := 0.0
	var mono := PackedVector2Array()
	for v: Vector2 in heard.Other:
		stereo = maxf(stereo, absf(v.x - v.y))
		mono.append(Vector2.ONE * (v.x + v.y) * 0.5)
	check("ping-pong is stereo without a host", stereo > 0.02, str(stereo))
	var spread := 0.0
	for v: Vector2 in heard.Host:
		spread = maxf(spread, absf(v.x - v.y))
	check("through a centred host both sides are equal", peak(heard.Host) > 0.02 and spread < 0.00001,
			"%f %f" % [peak(heard.Host), spread])
	var difference := mismatch(heard.Host, mono)
	check("the host gets the average of left and right, echoes and all", difference < 0.002, str(difference))
	remove([hosted, plain, host])

func test_warnings_and_scene() -> void:
	var holder := Node2D.new()
	var synth := AudioSynthPlayer.new()
	synth.name = "Synth"
	synth.configuration = make_config()
	var speaker := AudioStreamPlayer2D.new()
	speaker.name = "Speaker"
	speaker.bus = "Host"
	holder.add_child(synth)
	holder.add_child(speaker)
	synth.owner = holder
	speaker.owner = holder
	synth.host_path = ^"../Speaker"
	var scene := PackedScene.new()
	scene.pack(holder)
	holder.free()

	var copy := scene.instantiate()
	root.add_child(copy)
	var loaded: AudioSynthPlayer = copy.get_node(^"Synth")
	check("host_path is saved with a scene", loaded.host_path == ^"../Speaker", str(loaded.host_path))
	hold(loaded)
	await wait()
	var heard := await listen()
	check("a scene's host is used", peak(heard.Host) > 0.02, str(peak(heard.Host)))

	# A host that is not there yet is taken when it arrives.
	print("(expected: two warnings, host missing and wrong host)")
	loaded.host_path = ^"../Later"
	await wait()
	heard = await listen()
	check("missing host: silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, str(peak(heard.Own)))
	var later := AudioStreamPlayer2D.new()
	later.name = "Later"
	later.bus = "Host"
	copy.add_child(later)
	await wait()
	heard = await listen()
	check("a host added later is used", peak(heard.Host) > 0.02, str(peak(heard.Host)))
	loaded.host_path = ^".."
	await wait()
	heard = await listen()
	check("wrong kind of host: silent", peak(heard.Host) == 0.0 and peak(heard.Own) == 0.0, str(peak(heard.Own)))
	copy.free()
	await wait()

func test_cue_emitter() -> void:
	var catalog := CueCatalog.from_dict({"version": 1, "instruments": {
		"here": {"preset": "BassPreset"}, "radio": {"preset": "BassPreset"}}})
	var source := """tempo 150
state one:
  n("0*4").scale("C:major").s("here")
  n("0*4").scale("C:major").s("radio")
state two:
  n("4*4").scale("C:major").s("here")
  n("4*4").scale("C:major").s("radio")
transition one -> two on beat
transition two -> one on beat
"""
	var music := CuePlayer.new()
	music.catalog = catalog
	music.bus = &"Own"
	root.add_child(music)
	var diagnostics := music.load_source(source)
	check("cue loads", music.is_loaded(), str(diagnostics))
	var radio := host_2d("Host")
	check("a wrong emitter is refused", not music.set_track_emitter("radio", root), "expects a warning")
	check("an unknown instrument is refused", not music.set_track_emitter("nothing", radio), "expects a warning")

	# Set before play(), set while playing, after a state change, after play() again.
	check("set_track_emitter", music.set_track_emitter("radio", radio), "")
	check("get_track_emitter", music.get_track_emitter("radio") == radio, "")
	music.play()
	await wait(24)
	await cue_locked(music, "set before play()")
	music.set_track_emitter("radio", null)
	await wait(24)
	var heard := await listen(40)
	check("emitter cleared: all of the cue on its own bus", peak(heard.Host) == 0.0 and peak(heard.Own) > 0.02,
			"%f %f" % [peak(heard.Host), peak(heard.Own)])
	music.set_track_emitter("radio", radio)
	await wait(24)
	await cue_locked(music, "set while playing")
	check("state change", music.set_state("two"), "")
	await wait(64)
	check("state reached", music.get_state() == "two", music.get_state())
	await cue_locked(music, "after a state change")
	music.stop()
	await wait(24)
	music.play()
	await wait(24)
	await cue_locked(music, "after play() again")
	music.load_source(source)
	music.play()
	await wait(24)
	await cue_locked(music, "after loading again")

	radio.free()
	print("(expected: warnings that the host node is missing)")
	await wait(24)
	heard = await listen(40)
	music.load_source(source)
	music.play()
	await wait(24)
	var reloaded := await listen(40)
	check("emitter freed: the instrument is silent, the rest plays on, also after a load",
			peak(heard.Own) > 0.02 and peak(reloaded.Own) > 0.02 and peak(heard.Host) == 0.0 and peak(reloaded.Host) == 0.0,
			"%f %f" % [peak(heard.Own), peak(reloaded.Own)])
	var tracks := 0
	for track: String in music.players:
		var player: AudioSynthPlayer = music.players[track]
		if track.ends_with("/radio") and player.get_host() == null and not player.host_path.is_empty():
			tracks += 1
	check("emitter freed: its tracks stay silent after a load", tracks > 0, str(tracks))
	music.free()
	await wait()

# Both instruments play the same notes with the same sound, one of them from the
# emitter: the two buses must differ in volume only.
func cue_locked(music: CuePlayer, when: String) -> void:
	var heard := await listen(80)
	var difference := mismatch(heard.Host, heard.Own)
	check("cue emitter %s: same sample as the rest" % when, difference < 0.002, str(difference))
	var counts: Array[int] = []
	AudioServer.lock()
	for player: AudioSynthPlayer in music.players.values():
		counts.append(player.get_mixed_frames())
	AudioServer.unlock()
	check("cue emitter %s: one frame count" % when, counts.min() == counts.max(), str(counts))

func test_demo() -> void:
	var demo: Node3D = (load("res://addons/godot_synth/positional/positional_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	await wait()
	var synth: AudioSynthPlayer = demo.get("synth")
	var speaker: AudioStreamPlayer3D = demo.get("speaker")
	speaker.bus = "Host"
	var car: Node3D = demo.get("car")
	var before := car.position
	await wait(32)
	var heard := await listen()
	check("demo: the engine is heard through its speaker", synth.get_host() == speaker and peak(heard.Host) > 0.02,
			str(peak(heard.Host)))
	check("demo: the car moves", car.position.distance_to(before) > 0.5, str(car.position.distance_to(before)))
	demo.free()
	camera.make_current()
	listener.make_current()
	await wait()

func test_no_leaks() -> void:
	var cycle := func() -> void:
		var host := host_3d("Host")
		var synth := make_synth("Own")
		synth.set_host(host)
		hold(synth)
		await wait(4)
		synth.set_host(null)
		synth.set_host(host)
		await wait(4)
		synth.restart_stream()
		await wait(4)
		remove([synth, host])
		await wait(4)
	await cycle.call()
	await wait()
	var before := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	for i in 12:
		await cycle.call()
	await wait()
	var after := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	check("no objects left after 12 attach and free cycles", after - before <= 2, "%d -> %d" % [before, after])
