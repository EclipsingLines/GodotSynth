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
	if Time.get_ticks_msec() - wall_start > 240000:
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
	capture.buffer_length = 4.0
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
	await test_no_leaks()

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
