extends SceneTree
# Layered sounds (SynthLayeredConfiguration and SynthLayer), checked on rendered audio.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_layers.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const SAW := 3
const NOISE := 7
const SAVE_PATH := "user://test_layers.tres"
const CATALOG_PATH := "user://test_layers_catalog.tres"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func param(base: float, low := 0.0, high := 1.0, source: ModulationSource = null, amount := 0.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = base
	p.source = source
	p.mod_amount = amount
	return p

func adsr(attack: float, decay: float, sustain: float, release: float) -> ADSR:
	var envelope := ADSR.new()
	envelope.attack = attack
	envelope.decay = decay
	envelope.sustain_level = sustain
	envelope.release = release
	return envelope

# A plain voice with an envelope on its amplitude.
func va(wave: int, envelope: ADSR = null, level := 0.2) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	config.waveform_modulation = param(0.5)
	config.amplitude_modulation = param(0.0, 0.0, level, envelope if envelope != null else adsr(0.005, 0.02, 1.0, 0.05), 1.0)
	config.amplitude_modulation.mod_type = 2 # Absolute
	config.pitch_modulation = param(0.0, -48.0, 48.0)
	config.pulse_width_modulation = param(0.5)
	return config

func pluck() -> ResonatorSynthConfiguration:
	var config := ResonatorSynthConfiguration.new()
	config.decay = 0.4
	config.amplitude = 0.3
	return config

func chain(effects: Array) -> EffectChain:
	var result := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		result.add_effect(effect)
	return result

func low_pass(cutoff: float, source: ModulationSource = null) -> LowPassFilter:
	var filter := LowPassFilter.new()
	filter.cutoff_parameter = param(cutoff, 20.0, 20000.0, source, 1.0 if source != null else 0.0)
	filter.resonance_parameter = param(0.3)
	return filter

func delay(seconds: float, feedback: float) -> DelayEffect:
	var echo := DelayEffect.new()
	echo.delay_time_parameter = param(seconds, 0.001, 2.0)
	echo.feedback_parameter = param(feedback, 0.0, 0.95)
	echo.mix_parameter = param(0.5)
	return echo

func layer(config: SynthConfiguration, settings := {}) -> SynthLayer:
	var result := SynthLayer.new()
	result.configuration = config
	for key: String in settings:
		result.set(key, settings[key])
	return result

func layered(layers: Array) -> SynthLayeredConfiguration:
	var config := SynthLayeredConfiguration.new()
	var typed: Array[SynthLayer] = []
	typed.assign(layers)
	config.layers = typed
	return config

func render(config: SynthConfiguration, seconds := 0.5, note := 57.0, release := 0.3, block := 512, velocity := 1.0) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(config, note, velocity, seconds, release, SR, block)

func stereo(config: SynthConfiguration, seconds := 0.5) -> PackedVector2Array:
	return SynthOfflineRenderer.render_note_stereo(config, 57.0, 1.0, seconds, 0.3, SR)

func add(a: PackedFloat32Array, b: PackedFloat32Array, gain_b := 1.0) -> PackedFloat32Array:
	var out := a.duplicate()
	for i in out.size():
		out[i] += b[i] * gain_b
	return out

func difference(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	if a.size() != b.size():
		return INF
	var worst := 0.0
	for i in a.size():
		var d := absf(a[i] - b[i])
		if is_nan(d):
			return INF
		worst = maxf(worst, d)
	return worst

func peak(samples: PackedFloat32Array, from := 0.0, to := -1.0) -> float:
	var top := 0.0
	var last := samples.size() if to < 0.0 else mini(int(to * SR), samples.size())
	for i in range(int(from * SR), last):
		top = maxf(top, absf(samples[i]))
	return top

func rms(samples: PackedFloat32Array, from: float, to: float) -> float:
	var sum := 0.0
	for i in range(int(from * SR), int(to * SR)):
		sum += samples[i] * samples[i]
	return sqrt(sum / (int(to * SR) - int(from * SR)))

# From the rising zero crossings.
func frequency(samples: PackedFloat32Array, from := 0.05, to := 0.29) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i in range(int(from * SR) + 1, int(to * SR)):
		if samples[i - 1] <= 0.0 and samples[i] > 0.0:
			var at := float(i - 1) - samples[i - 1] / (samples[i] - samples[i - 1])
			if first < 0.0:
				first = at
			last = at
			count += 1
	return (count - 1) * SR / (last - first) if count > 1 else 0.0

func mono(frames: PackedVector2Array, side := 0) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i in frames.size():
		out[i] = frames[i][side]
	return out

# The largest step from one sample to the next.
func step(samples: PackedFloat32Array, from := 0.0, to := -1.0) -> float:
	var top := 0.0
	var last := samples.size() if to < 0.0 else int(to * SR)
	for i in range(maxi(int(from * SR), 1), last):
		top = maxf(top, absf(samples[i] - samples[i - 1]))
	return top

func mixer(config: SynthConfiguration, polyphony := 8) -> SynthOfflineMixer:
	var result := SynthOfflineMixer.new()
	result.init(SR)
	result.add_track(config, polyphony, 0)
	return result

func frame(seconds: float) -> int:
	return int(seconds * SR)

# Plays one note on a playback: what came out, the note and the voices left.
func play(config: SynthConfiguration, seconds: float, off := 0.1, note := 57.0, velocity := 1.0) -> Dictionary:
	var playback := SynthAudioStreamPlayback.new()
	playback.set_sample_rate(SR)
	var context := playback.queue_note_at(config, note, velocity, 0, -1 if off < 0.0 else frame(off))
	var out := PackedVector2Array()
	while out.size() < frame(seconds):
		out.append_array(playback.render_offline(mini(512, frame(seconds) - out.size())))
	return {"out": mono(out), "context": context, "voices": playback.get_active_voice_count(), "playback": playback}

func _initialize() -> void:
	test_sum()
	test_level_and_pitch()
	test_ranges()
	test_endings()
	test_names()
	test_macros_tempo_seed()
	test_voices()
	test_takeover()
	test_level_source()
	test_sound_effects()
	test_stereo_and_blocks()
	test_resources()
	test_catalog()
	test_volume_saved()
	test_note_changes()
	test_layer_effects()
	test_resonator_legato()
	await test_voice_reuse()
	await test_pitch_scale()
	print("%d failures" % failures.size())
	quit(1 if not failures.is_empty() else 0)

func test_sum() -> void:
	var a := va(SINE)
	var b := va(SAW, adsr(0.02, 0.1, 0.4, 0.2))
	b.effect_chain = chain([low_pass(1200.0)])
	var both := render(layered([layer(a), layer(b)]), 0.8)
	var alone := add(render(a, 0.8), render(b, 0.8))
	check("two layers are the sum of the two alone", difference(both, alone) < 1.0e-6 and peak(both) > 0.2, "differs by %f, peak %f" % [difference(both, alone), peak(both)])
	var c := pluck()
	var mixed := render(layered([layer(a), layer(c)]), 0.8)
	var parts := add(render(a, 0.8), render(c, 0.8))
	check("virtual analog and resonator together", difference(mixed, parts) < 1.0e-6 and difference(mixed, render(a, 0.8)) > 0.05, "differs by %f" % difference(mixed, parts))
	var four := layered([layer(va(SINE)), layer(va(SINE), {"transpose": 12}), layer(va(SINE), {"transpose": 19}), layer(va(SINE), {"transpose": 24})])
	var sum := render(va(SINE), 0.5)
	for n: float in [69.0, 76.0, 81.0]:
		sum = add(sum, render(va(SINE), 0.5, n))
	check("four layers", difference(render(four), sum) < 1.0e-5, "differs by %f" % difference(render(four), sum))
	var outer := layered([layer(a), layer(c)])
	outer.effect_chain = chain([low_pass(600.0)])
	var filtered := va(SINE)
	filtered.effect_chain = chain([low_pass(600.0)])
	var one := layered([layer(va(SINE))])
	one.effect_chain = chain([low_pass(600.0)])
	check("the outer effect chain is on the sum", difference(render(one), render(filtered)) < 1.0e-6 and difference(render(outer), mixed) > 0.01,
			"differs by %f" % difference(render(one), render(filtered)))

func test_level_and_pitch() -> void:
	var plain := render(va(SINE))
	var quiet := render(layered([layer(va(SINE), {"volume_db": -12.0})]))
	var measured := linear_to_db(rms(quiet, 0.05, 0.25) / rms(plain, 0.05, 0.25))
	check("volume_db", absf(measured + 12.0) < 0.05, "%f dB" % measured)
	var up := frequency(render(layered([layer(va(SINE), {"transpose": 12})])))
	check("transpose", absf(up - 440.0) < 0.5, "%f Hz" % up)
	var fine := frequency(render(layered([layer(va(SINE), {"transpose": 12, "detune": 50.0})])))
	check("detune", absf(fine - 440.0 * pow(2.0, 0.5 / 12.0)) < 0.5, "%f Hz" % fine)

func sounds(config: SynthConfiguration, note: float, velocity: float) -> bool:
	return peak(render(config, 0.2, note, 0.15, 512, velocity)) > 0.001

func test_ranges() -> void:
	var split := layered([layer(va(SINE), {"key_high": 59}), layer(va(SINE), {"key_low": 60, "transpose": 12})])
	var low := frequency(render(split, 0.5, 59.0))
	var high := frequency(render(split, 0.5, 60.0))
	check("a split at its border", absf(low - 246.94) < 0.5 and absf(high - 523.25) < 0.5, "%f and %f Hz" % [low, high])
	var band := layered([layer(va(SINE), {"key_low": 48, "key_high": 52})])
	check("both key borders are inside", sounds(band, 48, 1.0) and sounds(band, 52, 1.0) and not sounds(band, 47, 1.0) and not sounds(band, 53, 1.0))
	var hard := layered([layer(va(SINE), {"velocity_low": 0.5, "velocity_high": 0.75})])
	check("both velocity borders are inside", sounds(hard, 57, 0.5) and sounds(hard, 57, 0.75) and not sounds(hard, 57, 0.49) and not sounds(hard, 57, 0.76))
	var stacked := layered([layer(va(SINE)), layer(va(SAW), {"velocity_low": 0.8})])
	check("a hard hit adds a layer", difference(render(stacked, 0.3, 57.0, 0.2, 512, 0.5), render(va(SINE), 0.3, 57.0, 0.2, 512, 0.5)) < 1.0e-6
			and difference(render(stacked, 0.3), add(render(va(SINE), 0.3), render(va(SAW), 0.3))) < 1.0e-6)
	check("a disabled layer is silent", not sounds(layered([layer(va(SINE), {"enabled": false})]), 57, 1.0))
	var none := play(layered([layer(va(SINE), {"key_low": 100})]), 0.05, -1.0)
	check("a note outside every range finishes at once", none.voices == 0 and none.context.is_note_finished() and peak(none.out) == 0.0,
			"%d voices, %s" % [none.voices, none.context.get_note_state_name()])
	# A layer left out of the next note of the same voice still lets the last one ring out.
	var echo := va(SINE, adsr(0.001, 0.03, 0.0, 0.03))
	echo.effect_chain = chain([delay(0.2, 0.5)])
	var keyed := layered([layer(echo, {"key_high": 59}), layer(va(SINE, null, 0.0), {"key_low": 60})])
	var live := mixer(keyed, 1)
	live.schedule_note(0, 57, 1.0, 0, frame(0.05))
	live.schedule_note(0, 72, 1.0, frame(0.1), frame(0.15))
	var heard := mono(live.render(frame(0.5)))
	check("the last note's echo outlives a note the layer does not play", peak(heard, 0.19, 0.3) > 0.02, "%f" % peak(heard, 0.19, 0.3))

func test_endings() -> void:
	var short_and_long := layered([layer(va(SINE, adsr(0.001, 0.02, 1.0, 0.02))), layer(va(SINE, adsr(0.001, 0.02, 1.0, 0.5)), {"transpose": 7})])
	var out := render(short_and_long, 1.0, 57.0, 0.2)
	var alone := add(render(va(SINE, adsr(0.001, 0.02, 1.0, 0.02)), 1.0, 57.0, 0.2), render(va(SINE, adsr(0.001, 0.02, 1.0, 0.5)), 1.0, 64.0, 0.2))
	check("release on the note's own frame, long and short layer", difference(out, alone) < 1.0e-6 and peak(out, 0.4, 0.5) > 0.02, "differs by %f" % difference(out, alone))
	var held := play(short_and_long, 0.45, 0.2)
	check("the voice stays for the longest layer", held.voices == 1 and not held.context.is_note_finished() and peak(held.out, 0.4) > 0.02, "%d voices" % held.voices)
	var over := play(short_and_long, 1.0, 0.2)
	check("and leaves after it", over.voices == 0 and over.context.is_note_finished(), "%d voices, %s" % [over.voices, over.context.get_note_state_name()])
	var hits := play(layered([layer(va(SINE, adsr(0.001, 0.02, 0.0, 0.02))), layer(va(SINE, adsr(0.001, 0.2, 0.0, 0.02)))]), 0.5, -1.0)
	check("a held one-shot ends with its last layer", hits.voices == 0 and hits.context.is_note_finished(), hits.context.get_note_state_name())
	var tailed := va(SINE, adsr(0.001, 0.03, 0.0, 0.03))
	tailed.effect_chain = chain([delay(0.3, 0.5)])
	var ringing := play(layered([layer(tailed), layer(va(SINE, adsr(0.001, 0.03, 0.0, 0.03)))]), 0.62, 0.05)
	check("a layer's effect tail rings on", ringing.voices == 1 and peak(ringing.out, 0.59) > 0.01, "%d voices, %f" % [ringing.voices, peak(ringing.out, 0.59)])
	var done := play(layered([layer(tailed)]), 6.0, 0.05)
	check("and the voice leaves when it has", done.voices == 0 and done.context.is_note_finished(), "%d voices" % done.voices)
	# Past the five seconds after which a release is called over.
	var long := va(SINE, adsr(0.001, 0.03, 0.0, 0.03))
	long.effect_chain = chain([delay(1.0, 0.9)])
	for outer: bool in [false, true]:
		var sound := layered([layer(long)])
		if outer:
			sound.effect_chain = chain([low_pass(5000.0)])
		var late := play(sound, 7.2, 0.05)
		check("a layer's tail is not cut after 5 s" + (", outer chain" if outer else ""), late.voices == 1 and peak(late.out, 6.9) > 0.005,
				"%d voices, %f" % [late.voices, peak(late.out, 6.9)])
	var through := layered([layer(va(SINE, adsr(0.001, 0.03, 0.0, 0.03)))])
	through.effect_chain = chain([delay(0.3, 0.5)])
	var outer_echo := play(through, 0.62, 0.05)
	check("the outer chain rings out", outer_echo.voices == 1 and peak(outer_echo.out, 0.59) > 0.01, "%f" % peak(outer_echo.out, 0.59))

func test_names() -> void:
	var inner := va(SINE, adsr(0.001, 0.02, 1.0, 0.02))
	inner.effect_chain = chain([low_pass(8000.0)])
	var sound := layered([layer(inner), layer(va(SAW))])
	sound.effect_chain = chain([low_pass(18000.0)])
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	var missing: Array[String] = []
	for name: String in ["layer0.volume", "layer1.volume", "layer0.amplitude", "layer0.pitch.note", "layer0.fx0.cutoff",
			"layer0.fx0.cutoff.note", "layer1.amplitude.amount", "layer0.amplitude.source.release", "layer1.unison_detune",
			"layer0.seed", "layer0.volume.note", "fx0.cutoff", "seed", "pan", "glide"]:
		if not player.has_parameter(name):
			missing.append(name)
	check("parameter names", missing.is_empty(), str(missing))
	var wrong: Array[String] = []
	for name: String in ["layer2.volume", "layer0.nothing", "layer1.fx0.cutoff", "layer9.amplitude", "amplitude", "layer0.layer0.amplitude"]:
		if player.has_parameter(name):
			wrong.append(name)
	check("names the sound does not have", wrong.is_empty(), str(wrong))
	player.set_parameter("layer0.pitch", 5.0)
	player.set_parameter("layer1.volume", 0.5)
	check("set_parameter() reaches the layer's sound", is_equal_approx(inner.get_parameter("pitch").base_value, 5.0), str(inner.get_parameter("pitch").base_value))
	var after := render(sound)
	inner.get_parameter("pitch").base_value = 0.0
	sound.layers[1].volume_db = 0.0
	check("and the layer's volume", difference(after, render(sound)) > 0.01)
	player.free()

	# Each name against the plain sound it stands for.
	var base := layered([layer(va(SINE))])
	var expect := {"layer0.pitch.note": [12.0, "pitch.note"], "layer0.amplitude.source.attack": [0.2, "amplitude.source.attack"]}
	for name: String in expect:
		var a := mixer(base)
		a.schedule_note(0, 57, 1.0, 0, frame(0.3), {name: expect[name][0]})
		var b := mixer(va(SINE))
		b.schedule_note(0, 57, 1.0, 0, frame(0.3), {expect[name][1]: expect[name][0]})
		var x := mono(a.render(frame(0.5)))
		var y := mono(b.render(frame(0.5)))
		check("note control " + name, difference(x, y) < 1.0e-6 and difference(x, render(base)) > 0.01, "differs by %f" % difference(x, y))
	var cut := va(SAW)
	cut.effect_chain = chain([low_pass(8000.0)])
	var ramped := mixer(layered([layer(cut)]))
	var plain := mixer(cut)
	for pair: Array in [[ramped, "layer0.fx0.cutoff"], [plain, "fx0.cutoff"]]:
		pair[0].schedule_note(0, 57, 1.0, 0, frame(0.4))
		pair[0].schedule_parameter_ramp(0, pair[1], 200.0, frame(0.1), frame(0.2))
	var swept := mono(ramped.render(frame(0.5)))
	check("a ramp on a layer's effect", difference(swept, mono(plain.render(frame(0.5)))) < 1.0e-6 and difference(swept, render(cut, 0.5, 57.0, 0.4)) > 0.02)

	var live := mixer(layered([layer(va(SINE))]))
	live.schedule_note(0, 57, 1.0, 0, -1)
	live.schedule_parameter(0, "layer0.volume", 0.0, frame(0.101))
	live.schedule_parameter(0, "layer0.volume", 1.0, frame(0.2013))
	var turned := mono(live.render(frame(0.3)))
	check("layer volume is linear", peak(turned, 0.15, 0.2) < 1.0e-4 and peak(turned, 0.25) > 0.15, "%f, %f" % [peak(turned, 0.15, 0.2), peak(turned, 0.25)])
	# A sine of 220 Hz at 0.2 moves 0.0063 a sample at most.
	check("and changes without a click", step(turned, 0.05) < 0.0095, "a step of %f" % step(turned, 0.05))
	var noted := mixer(layered([layer(va(SINE))]))
	noted.schedule_note(0, 57, 1.0, 0, frame(0.1), {"layer0.volume": 0.25})
	noted.schedule_note(0, 57, 1.0, frame(0.3), frame(0.4))
	var two := mono(noted.render(frame(0.5)))
	check("a note's own layer volume ends with the note", absf(peak(two, 0.05, 0.1) - 0.05) < 0.003 and absf(peak(two, 0.35, 0.4) - 0.2) < 0.003,
			"%f, %f" % [peak(two, 0.05, 0.1), peak(two, 0.35, 0.4)])
	var panned := mixer(layered([layer(va(SINE))]))
	panned.schedule_note(0, 57, 1.0, 0, -1, {"pan": 0.0})
	var sides := panned.render(frame(0.1))
	check("pan", peak(mono(sides, 0)) > 0.2 and peak(mono(sides, 1)) < 1.0e-4)

func random_param(rate: float) -> ModulatedParameter:
	var source := SynthRandomModSource.new()
	source.rate = rate
	source.min_value = 0.02
	source.max_value = 0.3
	var p := param(0.0, 0.0, 1.0, source, 1.0)
	p.mod_type = 2
	return p

func test_macros_tempo_seed() -> void:
	var moved := va(SINE)
	var source := SynthMacroModSource.new()
	source.macro = "open"
	source.min_value = 0.02
	source.max_value = 0.4
	moved.amplitude_modulation = param(0.0, 0.0, 1.0, source, 1.0)
	moved.amplitude_modulation.mod_type = 2
	var macro := SynthMacro.new()
	macro.name = "open"
	macro.default_value = 0.5
	var sound := layered([layer(moved)])
	sound.macros = [macro]
	var by_default := peak(render(sound), 0.05, 0.25)
	check("a macro's default reaches a layer", absf(by_default - 0.21) < 0.005, "%f" % by_default)
	var turned := mixer(sound)
	turned.schedule_note(0, 57, 1.0, 0, -1)
	turned.schedule_macro(0, "open", 1.0, frame(0.1))
	var out := mono(turned.render(frame(0.4)))
	check("and a change of it", absf(peak(out, 0.3) - 0.4) < 0.01, "%f" % peak(out, 0.3))
	sound.macros = []
	moved.macros = [macro]
	check("a layer's own declaration counts when the outer sound has none", absf(peak(render(sound), 0.05, 0.25) - by_default) < 0.005, "%f" % peak(render(sound), 0.05, 0.25))

	var wobble := LFO.new()
	wobble.sync = 2 # Song
	wobble.beats = 1.0
	var pulsing := va(SINE)
	pulsing.effect_chain = chain([low_pass(2000.0)])
	pulsing.pitch_modulation = param(0.0, -12.0, 12.0, wobble, 1.0)
	var outer_tempo := layered([layer(pulsing)])
	var at_120 := SynthOfflineRenderer.render_note(outer_tempo, 57, 1.0, 1.0, -1.0, SR, 512, 120.0)
	var at_90 := SynthOfflineRenderer.render_note(outer_tempo, 57, 1.0, 1.0, -1.0, SR, 512, 90.0)
	var plain_90 := SynthOfflineRenderer.render_note(pulsing, 57, 1.0, 1.0, -1.0, SR, 512, 90.0)
	check("a tempo-synced LFO in a layer", difference(at_90, plain_90) < 1.0e-6 and difference(at_90, at_120) > 0.02, "differs by %f" % difference(at_90, plain_90))
	var changed := mixer(outer_tempo)
	var changed_plain := mixer(pulsing)
	for m: SynthOfflineMixer in [changed, changed_plain]:
		m.schedule_note(0, 57, 1.0, 0, -1)
		m.schedule_tempo(73.0, frame(0.3), -1.0)
	check("and a tempo change", difference(mono(changed.render(SR)), mono(changed_plain.render(SR))) < 1.0e-6)

	var echoing := va(SINE, adsr(0.001, 0.03, 0.0, 0.03))
	var beat_echo := delay(0.5, 0.5)
	beat_echo.delay_beats = 0.25
	echoing.effect_chain = chain([beat_echo])
	var slow := SynthOfflineRenderer.render_note(layered([layer(echoing)]), 57, 1.0, 1.0, -1.0, SR, 512, 90.0)
	var slow_plain := SynthOfflineRenderer.render_note(echoing, 57, 1.0, 1.0, -1.0, SR, 512, 90.0)
	check("a delay in beats in a layer", difference(slow, slow_plain) < 1.0e-6 and peak(slow_plain, 0.15) > 0.01, "differs by %f" % difference(slow, slow_plain))
	# Beats counted from the note's start, across a tempo change.
	wobble.sync = 1 # Note
	var from_note := mixer(layered([layer(pulsing)]))
	var from_note_plain := mixer(pulsing)
	for m: SynthOfflineMixer in [from_note, from_note_plain]:
		m.schedule_note(0, 57, 1.0, frame(0.11), -1)
		m.schedule_tempo(73.0, frame(0.4), -1.0)
	check("an LFO from the note's start in a layer", difference(mono(from_note.render(SR)), mono(from_note_plain.render(SR))) < 1.0e-6)
	var fast := SynthOfflineRenderer.render_note(layered([layer(va(SINE))]), 69, 1.0, 0.3, -1.0, 48000)
	var fast_plain := SynthOfflineRenderer.render_note(va(SINE), 69, 1.0, 0.3, -1.0, 48000)
	check("another sample rate", difference(fast, fast_plain) < 1.0e-6, "differs by %f" % difference(fast, fast_plain))

	var hiss := va(NOISE)
	hiss.effect_chain = chain([low_pass(4000.0)])
	var twice := layered([layer(hiss), layer(hiss)])
	var one := layered([layer(hiss), layer(hiss, {"enabled": false})])
	var seeded := func(config: SynthConfiguration, controls: Dictionary) -> PackedFloat32Array:
		var m := mixer(config)
		m.schedule_note(0, 57, 1.0, 0, frame(0.2), controls)
		m.schedule_note(0, 57, 1.0, frame(0.25), frame(0.45), controls)
		return mono(m.render(frame(0.5)))
	var first: PackedFloat32Array = seeded.call(twice, {"seed": 7})
	var again: PackedFloat32Array = seeded.call(twice, {"seed": 7})
	check("a seed repeats the whole note", difference(first, again) == 0.0
			and difference(first.slice(0, frame(0.2)), first.slice(frame(0.25), frame(0.45))) < 0.01
			and difference(first, seeded.call(twice, {"seed": 8})) > 0.02)
	var plain_seeded: PackedFloat32Array = seeded.call(hiss, {"seed": 7})
	check("the first layer takes the seed as it is", difference(seeded.call(one, {"seed": 7}), plain_seeded) < 1.0e-6)
	var second: PackedFloat32Array = add(first, plain_seeded, -1.0)
	check("two seeded layers have their own noise", difference(second, plain_seeded) > 0.05, "differs by %f" % difference(second, plain_seeded))
	# A layer that reads a random source: two of them must not move together.
	var random := va(SINE)
	random.amplitude_modulation = random_param(40.0)
	var random_two := render(layered([layer(random), layer(random, {"transpose": 12})]), 0.5)
	var together := add(render(random, 0.5), render(random, 0.5, 69.0))
	var random_one := render(layered([layer(random)]), 0.5)
	check("a layer keeps the sound's own time", difference(random_one, render(random, 0.5)) < 1.0e-6, "differs by %f" % difference(random_one, render(random, 0.5)))
	check("random sources of two layers differ", difference(random_two, together) > 0.08, "differs by %f" % difference(random_two, together))
	var resonators := layered([layer(random), layer(pluck())])
	check("a seed also repeats random sources", difference(seeded.call(resonators, {"seed": 3}), seeded.call(resonators, {"seed": 3})) == 0.0
			and difference(seeded.call(resonators, {"seed": 3}), seeded.call(resonators, {"seed": 4})) > 0.01)

func test_voices() -> void:
	var held := layered([layer(va(SINE)), layer(va(SINE), {"transpose": 7})])
	var stolen := mixer(held, 1)
	stolen.schedule_note(0, 57, 1.0, 0, -1)
	stolen.schedule_note(0, 40, 1.0, frame(0.1023), -1)
	var out := mono(stolen.render(frame(0.2)))
	check("a stolen voice fades every layer", stolen.get_stolen_note_count() == 1 and step(out, 0.09, 0.13) < 0.025 and peak(out, 0.15) > 0.2,
			"a step of %f" % step(out, 0.09, 0.13))
	# The note that takes the voice does not play the layer that sounds.
	var split := layered([layer(va(SINE), {"key_low": 50}), layer(va(SINE), {"key_high": 49})])
	var across := mixer(split, 1)
	across.schedule_note(0, 57, 1.0, 0, -1)
	across.schedule_note(0, 40, 1.0, frame(0.1023), -1)
	var crossed := mono(across.render(frame(0.2)))
	check("also a layer the new note does not play", step(crossed, 0.09, 0.13) < 0.025 and absf(frequency(crossed, 0.13, 0.2) - 82.41) < 0.5,
			"a step of %f, %f Hz" % [step(crossed, 0.09, 0.13), frequency(crossed, 0.13, 0.2)])
	var many := SynthAudioStreamPlayback.new()
	many.set_sample_rate(SR)
	for i in 8:
		many.queue_note_at(held, 48 + i, 0.5, i * 100, frame(0.1))
	many.render_offline(frame(0.05))
	var sounding := many.get_active_voice_count()
	many.render_offline(frame(0.5))
	check("voices return to none", sounding == 8 and many.get_active_voice_count() == 0, "%d, then %d" % [sounding, many.get_active_voice_count()])

	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var mode_name := "mono" if mode == SynthConfiguration.VOICE_MONO else "legato"
		var sound := layered([layer(va(SINE, adsr(0.05, 0.02, 1.0, 0.05))), layer(va(SINE, adsr(0.05, 0.02, 1.0, 0.05)), {"transpose": 12})])
		var plain := va(SINE, adsr(0.05, 0.02, 1.0, 0.05))
		sound.voice_mode = mode
		sound.glide_time = 0.1
		plain.voice_mode = mode
		plain.glide_time = 0.1
		var results: Array[PackedFloat32Array] = []
		for config: SynthConfiguration in [sound, plain, plain]:
			var m := mixer(config)
			var up := 12 if results.size() == 2 else 0
			m.schedule_note(0, 45 + up, 1.0, 0, frame(0.6))
			m.schedule_note(0, 52 + up, 1.0, frame(0.2), frame(0.4))
			results.append(mono(m.render(frame(0.8))))
		var expected := add(results[1], results[2])
		check(mode_name + " and glide as the two alone", difference(results[0], expected) < 1.0e-5 and peak(results[0], 0.5, 0.55) > 0.2,
				"differs by %f" % difference(results[0], expected))

func test_takeover() -> void:
	# A legato note goes on in the sound: the first note's own controls must end.
	var legato := layered([layer(va(SINE))])
	legato.voice_mode = SynthConfiguration.VOICE_LEGATO
	var m := mixer(legato)
	m.schedule_note(0, 57, 1.0, 0, frame(0.4), {"layer0.pitch.note": 12.0})
	m.schedule_note(0, 57, 1.0, frame(0.1), frame(0.3))
	var out := mono(m.render(frame(0.3)))
	check("a legato note ends the controls of the one before", absf(frequency(out, 0.02, 0.1) - 440.0) < 1.0 and absf(frequency(out, 0.15, 0.3) - 220.0) < 1.0,
			"%f then %f Hz" % [frequency(out, 0.02, 0.1), frequency(out, 0.15, 0.3)])

func test_level_source() -> void:
	# A source that reads the voice mix, in a layer and in a layer's effect.
	var source := SynthLevelModSource.new()
	source.min_value = 0.25
	source.max_value = 0.05
	var ducked := va(SINE)
	ducked.amplitude_modulation = param(0.0, 0.0, 1.0, source, 1.0)
	ducked.amplitude_modulation.mod_type = 2
	var closing := va(SAW)
	closing.effect_chain = chain([low_pass(400.0, source)])
	for config: VASynthConfiguration in [ducked, closing]:
		var out: Array[PackedFloat32Array] = []
		for sound: SynthConfiguration in [layered([layer(config)]), config]:
			var m := mixer(sound)
			m.schedule_note(0, 57, 1.0, 0, -1)
			out.append(mono(m.render(frame(0.3))))
		var unbound := render(config, 0.3, 57.0, -1.0)
		check("a level source in a layer" + ("'s effect" if config == closing else ""), difference(out[0], out[1]) < 1.0e-6,
				"differs by %f, %f" % [difference(out[0], out[1]), difference(out[0], unbound)])

func test_sound_effects() -> void:
	var sound := layered([layer(va(SINE)), layer(va(SINE), {"transpose": 12, "volume_db": -80.0})])
	var bent := mixer(sound)
	bent.schedule_note(0, 57, 1.0, 0, -1, {"pitch": 7.0})
	var hz := frequency(mono(bent.render(frame(0.3))))
	check("a pitch control bends every layer", absf(hz - 329.63) < 0.5, "%f Hz" % hz)
	var recipe := SynthSfxRecipe.new()
	recipe.configuration = sound
	recipe.note = 57
	var variation := SynthSfxVariation.new()
	variation.parameter = "layer0.pitch"
	variation.low = 0.1
	variation.high = 0.2
	recipe.variations = [variation]
	var shot: Dictionary = recipe.roll(3, 1.0, 0.5)[0]
	check("a sound effect recipe of a layered sound", shot.controls.has("pitch") and absf(shot.note + shot.controls.pitch - 57.5) < 0.001
			and shot.controls.has("seed") and shot.controls.get("layer0.pitch", 0.0) >= 0.09,
			str(shot))

func test_stereo_and_blocks() -> void:
	var wide := va(SAW)
	wide.unison = 5
	wide.unison_spread = 1.0
	var sound := layered([layer(va(SINE)), layer(wide)])
	var both := stereo(sound)
	var left := add(mono(stereo(va(SINE)), 0), mono(stereo(wide), 0))
	var right := add(mono(stereo(va(SINE)), 1), mono(stereo(wide), 1))
	check("a stereo layer makes the sound stereo", difference(mono(both, 0), left) < 1.0e-6 and difference(mono(both, 1), right) < 1.0e-6
			and difference(mono(both, 0), mono(both, 1)) > 0.01, "differs by %f and %f" % [difference(mono(both, 0), left), difference(mono(both, 1), right)])
	var filtered := layered([layer(wide)])
	filtered.effect_chain = chain([low_pass(1500.0)])
	var alone := wide.duplicate(true) as VASynthConfiguration
	alone.effect_chain = chain([low_pass(1500.0)])
	check("the outer chain keeps both sides", difference(mono(stereo(filtered), 1), mono(stereo(alone), 1)) < 1.0e-6)

	var envelope := va(SINE, adsr(0.01, 0.1, 0.3, 0.2))
	envelope.effect_chain = chain([delay(0.05, 0.4)])
	var mixed := layered([layer(envelope), layer(pluck(), {"transpose": 12}), layer(va(NOISE), {"enabled": false})])
	mixed.effect_chain = chain([low_pass(3000.0)])
	var reference := render(mixed, 0.6, 57.0, 0.3, 512)
	for block: int in [37, 256, 4096]:
		var other := render(mixed, 0.6, 57.0, 0.3, block)
		check("blocks of %d" % block, difference(reference, other) < 1.0e-5, "differs by %f" % difference(reference, other))

	var nan := va(SINE)
	nan.pitch_modulation = param(NAN, -48.0, 48.0)
	var broken := mixer(layered([layer(va(SINE)), layer(nan)]))
	broken.schedule_note(0, 57, 1.0, 0, -1)
	var survived := mono(broken.render(frame(0.4)))
	var finite := true
	for v: float in survived:
		finite = finite and is_finite(v) and absf(v) <= 1.0
	check("a bad layer is silenced as a bad voice is", finite and broken.get_non_finite_sample_count() > 0, str(broken.get_non_finite_sample_count()))

func test_resources() -> void:
	check("no layers is silence", peak(render(SynthLayeredConfiguration.new())) == 0.0)
	var empty := layered([null, SynthLayer.new(), layer(va(SINE))])
	check("empty entries are left out", difference(render(empty), render(va(SINE))) < 1.0e-6)
	var five := layered([layer(va(SINE)), layer(va(SINE)), layer(va(SINE)), layer(va(SINE)), layer(va(SAW))])
	var four := layered([layer(va(SINE)), layer(va(SINE)), layer(va(SINE)), layer(va(SINE))])
	check("a fifth layer is ignored", difference(render(five), render(four)) < 1.0e-6)
	var nested := layer(va(SINE))
	nested.configuration = four
	check("a layered sound is refused as a layer", nested.configuration is VASynthConfiguration)
	var itself := SynthLayer.new()
	var cycle := layered([itself])
	itself.configuration = cycle
	check("and no cycle can be made", itself.configuration == null and peak(render(cycle)) == 0.0)

	var saved := layered([layer(va(SINE), {"key_low": 12, "key_high": 90, "velocity_low": 0.25, "velocity_high": 0.9,
			"transpose": -12, "detune": 8.0, "volume_db": -6.0}), layer(pluck())])
	saved.effect_chain = chain([low_pass(2500.0)])
	var expected := render(saved, 0.5, 60.0, 0.3, 512, 0.8)
	var error := ResourceSaver.save(saved, SAVE_PATH)
	var loaded := ResourceLoader.load(SAVE_PATH, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthLayeredConfiguration
	check("save and load", error == OK and loaded != null and difference(expected, render(loaded, 0.5, 60.0, 0.3, 512, 0.8)) < 1.0e-6
			and loaded.layers[0].volume_db == -6.0 and loaded.layers[0].key_low == 12)
	var copy := saved.duplicate(true) as SynthLayeredConfiguration
	check("a deep duplicate", difference(expected, render(copy, 0.5, 60.0, 0.3, 512, 0.8)) < 1.0e-6)

# One voice played through by hand: the context can be changed between blocks.
func pull(playback: SynthAudioStreamPlayback, frames: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(playback.render_offline(mini(512, frames - out.size())))
	return out

# [plain, layered] renders of one held note, with p_change made after 4096 frames.
func changed_note(plain: SynthConfiguration, sound: SynthConfiguration, change: Callable, velocity := 1.0) -> Array[PackedFloat32Array]:
	var out: Array[PackedFloat32Array] = []
	for config: SynthConfiguration in [plain, sound]:
		var playback := SynthAudioStreamPlayback.new()
		playback.set_sample_rate(SR)
		var context := playback.queue_note_at(config, 57.0, velocity, 0, -1)
		var frames := pull(playback, 4096)
		change.call(context)
		frames.append_array(pull(playback, 8192))
		out.append(mono(frames))
	return out

func test_volume_saved() -> void:
	var sound := layered([layer(va(SINE))])
	var part: SynthLayer = sound.layers[0]
	var bake := SynthBake.new()
	bake.source = sound
	var before := bake.get_source_hash()
	var changes := [0]
	part.changed.connect(func() -> void: changes[0] += 1)
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	player.set_parameter("layer0.volume", 0.25)
	player.free()
	var quarter := linear_to_db(0.25)
	check("volume by name is volume_db", absf(part.volume_db - quarter) < 0.001 and changes[0] == 1, "%f dB, %d changes" % [part.volume_db, changes[0]])
	check("and the bake sees it", bake.get_source_hash() != before)
	ResourceSaver.save(sound, SAVE_PATH)
	var loaded := ResourceLoader.load(SAVE_PATH, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthLayeredConfiguration
	var copy := sound.duplicate(true) as SynthLayeredConfiguration
	for other: Array in [["saved", loaded], ["duplicated", copy]]:
		var got: SynthLayeredConfiguration = other[1]
		check("and is " + other[0], absf(got.layers[0].volume_db - quarter) < 0.001 and absf(peak(render(got), 0.05, 0.25) - 0.05) < 0.001,
				"%f dB, peak %f" % [got.layers[0].volume_db, peak(render(got), 0.05, 0.25)])
	part.volume_db = -6.0
	check("volume_db reads back", part.volume_db == -6.0, str(part.volume_db))
	var silent := AudioSynthPlayer.new()
	silent.configuration = sound
	silent.set_parameter("layer0.volume", 0.0)
	silent.free()
	ResourceSaver.save(sound, SAVE_PATH)
	loaded = ResourceLoader.load(SAVE_PATH, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthLayeredConfiguration
	check("silence by name is saved as silence", part.volume_db == -80.0 and loaded.layers[0].volume_db == -80.0 and peak(render(loaded)) == 0.0,
			"%f, %f, peak %f" % [part.volume_db, loaded.layers[0].volume_db, peak(render(loaded))])

func test_note_changes() -> void:
	var plain := va(SINE)
	var softer := changed_note(plain, layered([layer(plain)]), func(c: SynthNoteContext) -> void: c.velocity = 0.2)
	check("a change of velocity reaches a layer", difference(softer[0], softer[1]) < 1.0e-6 and absf(peak(softer[1], 0.15) - 0.04) < 0.002,
			"differs by %f, peak %f" % [difference(softer[0], softer[1]), peak(softer[1], 0.15)])
	# The ranges stay as they were at the start, and the silent note stays silent.
	var split := layered([layer(plain, {"velocity_low": 0.5}), layer(plain, {"velocity_high": 0.4, "transpose": 12})])
	var kept := changed_note(plain, split, func(c: SynthNoteContext) -> void: c.velocity = 0.2)
	check("ranges are decided at the start", difference(kept[0], kept[1]) < 1.0e-6, "differs by %f" % difference(kept[0], kept[1]))
	var other := va(SINE)
	var halves := layered([layer(plain, {"key_high": 50}), layer(other, {"key_low": 51})])
	var low := mixer(halves, 1)
	low.schedule_note(0, 45, 1.0, 0, -1)
	low.schedule_note(0, 60, 1.0, frame(0.1), -1)
	var first := mono(low.render(frame(0.3)))
	check("a left-out layer's silent note", absf(peak(first, 0.15) - 0.2) < 0.002, "%f" % peak(first, 0.15))

	var touch := ArticulationModSource.new()
	var reading := va(SINE)
	touch.max_value = 0.3
	reading.amplitude_modulation = param(0.0, 0.0, 1.0, touch, 1.0)
	reading.amplitude_modulation.mod_type = 2
	var articulated := changed_note(reading, layered([layer(reading)]), func(c: SynthNoteContext) -> void: c.articulation = 0.3)
	check("articulation reaches a layer", difference(articulated[0], articulated[1]) < 1.0e-6
			and absf(peak(articulated[1], 0.15) - peak(articulated[1], 0.02, 0.08)) > 0.05,
			"differs by %f" % difference(articulated[0], articulated[1]))

	# A new note_on() on the same context, with its trigger already taken by an
	# update of the time, as when it arrives while a block is mixed.
	# Split, so that only a note taken as new one plays the upper layer.
	var sound := layered([layer(plain, {"key_high": 59}), layer(plain, {"key_low": 60, "transpose": 12})])
	var playback := SynthAudioStreamPlayback.new()
	playback.set_sample_rate(SR)
	var context := playback.queue_note_at(sound, 57.0, 1.0, 0, -1)
	pull(playback, 4096)
	context.note_off(context.get_absolute_time())
	pull(playback, 1024)
	context.note_on(64, 1.0)
	context.update_time(context.get_absolute_time())
	var restarted := mono(pull(playback, 8192))
	check("a note_on() whose trigger was taken is not lost", not context.is_note_finished() and peak(restarted, 0.1) > 0.19
			and absf(frequency(restarted, 0.05, 0.18) - 659.26) < 2.0, "peak %f, %s" % [peak(restarted, 0.1), context.get_note_state_name()])

	var high := mixer(layered([layer(va(SINE))]))
	high.schedule_note(0, 130, 1.0, 0, -1)
	var above := mono(high.render(frame(0.1)))
	var ordinary := mixer(va(SINE))
	ordinary.schedule_note(0, 130, 1.0, 0, -1)
	check("an untouched layer plays a note above 127", difference(above, mono(ordinary.render(frame(0.1)))) < 1.0e-6 and peak(above) > 0.1,
			"%f" % peak(above))
	var bounded := mixer(layered([layer(va(SINE), {"key_high": 126})]))
	bounded.schedule_note(0, 130, 1.0, 0, -1)
	check("a border of its own still limits", peak(mono(bounded.render(frame(0.1)))) == 0.0)

func test_layer_effects() -> void:
	# A runaway that a later effect hides is reported by the chain's levels, and
	# the next note on the voice starts from a cleared chain.
	for hidden: bool in [false, true]:
		var effects := [runaway()]
		if hidden:
			effects.append(ClipDistortion.new())
		var broken := va(SINE)
		broken.effect_chain = chain(effects)
		var results: Array[PackedFloat32Array] = []
		var counts: Array[int] = []
		for config: SynthConfiguration in [broken, layered([layer(broken)])]:
			var m := mixer(config, 1)
			m.schedule_note(0, 57, 1.0, 0, frame(0.2))
			m.schedule_note(0, 57, 1.0, frame(0.4), frame(0.6))
			results.append(mono(m.render(frame(0.8))))
			counts.append(m.get_non_finite_sample_count())
		check("a runaway in a layer's effect" + (", hidden" if hidden else "") + " is reported and cleared",
				counts[1] > 0 and counts[0] == counts[1] and difference(results[0], results[1]) < 1.0e-6 and peak(results[1], 0.4, 0.41) > 0.01,
				"%s, differs by %f" % [counts, difference(results[0], results[1])])

	var wide := va(SAW)
	wide.unison = 5
	wide.unison_spread = 1.0
	wide.effect_chain = chain([low_pass(8000.0)])
	var sides: Array[PackedVector2Array] = []
	for pair: Array in [[wide, "fx0.cutoff"], [layered([layer(wide)]), "layer0.fx0.cutoff"]]:
		var m := mixer(pair[0])
		m.schedule_note(0, 57, 1.0, 0, -1)
		m.schedule_parameter(0, pair[1], 1500.0, frame(0.1))
		m.schedule_parameter_ramp(0, pair[1], 300.0, frame(0.2), frame(0.1))
		sides.append(m.render(frame(0.4)))
	for side in 2:
		check("changes of a stereo layer's effect, side %d" % side, difference(mono(sides[0], side), mono(sides[1], side)) < 1.0e-6,
				"differs by %f" % difference(mono(sides[0], side), mono(sides[1], side)))
	var mean := render(layered([layer(wide)]))
	check("the mono render of a stereo layered sound", difference(mean, render(wide)) < 1.0e-6, "differs by %f" % difference(mean, render(wide)))
	# The engine's own mono render, which scripts reach: the mean of its sides.
	var blocks: Array[PackedFloat32Array] = []
	for config: SynthConfiguration in [wide, layered([layer(wide)])]:
		var context := SynthNoteContext.new()
		context.note_on(57, 1.0)
		blocks.append(config.create_engine().process_block(4096, context, true))
	check("and its engine's", difference(blocks[0], blocks[1]) < 1.0e-6 and peak(blocks[0]) > 0.05, "differs by %f" % difference(blocks[0], blocks[1]))

	var tailed := va(SINE, adsr(0.001, 0.03, 0.0, 0.03))
	tailed.effect_chain = chain([delay(0.3, 0.5)])
	var alone := play(tailed, 0.4, 0.05)
	var inside := play(layered([layer(tailed)]), 0.4, 0.05)
	check("the note reads released while a layer's tail rings", inside.context.get_note_state() == SynthNoteContext.NOTE_STATE_RELEASED
			and inside.context.get_note_state() == alone.context.get_note_state(), inside.context.get_note_state_name())

	var whole := layered([layer(va(SINE), {"transpose": 7}), layer(va(SAW), {"transpose": -12, "volume_db": -9.0})])
	whole.effect_chain = chain([low_pass(900.0)])
	var engine := whole.create_engine()
	var voices: Array[PackedFloat32Array] = []
	for e: AudioStreamGeneratorEngine in [engine, engine.duplicate_engine()]:
		var voice := SynthVoice.new()
		voice.engine = e
		var context := voice.get_context()
		context.note_on(57, 0.8)
		voices.append(voice.process_block(4096, 0.0))
	check("duplicate() keeps the outer chain and the layers' settings", difference(voices[0], voices[1]) < 1.0e-6 and peak(voices[0]) > 0.05,
			"differs by %f" % difference(voices[0], voices[1]))

# A delay whose feedback gain is far above 1: it grows without limit.
func runaway() -> DelayEffect:
	var echo := delay(0.01, 0.5)
	echo.get_parameter("feedback").mod_max = 1.0e12
	# Far out of range within the note, and still a finite number at its end.
	echo.get_parameter("feedback").base_value = 4.0
	return echo

func test_resonator_legato() -> void:
	# A resonator cannot be taken over: legato plays as mono, with a new attack.
	var results: Array[PackedFloat32Array] = []
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var sound := layered([layer(va(SINE, adsr(0.05, 0.02, 1.0, 0.05))), layer(pluck())])
		sound.voice_mode = mode
		var m := mixer(sound)
		m.schedule_note(0, 45, 1.0, 0, frame(0.5))
		m.schedule_note(0, 52, 1.0, frame(0.2), frame(0.4))
		results.append(mono(m.render(frame(0.6))))
	check("legato with a resonator layer starts a new attack", difference(results[0], results[1]) == 0.0 and peak(results[1]) > 0.2,
			"differs by %f" % difference(results[0], results[1]))

# A player's voice is used again after its stream is restarted: nothing of the
# note it was cut off in may be left in a layer.
func test_voice_reuse() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = layered([layer(pluck())])
	player.polyphony = 1
	root.add_child(player)
	await process_frame
	# Held, so that only this test mixes.
	AudioServer.lock()
	var after: Array[PackedVector2Array] = []
	for cut: bool in [true, false]:
		if cut:
			player.restart_stream()
			player.schedule_note(45, 1.0, 0, -1)
			(player.get_stream_playback() as SynthAudioStreamPlayback).render_offline(1001)
			player.restart_stream()
		else:
			player.configuration = player.configuration # Fresh voices
			player.restart_stream()
		player.schedule_note(57, 1.0, 0, -1)
		after.append((player.get_stream_playback() as SynthAudioStreamPlayback).render_offline(2048))
	AudioServer.unlock()
	check("a restarted stream leaves nothing in a layer", difference(mono(after[0]), mono(after[1])) < 1.0e-6 and peak(mono(after[1])) > 0.05,
			"differs by %f, peak %f" % [difference(mono(after[0]), mono(after[1])), peak(mono(after[1]))])
	player.free()

func test_pitch_scale() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "Layers")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(bus, capture)
	var player := AudioSynthPlayer.new()
	player.configuration = layered([layer(va(SINE))])
	player.bus = "Layers"
	player.pitch_scale = 2.0
	root.add_child(player)
	await process_frame
	capture.clear_buffer()
	player.get_context().note_on(57, 1.0)
	var rate := AudioServer.get_mix_rate()
	var until := Time.get_ticks_msec() + 5000
	while capture.get_frames_available() < int(rate * 0.4) and Time.get_ticks_msec() < until:
		await process_frame
	var heard := mono(capture.get_buffer(capture.get_frames_available()))
	var hz := frequency(heard, 0.15, 0.35) * rate / SR if heard.size() > int(0.35 * SR) else 0.0
	check("the player's pitch_scale reaches the layers", heard.size() > int(rate * 0.35) and absf(hz - 440.0) < 2.0, "%f Hz, %d frames" % [hz, heard.size()])
	player.free()
	AudioServer.remove_bus(bus)

func test_catalog() -> void:
	var sound := layered([layer(va(SINE)), layer(va(SAW))])
	sound.layers[1].configuration.effect_chain = chain([low_pass(8000.0)])
	ResourceSaver.save(sound, CATALOG_PATH)
	var path := ProjectSettings.localize_path(ProjectSettings.globalize_path(CATALOG_PATH))
	# The catalog takes res:// and uid:// only.
	var res_path := "res://test_layers_catalog_%d.tres" % OS.get_process_id()
	ResourceSaver.save(sound, res_path)
	var catalog := CueCatalog.from_dict({"version": 1, "instruments": {"stack": {"config": res_path,
			"controls": {"lpf": {"target": "layer1.fx0.cutoff", "lo": 100, "hi": 8000}, "release": {"target": "layer0.amplitude.source.release", "lo": 0.01, "hi": 2.0}}}}})
	var problems := catalog.validate_presets()
	var config := catalog.create_configuration("stack")
	check("a layered sound in the cue catalog", catalog.errors.is_empty() and problems.is_empty() and config is SynthLayeredConfiguration
			and not catalog.is_dead_control("stack", "lpf") and not "attack" in catalog.control_names("stack"),
			str(catalog.errors) + str(problems) + str(catalog.control_names("stack")) + path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(res_path))
