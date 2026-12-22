extends SceneTree
# Output stage: clip after the gain ramp, soft clip and headroom, NaN/inf guards,
# clip and non-finite counters, denormal flushing.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_output_stage.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const KNEE := 0.75

var failures: Array[String] = []
var player: AudioSynthPlayer
var wall := 0.0
var scheduled := false
var closing := -1.0 # seconds since the player was freed

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func param(value: float) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.base_value = value
	return p

# A voice with a constant amplitude (no envelope), so levels are known exactly.
func make_config(amplitude := 1.0, wave := SINE) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	sound.amplitude_modulation = param(amplitude)
	sound.pitch_modulation = ModulatedParameter.new()
	sound.pulse_width_modulation = param(0.5)
	sound.top_waveform = wave
	sound.middle_waveform = wave
	sound.bottom_waveform = wave
	return sound

func chain_of(effect: SynthAudioEffect) -> EffectChain:
	var chain := EffectChain.new()
	chain.add_effect(effect)
	return chain

func low_pass(cutoff: float) -> LowPassFilter:
	var f := LowPassFilter.new()
	f.set_parameter("cutoff", ModulatedParameter.new())
	var c := f.get_parameter("cutoff")
	c.mod_min = 20.0
	c.mod_max = 20000.0
	c.base_value = cutoff
	f.set_parameter("resonance", param(0.0))
	return f

# `voices` held notes in unison on one track. ramps: Array of [gain, frame, ramp_frames].
# Returns [samples, mixer].
func mix(cfg: VASynthConfiguration, voices: int, frames: int, ramps := []) -> Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg)
	for i in voices:
		m.schedule_note(t, 69.0, 1.0, 0, -1)
	for r in ramps:
		m.schedule_gain_ramp(t, float(r[0]), int(r[1]), int(r[2]))
	return [m.render(frames), m]

func peak(s: PackedVector2Array, from := 0, to := -1) -> float:
	var p := 0.0
	for i in range(from, s.size() if to < 0 else to):
		p = maxf(p, maxf(absf(s[i].x), absf(s[i].y)))
	return p

func all_finite(s: PackedVector2Array) -> bool:
	for v in s:
		if not v.is_finite():
			return false
	return true

# Samples (both channels) of s whose magnitude is above 1.
func count_over(s: PackedVector2Array) -> int:
	var n := 0
	for v in s:
		n += int(absf(v.x) > 1.0) + int(absf(v.y) > 1.0)
	return n

func test_clip_and_gain() -> void:
	const N := 22050
	# One voice peaks near 1, four in unison near 4.
	var hot := make_config()
	var unison: PackedVector2Array = mix(hot, 4, N)[0]
	check("hot mix reaches full scale", peak(unison) == 1.0, "peak %f" % peak(unison))

	var one := make_config(0.5)
	var ref: PackedVector2Array = mix(one, 1, N)[0]
	var loud := mix(one, 1, N, [[4.0, 0, 0]])
	var loud_out: PackedVector2Array = loud[0]
	check("gain 4 never exceeds 1", peak(loud_out) == 1.0, "peak %f, input peak %f" % [peak(loud_out), peak(ref)])
	var ramped: PackedVector2Array = mix(one, 1, N, [[4.0, 1000, 8000]])[0]
	check("ramp to 4 never exceeds 1", peak(ramped) == 1.0, "peak %f" % peak(ramped))
	var over_hot: PackedVector2Array = mix(hot, 4, N, [[4.0, 0, 0]])[0]
	check("gain 4 on a hot mix never exceeds 1", peak(over_hot) == 1.0, "peak %f" % peak(over_hot))

	var wrong := 0
	var limited := 0
	for i in N:
		var want := clampf(ref[i].x * 4.0, -1.0, 1.0)
		wrong += int(loud_out[i].x != want)
		limited += 2 * int(absf(ref[i].x * 4.0) > 1.0)
	check("above unity the clamp follows the gain", wrong == 0, "%d samples differ from clamp(4x)" % wrong)
	var mixer: SynthOfflineMixer = loud[1]
	check("clipped counter counts limited samples", limited > 0 and mixer.get_clipped_sample_count() == limited,
			"counter %d, expected %d" % [mixer.get_clipped_sample_count(), limited])

	# At or below unity: the old order (clamp, then gain), bit for bit.
	for g: float in [1.0, 0.5, 0.25]:
		var out: PackedVector2Array = mix(hot, 4, N, [[g, 0, 0]])[0]
		var diff := 0
		for i in N:
			var x := PackedFloat32Array([unison[i].x * g])[0]
			diff += int(out[i].x != x)
		check("gain %.2f equals clamp then gain" % g, diff == 0, "%d samples differ" % diff)

	var quiet := mix(make_config(0.5), 1, N)
	var quiet_mixer: SynthOfflineMixer = quiet[1]
	check("nothing clipped, nothing counted", quiet_mixer.get_clipped_sample_count() == 0 and quiet_mixer.get_non_finite_sample_count() == 0,
			"%d / %d" % [quiet_mixer.get_clipped_sample_count(), quiet_mixer.get_non_finite_sample_count()])

	mixer = mix(one, 1, N, [[NAN, 100, 0]])[1]
	var after: PackedVector2Array = mixer.render(N)
	check("a NaN gain is ignored", all_finite(after) and peak(after) > 0.4, "peak %f" % peak(after))

func test_defaults() -> void:
	var cfg := make_config()
	check("soft_clip is off by default", cfg.soft_clip == false, str(cfg.soft_clip))
	check("headroom_db is 0 by default", cfg.headroom_db == 0.0, str(cfg.headroom_db))
	cfg.headroom_db = 99.0
	check("headroom_db clamps to 24", cfg.headroom_db == 24.0, str(cfg.headroom_db))
	cfg.headroom_db = -3.0
	check("headroom_db clamps to 0", cfg.headroom_db == 0.0, str(cfg.headroom_db))

func test_soft_clip_and_headroom() -> void:
	const N := 22050
	var quiet := make_config(0.5)
	var dry: PackedVector2Array = mix(quiet, 1, N)[0]
	quiet.soft_clip = true
	var soft: PackedVector2Array = mix(quiet, 1, N)[0]
	check("soft clip leaves low levels untouched", soft == dry and peak(dry) < KNEE, "peak %f" % peak(dry))

	# Around the knee and above: monotonic, bounded, never louder than the input.
	var hot := make_config()
	hot.soft_clip = true
	var drive := 0
	var worst_low := 0.0
	var bent := 0
	var louder := 0
	var raw := SynthOfflineRenderer.render_note_stereo(make_config(), 69.0, 1.0, float(N) / SR)
	for voices: int in [1, 4, 16]:
		var result := mix(hot, voices, N, [[4.0, 0, 0]])
		var out: PackedVector2Array = result[0]
		check("soft clip bounded, %d voices at gain 4" % voices, all_finite(out) and peak(out) <= 1.0, "peak %f" % peak(out))
		for i in N:
			var x := raw[i].x * 4.0 * voices
			var y := out[i].x
			if absf(x) <= 0.5:
				worst_low = maxf(worst_low, absf(y - x))
			elif absf(x) > KNEE + 0.01:
				bent += int(absf(y) < absf(x))
				drive += 1
			louder += int(absf(y) > absf(x) + 1.0e-4)
		var mixer: SynthOfflineMixer = result[1]
		check("soft clip counts samples over 1, %d voices" % voices, mixer.get_clipped_sample_count() > 0, str(mixer.get_clipped_sample_count()))
	check("soft clip is linear at low level", worst_low < 1.0e-4, "worst error " + String.num_scientific(worst_low))
	check("soft clip bends everything above the knee", drive > 0 and bent == drive and louder == 0, "%d of %d, %d louder" % [bent, drive, louder])

	# Slope 1 on both sides of the knee: a sine peaking just above it gives a
	# gain of 0.75..0.80 samples that the curve must barely touch.
	var near_knee := make_config(0.78)
	var clean := SynthOfflineRenderer.render_note_stereo(near_knee, 69.0, 1.0, 0.1)
	near_knee.soft_clip = true
	var shaped := SynthOfflineRenderer.render_note_stereo(near_knee, 69.0, 1.0, 0.1)
	var bend := 0.0
	for i in clean.size():
		bend = maxf(bend, absf(shaped[i].x - clean[i].x))
	check("soft clip has no kink at the knee", bend > 0.0 and bend < 0.002, "worst %f" % bend)

	var padded := make_config()
	padded.headroom_db = 6.0
	var attenuated: PackedVector2Array = mix(padded, 1, N)[0]
	var full: PackedVector2Array = mix(make_config(), 1, N)[0]
	var factor := pow(10.0, -6.0 / 20.0)
	var error := 0.0
	for i in N:
		error = maxf(error, absf(attenuated[i].x - full[i].x * factor))
	check("headroom attenuates by its dB value", error < 1.0e-6, "worst error " + String.num_scientific(error))

	# Live and offline share the stage: under full scale they give the same samples.
	padded.soft_clip = true
	var live: PackedVector2Array = mix(padded, 1, N)[0]
	var offline := SynthOfflineRenderer.render_note_stereo(padded, 69.0, 1.0, float(N) / SR)
	error = 0.0
	for i in N:
		error = maxf(error, absf(live[i].x - offline[i].x))
	check("live and offline agree", error < 1.0e-5, "worst error " + String.num_scientific(error))

func test_voice_non_finite() -> void:
	# A voice whose amplitude turns NaN for a while, behind a per-voice filter.
	var cfg := make_config(0.5)
	cfg.effect_chain = chain_of(low_pass(2000.0))
	cfg.master_effect_chain = chain_of(low_pass(5000.0))
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 69.0, 1.0, 0, -1)
	m.schedule_parameter(t, "amplitude", NAN, 4096)
	m.schedule_parameter(t, "amplitude", 0.5, 8192)
	var out := m.render(16384)
	check("NaN voice gives a finite mix", all_finite(out), "")
	check("NaN voice samples are silent", peak(out, 4096 + 1024, 8192) < 1.0e-3, "peak " + String.num_scientific(peak(out, 4096 + 1024, 8192)))
	# The filter outputs its cleared state first, so one sample per 512 frame
	# chunk after each reset is already finite.
	check("non-finite counter counts the bad voice samples", m.get_non_finite_sample_count() == 4096 - 8, str(m.get_non_finite_sample_count()))
	check("voice chain is not stuck", peak(out, 12000, 16384) > 0.1, "peak %f" % peak(out, 12000, 16384))

	# Without any chain every sample of the NaN stretch is counted exactly.
	var bare := SynthOfflineMixer.new()
	bare.init(SR)
	t = bare.add_track(make_config(0.5), 1)
	bare.schedule_note(t, 69.0, 1.0, 0, -1)
	bare.schedule_parameter(t, "amplitude", INF, 4096)
	bare.schedule_parameter(t, "amplitude", NAN, 4096)
	bare.schedule_parameter(t, "amplitude", 0.5, 8192)
	out = bare.render(16384)
	check("non-finite counter is exact", bare.get_non_finite_sample_count() == 4096 and all_finite(out), str(bare.get_non_finite_sample_count()))

func test_master_non_finite() -> void:
	# This filter is unstable near the top of its range: it runs away to inf and
	# then NaN, which would otherwise stay in its state for good.
	var cfg := make_config(0.5)
	cfg.master_effect_chain = chain_of(low_pass(20000.0))
	var result := mix(cfg, 1, SR)
	var out: PackedVector2Array = result[0]
	var mixer: SynthOfflineMixer = result[1]
	check("unstable master chain gives a finite mix", all_finite(out) and peak(out) <= 1.0, "peak %f" % peak(out))
	check("master chain non-finite samples are counted", mixer.get_non_finite_sample_count() > 0, str(mixer.get_non_finite_sample_count()))
	# The reset chain processes again: the second half is not all silence.
	check("master chain is not stuck", peak(out, SR / 2) > 0.1, "peak %f" % peak(out, SR / 2))

	var before := SynthOfflineRenderer.get_non_finite_sample_count()
	var offline := SynthOfflineRenderer.render_note_stereo(cfg, 69.0, 1.0, 1.0)
	check("offline render guards the same way", all_finite(offline) and SynthOfflineRenderer.get_non_finite_sample_count() > before,
			"%d counted" % (SynthOfflineRenderer.get_non_finite_sample_count() - before))

# A NaN in one note must leave the next ones on the same voice as they were.
func test_recovery() -> void:
	var formant := make_config(0.5, SQUARE)
	var filter := FormantFilter.new()
	filter.set_parameter("vowel_position", param(1.0))
	formant.effect_chain = chain_of(filter)
	for case: Array in [["square pitch", make_config(0.5, SQUARE), "pitch", 0.0], ["formant vowel", formant, "fx0.vowel_position", 1.0]]:
		var m := SynthOfflineMixer.new()
		m.init(SR)
		var t := m.add_track(case[1], 1)
		for k in 3:
			var value: float = NAN if k == 1 else case[3]
			m.schedule_note(t, 69.0, 1.0, k * SR, k * SR + SR / 2, {case[2]: value})
		var out := m.render(3 * SR)
		var first := peak(out, 1000, SR / 2)
		var third := peak(out, 2 * SR + 1000, 2 * SR + SR / 2)
		check(case[0] + " NaN is counted", m.get_non_finite_sample_count() > 0 and all_finite(out), str(m.get_non_finite_sample_count()))
		check(case[0] + " recovers on the next note", first > 0.01 and absf(third - first) < 0.1 * first, "peak %f then %f" % [first, third])

# The low pass runs away near the top of its range. That must not come out as
# noise, neither from the voice nor from a master tail fed by it.
func test_runaway() -> void:
	for cutoff: float in [16000.0, 20000.0]:
		var cfg := make_config(0.3)
		cfg.effect_chain = chain_of(low_pass(cutoff))
		cfg.master_effect_chain = chain_of(Reverb.new())
		var m := SynthOfflineMixer.new()
		m.init(SR)
		var t := m.add_track(cfg, 1)
		m.schedule_note(t, 69.0, 1.0, 0, SR)
		var out := m.render(3 * SR)
		var label := "runaway voice at %d Hz" % int(cutoff)
		check(label + " is counted", m.get_non_finite_sample_count() > 0, str(m.get_non_finite_sample_count()))
		var sum := 0.0
		for i in range(SR / 4, SR):
			sum += out[i].x * out[i].x
		var level := sqrt(sum / float(SR - SR / 4))
		check(label + " is muted", level < 0.05, "rms %f" % level)
		check(label + " leaves no tail", peak(out, 2 * SR) < 0.05, "peak %f" % peak(out, 2 * SR))

func test_denormals() -> void:
	# A short note into a reverb, then a long tail: it has to end in exact zeros.
	var cfg := make_config(0.5)
	var amp := param(0.0)
	amp.mod_amount = 0.5
	amp.mod_type = 2
	var adsr := ADSR.new()
	adsr.attack = 0.005
	adsr.decay = 0.05
	adsr.sustain_level = 0.0
	adsr.release = 0.01
	amp.source = adsr
	cfg.amplitude_modulation = amp
	cfg.master_effect_chain = chain_of(Reverb.new())
	var seconds := 30.0
	var out := SynthOfflineRenderer.render_note_stereo(cfg, 69.0, 1.0, seconds, 0.1)
	var n := out.size()
	check("reverb tail is audible first", peak(out, SR / 2, SR) > 0.0, "peak " + String.num_scientific(peak(out, SR / 2, SR)))
	var last_non_zero := 0
	for i in n:
		if out[i] != Vector2.ZERO:
			last_non_zero = i
	check("long reverb tail reaches exact zero", last_non_zero < n - SR, "last non-zero sample at %.1f s of %.0f s" % [float(last_non_zero) / SR, seconds])

	# The renders above flushed denormals on this thread; the state must be back.
	var tiny := 1.0e-300
	var scale := 1.0e-10
	check("float control state is restored", tiny * scale > 0.0, String.num_scientific(tiny * scale))

func _initialize() -> void:
	test_clip_and_gain()
	test_defaults()
	test_soft_clip_and_headroom()
	test_voice_non_finite()
	test_master_non_finite()
	test_recovery()
	test_runaway()
	test_denormals()

	# AudioSynthPlayer: the settings and counters reach the live playback.
	for method in ["get_late_event_count", "get_clipped_sample_count", "get_non_finite_sample_count"]:
		check("player has " + method, ClassDB.class_has_method("AudioSynthPlayer", method), "")
	player = AudioSynthPlayer.new()
	player.configuration = make_config()
	# Changed after it was assigned: the player follows the "changed" signal.
	player.configuration.headroom_db = 24.0
	root.add_child(player)

# Waits on the Dummy audio driver for the player to mix.
func _process(delta: float) -> bool:
	wall += delta
	if closing >= 0.0:
		# Give the audio server time to drop the freed player's playback.
		closing += delta
		if closing < 0.3:
			return false
		print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
		quit(0 if failures.is_empty() else 1)
		return true
	if wall > 15.0:
		check("player test finished in time", false, "clipped %d" % player.get_clipped_sample_count())
		return finish()
	if player.get_mixed_frames() == 0:
		return false
	if not scheduled:
		# 4 notes at -24 dB of headroom stay far under full scale.
		for i in 4:
			player.schedule_note(69, 1.0, player.get_mixed_frames() + 2048, -1)
		scheduled = true
		wall = 0.0
		return false
	if wall < 0.5:
		return false
	if player.configuration.headroom_db > 0.0:
		check("player applies headroom_db", player.get_clipped_sample_count() == 0, str(player.get_clipped_sample_count()))
		player.configuration.headroom_db = 0.0
		wall = 0.0
		return false
	check("player counts clipped samples", player.get_clipped_sample_count() > 0, str(player.get_clipped_sample_count()))
	check("player counts no non-finite samples", player.get_non_finite_sample_count() == 0, str(player.get_non_finite_sample_count()))
	return finish()

func finish() -> bool:
	player.stop()
	player.free()
	closing = 0.0
	return false
