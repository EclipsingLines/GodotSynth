extends SceneTree
# Where the rules of the output stage, note starts and the event queue meet: a voice
# that ran away starts its next note clean and from the attack, refused values use no
# event slot and are not held back, late events count once, and the output settings and
# reset_phase_on_note are copied, saved and applied live.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_merged_rules.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const SinkScript = preload("res://addons/godot_synth/cue/cue_live_sink.gd")

var failures: Array[String] = []
var player: AudioSynthPlayer
var capture := AudioEffectCapture.new()
var rate := 0
var captured := PackedVector2Array()
var runaway: AudioSynthPlayer
var scheduled := false
var wall := 0.0
var closing := -1.0 # seconds since the players were freed

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func param(value: float) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.base_value = value
	return p

func envelope(attack: float, decay: float, sustain: float, release: float) -> ModulatedParameter:
	var p := param(0.0)
	p.mod_amount = 0.5
	p.mod_type = 2 # absolute
	var adsr := ADSR.new()
	adsr.attack = attack
	adsr.decay = decay
	adsr.sustain_level = sustain
	adsr.release = release
	p.source = adsr
	return p

func make_config(amplitude: ModulatedParameter, wave := SINE, effects: Array = []) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	sound.amplitude_modulation = amplitude
	sound.pitch_modulation = ModulatedParameter.new()
	sound.pulse_width_modulation = param(0.5)
	sound.top_waveform = wave
	sound.middle_waveform = wave
	sound.bottom_waveform = wave
	if not effects.is_empty():
		var chain := EffectChain.new()
		for effect: SynthAudioEffect in effects:
			chain.add_effect(effect)
		sound.effect_chain = chain
	return sound

# Stands in for a broken effect: a delay whose feedback gain is above 1 grows without
# limit. 1.1 per 10 ms pass is about 80 dB/s.
func runaway_effect(feedback: float) -> DelayEffect:
	var d := delay(0.01, 0.0, 0.5)
	d.feedback_parameter.mod_max = 100.0
	d.feedback_parameter.base_value = feedback
	return d

func delay(time: float, feedback: float, wet: float) -> DelayEffect:
	var d := DelayEffect.new()
	d.delay_time_parameter.base_value = time
	d.feedback_parameter.base_value = feedback
	d.mix_parameter.base_value = wet
	return d

func boost() -> ShelfFilter:
	var shelf := ShelfFilter.new()
	var gain := ModulatedParameter.new()
	gain.mod_min = -24.0
	gain.mod_max = 48.0
	gain.base_value = 48.0
	shelf.set_parameter("gain", gain)
	return shelf

func peak(s: PackedVector2Array, from := 0, to := -1) -> float:
	var p := 0.0
	for i in range(from, s.size() if to < 0 else to):
		p = maxf(p, maxf(absf(s[i].x), absf(s[i].y)))
	return p

func max_diff(a: PackedVector2Array, b: PackedVector2Array, from: int, to: int) -> float:
	var d := 0.0
	for i in range(from, to):
		d = maxf(d, maxf(absf(a[i].x - b[i].x), absf(a[i].y - b[i].y)))
	return d

# A note that runs away, then the next one on the same (only) voice. off < 0 keeps the
# first one held, so it is stolen; otherwise it has ended before the next one.
func test_next_note_after_runaway() -> void:
	const AT := 4 * SR
	var cfg := make_config(envelope(0.05, 0.05, 0.8, 0.01), SQUARE, [runaway_effect(1.1), delay(0.2, 0.5, 0.5)])
	var fresh := SynthOfflineMixer.new()
	fresh.init(SR)
	var t := fresh.add_track(cfg, 1)
	fresh.schedule_note(t, 69.0, 1.0, AT, -1, {"fx0.feedback": 0.3})
	var clean := fresh.render(6 * SR)
	for row: Array in [["stolen", -1], ["ended", 3 * SR]]:
		var m := SynthOfflineMixer.new()
		m.init(SR)
		t = m.add_track(cfg, 1)
		m.schedule_note(t, 69.0, 1.0, 0, row[1])
		m.schedule_note(t, 69.0, 1.0, AT, -1, {"fx0.feedback": 0.3})
		var out := m.render(6 * SR)
		check("the %s note ran away" % row[0], m.get_non_finite_sample_count() > 0 and peak(out, AT - SR / 2, AT) == 0.0,
				"%d counted" % m.get_non_finite_sample_count())
		var error := max_diff(out, clean, AT, 6 * SR)
		check("after a %s runaway the next note attacks like a fresh one, delay empty" % row[0],
				error < 1.0e-5 and peak(clean, AT) > 0.1, "worst difference " + String.num_scientific(error))

# An echo far louder than the (by then silent) input is not a climbing filter: the next
# note on the voice keeps it.
func test_loud_echo_survives() -> void:
	var amplitude := envelope(0.001, 0.1, 0.0, 0.01)
	amplitude.mod_amount = 1.0
	var cfg := make_config(amplitude, SINE, [boost(), boost(), boost(), delay(0.2, 0.7, 1.0)])
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 43.0, 1.0, 0, -1)
	# During the second echo, which is over 1000 while nothing goes into the delay.
	m.schedule_note(t, 43.0, 1.0e-12, SR * 42 / 100, -1)
	var out := m.render(SR)
	var echo := peak(out, SR * 62 / 100, SR * 68 / 100)
	check("loud echoes survive a new note on the voice", echo > 0.5 and m.get_non_finite_sample_count() == 0,
			"echo peak %f" % echo)

# A runaway voice can push a stable master chain over the limit first. Muting that voice
# clears the master effects, which also takes them back.
func test_master_chain_back_after_voice_runaway() -> void:
	for effect: String in ["Flanger", "Phaser", "CombFilterDelay"]:
		var outs: Array[PackedVector2Array] = []
		for with_master in [false, true]:
			var cfg := make_config(param(0.5), SQUARE, [runaway_effect(0.3)])
			if with_master:
				var chain := EffectChain.new()
				chain.add_effect(ClassDB.instantiate(effect))
				cfg.master_effect_chain = chain
			var m := SynthOfflineMixer.new()
			m.init(SR)
			var t := m.add_track(cfg, 2)
			m.schedule_note(t, 69.0, 1.0, 0, -1, {"fx0.feedback": 0.3})
			m.schedule_note(t, 69.0, 1.0, 3 * SR, 4 * SR, {"fx0.feedback": 1.2})
			outs.append(m.render(8 * SR))
		var d := max_diff(outs[0], outs[1], 6 * SR, 8 * SR)
		check("%s on the master is back after a voice ran away" % effect, d > 0.01, "differs from dry by %f" % d)

func test_one_count_per_late_event() -> void:
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = SR
	playback.render_offline(1024)
	# Voice start, note on and note off, all behind the clock.
	playback.queue_note_at(make_config(param(0.5)), 69.0, 1.0, 0, 10)
	playback.render_offline(1024)
	playback.render_offline(1024)
	check("three late events count three", playback.get_late_event_count() == 3, str(playback.get_late_event_count()))

func test_copied_and_saved() -> void:
	var cfg := make_config(param(0.5))
	cfg.soft_clip = true
	cfg.headroom_db = 6.0
	cfg.reset_phase_on_note = true
	const PATH := "user://test_merged_rules.tres"
	var error := ResourceSaver.save(cfg, PATH)
	var loaded: VASynthConfiguration = ResourceLoader.load(PATH, "", ResourceLoader.CACHE_MODE_IGNORE) if error == OK else null
	DirAccess.remove_absolute(PATH)
	for row: Array in [["duplicated", cfg.duplicate()], ["saved and loaded", loaded]]:
		var c: VASynthConfiguration = row[1]
		check("output settings and phase reset are " + row[0],
				c != null and c.soft_clip and c.headroom_db == 6.0 and c.reset_phase_on_note, str(c))

# Under AudioServer.lock() the free slots only change through these calls.
func test_refused_values_and_slots() -> void:
	AudioServer.lock()
	var at := player.get_mixed_frames() + 100 * SR
	var free := player.get_free_event_slots()
	var late := player.get_late_event_count()
	var refused := player.schedule_note(69, NAN, at, at + 10, {"amplitude": 0.5})
	check("a refused note uses no slot and is not late", refused == null and player.get_free_event_slots() == free and player.get_late_event_count() == late,
			"%d of %d free" % [player.get_free_event_slots(), free])
	player.schedule_note(69, 0.1, at, at + 10, {"amplitude": NAN})
	check("a refused control uses no slot", free - player.get_free_event_slots() == 3, "%d used" % (free - player.get_free_event_slots()))

	# Exactly room for a note: the refused control must not make it "too big".
	while player.get_free_event_slots() > 3:
		player.schedule_gain_ramp(1.0, at, 0)
	var fits := player.schedule_note(69, 0.1, at, at + 10, {"amplitude": INF})
	check("a note with a refused control fits where the note fits", fits != null and player.get_late_event_count() == late, str(player.get_free_event_slots()))

	var sink: RefCounted = SinkScript.new()
	sink.register_player("g", "i", player)
	sink.param("g/i", "amplitude", 0.25, at)
	check("the player is full, so the param is held", sink.get_held_count() == 1, str(sink.get_held_count()))
	for frame in 3:
		sink.param("g/i", "amplitude", NAN, at + frame)
		sink.gain_ramp("g", INF, at + frame, 0)
		sink.note("g/i", 69.0, NAN, at + frame, at + frame + 10, {})
	var value: float = sink._held[0]["send"].get_bound_arguments()[1]
	check("refused values are not held and keep the good one", sink.get_held_count() == 1 and value == 0.25,
			"%d held, first value %f" % [sink.get_held_count(), value])
	AudioServer.unlock()

func _initialize() -> void:
	test_next_note_after_runaway()
	test_loud_echo_survives()
	test_master_chain_back_after_voice_runaway()
	test_one_count_per_late_event()
	test_copied_and_saved()

	rate = int(AudioServer.get_mix_rate())
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Capture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)

	# One voice, an envelope that is over well before the next note.
	player = AudioSynthPlayer.new()
	player.polyphony = 1
	var cfg := make_config(envelope(0.001, 0.05, 0.0, 0.01))
	cfg.output_bus = "Capture"
	# Envelopes on every sample, so they do not depend on where blocks fall.
	cfg.mod_update_rate = 1
	player.configuration = cfg
	# Changed after it was assigned: the pooled engine has to follow.
	cfg.reset_phase_on_note = true
	root.add_child(player)

	runaway = AudioSynthPlayer.new()
	var master := make_config(param(0.5), SQUARE)
	var chain := EffectChain.new()
	chain.add_effect(runaway_effect(2.0))
	master.master_effect_chain = chain
	runaway.configuration = master
	root.add_child(runaway)

# Waits on the Dummy audio driver for the players to mix.
func _process(delta: float) -> bool:
	wall += delta
	if closing >= 0.0:
		closing += delta
		if closing < 0.3:
			return false
		print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
		quit(0 if failures.is_empty() else 1)
		return true
	if wall > 20.0:
		check("live test finished in time", false, "%d frames captured" % captured.size())
		return finish()
	if player.get_mixed_frames() == 0 or runaway.get_mixed_frames() == 0:
		return false
	if not scheduled:
		check("a new playback has its master chain", not runaway.is_master_chain_bypassed(), "")
		runaway.schedule_note(69, 1.0, runaway.get_mixed_frames() + 1024, -1)
		capture.clear_buffer()
		AudioServer.lock()
		var at := player.get_mixed_frames() + rate / 4
		player.schedule_note(69, 1.0, at, at + rate / 4)
		# Not a whole number of periods later, so a running phase would show.
		player.schedule_note(69, 1.0, at + rate / 2 + 37, at + rate * 3 / 4)
		AudioServer.unlock()
		scheduled = true
		return false
	captured.append_array(capture.get_buffer(capture.get_frames_available()))
	if captured.size() < rate * 3 / 2:
		return false
	var first := 0
	while first < captured.size() - 1 and captured[first] == Vector2.ZERO:
		first += 1
	var second := first + rate / 2 + 37
	var d := 1.0
	if second + 1024 <= captured.size():
		d = 0.0
		for i in 1024:
			d = maxf(d, absf(captured[first + i].x - captured[second + i].x))
	check("reset_phase_on_note set on a running player applies", d < 0.001 and peak(captured) > 0.1,
			"onsets differ by %f, peak %f" % [d, peak(captured)])
	check("player says its master chain is left out", runaway.is_master_chain_bypassed(), "")
	test_refused_values_and_slots()
	return finish()

func finish() -> bool:
	player.stop()
	player.free()
	runaway.stop()
	runaway.free()
	closing = 0.0
	return false
