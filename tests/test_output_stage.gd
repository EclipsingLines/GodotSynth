extends SceneTree
# Output stage: clip after the gain ramp, soft clip and headroom, NaN/inf and
# runaway guards, voice muting, rejected values, clip and non-finite counters,
# denormal flushing.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_output_stage.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const SUPER_SAW := 8
# Every WaveHelper wave type.
const WAVES: Array[int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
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

# Stands in for a broken effect: a delay whose feedback gain is above 1 grows without
# limit. 1.1 per 10 ms pass is about 80 dB/s, 1.0e10 per 0.1 ms overflows in one block.
func runaway(feedback: float, time := 0.01) -> DelayEffect:
	var d := DelayEffect.new()
	var fb := d.get_parameter("feedback")
	fb.mod_max = 1.0e12
	fb.base_value = feedback
	var t := d.get_parameter("delay_time")
	t.mod_min = 0.0001
	t.base_value = time
	d.get_parameter("mix").base_value = 0.5
	return d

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
	# Just above the knee the curve still rises at slope 1: no kink.
	var bent_hot := make_config()
	bent_hot.soft_clip = true
	var at_knee: PackedVector2Array = mix(bent_hot, 1, N)[0]
	var near := 0
	var slope_low := 1.0
	var slope_high := 1.0
	for i in N:
		var x := absf(raw[i].x)
		if x > KNEE + 0.004 and x < KNEE + 0.02:
			var slope := (absf(at_knee[i].x) - KNEE) / (x - KNEE)
			slope_low = minf(slope_low, slope)
			slope_high = maxf(slope_high, slope)
			near += 1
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
	check("soft clip has slope 1 at the knee, no kink",
			near > 20 and slope_low > 0.99 and slope_high < 1.01 and bend > 0.0 and bend < 0.002,
			"slope %f to %f over %d samples, worst bend %f" % [slope_low, slope_high, near, bend])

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

# A finite pitch high enough that the frequency overflows to inf.
const BAD_PITCH := 1.0e30

func wide_pitch(cfg: VASynthConfiguration) -> VASynthConfiguration:
	cfg.pitch_modulation.mod_max = 1.0e38
	return cfg

func test_voice_non_finite() -> void:
	# A voice that produces bad samples for two blocks, behind a per-voice filter.
	var cfg := wide_pitch(make_config(0.5))
	cfg.effect_chain = chain_of(low_pass(2000.0))
	cfg.master_effect_chain = chain_of(low_pass(5000.0))
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 69.0, 1.0, 0, -1)
	m.schedule_parameter(t, "pitch", BAD_PITCH, 4096)
	m.schedule_parameter(t, "pitch", 0.0, 5120)
	var out := m.render(16384)
	check("NaN voice gives a finite mix", all_finite(out), "")
	check("NaN voice samples are silent", peak(out, 4096 + 512, 5120) < 1.0e-3, "peak " + String.num_scientific(peak(out, 4096 + 512, 5120)))
	check("non-finite counter counts the bad voice samples", m.get_non_finite_sample_count() == 1024, str(m.get_non_finite_sample_count()))
	check("voice chain is not stuck", peak(out, 12000, 16384) > 0.1, "peak %f" % peak(out, 12000, 16384))

	# Without any chain.
	var bare := SynthOfflineMixer.new()
	bare.init(SR)
	t = bare.add_track(wide_pitch(make_config(0.5)), 1)
	bare.schedule_note(t, 69.0, 1.0, 0, -1)
	bare.schedule_parameter(t, "pitch", BAD_PITCH, 4096)
	bare.schedule_parameter(t, "pitch", 0.0, 5120)
	out = bare.render(16384)
	check("non-finite counter is exact", bare.get_non_finite_sample_count() == 1024 and all_finite(out), str(bare.get_non_finite_sample_count()))

func test_master_non_finite() -> void:
	# This chain runs away to inf within a block, and inf would otherwise stay in
	# its state for good.
	var cfg := make_config(0.5)
	cfg.master_effect_chain = chain_of(runaway(1.0e10, 0.0001))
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

# RMS of the left channel around its mean: a stuck oscillator (pure DC) gives 0.
func ac_rms(s: PackedVector2Array, from: int, to: int) -> float:
	var mean := 0.0
	var square := 0.0
	for i in range(from, to):
		mean += s[i].x
		square += s[i].x * s[i].x
	mean /= to - from
	return sqrt(maxf(0.0, square / (to - from) - mean * mean))

# Every waveform: four notes on one voice, only note 1 has a bad pitch.
func test_bad_pitch_recovery() -> void:
	const L := 11025
	for wave in WAVES:
		var cfg := wide_pitch(make_config(0.5, wave))
		var m := SynthOfflineMixer.new()
		m.init(SR)
		var t := m.add_track(cfg, 1)
		for k in 4:
			m.schedule_note(t, 69.0, 1.0, k * L, k * L + L / 2, {"pitch": BAD_PITCH if k == 1 else 0.0})
		var out := m.render(4 * L)
		var levels: Array[float] = []
		for k in 4:
			levels.append(ac_rms(out, k * L + 600, k * L + L / 2))
		# NOISE has no pitch of its own to compare; it only has to keep sounding.
		var back := levels[2] > 0.7 * levels[0] and levels[3] > 0.7 * levels[0]
		check("wave %d recovers from a bad pitch" % wave, levels[0] > 0.02 and levels[1] == 0.0 and back and all_finite(out),
				"AC RMS %.3f %.3f %.3f %.3f" % levels)
		if wave == SQUARE:
			# The peak of the note after the bad one is back within a tenth.
			var first := peak(out, 600, L / 2)
			var third := peak(out, 2 * L + 600, 2 * L + L / 2)
			check("square is back at its old peak", first > 0.01 and absf(third - first) < 0.1 * first, "peak %f then %f" % [first, third])
		check("wave %d counts the bad samples" % wave, m.get_non_finite_sample_count() > 0, str(m.get_non_finite_sample_count()))

# NaN pitch and pulse width, straight into the voice (process_block is unguarded,
# so this is the oscillator's own state).
func test_bad_state_direct() -> void:
	for wave in WAVES:
		for name: String in ["pitch", "pulse_width"]:
			var engine := VAOscillatorEngine.new()
			engine.set_top_waveform(wave)
			engine.set_middle_waveform(wave)
			engine.set_bottom_waveform(wave)
			var cfg := make_config(0.5, wave)
			var params := {"waveform": cfg.waveform_modulation, "amplitude": cfg.amplitude_modulation,
					"pitch": cfg.pitch_modulation, "pulse_width": cfg.pulse_width_modulation}
			for p: String in params:
				engine.set_parameter(p, params[p])
			var voice := SynthVoice.new()
			voice.set_engine(engine)
			var context: SynthNoteContext = voice.get_context()
			context.note_on(69.0, 1.0)
			var target: ModulatedParameter = params[name]
			var valid := target.base_value
			target.base_value = NAN
			var bad: PackedFloat32Array = voice.process_block(512, 0.0)
			target.base_value = valid
			var good: PackedFloat32Array = voice.process_block(512, 512.0 / SR)
			var nan := 0
			var low := 1.0
			var high := -1.0
			var finite := true
			for i in 512:
				nan += int(is_nan(bad[i]))
				finite = finite and is_finite(good[i])
				low = minf(low, good[i])
				high = maxf(high, good[i])
			check("wave %d: NaN %s marks its block and the next is normal" % [wave, name], nan == 512 and finite and high - low > 0.2,
					"%d NaN, next block %f to %f" % [nan, low, high])

	# A NaN pulse width set on the configuration is silenced and counted.
	var cfg := make_config(0.5, SQUARE)
	cfg.pulse_width_modulation.base_value = NAN
	var result := mix(cfg, 1, 2048)
	var mixer: SynthOfflineMixer = result[1]
	check("NaN pulse width is silent and counted", peak(result[0]) == 0.0 and mixer.get_non_finite_sample_count() == 2048,
			"peak %f, %d counted" % [peak(result[0]), mixer.get_non_finite_sample_count()])

	# Above the sample rate the phases stay bounded, so a later valid pitch works.
	var high := wide_pitch(make_config(0.5, SQUARE))
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(high, 1)
	m.schedule_note(t, 69.0, 1.0, 0, -1)
	m.schedule_parameter(t, "pitch", 240.0, 4096)
	m.schedule_parameter(t, "pitch", 0.0, 8192)
	var out := m.render(16384)
	check("an absurd but finite pitch does not wedge the oscillator", ac_rms(out, 12000, 16384) > 0.3, "AC RMS %f" % ac_rms(out, 12000, 16384))

func test_formant_recovery() -> void:
	var filter := FormantFilter.new()
	var vowel := filter.get_parameter("vowel_position")
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	vowel.base_value = NAN
	var poisoned := filter.process_sample(1.0, context)
	vowel.base_value = 1.0
	filter.reset()
	var energy := 0.0
	for i in 512:
		var y := filter.process_sample(sin(i * 0.1), context)
		energy += y * y
	check("FormantFilter recovers from a NaN vowel", is_nan(poisoned) and is_finite(energy) and energy > 0.0, "poisoned %f, energy after reset %f" % [poisoned, energy])

	# Three notes on one voice, straight into its own filter.
	var cfg := make_config(0.5, SQUARE)
	var engine := VAOscillatorEngine.new()
	engine.set_parameter("amplitude", cfg.amplitude_modulation)
	engine.set_effect_chain(chain_of(filter))
	var voice := SynthVoice.new()
	voice.set_engine(engine)
	var voice_context: SynthNoteContext = voice.get_context()
	var notes: Array[PackedFloat32Array] = []
	for k in 3:
		vowel.base_value = NAN if k == 1 else 1.0
		engine.reset() # As the guard does after a bad block.
		voice_context.note_on(69.0, 1.0)
		notes.append(voice.process_block(4096, 0.0))
	var levels: Array[float] = []
	var finite := true
	for note in [notes[0], notes[2]]:
		var loudest := 0.0
		for v in note:
			finite = finite and is_finite(v)
			loudest = maxf(loudest, absf(v))
		levels.append(loudest)
	check("formant vowel recovers on the next note", is_nan(notes[1][100]) and finite and levels[0] > 0.01 and absf(levels[1] - levels[0]) < 0.1 * levels[0],
			"peak %f then %f" % levels)

	# Through the mix, the same bad parameter is silenced and counted, also with a
	# later effect that could hide it.
	vowel.base_value = NAN
	for after: SynthAudioEffect in [null, ClipDistortion.new()]:
		cfg.effect_chain = chain_of(filter)
		if after:
			cfg.effect_chain.add_effect(after)
		var result := mix(cfg, 1, 4096)
		var mixer: SynthOfflineMixer = result[1]
		check("formant vowel NaN is silent and counted, %s" % ("clipped" if after else "bare"),
				mixer.get_non_finite_sample_count() > 0 and all_finite(result[0]) and peak(result[0]) == 0.0,
				"%d counted, peak %f" % [mixer.get_non_finite_sample_count(), peak(result[0])])

# Catalog bass with a delay in front of its chain. A `feedback` of 0 leaves the sound
# untouched; a huge one makes the voice run away, within its first block, in front of
# its filter and overdrive.
func bass(feedback: float, master: SynthAudioEffect = null) -> SynthConfiguration:
	var cfg: SynthConfiguration = CatalogScript.load_default().create_configuration("bass")
	var front := runaway(feedback, 0.0001)
	front.get_parameter("mix").base_value = 0.5 if feedback > 0.0 else 0.0
	var effects: Array = cfg.effect_chain.effects.duplicate()
	effects.push_front(front)
	cfg.effect_chain.effects = effects
	if master:
		cfg.master_effect_chain = chain_of(master)
	return cfg

func rms(s: PackedVector2Array, from: int, to: int) -> float:
	var square := 0.0
	for i in range(from, to):
		square += s[i].x * s[i].x
	return sqrt(square / (to - from))

func test_runaway() -> void:
	const OFF := 43 * 512
	var normal := mix_bass([[0.0, 0, OFF]], null)
	var level := rms(normal[0], 0, OFF)
	check("normal bass is audible", level > 0.05, "RMS %f" % level)
	for feedback: float in [1.0e10, 1.0e11]:
		for master: SynthAudioEffect in [null, Reverb.new(), PingPongDelay.new()]:
			var label := "feedback %s, %s" % [String.num_scientific(feedback), master.get_class() if master else "no master"]
			var result := mix_bass([[feedback, 0, OFF]], master)
			var out: PackedVector2Array = result[0]
			check("runaway voice is not loud: " + label, rms(out, 0, OFF) < level and peak(out) <= 1.0,
					"RMS %f, peak %f" % [rms(out, 0, OFF), peak(out)])
			var tail := peak(out, OFF + SR / 2)
			check("no master tail after a runaway: " + label, tail < 1.0e-3, "peak " + String.num_scientific(tail))
			var mixer: SynthOfflineMixer = result[1]
			check("runaway samples are counted: " + label, mixer.get_non_finite_sample_count() > 0, str(mixer.get_non_finite_sample_count()))

	# A plain sine voice into a master reverb, released after a second.
	for row: Array in [[100.0, 0.01], [1.0e10, 0.0001]]:
		var cfg := make_config(0.3)
		cfg.effect_chain = chain_of(runaway(row[0], row[1]))
		cfg.master_effect_chain = chain_of(Reverb.new())
		var m := SynthOfflineMixer.new()
		m.init(SR)
		var t := m.add_track(cfg, 1)
		m.schedule_note(t, 69.0, 1.0, 0, SR)
		var out := m.render(3 * SR)
		var label := "runaway sine, feedback " + String.num_scientific(row[0])
		check(label + " is counted", m.get_non_finite_sample_count() > 0, str(m.get_non_finite_sample_count()))
		var muted := rms(out, SR / 4, SR)
		check(label + " is muted", muted < 0.05, "rms %f" % muted)
		check(label + " leaves no tail", peak(out, 2 * SR) < 0.05, "peak %f" % peak(out, 2 * SR))

	# Next to a healthy note on the same player it changes nothing.
	var both: PackedVector2Array = mix_bass([[0.0, 0, OFF], [1.0e10, 0, OFF]], null)[0]
	var error := 0.0
	for i in OFF:
		error = maxf(error, absf(both[i].x - normal[0][i].x))
	check("a runaway voice leaves the others alone", error < 1.0e-6, "worst difference " + String.num_scientific(error))

	# The same voice plays the next note.
	var again: PackedVector2Array = mix_bass([[1.0e10, 0, OFF], [0.0, SR, SR + OFF]], null, 1)[0]
	var second := rms(again, SR, SR + OFF)
	check("a new note on a muted voice sounds", absf(second - level) < 0.1 * level, "RMS %f, normally %f" % [second, level])

	# Live and offline give the same samples.
	for master: SynthAudioEffect in [null, PingPongDelay.new()]:
		var live: PackedVector2Array = mix_bass([[1.0e10, 0, OFF]], master)[0]
		var offline := SynthOfflineRenderer.render_note_stereo(bass(1.0e10, master), 36.0, 0.8, float(live.size()) / SR, float(OFF) / SR)
		error = 0.0
		for i in mini(live.size(), offline.size()):
			error = maxf(error, maxf(absf(live[i].x - offline[i].x), absf(live[i].y - offline[i].y)))
		check("live and offline agree on a runaway, %s" % (master.get_class() if master else "no master"), error < 1.0e-5, "worst difference " + String.num_scientific(error))

	# A muted voice still ends and is freed.
	var playback := SynthAudioStreamPlayback.new()
	playback.set_sample_rate(SR)
	var context := playback.queue_note_at(bass(1.0e10), 36.0, 0.8, 0, OFF)
	playback.render_offline(4096)
	var held := playback.get_active_voice_count()
	for i in 16:
		playback.render_offline(SR / 2)
	check("a muted voice ends and is freed", held == 1 and context.is_note_finished() and playback.get_active_voice_count() == 0,
			"%d voices while held, %d at the end, state %s" % [held, playback.get_active_voice_count(), context.get_note_state_name()])

# A slow runaway: the climb is in the master delay lines before it is detected.
func test_slow_runaway() -> void:
	var cfg := make_config(1.0, SQUARE)
	cfg.effect_chain = chain_of(runaway(1.1))
	cfg.master_effect_chain = chain_of(PingPongDelay.new())
	var out: PackedVector2Array = mix(cfg, 1, 5 * SR)[0]
	check("slow runaway is audible first", peak(out, 0, SR) > 0.1, "peak %f" % peak(out, 0, SR))
	var tail := peak(out, 3 * SR)
	check("slow runaway leaves nothing in the master delay", tail == 0.0, "peak " + String.num_scientific(tail))
	# The offline stereo render has no hard clamp, so apply it here.
	var offline := SynthOfflineRenderer.render_note_stereo(cfg, 69.0, 1.0, 5.0)
	var error := 0.0
	for i in out.size():
		var left := clampf(offline[i].x, -1.0, 1.0)
		var right := clampf(offline[i].y, -1.0, 1.0)
		error = maxf(error, maxf(absf(out[i].x - left), absf(out[i].y - right)))
	check("live and offline agree on a slow runaway", error < 1.0e-5, "worst difference " + String.num_scientific(error))

func test_muting_threshold() -> void:
	var cfg := wide_pitch(make_config(0.5))
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 69.0, 1.0, 0, -1)
	# Two bad blocks, over a second of clean ones, two more: never muted.
	for start: int in [4096, 4096 + 2 * SR]:
		m.schedule_parameter(t, "pitch", BAD_PITCH, start)
		m.schedule_parameter(t, "pitch", 0.0, start + 1024)
	# Eight in a row: muted until the next note.
	m.schedule_parameter(t, "pitch", BAD_PITCH, 3 * SR)
	m.schedule_parameter(t, "pitch", 0.0, 3 * SR + 4096)
	m.schedule_note(t, 69.0, 1.0, 4 * SR, -1)
	var out := m.render(5 * SR)
	check("brief bad stretches far apart do not mute", peak(out, 3 * SR - 4096, 3 * SR) > 0.4, "peak %f" % peak(out, 3 * SR - 4096, 3 * SR))
	check("a voice that keeps going bad is muted", peak(out, 3 * SR + 4096, 4 * SR) == 0.0, "peak %f" % peak(out, 3 * SR + 4096, 4 * SR))
	check("its next note sounds", peak(out, 4 * SR, 5 * SR) > 0.4, "peak %f" % peak(out, 4 * SR, 5 * SR))

# Loud but stable patches must pass through untouched.
func test_hot_signals_untouched() -> void:
	const N := 22050
	var patches := {}
	for count: int in [1, 2, 3]:
		var cfg := make_config(1.0, SUPER_SAW)
		cfg.pulse_width_modulation.base_value = 0.99
		var chain := EffectChain.new()
		for i in count:
			var shelf := ShelfFilter.new()
			shelf.get_parameter("cutoff").base_value = 2000.0
			shelf.get_parameter("gain").base_value = 24.0
			chain.add_effect(shelf)
		cfg.effect_chain = chain
		patches["%d shelves at +24 dB" % count] = cfg
	var resonant := make_config(1.0, SQUARE)
	var filter := low_pass(440.0)
	filter.get_parameter("resonance").base_value = 1.0
	resonant.effect_chain = chain_of(filter)
	patches["low-pass at full resonance"] = resonant
	for label: String in patches:
		var raw := SynthOfflineRenderer.render_note(patches[label], 69.0, 1.0, float(N) / SR)
		var result := mix(patches[label], 1, N)
		var out: PackedVector2Array = result[0]
		var mixer: SynthOfflineMixer = result[1]
		var loudest := 0.0
		var wrong := 0
		for i in N:
			loudest = maxf(loudest, absf(raw[i]))
			wrong += int(out[i].x != clampf(raw[i], -1.0, 1.0))
		check("hot signal untouched: " + label, loudest > 1.0 and wrong == 0 and mixer.get_non_finite_sample_count() == 0,
				"voice peak %.1f, %d samples differ" % [loudest, wrong])

# Track with one note per entry [feedback, on, off], see bass(). Returns [samples, mixer].
func mix_bass(notes: Array, master: SynthAudioEffect, polyphony := 4) -> Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(bass(0.0, master), polyphony)
	for n: Array in notes:
		m.schedule_note(t, 36.0, 0.8, n[1], n[2], {"fx0.feedback": n[0], "fx0.mix": 0.5 if n[0] > 0.0 else 0.0})
	return [m.render(4 * SR), m]

func test_rejected_values() -> void:
	const N := 16384
	var cfg := make_config(0.5)
	var ping := PingPongDelay.new()
	var tape := TapeDelay.new()
	var chain := chain_of(ping)
	chain.add_effect(tape)
	cfg.effect_chain = chain
	var clean: PackedVector2Array = mix(cfg, 1, N)[0]
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg)
	var accepted: Array[String] = []
	for name: String in ["pitch", "pulse_width", "amplitude", "fx0.delay_time", "fx0.offset", "fx1.wow_amount"]:
		for value: float in [NAN, INF, -INF, 1.0e39]:
			if m.schedule_parameter(t, name, value, 4096):
				accepted.append("%s %f" % [name, value])
	check("schedule_parameter refuses non-finite values", accepted.is_empty(), str(accepted))
	check("schedule_gain_ramp refuses non-finite values", not m.schedule_gain_ramp(t, NAN, 4096, 0) and not m.schedule_gain_ramp(t, INF, 4096, 0), "")
	check("schedule_note refuses a non-finite note or velocity",
			not m.schedule_note(t, NAN, 1.0, 0, -1) and not m.schedule_note(t, 69.0, INF, 0, -1), "")
	m.schedule_note(t, 69.0, 1.0, 0, -1, {"pitch": NAN, "fx0.delay_time": NAN, "fx0.offset": INF, "fx1.wow_amount": NAN})
	var out := m.render(N)
	check("rejected values and controls change nothing", out == clean and peak(out) > 0.05 and m.get_non_finite_sample_count() == 0,
			"peak %f, %d non-finite" % [peak(out), m.get_non_finite_sample_count()])

# A square at A4 into a runaway with this feedback per 10 ms, then `after`.
func runaway_config(feedback: float, after: SynthAudioEffect = null, master: SynthAudioEffect = null) -> VASynthConfiguration:
	var cfg := make_config(0.5, SQUARE)
	cfg.effect_chain = chain_of(runaway(feedback))
	if after:
		cfg.effect_chain.add_effect(after)
	if master:
		cfg.master_effect_chain = chain_of(master)
	return cfg

# A saturating effect keeps the voice near full scale while the filter before it
# climbs, so only the signal between the two shows the runaway.
func test_saturated_runaway() -> void:
	for row: Array in [[1.1, "OverdriveDistortion"], [1.1, "FuzzDistortion"], [3.0, "OverdriveDistortion"],
			[1.2, "WaveShaperDistortion"], [1.1, "Chorus"], [1.1, "Flanger"], [1.1, "Phaser"]]:
		var label := "runaway %.1f then %s" % [row[0], row[1]]
		var cfg := runaway_config(row[0], ClassDB.instantiate(row[1]))
		var result := mix(cfg, 1, 12 * SR)
		var out: PackedVector2Array = result[0]
		var mixer: SynthOfflineMixer = result[1]
		check(label + " is audible first", peak(out, 0, SR / 4) > 0.1, "peak %f" % peak(out, 0, SR / 4))
		check(label + " is silent after 4 s", peak(out, 4 * SR) == 0.0, "peak %f" % peak(out, 4 * SR))
		check(label + " is counted", mixer.get_non_finite_sample_count() > 0, str(mixer.get_non_finite_sample_count()))

	# The same with a master delay: nothing of the climb stays in it.
	var echoed: PackedVector2Array = mix(runaway_config(1.1, OverdriveDistortion.new(), PingPongDelay.new()), 1, 8 * SR)[0]
	check("saturated runaway leaves nothing in the master delay", peak(echoed, 4 * SR) == 0.0, "peak " + String.num_scientific(peak(echoed, 4 * SR)))

# The same chains on the master: it is left out until the voices have stopped.
func test_master_runaway() -> void:
	var dry: PackedVector2Array = mix(make_config(0.5, SQUARE), 1, 8 * SR)[0]
	for after: String in ["", "OverdriveDistortion", "FuzzDistortion", "PingPongDelay"]:
		var label := "master runaway then " + (after if after else "nothing")
		var cfg := runaway_config(1.1)
		var chain := cfg.effect_chain
		if after:
			chain.add_effect(ClassDB.instantiate(after))
		cfg.effect_chain = null
		cfg.master_effect_chain = chain
		var result := mix(cfg, 1, 8 * SR)
		var out: PackedVector2Array = result[0]
		var mixer: SynthOfflineMixer = result[1]
		check(label + " passes the voice dry after 4 s", out.slice(4 * SR) == dry.slice(4 * SR) and mixer.get_non_finite_sample_count() > 0,
				"peak %f, %d counted" % [peak(out, 4 * SR), mixer.get_non_finite_sample_count()])

	# Once nothing is playing, the next note gets the chain again. The voice
	# needs an envelope to end after its note off.
	var cfg := runaway_config(1.1)
	cfg.master_effect_chain = cfg.effect_chain
	cfg.effect_chain = null
	var amp := param(0.0)
	amp.mod_amount = 0.5
	amp.mod_type = 2
	var adsr := ADSR.new()
	adsr.attack = 0.005
	adsr.decay = 0.005
	adsr.sustain_level = 1.0
	adsr.release = 0.01
	amp.source = adsr
	cfg.amplitude_modulation = amp
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 69.0, 1.0, 0, 5 * SR)
	m.schedule_note(t, 69.0, 1.0, 7 * SR, -1)
	var out := m.render(8 * SR)
	var first := out.slice(0, SR / 2)
	var again := out.slice(7 * SR, 7 * SR + SR / 2)
	# The dry voice peaks at 0.5: anything over that has been through the chain.
	check("a left out master chain is back for the next note",
			peak(out, 4 * SR, 5 * SR) <= 0.5 and peak(out, 6 * SR, 7 * SR) == 0.0 and peak(first) > 0.55 and peak(again) > 0.55,
			"peaks %f, dry %f, %f" % [peak(first), peak(out, 4 * SR, 5 * SR), peak(again)])

# A new note that cuts off a climbing voice must not inherit the climb, neither
# from the filter nor from the master delay.
func test_stolen_runaway() -> void:
	const AT := 3 * SR / 2
	var cfg := runaway_config(1.1, null, PingPongDelay.new())
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(cfg, 1)
	m.schedule_note(t, 69.0, 1.0, 0, -1)
	# The delay is stable at 0.3.
	m.schedule_note(t, 69.0, 1.0, AT, -1, {"fx0.feedback": 0.3})
	var out := m.render(6 * SR)
	check("the stolen voice was climbing", peak(out, SR, AT) == 1.0 and m.get_non_finite_sample_count() == 0,
			"peak %f, %d counted" % [peak(out, SR, AT), m.get_non_finite_sample_count()])

	var fresh := SynthOfflineMixer.new()
	fresh.init(SR)
	t = fresh.add_track(cfg, 1)
	fresh.schedule_note(t, 69.0, 1.0, AT, -1, {"fx0.feedback": 0.3})
	var clean := fresh.render(6 * SR)
	var error := 0.0
	for i in range(AT, out.size()):
		error = maxf(error, maxf(absf(out[i].x - clean[i].x), absf(out[i].y - clean[i].y)))
	check("the note that steals it sounds like a fresh one", error < 1.0e-5 and peak(clean, AT) > 0.1, "worst difference " + String.num_scientific(error))

# The guards count blocks. A long render block must not turn one bad stretch into
# a muted note.
func test_block_size() -> void:
	# The pitch overflows while the envelope is above zero: about 10 ms.
	var cfg := wide_pitch(make_config(0.5))
	var pitch := param(0.0)
	pitch.mod_max = 1.0e38
	pitch.mod_amount = 1.0e30
	var adsr := ADSR.new()
	adsr.attack = 0.0
	adsr.decay = 0.01
	adsr.sustain_level = 0.0
	pitch.source = adsr
	cfg.pitch_modulation = pitch
	var before := SynthOfflineRenderer.get_non_finite_sample_count()
	var small := SynthOfflineRenderer.render_note_stereo(cfg, 69.0, 1.0, 0.5, -1.0, SR, 512)
	var counted := SynthOfflineRenderer.get_non_finite_sample_count() - before
	var large := SynthOfflineRenderer.render_note_stereo(cfg, 69.0, 1.0, 0.5, -1.0, SR, 8192)
	check("a short bad stretch does not mute, whatever the block size", counted > 0 and counted < 1536 and large == small and peak(large, SR / 4) > 0.4,
			"%d counted, peak %f" % [counted, peak(large, SR / 4)])
	var slow := runaway_config(1.1, OverdriveDistortion.new(), PingPongDelay.new())
	check("a runaway renders the same in long blocks",
			SynthOfflineRenderer.render_note_stereo(slow, 69.0, 1.0, 5.0, -1.0, SR, 512) == SynthOfflineRenderer.render_note_stereo(slow, 69.0, 1.0, 5.0, -1.0, SR, 3000), "")

# NaN and inf through every registered effect, then reset(): it must be as new.
# Seen through an EffectChain, which is what gives an effect its sample rate.
func test_every_effect_recovers() -> void:
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	var names := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect"))
	names.sort()
	var tested: Array[String] = []
	var broken: Array[String] = []
	for cls: String in names:
		# MS20Filter gives NaN with its default parameters.
		if not ClassDB.can_instantiate(cls) or cls == "MS20Filter":
			continue
		var used := chain_of(ClassDB.instantiate(cls))
		var fresh := chain_of(ClassDB.instantiate(cls))
		used.set_sample_rate(SR)
		fresh.set_sample_rate(SR)
		for bad: float in [NAN, INF, -INF]:
			for i in 600:
				used.process_sample(bad if i < 300 else 0.5, context)
		used.reset()
		var same := true
		for i in 8192:
			var x := 0.5 * sin(i * 0.05)
			var y := used.process_sample(x, context)
			same = same and is_finite(y) and y == fresh.process_sample(x, context)
		tested.append(cls)
		if not same:
			broken.append(cls)
	check("every effect is as new after NaN, inf and reset()", broken.is_empty() and tested.has("Chorus") and tested.has("Flanger")
			and tested.has("Phaser") and tested.has("TapeDelay"), "%d tested, broken: %s" % [tested.size(), str(broken)])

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
	test_bad_pitch_recovery()
	test_bad_state_direct()
	test_formant_recovery()
	test_runaway()
	test_slow_runaway()
	test_muting_threshold()
	test_hot_signals_untouched()
	test_rejected_values()
	test_saturated_runaway()
	test_master_runaway()
	test_stolen_runaway()
	test_block_size()
	test_every_effect_recovers()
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
	# Every player call that reaches the audio thread refuses NaN and inf.
	var amplitude: ModulatedParameter = player.configuration.amplitude_modulation
	var before := amplitude.base_value
	player.set_parameter("amplitude", NAN)
	player.schedule_parameter("amplitude", INF, player.get_mixed_frames())
	player.schedule_gain_ramp(NAN, player.get_mixed_frames(), 0)
	check("player keeps the old value on a non-finite one", amplitude.base_value == before, "%f, was %f" % [amplitude.base_value, before])
	check("player refuses a non-finite velocity", player.schedule_note(69, NAN, player.get_mixed_frames(), -1) == null, "")
	return finish()

func finish() -> bool:
	player.stop()
	player.free()
	closing = 0.0
	return false
