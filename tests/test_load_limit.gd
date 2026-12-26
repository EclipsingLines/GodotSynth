extends SceneTree
# The load limit: SynthStats.set_load_limit() and AudioSynthPlayer.load_shedding.
# No check depends on the machine's speed. The control loop is run on made-up
# loads (SynthStats._simulate_load_limit()); live players get a limit of
# practically 0, which every load is over, or of 1000, which none is.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_load_limit.gd

const SINE := 0
const DROP_NEW := 2
const ALWAYS := 1e-9 # A limit every load is over
const NEVER := 1000.0
const LIMIT := 0.6 # Of the simulations
const BLOCK_SECONDS := 512.0 / 48000.0

var failures: Array[String] = []
var wall_start := 0

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func _initialize() -> void:
	wall_start = Time.get_ticks_msec()
	_run.call_deferred()

func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - wall_start > 200000:
		check("test finished in time", false, "timeout")
		quit(1)
	return false

func _run() -> void:
	test_setting()
	test_simulated_spikes()
	test_simulated_step()
	test_simulated_ramp()
	test_simulated_heavy_voices()
	test_simulated_noise()
	test_simulated_players()
	test_offline()
	await test_off_and_never()
	await test_stolen_is_newest()
	await test_order()
	await test_ringing_first()
	await test_new_notes()
	await test_exempt()
	await test_recovery()
	await test_click()
	await test_mono()
	await test_kit_and_layers()
	await test_host_and_restart()
	await test_idle_players()
	await test_one_block()
	await test_no_old_echoes()
	await test_waiting_notes()
	await test_exempt_load()
	await test_pause_forgets()
	await test_silence_cuts_the_fade()
	await test_slots()
	test_reset_time()
	test_reset_empties()
	await test_new_notes_and_waiting_voices()
	await test_reused_waiting_voice()
	await test_chords_stay_within()
	await test_retrigger_while_mixing()
	SynthStats.set_load_limit(0.0)
	print("%d failure(s)" % failures.size())
	quit(0 if failures.is_empty() else 1)

# --- The control loop on made-up loads ------------------------------------------

func blocks(seconds: float) -> int:
	return int(seconds / BLOCK_SECONDS)

func flat(seconds: float, value: float) -> PackedFloat32Array:
	var trace := PackedFloat32Array()
	trace.resize(blocks(seconds))
	trace.fill(value)
	return trace

func simulate(load_trace: PackedFloat32Array, voice_load: float, voices: PackedInt32Array) -> PackedInt32Array:
	return SynthStats._simulate_load_limit(LIMIT, load_trace, voice_load, voices, BLOCK_SECONDS)

func changes(x: PackedInt32Array, from: int) -> int:
	var count := 0
	for i in range(maxi(from, 1), x.size()):
		count += 1 if x[i] != x[i - 1] else 0
	return count

func lowest(x: PackedInt32Array, from := 0) -> int:
	var result := 1 << 30
	for i in range(from, x.size()):
		result = mini(result, x[i])
	return result

func test_setting() -> void:
	check("off by default", SynthStats.get_load_limit() == 0.0, str(SynthStats.get_load_limit()))
	SynthStats.set_load_limit(0.6)
	check("the limit is kept", is_equal_approx(SynthStats.get_load_limit(), 0.6), str(SynthStats.get_load_limit()))
	print("(two errors expected)")
	SynthStats.set_load_limit(-1.0)
	SynthStats.set_load_limit(NAN)
	check("a bad limit is refused", is_equal_approx(SynthStats.get_load_limit(), 0.6), str(SynthStats.get_load_limit()))
	SynthStats.set_load_limit(0.0)
	var synth := AudioSynthPlayer.new()
	check("players shed by default", synth.load_shedding, "false")
	synth.free()

func test_simulated_spikes() -> void:
	# 8 voices at 0.5 of the time, and one block in a hundred takes five times a block.
	var trace := flat(10.0, 0.1)
	for i in range(50, trace.size(), 100):
		trace[i] = 5.0
	var x := simulate(trace, 0.05, [8])
	check("a lone late block sheds nothing", lowest(x) == 8, "lowest %d" % lowest(x))

func test_simulated_step() -> void:
	# 16 voices cost 0.85 of the time; 11 fit under 0.6.
	var x := simulate(flat(10.0, 0.05), 0.05, [16])
	var settled := x[blocks(1.0)]
	check("a step is brought under the limit within a second", settled <= 11 and settled >= 7, "%d voices" % settled)
	check("and stays there", changes(x, blocks(2.0)) == 0 and x[x.size() - 1] == settled,
			"%d changes, ends at %d" % [changes(x, blocks(2.0)), x[x.size() - 1]])
	var first := 0
	while first < x.size() and x[first] == 16:
		first += 1
	check("it acts after a tenth of a second or so", first > blocks(0.05) and first < blocks(0.25), "%.3f s" % (first * BLOCK_SECONDS))
	check("not everything at once", x[first] >= 8, "%d voices after the first step" % x[first])

func test_simulated_ramp() -> void:
	# The load of something else rises to 0.5 and goes away again.
	var trace := flat(30.0, 0.0)
	for i in trace.size():
		var t := i * BLOCK_SECONDS
		trace[i] = 0.5 * clampf(t / 5.0, 0.0, 1.0) if t < 10.0 else 0.0
	var x := simulate(trace, 0.03, [12])
	var over := 0
	var longest := 0
	for i in x.size():
		over = over + 1 if trace[i] + 0.03 * x[i] > LIMIT + 0.031 else 0
		longest = maxi(longest, over)
	check("a ramp is followed", longest * BLOCK_SECONDS < 0.5 and x[blocks(9.9)] <= 4, "over for %.2f s, %d voices at the top" % [longest * BLOCK_SECONDS, x[blocks(9.9)]])
	var back := blocks(10.0)
	while back < x.size() and x[back] < 12:
		back += 1
	var seconds := back * BLOCK_SECONDS - 10.0
	check("the voices come back, slowly", seconds > 1.0 and seconds < 10.0, "%.2f s" % seconds)

func test_simulated_heavy_voices() -> void:
	# One voice is under the room to give back, two are over the limit: what a voice
	# costs cannot be known before it sounds, so it is tried, ever more rarely.
	var x := simulate(flat(120.0, 0.0), 0.35, [4])
	var late := changes(x, blocks(60.0))
	check("heavy voices do not pump", x[x.size() - 1] <= 2 and late <= 10 and lowest(x) == 1,
			"%d changes in the last minute, lowest %d" % [late, lowest(x)])
	# The cost falls to a tenth: the voices are back well before the long wait is over.
	var trace := flat(60.0, 0.4)
	for i in range(blocks(40.0), trace.size()):
		trace[i] = 0.0
	x = simulate(trace, 0.05, [8])
	check("a load that falls ends the wait", x[blocks(48.0)] == 8, "%d voices" % x[blocks(48.0)])

func test_simulated_noise() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var trace := flat(60.0, 0.0)
	for i in trace.size():
		trace[i] = random.randf_range(0.0, 0.4)
	var x := simulate(trace, 0.04, [16])
	var late := changes(x, blocks(20.0))
	var low := lowest(x, blocks(20.0))
	check("a very noisy load does not pump", late <= 12 and low >= 6 and x[x.size() - 1] <= 12,
			"%d changes in 40 s, lowest %d, ends at %d" % [late, low, x[x.size() - 1]])

func test_simulated_players() -> void:
	var x := simulate(flat(10.0, 0.0), 1.0, [8])
	check("one voice always stays", lowest(x) == 1 and x[x.size() - 1] == 1, "lowest %d" % lowest(x))
	x = simulate(flat(10.0, 0.0), 1.0, [8, 8, 8])
	check("one voice per synth always stays", lowest(x) == 3 and x[x.size() - 1] == 3, "lowest %d" % lowest(x))
	# Negative: sheds nothing. 16 voices cost 0.8, so the other synth gives 4 or more.
	x = simulate(flat(10.0, 0.0), 0.05, [-8, 8])
	check("an exempt synth keeps its voices and the other carries the load", lowest(x) >= 9 and x[x.size() - 1] <= 12,
			"%d voices at the end, lowest %d" % [x[x.size() - 1], lowest(x)])
	x = simulate(flat(10.0, 0.0), 1.0, [-8])
	check("an exempt synth alone is left as it is", lowest(x) == 8, "lowest %d" % lowest(x))
	# Ten small synths, 10 % over: no synth may drop a voice for every step.
	var ten := PackedInt32Array()
	ten.resize(10)
	ten.fill(2)
	x = simulate(flat(10.0, 0.0), 0.033, ten)
	check("many small synths do not all shed at once", lowest(x) >= 14 and x[x.size() - 1] <= 19,
			"%d of 20 voices at the end, lowest %d" % [x[x.size() - 1], lowest(x)])

# --- Offline ----------------------------------------------------------------------

func param(value: float, low := 0.0, high := 1.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = value
	return p

# A sine with an envelope.
func patch(release := 4.0, effects: Array = [], level := 0.05) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := param(0.0)
	amp.mod_amount = level
	amp.mod_type = 2 # absolute
	var env := ADSR.new()
	env.attack = 0.005
	env.decay = 0.01
	env.sustain_level = 1.0
	env.release = release
	amp.source = env
	sound.amplitude_modulation = amp
	sound.pitch_modulation = param(0.0, -48.0, 48.0)
	sound.pulse_width_modulation = param(0.5)
	sound.bottom_waveform = SINE
	sound.middle_waveform = SINE
	sound.top_waveform = SINE
	sound.mod_update_rate = 1
	if not effects.is_empty():
		var chain := EffectChain.new()
		for effect: SynthAudioEffect in effects:
			chain.add_effect(effect)
		sound.effect_chain = chain
	return sound

func offline_render() -> PackedByteArray:
	var mixer := SynthOfflineMixer.new()
	mixer.init(44100)
	var track := mixer.add_track(patch(), 8)
	for i in 8:
		mixer.schedule_note(track, 50 + 3 * i, 0.8, i * 500, 20000 + i * 500)
	var bytes := mixer.render(44100).to_byte_array()
	var playback := SynthAudioStreamPlayback.new()
	for i in 8:
		playback.queue_note(patch(), 50 + 3 * i, 0.8)
	bytes.append_array(playback.render_offline(22050).to_byte_array())
	return bytes

func test_offline() -> void:
	var without := offline_render()
	SynthStats.set_load_limit(ALWAYS)
	var with := offline_render()
	SynthStats.set_load_limit(0.0)
	check("offline renders are never limited", without == with, "they differ")

# --- Live players -----------------------------------------------------------------

func make_synth(sound: SynthConfiguration, polyphony := 8) -> AudioSynthPlayer:
	var synth := AudioSynthPlayer.new()
	synth.configuration = sound
	synth.polyphony = polyphony
	root.add_child(synth)
	return synth

func wait(seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until:
		await process_frame

# p_blocks mix steps of a synth, so that what was asked for has happened.
func mixed(synth: AudioSynthPlayer, p_blocks := 8) -> void:
	var until := synth.get_mixed_frames() + p_blocks * 512
	var deadline := Time.get_ticks_msec() + 10000
	while synth.get_mixed_frames() < until and Time.get_ticks_msec() < deadline:
		await process_frame
	await process_frame

func hold(synth: AudioSynthPlayer, notes: int, from := 50) -> Array[SynthNoteContext]:
	var held: Array[SynthNoteContext] = []
	for i in notes:
		var context := synth.get_context()
		context.note_on(from + i, 0.8)
		held.append(context)
	return held

func release(context: SynthNoteContext) -> void:
	context.note_off(context.get_absolute_time())

func finished(notes: Array[SynthNoteContext]) -> Array[bool]:
	var result: Array[bool] = []
	for context in notes:
		result.append(context.is_note_finished())
	return result

# Under ALWAYS until one voice is left: for each note the step it went in, or -1.
func shed_all(synth: AudioSynthPlayer, notes: Array[SynthNoteContext]) -> Array[int]:
	var went: Array[int] = []
	went.resize(notes.size())
	went.fill(-1)
	var step := 0
	SynthStats.set_load_limit(ALWAYS)
	var deadline := Time.get_ticks_msec() + 15000
	while synth.get_active_voice_count() > 1 and Time.get_ticks_msec() < deadline:
		await process_frame
		var found := false
		for i in notes.size():
			if went[i] < 0 and notes[i].is_note_finished():
				went[i] = step
				found = true
		if found:
			step += 1
	await mixed(synth)
	for i in notes.size():
		if went[i] < 0 and notes[i].is_note_finished():
			went[i] = step
	return went

func off() -> void:
	SynthStats.set_load_limit(0.0)

func done(synths: Array[AudioSynthPlayer]) -> void:
	off()
	for synth in synths:
		synth.queue_free()
	await wait(0.1)

# A voice that is stolen while it sounds counts as the newest from then on.
func test_stolen_is_newest() -> void:
	var synth := make_synth(patch(), 2)
	synth.steal_policy = AudioSynthPlayer.STEAL_OLDEST
	await mixed(synth)
	var notes := hold(synth, 2)
	await mixed(synth)
	notes.append_array(hold(synth, 1, 60))
	await mixed(synth)
	var went: Array[int] = await shed_all(synth, notes)
	check("the voice of a stolen note is shed after the older note", went[1] > 0 and went[2] < 0, str(went))
	await done([synth])

func test_off_and_never() -> void:
	var synth := make_synth(patch())
	await mixed(synth)
	var notes := hold(synth, 8)
	await wait(0.4)
	var stats := synth.get_stats()
	check("off: nothing is shed", stats["voices"] == 8 and stats["shed_notes"] == 0 and stats["voice_limit"] == 0, str(stats))
	SynthStats.set_load_limit(NEVER)
	await wait(0.6)
	stats = synth.get_stats()
	check("a limit far above the load sheds nothing", stats["voices"] == 8 and stats["shed_notes"] == 0 and stats["voice_limit"] == 0
			and not true in finished(notes), str(stats))
	await done([synth])

# Held and released notes: released ones go first, the quieter first, then the oldest.
func test_order() -> void:
	var synth := make_synth(patch(4.0))
	await mixed(synth)
	var before: int = SynthStats.get_totals()["shed_notes"]
	# 0, 1: held, the oldest. 2: released last, loud. 3: released first, quiet. 4, 5: held.
	var notes := hold(synth, 6)
	await mixed(synth)
	release(notes[3])
	await wait(1.5)
	release(notes[2])
	await mixed(synth)
	var went: Array[int] = await shed_all(synth, notes)
	var order := [3, 2, 0, 1, 4] # The newest held note stays.
	var sorted := true
	for i in order.size() - 1:
		sorted = sorted and went[order[i]] >= 0 and went[order[i]] <= went[order[i + 1]]
	check("released notes go first, the quietest first, then the oldest held", sorted and went[5] == -1, "steps %s" % [went])
	check("it takes several steps", went[4] - went[3] >= 2, "steps %s" % [went])
	var stats := synth.get_stats()
	check("one voice stays", stats["voices"] == 1 and notes[5].is_note_on(), str(stats))
	check("a shed note reads as a stolen one", notes[0].is_note_finished() and not notes[0].is_note_on() and not notes[0].is_releasing(),
			"finished %s, on %s" % [notes[0].is_note_finished(), notes[0].is_note_on()])
	var totals := SynthStats.get_totals()
	check("statistics count shed notes, not stolen ones", stats["shed_notes"] == 5 and synth.get_shed_note_count() == 5
			and stats["stolen_notes"] == 0 and stats["voice_limit"] >= 1 and totals["shed_notes"] - before == 5
			and totals["limited_playbacks"] == 1, "%s / %s" % [stats, totals])
	off()
	await mixed(synth)
	check("off again: no limit acts", synth.get_stats()["voice_limit"] == 0 and SynthStats.get_totals()["limited_playbacks"] == 0,
			str(synth.get_stats()))
	await done([synth])

func test_ringing_first() -> void:
	var delay := DelayEffect.new()
	delay.delay_time_parameter.base_value = 0.2
	delay.feedback_parameter.base_value = 0.9
	delay.mix_parameter.base_value = 0.5
	var synth := make_synth(patch(0.02, [delay]), 6)
	await mixed(synth)
	# 0 to 2 held, the oldest; 3 to 5 ring out their echoes.
	var notes := hold(synth, 6)
	await mixed(synth)
	for i in [3, 4, 5]:
		release(notes[i])
	await wait(0.3)
	var went: Array[int] = await shed_all(synth, notes)
	check("voices that only ring out go before held notes", maxi(went[3], maxi(went[4], went[5])) <= went[0]
			and went[3] >= 0 and went[4] >= 0 and went[5] >= 0 and went[2] == -1, "steps %s" % [went])
	await done([synth])

func test_new_notes() -> void:
	var synth := make_synth(patch(), 8)
	await mixed(synth)
	var notes := hold(synth, 8)
	await mixed(synth)
	await shed_all(synth, notes)
	var shed := synth.get_shed_note_count()
	var limit: int = synth.get_stats()["voice_limit"]
	var next := synth.get_context()
	next.note_on(80, 0.8)
	await mixed(synth)
	check("a new note sounds under a limit, in place of the old one", limit == 1 and next.is_note_on() and notes[7].is_note_finished()
			and synth.get_active_voice_count() == 1 and synth.get_shed_note_count() == shed + 1 and synth.get_stolen_note_count() == 0,
			"limit %d, %s" % [limit, synth.get_stats()])
	synth.steal_policy = DROP_NEW
	var dropped := synth.get_context()
	dropped.note_on(84, 0.8)
	await mixed(synth)
	check("with Drop New the new note is dropped", dropped.is_note_finished() and next.is_note_on()
			and synth.get_shed_note_count() == shed + 2, str(synth.get_stats()))
	# A scheduled note waits in the event queue and meets the ceiling on its frame.
	synth.steal_policy = 0
	var later := synth.schedule_note(86, 0.8, synth.get_mixed_frames() + 8192, -1)
	await mixed(synth, 32)
	check("a scheduled note takes a voice on its frame", not later.is_note_finished() and next.is_note_finished()
			and synth.get_active_voice_count() == 1, str(synth.get_stats()))
	await done([synth])

func test_exempt() -> void:
	var lead := make_synth(patch(), 4)
	lead.load_shedding = false
	var other := make_synth(patch(), 8)
	await mixed(other)
	var kept := hold(lead, 4)
	var notes := hold(other, 8, 62)
	await mixed(other)
	await shed_all(other, notes)
	check("an exempt player keeps its voices", lead.get_active_voice_count() == 4 and lead.get_shed_note_count() == 0
			and lead.get_stats()["voice_limit"] == 0 and not true in finished(kept), str(lead.get_stats()))
	check("the others carry the reduction", other.get_active_voice_count() == 1, str(other.get_stats()))
	lead.load_shedding = true
	await shed_all(lead, kept)
	check("switched on, it sheds too", lead.get_active_voice_count() == 1, str(lead.get_stats()))
	await done([lead, other])

func test_recovery() -> void:
	var synth := make_synth(patch(), 6)
	await mixed(synth)
	var notes := hold(synth, 6)
	await mixed(synth)
	await shed_all(synth, notes)
	SynthStats.set_load_limit(NEVER)
	await wait(0.2)
	var early: int = synth.get_stats()["voice_limit"]
	await wait(8.0)
	var late: int = synth.get_stats()["voice_limit"]
	hold(synth, 6, 70)
	await mixed(synth)
	check("voices come back step by step when there is room", early == 1 and late == 0 and synth.get_active_voice_count() == 6,
			"limit %d, then %d, voices %d" % [early, late, synth.get_active_voice_count()])
	await done([synth])

# The largest change of slope from one sample to the next: a click.
func roughness(x: PackedVector2Array) -> float:
	var worst := 0.0
	for i in range(1, x.size() - 1):
		worst = maxf(worst, absf(x[i + 1].x - 2.0 * x[i].x + x[i - 1].x))
	return worst

func loudest(x: PackedVector2Array) -> float:
	var worst := 0.0
	for v in x:
		worst = maxf(worst, absf(v.x))
	return worst

# What a player's bus carries while p_action runs on it.
func captured(synth: AudioSynthPlayer, action: Callable) -> PackedVector2Array:
	var capture := AudioServer.get_bus_effect(AudioServer.get_bus_index("Captured"), 0) as AudioEffectCapture
	capture.clear_buffer()
	await mixed(synth)
	await action.call()
	await mixed(synth)
	return capture.get_buffer(capture.get_frames_available())

func test_click() -> void:
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Captured")
	var effect := AudioEffectCapture.new()
	effect.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, effect)
	var synth := make_synth(patch(4.0, [], 0.3), 2)
	synth.bus = &"Captured"
	await mixed(synth)
	hold(synth, 2, 45)
	await mixed(synth)
	var steady: PackedVector2Array = await captured(synth, func() -> void: await wait(0.1))
	var stolen: PackedVector2Array = await captured(synth, func() -> void:
		synth.get_context().note_on(52, 0.8)
		await wait(0.1))
	var shed: PackedVector2Array = await captured(synth, func() -> void:
		SynthStats.set_load_limit(ALWAYS)
		await wait(0.5))
	var steal_step := roughness(stolen)
	var shed_step := roughness(shed)
	print("largest change of slope: steady %f, steal %f, shed %f" % [roughness(steady), steal_step, shed_step])
	check("the captured sound is heard and was shed", loudest(steady) > 0.1 and synth.get_shed_note_count() == 1,
			"peak %f, shed %d" % [loudest(steady), synth.get_shed_note_count()])
	# A cut of this sine would be a step of some tenths.
	check("shedding does not click", shed_step < 0.01 and shed_step < maxf(steal_step, roughness(steady)) * 1.5,
			"shed %f, steal %f" % [shed_step, steal_step])
	await done([synth])
	AudioServer.remove_bus(AudioServer.get_bus_index("Captured"))

func test_mono() -> void:
	for mode: int in [1, 2]: # Mono, legato
		var sound := patch()
		sound.voice_mode = mode
		var synth := make_synth(sound)
		await mixed(synth)
		SynthStats.set_load_limit(ALWAYS)
		await wait(0.4)
		var first := synth.get_context()
		first.note_on(50, 0.8)
		await mixed(synth)
		var second := synth.get_context()
		second.note_on(57, 0.8)
		await wait(0.4)
		var both := first.is_note_on() and second.is_note_on()
		release(second)
		await mixed(synth)
		check("voice_mode %d is left alone and goes back to the held note" % mode, both and first.is_note_on()
				and not first.is_note_finished() and synth.get_active_voice_count() == 1 and synth.get_shed_note_count() == 0,
				str(synth.get_stats()))
		await done([synth])

func test_kit_and_layers() -> void:
	var kit := SynthDrumKitConfiguration.new()
	for i in 3:
		var piece := SynthDrumKitPiece.new()
		piece.key = 36 + i
		var drum := SynthDrumConfiguration.new()
		drum.decay = 2.0
		piece.configuration = drum
		piece.choke_group = 1 if i > 0 else 0
		kit.pieces.append(piece)
	var layered := SynthLayeredConfiguration.new()
	for i in 2:
		var layer := SynthLayer.new()
		layer.configuration = patch()
		layer.transpose = 12 * i
		layered.layers.append(layer)
	var unison := patch()
	unison.unison = 7
	for sound: SynthConfiguration in [kit, layered, unison]:
		var name: String = "unison" if sound == unison else sound.get_class()
		var synth := make_synth(sound, 4)
		await mixed(synth)
		var notes := hold(synth, 3, 36)
		await mixed(synth)
		await shed_all(synth, notes)
		var after := synth.get_context()
		after.note_on(38, 0.8)
		await mixed(synth)
		check("%s: whole voices are shed and a new note sounds" % name, synth.get_active_voice_count() == 1
				and synth.get_shed_note_count() >= 2 and not after.is_note_finished()
				and synth.get_non_finite_sample_count() == 0, str(synth.get_stats()))
		await done([synth])

func test_host_and_restart() -> void:
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.make_current()
	var host := AudioStreamPlayer3D.new()
	host.position = Vector3(0, 0, -2)
	root.add_child(host)
	var synth := make_synth(patch(), 6)
	synth.set_host(host)
	synth.load_shedding = false
	await mixed(synth)
	synth.restart_stream()
	await mixed(synth)
	SynthStats.set_load_limit(ALWAYS)
	var notes := hold(synth, 4)
	await wait(0.6)
	check("positional, after restart_stream(): an exempt player stays exempt", synth.get_active_voice_count() == 4, str(synth.get_stats()))
	synth.load_shedding = true
	await shed_all(synth, notes)
	check("positional: voices are shed", synth.get_active_voice_count() == 1, str(synth.get_stats()))
	synth.stop()
	synth.play()
	notes = hold(synth, 4)
	await wait(0.2)
	await shed_all(synth, notes)
	check("after stop() and play() the limit acts again", synth.get_active_voice_count() == 1, str(synth.get_stats()))
	await done([synth])
	host.queue_free()
	camera.queue_free()

# Stopped, paused and freed players leave the load the limit sees.
func test_idle_players() -> void:
	var synths: Array[AudioSynthPlayer] = [make_synth(patch()), make_synth(patch()), make_synth(patch())]
	await mixed(synths[0])
	for synth in synths:
		hold(synth, 2)
	SynthStats.set_load_limit(NEVER)
	await wait(0.4)
	var busy: float = SynthStats._get_limited_load().x
	synths[0].stop()
	synths[1].stream_paused = true
	synths[2].queue_free()
	await wait(0.6)
	var idle: float = SynthStats._get_limited_load().x
	check("stopped, paused and freed players leave the sum", busy > 0.0 and idle == 0.0, "%f, then %f" % [busy, idle])
	synths.remove_at(2)
	await done(synths)

# --- Block by block --------------------------------------------------------------
# A paused player's playback, mixed by hand: the block in which voices are shed
# is known exactly, and nothing else mixes it.

func paused(sound: SynthConfiguration, polyphony: int) -> AudioSynthPlayer:
	var synth := make_synth(sound, polyphony)
	await mixed(synth)
	synth.stream_paused = true
	await wait(0.1) # Past the block the server still mixes
	return synth

func roll(synth: AudioSynthPlayer, out: PackedVector2Array, count: int) -> void:
	var playback := synth.get_stream_playback()
	for i in count:
		out.append_array(playback.mix_audio(1.0, 512))

func voice_limit(synth: AudioSynthPlayer) -> int:
	return (synth.get_stream_playback() as SynthAudioStreamPlayback).get_voice_limit()

# Mixes under ALWAYS until p_count voices have been shed. Returns where the first
# block with a shed voice begins in r_out, and how many went in that block.
func shed_by_hand(synth: AudioSynthPlayer, r_out: PackedVector2Array, p_count: int) -> Array[int]:
	SynthStats.set_load_limit(ALWAYS)
	var at := -1
	var together := 0
	for i in 400:
		var before := synth.get_shed_note_count()
		var from := r_out.size()
		r_out.append_array(synth.get_stream_playback().mix_audio(1.0, 512))
		if at < 0 and synth.get_shed_note_count() > before:
			at = from
			together = synth.get_shed_note_count() - before
		if synth.get_shed_note_count() >= p_count:
			break
	return [at, together]

func schedule(synth: AudioSynthPlayer, note: int, pan: float) -> SynthNoteContext:
	return synth.schedule_note(note, 0.8, synth.get_mixed_frames(), -1, {"pan": pan})

func roughness_of(x: PackedVector2Array, from: int, to: int, side: int) -> float:
	var worst := 0.0
	for i in range(maxi(from, 1), mini(to, x.size() - 1)):
		worst = maxf(worst, absf(x[i + 1][side] - 2.0 * x[i][side] + x[i - 1][side]))
	return worst

func peak_of(x: PackedVector2Array, from: int, to: int, side: int) -> float:
	var worst := 0.0
	for i in range(from, to):
		worst = maxf(worst, absf(x[i][side]))
	return worst

# Several voices go in one block, and each of them fades, where it is.
func test_one_block() -> void:
	var sound := patch(4.0, [], 0.2)
	sound.reset_phase_on_note = true
	var synth: AudioSynthPlayer = await paused(sound, 8)
	# The notes to go are hard right, the one that stays hard left.
	for i in 7:
		schedule(synth, 60 + 2 * i, 1.0)
	schedule(synth, 45, -1.0)
	var out := PackedVector2Array()
	roll(synth, out, 20)
	var steady := roughness_of(out, out.size() - 2048, out.size(), 1)
	var went := shed_by_hand(synth, out, 7)
	roll(synth, out, 4)
	off()
	var at := went[0]
	check("several voices are shed in one block", at >= 0 and went[1] >= 2, "%d in the first" % went[1])
	var step := roughness_of(out, at - 64, out.size(), 1)
	check("each of them fades", step < steady * 1.5, "%f, steady %f" % [step, steady])
	# The kept note is all there is on the left, and the faded ones stay on the right.
	var left := roughness_of(out, at - 64, out.size(), 0)
	check("a panned voice fades where it is", at >= 0 and left < 0.001 and peak_of(out, out.size() - 512, out.size(), 1) == 0.0,
			"left %f, right after %f" % [left, peak_of(out, out.size() - 512, out.size(), 1)])
	await done([synth])

func echo_chain(kind: String) -> Array:
	var effect: SynthAudioEffect = ClassDB.instantiate(kind)
	return [effect]

# The next note on a shed voice sounds as on a player that never played another.
func test_no_old_echoes() -> void:
	for kind: String in ["DelayEffect", "PingPongDelay", "ReverseDelay", "MultiTapDelay", "TapeDelay",
			"FilteredDelay", "Reverb", "CombFilterDelay", "Chorus", "Flanger"]:
		var sound := patch(0.02, echo_chain(kind), 0.3)
		sound.reset_phase_on_note = true
		var renders: Array[PackedVector2Array] = []
		for used: bool in [true, false]:
			var synth: AudioSynthPlayer = await paused(sound, 2)
			var out := PackedVector2Array()
			if used:
				schedule(synth, 64, 1.0) # To be shed: the older one
				var kept := schedule(synth, 45, -1.0)
				roll(synth, out, 60)
				shed_by_hand(synth, out, 1)
				off()
				release(kept)
				roll(synth, out, 4)
				out.clear()
			schedule(synth, 57, 1.0) # The free voice: the shed one
			roll(synth, out, 60)
			renders.append(out)
			synth.queue_free()
			await process_frame
		var worst := 0.0
		var loudest_right := 0.0
		for i in mini(renders[0].size(), renders[1].size()):
			worst = maxf(worst, absf(renders[0][i].y - renders[1][i].y))
			loudest_right = maxf(loudest_right, absf(renders[1][i].y))
		check("%s: no old echoes on a shed voice" % kind, loudest_right > 0.01 and worst < 1e-5,
				"differs by %f, peak %f" % [worst, loudest_right])

# get_context() without a note_on() yet: not shed, and it sounds when it comes.
func test_waiting_notes() -> void:
	var synth: AudioSynthPlayer = await paused(patch(), 8)
	var waiting: Array[SynthNoteContext] = []
	for i in 4:
		waiting.append(synth.get_context())
	var notes := hold(synth, 4)
	var out := PackedVector2Array()
	roll(synth, out, 4)
	shed_by_hand(synth, out, 3)
	roll(synth, out, 40)
	check("notes that wait for note_on() are not shed", not true in finished(waiting) and finished(notes).count(true) == 3
			and synth.get_shed_note_count() == 3, "waiting %s, sounding %s" % [finished(waiting), finished(notes)])
	# Still limited to one voice: the note that comes late is the newest.
	waiting[0].note_on(72, 0.8)
	roll(synth, out, 4)
	check("its note_on() sounds under the limit too", not waiting[0].is_note_finished() and finished(notes).count(true) == 4,
			"%s, sounding %s" % [waiting[0].is_note_finished(), finished(notes)])
	off()
	waiting[1].note_on(76, 0.8)
	roll(synth, out, 4)
	check("and without one", not waiting[0].is_note_finished() and not waiting[1].is_note_finished()
			and waiting[1].is_note_on(), "%s" % [finished(waiting)])
	await done([synth])

func test_exempt_load() -> void:
	var lead := make_synth(patch())
	lead.load_shedding = false
	await mixed(lead)
	SynthStats.set_load_limit(NEVER)
	hold(lead, 4)
	await wait(0.4)
	var seen: Vector2 = SynthStats._get_limited_load()
	check("an exempt player's load is marked as exempt", seen.x > 0.0 and is_equal_approx(seen.x, seen.y), str(seen))
	await done([lead])

func test_pause_forgets() -> void:
	var synth: AudioSynthPlayer = await paused(patch(), 6)
	hold(synth, 6)
	var out := PackedVector2Array()
	roll(synth, out, 4)
	shed_by_hand(synth, out, 5)
	roll(synth, out, 1)
	var before := voice_limit(synth)
	SynthStats.set_load_limit(NEVER)
	await wait(0.8)
	roll(synth, out, 1)
	var after := voice_limit(synth)
	hold(synth, 6, 70)
	roll(synth, out, 2)
	check("after a pause nothing of the old limit is left", before == 1 and after == 0
			and (synth.get_stream_playback() as SynthAudioStreamPlayback).get_active_voice_count() == 6,
			"limit %d, then %d" % [before, after])
	await done([synth])

# schedule_silence() cuts the fade of a shed voice too.
func test_silence_cuts_the_fade() -> void:
	var synth: AudioSynthPlayer = await paused(patch(4.0, [], 0.3), 2)
	hold(synth, 2)
	var out := PackedVector2Array()
	roll(synth, out, 4)
	SynthStats.set_load_limit(ALWAYS)
	# The limit is set at the end of a block, and acts at the start of the next.
	for i in 400:
		roll(synth, out, 1)
		if voice_limit(synth) == 1:
			break
	synth.schedule_silence(synth.get_mixed_frames() + 16)
	var from := out.size()
	roll(synth, out, 1)
	off()
	var before := maxf(peak_of(out, from, from + 16, 0), peak_of(out, from, from + 16, 1))
	var after := maxf(peak_of(out, from + 16, out.size(), 0), peak_of(out, from + 16, out.size(), 1))
	check("schedule_silence() cuts a fading voice", synth.get_shed_note_count() == 1 and before > 0.0 and after == 0.0,
			"shed %d, %f then %f" % [synth.get_shed_note_count(), before, after])
	await done([synth])

# A freed playback gives its place in the sum back.
func test_slots() -> void:
	for i in 600:
		SynthAudioStreamPlayback.new()
	var synth := make_synth(patch(), 4)
	await mixed(synth)
	var notes := hold(synth, 4)
	await mixed(synth)
	await shed_all(synth, notes)
	check("the limit still acts after hundreds of playbacks", synth.get_active_voice_count() == 1, str(synth.get_stats()))
	await done([synth])

# --- What shedding costs ---------------------------------------------------------
# A shed voice's effects are reset on the audio thread, many voices in one block:
# that must not grow with the delay lines. Reverb's own lines are short. Compared with itself, so the machine's
# speed does not matter; writing the lines would take 24 times as long at 192 kHz.
func resets_usec(effect: SynthAudioEffect, rate: float) -> int:
	effect.set_sample_rate(rate)
	var best := 1 << 62
	for trial in 3:
		var began := Time.get_ticks_usec()
		for i in 1000:
			effect.reset()
		best = mini(best, Time.get_ticks_usec() - began)
	return best

func test_reset_time() -> void:
	for kind: String in ["DelayEffect", "PingPongDelay", "ReverseDelay", "MultiTapDelay", "TapeDelay",
			"FilteredDelay"]:
		var effect: SynthAudioEffect = ClassDB.instantiate(kind)
		var short := resets_usec(effect, 8000.0)
		var long := resets_usec(effect, 192000.0)
		check("%s: reset() takes no longer with long lines" % kind, long < short * 4 + 5000,
				"1000 resets: %d us at 8 kHz, %d us at 192 kHz" % [short, long])

# What was in an effect before a reset is gone.
func test_reset_empties() -> void:
	var context := SynthNoteContext.new()
	context.note_on(60, 1.0)
	for kind: String in ["DelayEffect", "PingPongDelay", "ReverseDelay", "MultiTapDelay", "TapeDelay",
			"FilteredDelay", "Reverb", "CombFilterDelay"]:
		var used: SynthAudioEffect = ClassDB.instantiate(kind)
		var fresh: SynthAudioEffect = ClassDB.instantiate(kind)
		var random := RandomNumberGenerator.new()
		random.seed = 3
		for i in 100000:
			used.process_sample(random.randf_range(-0.5, 0.5), context)
		used.reset()
		var worst := 0.0
		var heard_something := 0.0
		for i in 100000:
			var x := sin(i * 0.031) * 0.4 if i < 3000 else 0.0
			var expected: float = fresh.process_sample(x, context)
			worst = maxf(worst, absf(used.process_sample(x, context) - expected))
			heard_something = maxf(heard_something, absf(expected))
		check("%s: empty after reset()" % kind, worst == 0.0 and heard_something > 0.05,
				"differs by %f, peak %f" % [worst, heard_something])

# A player held to p_limit voices with nothing sounding.
func held_to(limit: int, polyphony: int) -> AudioSynthPlayer:
	var synth: AudioSynthPlayer = await paused(patch(), polyphony)
	hold(synth, polyphony)
	var out := PackedVector2Array()
	roll(synth, out, 4)
	SynthStats.set_load_limit(ALWAYS)
	for i in 400:
		roll(synth, out, 1)
		if voice_limit(synth) == limit:
			break
	# Voices come back only after half a second of sound, far more than is mixed here.
	SynthStats.set_load_limit(NEVER)
	synth.schedule_silence(synth.get_mixed_frames())
	roll(synth, out, 1)
	return synth

func note(synth: AudioSynthPlayer, pitch: int) -> SynthNoteContext:
	var context := synth.get_context()
	context.note_on(pitch, 0.8)
	return context

func test_new_notes_and_waiting_voices() -> void:
	var out := PackedVector2Array()
	for policy: int in [0, 1]: # Quietest, oldest
		var synth: AudioSynthPlayer = await held_to(1, 2)
		synth.steal_policy = policy
		var waiting := synth.get_context()
		var first := note(synth, 60)
		roll(synth, out, 2)
		var second := note(synth, 64)
		roll(synth, out, 2)
		check("policy %d: a new note takes the sounding voice, not the waiting one" % policy, voice_limit(synth) == 1
				and first.is_note_finished() and not waiting.is_note_finished() and not second.is_note_finished(),
				"limit %d, waiting %s, first %s" % [voice_limit(synth), waiting.is_note_finished(), first.is_note_finished()])
		await done([synth])

	var synth: AudioSynthPlayer = await held_to(2, 4)
	var late := synth.get_context()
	var older := note(synth, 60)
	roll(synth, out, 2)
	late.note_on(64, 0.8)
	roll(synth, out, 2)
	var newest := note(synth, 67)
	roll(synth, out, 2)
	check("a note that waited is the newest for new notes too", older.is_note_finished() and not late.is_note_finished()
			and not newest.is_note_finished(), "older %s, late %s" % [older.is_note_finished(), late.is_note_finished()])
	await done([synth])

	# The old sound holds the one voice; the new pool has nothing but a waiting one.
	synth = await held_to(1, 4)
	var old := note(synth, 60)
	roll(synth, out, 2)
	synth.configuration = patch()
	synth.steal_policy = DROP_NEW
	var fresh := synth.schedule_note(72, 0.8, synth.get_mixed_frames() + 1024, -1)
	synth.steal_policy = 0
	var waiting := synth.get_context()
	roll(synth, out, 4)
	check("a waiting voice does not count in the choice of a voice", not fresh.is_note_finished()
			and not waiting.is_note_finished(), "new %s, waiting %s, old %s" % [fresh.is_note_finished(),
			waiting.is_note_finished(), old.is_note_finished()])
	await done([synth])

# A voice that waited, was freed and got another note: that one did not wait.
func test_reused_waiting_voice() -> void:
	var out := PackedVector2Array()
	var synth: AudioSynthPlayer = await held_to(2, 4)
	synth.get_context()
	roll(synth, out, 2) # Seen waiting
	synth.schedule_silence(synth.get_mixed_frames())
	for i in 3: # Round the pool, unseen
		synth.get_context()
	synth.schedule_silence(synth.get_mixed_frames())
	var first := note(synth, 60) # On the voice that waited
	var second := note(synth, 64)
	roll(synth, out, 2)
	var third := note(synth, 67)
	roll(synth, out, 2)
	check("a voice does not stay marked as waited for its next note", first.is_note_finished()
			and not second.is_note_finished() and not third.is_note_finished(),
			"%s %s %s" % [first.is_note_finished(), second.is_note_finished(), third.is_note_finished()])
	await done([synth])

# A chord at the ceiling, however it is started, sounds within it from its first
# block on.
func test_chords_stay_within() -> void:
	for how: String in ["note_on_deferred", "note_on", "schedule_note"]:
		var synth: AudioSynthPlayer = await held_to(4, 16)
		var out := PackedVector2Array()
		var playback := synth.get_stream_playback() as SynthAudioStreamPlayback
		var most := 0
		for chord in 3:
			for i in 4:
				var pitch := 60 + 4 * chord + i
				if how == "schedule_note":
					synth.schedule_note(pitch, 0.8, synth.get_mixed_frames(), -1)
				elif how == "note_on":
					synth.get_context().note_on(pitch, 0.8)
				else:
					synth.get_context().note_on_deferred(pitch, 0.8)
			roll(synth, out, 1)
			most = maxi(most, playback.get_active_voice_count())
		check("chords by %s stay within the ceiling" % how, voice_limit(synth) == 4 and most == 4,
				"limit %d, %d voices" % [voice_limit(synth), most])
		await done([synth])

var mixing := false

func mix_on(playback: AudioStreamPlayback) -> void:
	while mixing:
		playback.mix_audio(1.0, 16)

# note_on() again on a playing note, from the main thread, while another thread
# mixes new notes in under a limit: the voices change under the choice of one.
# A mistake here crashes rather than fails.
func test_retrigger_while_mixing() -> void:
	var synth: AudioSynthPlayer = await paused(patch(), 32)
	var out := PackedVector2Array()
	hold(synth, 4)
	SynthStats.set_load_limit(ALWAYS)
	roll(synth, out, 200)
	mixing = true
	var thread := Thread.new()
	thread.start(mix_on.bind(synth.get_stream_playback()))
	var current := synth.schedule_note(60, 0.5, 0, -1)
	var notes := 0
	var until := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < until:
		var next := synth.schedule_note(62, 0.5, synth.get_mixed_frames(), -1)
		if next == null:
			OS.delay_usec(200)
			continue
		for i in 25:
			current.note_on(60, 0.5)
		current = next
		notes += 1
	mixing = false
	thread.wait_to_finish()
	check("retriggers while another thread mixes under a limit", notes > 1000, "%d notes" % notes)
	await done([synth])
