extends SceneTree
# Unison voices of the virtual analog engine (VASynthConfiguration.unison,
# unison_detune, unison_spread), checked on rendered audio.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_unison.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const TRIANGLE := 2
const SAW := 3
const LOG_SAW := 4
const EXP_SAW := 5
const PULSE := 6
const NOISE := 7
const SUPER_SAW := 8
const SUB_SQUARE := 9
const PULSE_TRAIN := 10
const SYNC_SAW := 13
const LEVEL := 0.2 # Amplitude of the test sounds, so that nothing clips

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

func sound(wave: int, count := 1, spread := 0.0, detune := 15.0, pulse_width := 0.5) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	config.waveform_modulation = param(0.5)
	config.amplitude_modulation = param(LEVEL)
	config.pitch_modulation = param(0.0, -48.0, 48.0)
	config.pulse_width_modulation = param(pulse_width)
	config.unison = count
	config.unison_detune = detune
	config.unison_spread = spread
	return config

func with_effect(config: VASynthConfiguration, effect: SynthAudioEffect) -> VASynthConfiguration:
	var chain := EffectChain.new()
	chain.add_effect(effect)
	config.effect_chain = chain
	return config

func low_pass(cutoff: float, source: ModulationSource = null, amount := 0.0) -> LowPassFilter:
	var filter := LowPassFilter.new()
	filter.cutoff_parameter = param(cutoff, 20.0, 20000.0, source, amount)
	filter.resonance_parameter = param(0.3)
	return filter

func render(config: SynthConfiguration, seconds := 1.0, note := 69.0, release := -1.0, block := 512) -> PackedVector2Array:
	return SynthOfflineRenderer.render_note_stereo(config, note, 1.0, seconds, release, SR, block)

# side: 0 left, 1 right, 2 their mean.
func side(frames: PackedVector2Array, which: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i in frames.size():
		out[i] = frames[i].x if which == 0 else frames[i].y if which == 1 else 0.5 * (frames[i].x + frames[i].y)
	return out

func power(samples: PackedFloat32Array, from := 0, to := -1) -> float:
	var sum := 0.0
	var last := samples.size() if to < 0 else to
	for i in range(from, last):
		sum += samples[i] * samples[i]
	return sum / maxi(last - from, 1)

# The mean of the two sides' powers.
func loudness(frames: PackedVector2Array, from := 0) -> float:
	return 0.5 * (power(side(frames, 0), from) + power(side(frames, 1), from))

func db(ratio: float) -> float:
	return 10.0 * log(maxf(ratio, 1.0e-20)) / log(10.0)

func peak(frames: PackedVector2Array) -> float:
	var top := 0.0
	for frame in frames:
		top = maxf(top, maxf(absf(frame.x), absf(frame.y)))
	return top

func step(frames: PackedVector2Array, from := 1, to := -1) -> float:
	var top := 0.0
	for i in range(maxi(from, 1), frames.size() if to < 0 else to):
		var d := frames[i] - frames[i - 1]
		top = maxf(top, maxf(absf(d.x), absf(d.y)))
	return top

func finite(frames: PackedVector2Array) -> bool:
	for frame in frames:
		if not (is_finite(frame.x) and is_finite(frame.y)):
			return false
	return true

# Amplitude of one frequency, through a Hann window.
func tone(samples: PackedFloat32Array, frequency: float) -> float:
	var n := samples.size()
	var w := TAU * frequency / SR
	var coefficient := 2.0 * cos(w)
	var s1 := 0.0
	var s2 := 0.0
	for i in n:
		var s := samples[i] * (0.5 - 0.5 * cos(TAU * i / n)) + coefficient * s1 - s2
		s2 = s1
		s1 = s
	return 4.0 * sqrt(maxf(s1 * s1 + s2 * s2 - coefficient * s1 * s2, 0.0)) / n

func test_partials() -> void:
	for count in range(2, 8):
		# 100 cents on 880 Hz: at least 16 Hz between two copies, over 2 s.
		var out := side(render(sound(SINE, count, 0.0, 100.0), 2.0, 81.0), 2)
		var expected := LEVEL / sqrt(count)
		var ok := true
		var detail := ""
		var previous := 0.0
		for i in count:
			var cents := 100.0 * (-1.0 + 2.0 * i / (count - 1))
			var frequency := 880.0 * pow(2.0, cents / 1200.0)
			var found := tone(out, frequency)
			if absf(found - expected) > 0.03 * expected:
				ok = false
				detail += " %.1f Hz: %f, expected %f;" % [frequency, found, expected]
			if i > 0:
				var between := tone(out, 0.5 * (frequency + previous))
				if between > 0.15 * expected:
					ok = false
					detail += " %f between %.1f and %.1f Hz;" % [between, previous, frequency]
			previous = frequency
		check("partials: %d copies, evenly spaced around the note" % count, ok, detail)
	var one := side(render(sound(SINE, 1, 0.0, 100.0), 2.0, 81.0), 2)
	check("partials: one copy is the note", absf(tone(one, 880.0) - LEVEL) < 0.01 * LEVEL, str(tone(one, 880.0)))
	var slot := side(render(sound(SUB_SQUARE, 3, 0.0, 100.0), 2.0, 81.0), 2)
	var ratio := pow(2.0, 100.0 / 1200.0)
	var subs := [tone(slot, 440.0 / ratio), tone(slot, 440.0), tone(slot, 440.0 * ratio)]
	check("partials: sub square copies an octave below", subs.min() > 0.5 * LEVEL, str(subs))
	var pitched := sound(SINE, 3, 0.0, 100.0)
	pitched.pitch_modulation.base_value = 12.0
	var up := side(render(pitched, 2.0, 69.0), 2)
	check("partials: copies follow pitch modulation", tone(up, 880.0 * ratio) > 0.5 * LEVEL / sqrt(3.0), str(tone(up, 880.0 * ratio)))
	# Noise and the super saw stay single.
	for wave: int in [NOISE, SUPER_SAW]:
		var alone := loudness(render(sound(wave), 1.0))
		var stacked := render(sound(wave, 7, 1.0, 50.0), 1.0)
		var same := true
		for frame in stacked:
			same = same and frame.x == frame.y
		check("waveform %d stays single, in the middle" % wave, same and absf(db(loudness(stacked) / alone)) < 0.3,
				"%s, %.2f dB" % [same, db(loudness(stacked) / alone)])

func test_loudness() -> void:
	var cases := [[SINE, 0.5], [SINE, 0.2], [SQUARE, 0.5], [TRIANGLE, 0.5], [SAW, 0.5], [SAW, 0.2], [PULSE, 0.2],
			[LOG_SAW, 0.3], [EXP_SAW, 0.3], [PULSE_TRAIN, 0.4], [SUB_SQUARE, 0.3], [SYNC_SAW, 0.3]]
	for entry: Array in cases:
		var single := loudness(render(sound(entry[0], 1, 0.0, 15.0, entry[1]), 3.0, 57.0))
		var worst := 0.0
		var highest := 0.0
		var single_peak := peak(render(sound(entry[0], 1, 0.0, 15.0, entry[1]), 0.5, 57.0))
		var peaks_ok := true
		for count in range(2, 8):
			var frames := render(sound(entry[0], count, 0.0, 15.0, entry[1]), 3.0, 57.0)
			var off := db(loudness(frames) / single)
			if absf(off) > absf(worst):
				worst = off
			highest = peak(frames) / single_peak
			# A lopsided wave (a mean away from 0) may reach up to twice as far.
			var lopsided: bool = entry[0] not in [SINE, TRIANGLE, SAW] and not (entry[0] == SQUARE and entry[1] == 0.5)
			peaks_ok = peaks_ok and highest <= sqrt(count) * (2.0 if lopsided else 1.15)
		check("loudness: waveform %d at pulse width %.1f, 2 to 7 copies" % [entry[0], entry[1]], absf(worst) < 1.0, "%.2f dB" % worst)
		check("peaks: waveform %d at pulse width %.1f, bounded" % [entry[0], entry[1]], peaks_ok, str(highest))
	for count in [2, 5, 7]:
		var mono := loudness(render(sound(SAW, count, 0.0), 3.0, 57.0))
		for spread in [0.3, 1.0]:
			var off := db(loudness(render(sound(SAW, count, spread), 3.0, 57.0)) / mono)
			check("loudness: %d copies, the same at spread %.1f" % [count, spread], absf(off) < 0.25, "%.2f dB" % off)
	# The first samples are no hole and no spike. Without detune the phases stay as
	# they start, and the fundamentals add up as unrelated ones do.
	for count in range(2, 8):
		var held := db(loudness(render(sound(SINE, count, 0.0, 0.0), 0.5, 69.0)) / (LEVEL * LEVEL * 0.5))
		var start := db(power(side(render(sound(SINE, count, 0.0, 15.0), 0.01, 69.0), 2)) / (LEVEL * LEVEL * 0.5))
		check("start: %d copies neither peak nor cancel" % count, absf(held) < 0.1 and absf(start) < 2.0, "%.2f dB, %.2f dB" % [held, start])

func test_stereo() -> void:
	for count in [2, 3, 7]:
		var mono := render(sound(SAW, count, 0.0), 2.0, 57.0)
		var equal := true
		for frame in mono:
			equal = equal and frame.x == frame.y
		check("stereo: %d copies at spread 0 are the same on both sides" % count, equal)
		var wide := render(sound(SAW, count, 1.0), 3.0, 57.0)
		var left := side(wide, 0)
		var right := side(wide, 1)
		var lean := db(power(left) / power(right))
		check("stereo: %d copies are balanced" % count, absf(lean) < 0.5, "%.2f dB" % lean)
		var both := 0.0
		for frame in wide:
			both += frame.x * frame.y
		var correlation := both / wide.size() / sqrt(power(left) * power(right))
		check("stereo: %d copies are apart at spread 1" % count, correlation < 0.75, str(correlation))
		var folded := db(power(side(wide, 2)) / loudness(mono))
		check("stereo: %d copies keep their level in mono" % count, folded > -3.2 and folded < 0.3, "%.2f dB" % folded)
	# The outermost copies are hard left and right: with two, each side has one.
	var two := render(sound(SINE, 2, 1.0, 100.0), 2.0, 81.0)
	var low := 880.0 * pow(2.0, -100.0 / 1200.0)
	var high := 880.0 * pow(2.0, 100.0 / 1200.0)
	check("stereo: the lowest copy is left, the highest right",
			tone(side(two, 0), low) > 0.9 * LEVEL and tone(side(two, 0), high) < 0.02 * LEVEL
			and tone(side(two, 1), high) > 0.9 * LEVEL and tone(side(two, 1), low) < 0.02 * LEVEL,
			str([tone(side(two, 0), low), tone(side(two, 0), high), tone(side(two, 1), high)]))
	var config := sound(SAW, 5, 1.0)
	var mean := SynthOfflineRenderer.render_note(config, 57, 1.0, 0.5, -1.0, SR)
	var stereo := side(render(config, 0.5, 57.0), 2)
	var apart := 0.0
	for i in mean.size():
		apart = maxf(apart, absf(mean[i] - stereo[i]))
	check("stereo: render_note is the mean of the two sides", mean.size() == stereo.size() and apart < 1.0e-6, str(apart))

func test_single_unchanged() -> void:
	var plain := sound(SAW)
	var set_up := sound(SAW, 1, 1.0, 70.0)
	check("one copy: detune and spread change nothing", render(plain, 0.5) == render(set_up, 0.5))
	var seven := sound(SAW, 7)
	check("seven copies differ from one", render(seven, 0.5) != render(plain, 0.5))

func test_blocks_and_live() -> void:
	var config := with_effect(sound(SAW, 5, 0.8), low_pass(2000.0, lfo(3.0), 1000.0))
	config.unison_spread_modulation = param(0.5, 0.0, 1.0, lfo(4.0), 0.4)
	config.unison_detune_modulation = param(20.0, 0.0, 100.0, lfo(2.0), 10.0)
	var whole := render(config, 0.6, 57.0, 0.4, 512)
	check("blocks: the same in blocks of 37 samples", render(config, 0.6, 57.0, 0.4, 37) == whole)
	var still := sound(SAW, 5, 0.8)
	var moving := config
	check("modulation: an LFO moves spread and detune", moving != still and render(moving, 0.6, 57.0) != render(still, 0.6, 57.0))
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, 4)
	mixer.schedule_note(track, 57, 1.0, 0, int(0.4 * SR))
	var live := mixer.render(int(0.6 * SR))
	var apart := 0.0
	for i in mini(live.size(), whole.size()):
		apart = maxf(apart, (live[i] - whole[i]).length())
	check("live: the mixer plays what the offline renderer does", live.size() == whole.size() and apart < 1.0e-5, str(apart))

func lfo(rate: float) -> LFO:
	var source := LFO.new()
	source.rate = rate
	return source

func play(config: SynthConfiguration, notes: Array, seconds: float, changes: Array = [], polyphony := 4) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, polyphony)
	for note: Array in notes: # [note, on seconds, off seconds, controls]
		mixer.schedule_note(track, note[0], 1.0, int(note[1] * SR), int(note[2] * SR), note[3] if note.size() > 3 else {})
	for change: Array in changes: # [name, value, seconds, ramp seconds]
		if change.size() > 3:
			mixer.schedule_parameter_ramp(track, change[0], change[1], int(change[2] * SR), int(change[3] * SR))
		else:
			mixer.schedule_parameter(track, change[0], change[1], int(change[2] * SR))
	var out := mixer.render(int(seconds * SR))
	if mixer.get_non_finite_sample_count() > 0:
		out.append(Vector2(NAN, NAN))
	return out

func test_no_clicks() -> void:
	# A low sine, where a jump in level would stand far above the waveform's own steps.
	var calm := play(sound(SINE, 3, 1.0, 15.0), [[45, 0.0, 1.0]], 1.0)
	var own := step(calm)
	# Many jumps, so that some fall where the copies are far from zero.
	var jumps: Array = []
	for i in 16:
		jumps.append(["unison_spread", float(i % 2 == 0), 0.2 + i * 0.0317])
	jumps.append(["unison_spread", 1.0, 0.8, 0.05])
	var spread := play(sound(SINE, 3, 0.0, 15.0), [[45, 0.0, 1.0]], 1.0, jumps)
	check("clicks: spread jumps and ramps", step(spread) < 1.25 * own and spread != calm, "%f, waveform %f" % [step(spread), own])
	var detune := play(sound(SINE, 3, 1.0, 15.0), [[45, 0.0, 1.0]], 1.0,
			[["unison_detune", 80.0, 0.301], ["unison_detune", 0.0, 0.6, 0.1]])
	check("clicks: detune jumps and ramps", step(detune) < 1.25 * own, "%f, waveform %f" % [step(detune), own])
	var adsr := ADSR.new()
	adsr.attack = 0.005
	adsr.sustain_level = 1.0
	adsr.release = 0.1
	var enveloped := sound(SINE, 3, 1.0, 15.0)
	enveloped.amplitude_modulation = param(0.0, 0.0, 1.0, adsr, LEVEL)
	enveloped.amplitude_modulation.mod_type = 2
	# The envelope moves in steps of its own, which one copy has too.
	var one := enveloped.duplicate(true) as VASynthConfiguration
	one.unison = 1
	var bound := 1.1 * sqrt(3.0)
	var started := play(enveloped, [[45, 0.0, 0.3]], 0.6)
	var alone := step(play(one, [[45, 0.0, 0.3]], 0.6))
	check("clicks: note start and release", step(started) < bound * alone, "%f, one copy %f" % [step(started), alone])
	# One voice: the second note takes it from the first while it sounds.
	var stolen := play(enveloped, [[45, 0.0, 0.8], [46, 0.3013, 0.8]], 0.8, [], 1)
	alone = step(play(one, [[45, 0.0, 0.8], [46, 0.3013, 0.8]], 0.8, [], 1))
	check("clicks: a stolen voice fades on both sides", step(stolen) < bound * alone, "%f, one copy %f" % [step(stolen), alone])
	# Just after the second note takes the voice, the first is still on each side.
	var at := int(0.3013 * SR)
	for which in 2:
		var after := power(side(stolen, which), at, at + 60)
		var before := power(side(stolen, which), at - 400, at)
		check("clicks: the stolen note fades out on the %s" % ["left", "right"][which], after > 0.25 * before, "%f of %f" % [after, before])

func differs(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	return a != b

func both_sides_equal(frames: PackedVector2Array) -> bool:
	for frame in frames:
		if frame.x != frame.y:
			return false
	return true

func test_effects() -> void:
	# With the copies in the middle both sides get the same signal, so they stay
	# equal exactly as long as the right side's effect follows the left's.
	var config := with_effect(sound(SAW, 3, 0.0), low_pass(3000.0, lfo(3.0), 1500.0))
	var notes: Array = [[45, 0.0, 0.25], [52, 0.4, 0.7]]
	var plain := play(config, notes, 0.9, [], 1)
	check("effects: same filter state on both sides", both_sides_equal(plain) and finite(plain))
	for change: Array in [["fx0.cutoff", 300.0, 0.1], ["fx0.cutoff", 300.0, 0.1, 0.3], ["fx0.cutoff.amount", 100.0, 0.1],
			["fx0.cutoff.source.rate", 11.0, 0.1], ["fx0.resonance", 0.9, 0.1, 0.2]]:
		var changed := play(config, notes, 0.9, [change], 1)
		check("effects: %s%s reaches both sides" % [change[0], " ramp" if change.size() > 3 else ""],
				both_sides_equal(changed) and differs(changed, plain))
	var controlled := play(config, [[45, 0.0, 0.25, {"fx0.cutoff": 200.0}], [52, 0.4, 0.7]], 0.9, [], 1)
	check("effects: a note's own control reaches both sides", both_sides_equal(controlled) and differs(controlled, plain))
	var macro := SynthMacro.new()
	macro.name = "dark"
	var source := SynthMacroModSource.new()
	source.macro = "dark"
	config = with_effect(sound(SAW, 3, 0.0), low_pass(3000.0, source, -2800.0))
	config.macros = [macro]
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, 1)
	mixer.schedule_note(track, 45, 1.0, 0, SR)
	mixer.schedule_macro(track, "dark", 1.0, SR / 10)
	var darkened := mixer.render(SR / 2)
	check("effects: a macro reaches both sides", both_sides_equal(darkened) and differs(darkened, play(config, [[45, 0.0, 1.0]], 0.5, [], 1)))
	var wide := with_effect(sound(SAW, 3, 1.0), low_pass(20000.0))
	var open := play(wide, [[57, 0.0, 1.0]], 1.0)
	var shut := play(wide, [[57, 0.0, 1.0]], 1.0, [["fx0.cutoff", 100.0, 0.0]])
	for which in 2:
		check("effects: the cutoff closes the %s side" % ["left", "right"][which],
				power(side(shut, which), SR / 2) < 0.2 * power(side(open, which), SR / 2))
	var echo := PingPongDelay.new()
	var bounced := play(with_effect(sound(SAW, 3, 0.0), echo), [[57, 0.0, 0.05]], 1.0)
	check("effects: a ping-pong delay is in stereo on a unison voice", not both_sides_equal(bounced))
	var player := AudioSynthPlayer.new()
	player.configuration = with_effect(sound(SAW, 3, 0.0), low_pass(3000.0))
	get_root().add_child(player)
	player.set_parameter("fx0.cutoff", 500.0)
	check("effects: set_parameter is kept in the configuration",
			player.configuration.effect_chain.get_effects()[0].get_parameter("cutoff").base_value == 500.0)
	player.free()

func test_pan_and_endings() -> void:
	var config := sound(SAW, 5, 1.0)
	var none := play(config, [[57, 0.0, 1.0]], 1.0)
	check("pan: the centre is exactly neutral", play(config, [[57, 0.0, 1.0, {"pan": 0.5}]], 1.0) == none)
	var hard := play(config, [[57, 0.0, 1.0, {"pan": 0.0}]], 1.0)
	check("pan: hard left", power(side(hard, 1)) < 1.0e-9 and absf(db(power(side(hard, 0)) / power(side(none, 0))) - 3.01) < 0.1,
			str([power(side(hard, 1)), db(power(side(hard, 0)) / power(side(none, 0)))]))
	var part := play(config, [[57, 0.0, 1.0, {"pan": 0.25}]], 1.0)
	check("pan: equal power on the way", absf(db(loudness(part) / loudness(none))) < 0.3, str(db(loudness(part) / loudness(none))))
	var adsr := ADSR.new()
	adsr.release = 0.05
	var echoing := sound(SINE, 2, 1.0, 100.0)
	echoing.amplitude_modulation = param(0.0, 0.0, 1.0, adsr, LEVEL)
	echoing.amplitude_modulation.mod_type = 2
	var delay := DelayEffect.new()
	delay.delay_time_parameter = param(0.2, 0.001, 2.0)
	delay.feedback_parameter = param(0.5)
	delay.mix_parameter = param(0.5)
	var tail := render(with_effect(echoing, delay), 1.2, 81.0, 0.1)
	var late := tail.slice(int(0.45 * SR), int(0.7 * SR))
	check("tails: echoes ring out on both sides", power(side(late, 0)) > 1.0e-6 and power(side(late, 1)) > 1.0e-6,
			str([power(side(late, 0)), power(side(late, 1))]))

func test_notes() -> void:
	var noisy := sound(SAW, 5, 1.0)
	noisy.top_waveform = NOISE
	noisy.waveform_modulation.base_value = 0.75
	var seeded: Array = [[57, 0.0, 0.2, {"seed": 5}], [57, 0.4, 0.6, {"seed": 5}]]
	var twice := play(noisy, seeded, 0.6, [], 1)
	var again := true
	for i in int(0.2 * SR):
		again = again and twice[i] == twice[i + int(0.4 * SR)]
	check("seed: a seeded note repeats sample for sample", again)
	for mode in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var mono := sound(SINE, 3, 1.0, 10.0)
		mono.voice_mode = mode
		mono.glide_time = 0.1
		var adsr := ADSR.new()
		adsr.sustain_level = 1.0
		mono.amplitude_modulation = param(0.0, 0.0, 1.0, adsr, LEVEL)
		mono.amplitude_modulation.mod_type = 2
		var glided := play(mono, [[57, 0.0, 0.5], [69, 0.3, 1.2]], 1.2)
		var end := side(glided.slice(int(0.6 * SR), int(1.1 * SR)), 2)
		check("voice mode %d: glides to the next note" % mode, finite(glided) and tone(end, 440.0) > 0.3 * LEVEL
				and tone(end, 220.0) < 0.05 * LEVEL, str([tone(end, 440.0), tone(end, 220.0)]))
		check("voice mode %d: no click" % mode, step(glided) < 2.0 * LEVEL * TAU * 440.0 / SR * 1.5, str(step(glided)))
	var many: Array = []
	for i in 12:
		many.append([45 + i * 3, i * 0.03, 0.8])
	var crowd := play(sound(SAW, 7, 1.0), many, 1.0, [], 6)
	check("polyphony: notes over the limit", finite(crowd) and peak(crowd) <= 1.0)

func test_bad_values() -> void:
	for value: float in [NAN, INF, -INF]:
		for name: String in ["unison_detune", "unison_spread"]:
			var config := sound(SAW, 3, 0.5)
			config.set(name, value)
			var before := SynthOfflineRenderer.get_non_finite_sample_count()
			var frames := render(config, 0.2)
			check("bad values: %s %f stays finite" % [name, value], finite(frames) and peak(frames) <= 1.0,
					str(SynthOfflineRenderer.get_non_finite_sample_count() - before))
	var config := sound(SAW, 3, 0.5)
	config.unison_detune = 1000.0
	var top := sound(SAW, 3, 0.5, 100.0)
	check("bad values: detune is held to 100 cents", render(config, 0.2) == render(top, 0.2))
	check("bad values: unison is held to 1..7", sound(SAW, 0).unison == 1 and sound(SAW, 99).unison == 7)

func test_names_and_files() -> void:
	var fresh := VASynthConfiguration.new()
	check("defaults: one copy, 15 cents, no spread", fresh.unison == 1 and fresh.unison_detune == 15.0 and fresh.unison_spread == 0.0)
	var early := VASynthConfiguration.new()
	early.unison_detune = 30.0
	check("defaults: unison settings leave the other defaults to be filled in", early.amplitude_modulation != null
			and early.unison_detune == 30.0)
	var path := "user://test_unison.tres"
	var plain := sound(SAW)
	ResourceSaver.save(plain, path)
	check("files: a sound without unison saves nothing of it", not FileAccess.get_file_as_string(path).contains("unison"),
			FileAccess.get_file_as_string(path))
	var full := sound(SAW, 5, 0.7, 25.0)
	full.unison_detune_modulation = param(25.0, 0.0, 100.0, lfo(2.0), 5.0)
	ResourceSaver.save(full, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	check("files: saved and loaded", loaded.unison == 5 and is_equal_approx(loaded.unison_spread, 0.7) and loaded.unison_detune == 25.0
			and loaded.unison_detune_modulation.source is LFO and render(loaded, 0.3) == render(full, 0.3))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var player := AudioSynthPlayer.new()
	player.configuration = sound(SAW, 3)
	get_root().add_child(player)
	check("names: the player has them", player.has_parameter("unison_detune") and player.has_parameter("unison_spread"))
	player.set_parameter("unison_spread", 0.4)
	check("names: set_parameter is kept in the configuration", is_equal_approx(player.configuration.unison_spread, 0.4))
	player.free()
	var untouched := AudioSynthPlayer.new()
	untouched.configuration = sound(SAW)
	get_root().add_child(untouched)
	for name: String in ["unison_detune.amount", "unison_spread.amount", "unison_detune.source.rate"]:
		untouched.set_parameter(name, 1.0)
	check("names: a name inside them adds no parameter", untouched.configuration.unison_detune_modulation == null
			and untouched.configuration.unison_spread_modulation == null)
	untouched.free()
	var Sound: GDScript = load("res://addons/godot_synth/cue/rack/rack_sound.gd")
	var listed: Array = Sound.targets(sound(SAW, 3)).map(func(info: Dictionary) -> String: return info["target"])
	check("names: the Instruments dock offers them for a unison sound", "unison_detune" in listed and "unison_spread" in listed, str(listed))
	var single: Array = Sound.targets(sound(SAW)).map(func(info: Dictionary) -> String: return info["target"])
	check("names: and not for a sound without", not "unison_detune" in single, str(single))
	var Changes: GDScript = load("res://addons/godot_synth/audition/audition_changes.gd")
	var edited := sound(SAW, 3)
	var before: Dictionary = Changes.take(edited)
	edited.unison = 5
	check("names: a new count restarts the audition note", Changes.diff(before, Changes.take(edited)).structural)
	edited.unison_spread = 0.5
	before = Changes.take(edited)
	edited.unison_spread = 0.8
	var change: Dictionary = Changes.diff(before, Changes.take(edited))
	check("names: a new spread reaches it live", not change.structural and change.live.has("unison_spread"), str(change))
	check("names: with the sound's value", Sound.value_of(sound(SAW, 3, 0.25), "unison_spread") == 0.25
			and Sound.value_of(sound(SAW, 3), "unison_detune") == 15.0)

func test_level() -> void:
	# A level source that turns the voice down as it gets loud: the same live and offline.
	var config := sound(SAW, 3, 1.0)
	var source := SynthLevelModSource.new()
	config.amplitude_modulation = param(LEVEL, 0.0, 1.0, source, -LEVEL)
	var offline := render(config, 0.5, 57.0)
	var live := play(config, [[57, 0.0, 1.0]], 0.5)
	var apart := 0.0
	for i in mini(live.size(), offline.size()):
		apart = maxf(apart, (live[i] - offline[i]).length())
	check("level: a level source hears a stereo voice, live as offline", live.size() == offline.size() and apart < 1.0e-5
			and loudness(offline) < 0.9 * loudness(render(sound(SAW, 3, 1.0), 0.5, 57.0)), str(apart))

# What a change writes on the left effect has to reach the right one too. With
# the copies in the middle the sides are equal only if it did.
func test_right_side() -> void:
	var adsr := ADSR.new()
	adsr.attack = 0.01
	adsr.decay = 0.5
	adsr.sustain_level = 0.2
	adsr.release = 0.4
	var swept := with_effect(sound(SAW, 3, 0.0), low_pass(300.0, adsr, 4000.0))
	var short: Array = [[45, 0.0, 0.1]]
	var plain := play(swept, short, 0.6, [], 1)
	var rung := play(swept, short, 0.6, [["fx0.cutoff.source.ring", 1.0, 0.0]], 1)
	check("right: a switch a change turns on", both_sides_equal(rung) and differs(rung, plain))
	var noted := play(swept, [[45, 0.0, 0.1, {"fx0.cutoff.source.ring": 1.0}]], 0.6, [], 1)
	check("right: a switch a note's control turns on", both_sides_equal(noted) and differs(noted, plain))
	var moving := with_effect(sound(SAW, 3, 0.0), low_pass(500.0, lfo(3.0), 300.0))
	var controlled := play(moving, [[45, 0.0, 0.6, {"fx0.cutoff.amount": 2000.0}]], 0.6,
			[["fx0.cutoff.amount", 100.0, 0.3]], 1)
	check("right: a change takes over from a note's own value", both_sides_equal(controlled))
	moving.voice_mode = SynthConfiguration.VOICE_LEGATO
	var taken := play(moving, [[45, 0.0, 0.4, {"fx0.cutoff.amount": 2000.0}], [52, 0.2, 0.6]], 0.6, [], 1)
	check("right: a legato note ends the last one's own value", both_sides_equal(taken))
	var delay := DelayEffect.new()
	delay.delay_time_parameter = param(0.05, 0.001, 2.0)
	delay.feedback_parameter = param(1.0)
	delay.mix_parameter = param(0.5)
	var endless := render(with_effect(sound(SAW, 3, 0.0), delay), 40.0, 45.0, 0.05)
	var last_second := peak(endless.slice(endless.size() - SR))
	check("right: the fade at the ring limit is on both sides", both_sides_equal(endless) and last_second == 0.0, str(last_second))

# A voice is over when both sides are: here the right one is the louder by far.
func test_right_tail() -> void:
	var chain := EffectChain.new()
	for i in 4:
		var filter := HighPassFilter.new()
		filter.cutoff_parameter = param(4000.0, 20.0, 20000.0)
		filter.resonance_parameter = param(0.0)
		chain.add_effect(filter)
	var delay := DelayEffect.new()
	delay.delay_time_parameter = param(0.2, 0.001, 2.0)
	delay.feedback_parameter = param(0.7)
	delay.mix_parameter = param(0.5)
	chain.add_effect(delay)
	var config := sound(SINE, 2, 1.0, 100.0)
	config.effect_chain = chain
	var frames := render(config, 12.0, 81.0, 0.1)
	var last := [0, 0]
	for i in frames.size():
		for which in 2:
			if absf(frames[i][which]) >= 1.0e-4:
				last[which] = i
	check("right: the voice stays while only its right side is heard", last[1] - last[0] > int(0.35 * SR), str(last))

func test_pan_glide() -> void:
	var config := sound(SAW, 2, 1.0, 100.0)
	var still := play(config, [[57, 0.0, 0.5]], 0.5)
	var moved := play(config, [[57, 0.0, 0.5]], 0.5, [["pan", 1.0, 0.25]])
	# Equal power: the right side ends at sqrt(2), in a straight line over 3 ms.
	var from := int(0.25 * SR)
	var length := int(0.003 * SR)
	var off := 0.0
	for i in length + 100:
		var gain := 1.0 + (sqrt(2.0) - 1.0) * minf(1.0, float(i + 1) / length)
		off = maxf(off, absf(moved[from + i].y - gain * still[from + i].y))
	check("pan: each side keeps its own signal while it glides", off < 1.0e-4, str(off))

func test_moving_mean() -> void:
	var frames := play(sound(PULSE, 5, 0.0), [[57, 0.0, 1.0]], 1.0, [["pulse_width", 0.15, 0.2]])
	var sum := 0.0
	for i in range(SR / 2, SR):
		sum += frames[i].x
	var mean := sum / (SR / 2)
	check("loudness: the mean follows a moving pulse width", absf(mean - LEVEL * -0.7) < 0.01, str(mean))

func test_master_level() -> void:
	var source := SynthLevelModSource.new()
	var drive := ClipDistortion.new()
	drive.get_parameter("drive").base_value = 1.0
	drive.get_parameter("mix").base_value = 1.0
	var gain := drive.get_parameter("output_gain")
	gain.mod_max = 1.0
	gain.base_value = 1.0
	gain.source = source
	gain.mod_amount = -1.0
	var chain := EffectChain.new()
	chain.add_effect(drive)
	var config := sound(SAW, 2, 1.0, 100.0)
	config.master_effect_chain = chain
	var offline := render(config, 0.5, 57.0)
	var live := play(config, [[57, 0.0, 1.0]], 0.5)
	var apart := 0.0
	for i in mini(live.size(), offline.size()):
		apart = maxf(apart, (live[i] - offline[i]).length())
	check("level: a master level source hears both sides, live as offline", live.size() == offline.size() and apart < 1.0e-5, str(apart))

func test_repeats() -> void:
	# Short hits on one voice whose phases run on: each starts the copies alike.
	var adsr := ADSR.new()
	adsr.attack = 0.002
	adsr.sustain_level = 1.0
	adsr.release = 0.005
	var config := sound(SINE, 7, 0.0, 15.0)
	config.amplitude_modulation = param(0.0, 0.0, 1.0, adsr, LEVEL)
	config.amplitude_modulation.mod_type = 2
	var hits: Array = []
	for i in 20:
		hits.append([69, i * 0.1137, i * 0.1137 + 0.05])
	var frames := play(config, hits, 2.4, [], 1)
	var lowest := INF
	var highest := 0.0
	for i in 20:
		var at := int(i * 0.1137 * SR)
		var level := power(side(frames, 2), at, at + int(0.05 * SR))
		lowest = minf(lowest, level)
		highest = maxf(highest, level)
	check("start: short hits on one voice are equally loud", db(highest / lowest) < 0.3, "%.2f dB" % db(highest / lowest))

# A stopped player writes its pooled voices directly. Needs a real player.
func test_stopped_player() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "unison_test")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(bus, capture)
	var player := AudioSynthPlayer.new()
	player.configuration = with_effect(sound(SAW, 3, 0.0), low_pass(3000.0))
	player.bus = "unison_test"
	get_root().add_child(player)
	player.get_context().note_on(45, 1.0)
	await create_timer(0.3).timeout
	player.stop()
	await create_timer(0.5).timeout
	player.set_parameter("fx0.cutoff", 300.0)
	capture.clear_buffer()
	player.get_context().note_on(45, 1.0)
	await create_timer(0.5).timeout
	var frames := capture.get_buffer(capture.get_frames_available())
	check("right: set_parameter on a stopped player", peak(frames) > 0.01 and both_sides_equal(frames),
			"%d frames, peak %f" % [frames.size(), peak(frames)])
	player.free()

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	test_partials()
	test_loudness()
	test_stereo()
	test_single_unchanged()
	test_blocks_and_live()
	test_no_clicks()
	test_effects()
	test_pan_and_endings()
	test_notes()
	test_bad_values()
	test_names_and_files()
	test_level()
	test_right_side()
	test_right_tail()
	test_pan_glide()
	test_moving_mean()
	test_master_level()
	test_repeats()
	await test_stopped_player()
	print("%d failures" % failures.size())
	quit(1 if failures.size() > 0 else 0)
