extends SceneTree
# SynthStringResonator (the string in an effect chain) and the filters'
# key_tracking: tuning, decay, tone, clicks, level, the life of a voice and the
# pitch the engines publish.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_string_resonator.gd

const RATES: Array[int] = [44100, 48000]
const SR := 44100
const SINE := 0
const SAW := 3

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if detail.is_empty() else ": " + detail))
	if not ok:
		failures.append(name)

# --- helpers --------------------------------------------------------------

func string_fx(values := {}, sr := SR) -> SynthStringResonator:
	var fx := SynthStringResonator.new()
	for k: String in values:
		fx.set(k, values[k])
	fx.set_sample_rate(sr)
	return fx

func context(note: float) -> SynthNoteContext:
	var ctx := SynthNoteContext.new()
	ctx.note_on(note, 1.0)
	return ctx

func run(fx: SynthAudioEffect, ctx: SynthNoteContext, input: PackedFloat32Array, count: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(count)
	for i in count:
		out[i] = fx.process_sample(input[i] if i < input.size() else 0.0, ctx)
	return out

# An impulse, which has every harmonic of the string.
func pluck(fx: SynthAudioEffect, note: float, seconds: float, sr := SR) -> PackedFloat32Array:
	return run(fx, context(note), PackedFloat32Array([0.5]), int(seconds * sr))

# A smooth pulse of one period: a pluck without high harmonics.
func soft_pulse(length: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(length)
	for i in length:
		out[i] = 0.25 - 0.25 * cos(TAU * i / length)
	return out

# Hann windowed DFT of [from, from + n) at w radians per sample.
func dft(s: PackedFloat32Array, from: int, n: int, w: float) -> Vector2:
	var re := 0.0
	var im := 0.0
	for i in n:
		var v := s[from + i] * (0.5 - 0.5 * cos(TAU * i / n))
		re += v * cos(w * (from + i))
		im -= v * sin(w * (from + i))
	return Vector2(re, im) * (4.0 / n)

func level_at(s: PackedFloat32Array, from: int, n: int, hz: float, sr := SR) -> float:
	return dft(s, from, n, TAU * hz / sr).length()

# The frequency near `expected` (within 10 Hz) from the phase it gains in 40 ms.
func frequency(s: PackedFloat32Array, expected: float, sr := SR, start := 0.02) -> float:
	var w := TAU * expected / sr
	var n := int(0.25 * sr)
	var from := int(start * sr)
	var hop := int(0.04 * sr)
	var a := dft(s, from, n, w)
	var b := dft(s, from + hop, n, w)
	return expected + wrapf(b.angle() - a.angle(), -PI, PI) / hop * sr / TAU

func hertz(note: float) -> float:
	return 440.0 * pow(2.0, (note - 69.0) / 12.0)

func cents(found: float, expected: float) -> float:
	return 1200.0 * log(found / expected) / log(2.0)

func peak(s: PackedFloat32Array, from := 0, to := -1) -> float:
	var p := 0.0
	for i in range(from, s.size() if to < 0 else to):
		if not is_finite(s[i]):
			return INF
		p = maxf(p, absf(s[i]))
	return p

# The largest second difference: a click stands far above that of the signal.
func roughness(s: PackedFloat32Array, from: int, to: int) -> float:
	var worst := 0.0
	for i in range(maxi(from, 2), to):
		worst = maxf(worst, absf(s[i] - 2.0 * s[i - 1] + s[i - 2]))
	return worst

func difference(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	if a.size() != b.size():
		return INF
	var worst := 0.0
	for i in a.size():
		worst = maxf(worst, absf(a[i] - b[i]))
	return worst

func param(value: float, low: float, high: float) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = value
	return p

# An oscillator with a short envelope (the exciter) or a held one.
func va(wave: int, decay: float, sustain: float, effect: SynthAudioEffect = null) -> VASynthConfiguration:
	var envelope := ADSR.new()
	envelope.attack = 0.002
	envelope.decay = decay
	envelope.sustain_level = sustain
	envelope.release = 0.01
	var amplitude := param(0.0, 0.0, 1.0)
	amplitude.mod_amount = 0.4
	amplitude.mod_type = 2
	amplitude.source = envelope
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	config.waveform_modulation = param(0.5, 0.0, 1.0)
	config.amplitude_modulation = amplitude
	config.pitch_modulation = param(0.0, -48.0, 48.0)
	config.pulse_width_modulation = param(0.5, 0.0, 1.0)
	if effect != null:
		var chain := EffectChain.new()
		chain.add_effect(effect)
		config.effect_chain = chain
	return config

func mono(samples: PackedVector2Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(samples.size())
	for i in samples.size():
		out[i] = samples[i].x
	return out

# Notes as [on frame, off frame, midi].
func mix(config: SynthConfiguration, notes: Array, frames: int, polyphony := 4, block := 0) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, polyphony)
	for n: Array in notes:
		mixer.schedule_note(track, n[2], 1.0, n[0], n[1])
	if block <= 0:
		return mono(mixer.render(frames))
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(mixer.render(mini(block, frames - out.size())))
	return mono(out)

func step(s: PackedFloat32Array, from: int, to: int) -> float:
	var worst := 0.0
	for i in range(maxi(from, 1), to):
		worst = maxf(worst, absf(s[i] - s[i - 1]))
	return worst

func rms(s: PackedFloat32Array, from: int, to: int) -> float:
	var sum := 0.0
	for i in range(from, to):
		sum += s[i] * s[i]
	return sqrt(sum / (to - from))

# --- the string -----------------------------------------------------------

func test_tuning() -> void:
	for sr: int in RATES:
		for damping: float in [0.0, 0.3, 1.0]:
			var worst := 0.0
			var where := 0
			for note: int in [28, 35, 40, 47, 52, 60, 67, 72, 79, 84, 89, 93, 96]:
				var s := pluck(string_fx({"damping": damping, "decay": 4.0}, sr), note, 0.35, sr)
				var off := cents(frequency(s, hertz(note), sr), hertz(note))
				if not absf(off) <= absf(worst):
					worst = off
					where = note
			check("tuning @%d damping %s" % [sr, damping], absf(worst) < 1.0, "worst %.3f cents at note %d" % [worst, where])
	# Outside the range the string is held at a pitch, and stays finite.
	for note: float in [-10.0, 0.0, 127.0, 200.0]:
		var s := pluck(string_fx(), note, 0.2)
		check("note %.0f is clamped safely" % note, peak(s) <= 1.0 and peak(s) > 0.01, "peak %f" % peak(s))

# Seconds for the fundamental to fall 60 dB.
func t60(note: float, decay: float, damping: float, sr: int) -> float:
	var s := pluck(string_fx({"decay": decay, "damping": damping}, sr), note, decay * 0.4 + 0.25, sr)
	var n := int(0.2 * sr)
	var later := int(decay * 0.4 * sr)
	var a := level_at(s, int(0.02 * sr), n, hertz(note), sr)
	var b := level_at(s, int(0.02 * sr) + later, n, hertz(note), sr)
	return 60.0 * float(later) / sr / (linear_to_db(a) - linear_to_db(b))

func test_decay() -> void:
	for decay: float in [0.5, 3.0]:
		for note: int in [28, 52, 76, 96]:
			var found := t60(note, decay, 0.3, SR)
			check("decay %s s at note %d" % [decay, note], absf(found / decay - 1.0) < 0.06, "%.3f s" % found)
	for note: int in [40, 84]:
		var found := t60(note, 2.0, 1.0, 48000)
		check("decay with full damping at note %d @48000" % note, absf(found / 2.0 - 1.0) < 0.06, "%.3f s" % found)

func test_tone() -> void:
	var ratios: Array[float] = []
	for damping: float in [0.0, 0.3, 0.9]:
		var s := pluck(string_fx({"damping": damping, "decay": 4.0}), 57, 0.6)
		ratios.append(level_at(s, int(0.3 * SR), 8192, 220.0 * 10) / level_at(s, int(0.3 * SR), 8192, 220.0))
	check("damping darkens", ratios[1] < ratios[0] * 0.8 and ratios[2] < ratios[1] * 0.3,
			"harmonic 10 to fundamental: %.3f, %.3f, %.3f" % ratios)

	var plain := pluck(string_fx({"damping": 0.0}), 45, 0.4)
	var picked := pluck(string_fx({"damping": 0.0, "position": 0.25}), 45, 0.4)
	var at := func(s: PackedFloat32Array, k: int) -> float: return level_at(s, 4000, 8192, 110.0 * k)
	var fourth: float = at.call(picked, 4) / at.call(plain, 4)
	var eighth: float = at.call(picked, 8) / at.call(plain, 8)
	var second: float = at.call(picked, 2) / at.call(plain, 2)
	check("position notches its harmonics", fourth < 0.03 and eighth < 0.05 and second > 1.5,
			"harmonics 4, 8, 2 against no position: %.3f, %.3f, %.3f" % [fourth, eighth, second])

	for case: Array in [[{"transpose": 12.0}, 72.0], [{"transpose": -7.0}, 53.0], [{"fine": 40.0}, 60.4], [{"transpose": 5.0, "fine": -100.0}, 64.0]]:
		var values: Dictionary = case[0]
		values["decay"] = 4.0
		var off := cents(frequency(pluck(string_fx(values), 60, 0.35), hertz(case[1])), hertz(case[1]))
		check("transpose and fine %s" % [case[0]], absf(off) < 1.0, "%.3f cents" % off)

	var dry := soft_pulse(200)
	var out := run(string_fx({"mix": 0.0}), context(60), dry, 2000)
	dry.resize(2000)
	check("mix 0 is the input", difference(out, dry) == 0.0)

# --- clicks ---------------------------------------------------------------

# A ringing string, one change at 0.3 s, and no step where it happens.
func test_changes() -> void:
	var changes := {
		"decay": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.decay = 0.3,
		"damping": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.damping = 0.9,
		"transpose": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.transpose = 7.0,
		"fine": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.fine = 80.0,
		"position": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.position = 0.3,
		"mix": func(fx: SynthStringResonator, _c: SynthNoteContext) -> void: fx.mix = 0.3,
		"note": func(_fx: SynthStringResonator, c: SynthNoteContext) -> void: c.set_note(69.0),
		"note down": func(_fx: SynthStringResonator, c: SynthNoteContext) -> void: c.set_note(45.0),
	}
	var excite := soft_pulse(120)
	var at := int(0.3 * SR) + 7
	for name: String in changes:
		var fx := string_fx({"decay": 6.0, "damping": 0.2})
		var ctx := context(57)
		var s := run(fx, ctx, excite, at)
		changes[name].call(fx, ctx)
		var after := PackedFloat32Array()
		after.resize(4000)
		for i in 4000:
			after[i] = fx.process_sample(0.0, ctx)
		s.append_array(after)
		# The signal's own roughness, a little higher if it went up in pitch.
		var before := roughness(s, at - 2000, at)
		var worst := roughness(s, at, s.size())
		# A read position that jumped would be a hundred times as rough.
		var allowed := 8.0 if name == "note" else 3.0
		check("no click when %s changes" % name, worst < before * allowed and peak(s, at) > 0.001,
				"%.5f after, %.5f before" % [worst, before])
	# Vibrato crosses whole samples of the delay line many times.
	var fx := string_fx({"decay": 6.0, "damping": 0.2})
	var ctx := context(84)
	var still := run(string_fx({"decay": 6.0, "damping": 0.2}), context(84), excite, 12000)
	var out := PackedFloat32Array()
	out.resize(12000)
	for i in out.size():
		ctx.set_note(84.0 + 0.5 * sin(TAU * 5.0 * i / SR))
		out[i] = fx.process_sample(excite[i] if i < excite.size() else 0.0, ctx)
	check("no click from vibrato", roughness(out, 1000, 12000) < roughness(still, 1000, 12000) * 1.6,
			"%.5f, held note %.5f" % [roughness(out, 1000, 12000), roughness(still, 1000, 12000)])

func test_new_notes() -> void:
	var config := va(SINE, 0.02, 0.0, string_fx({"decay": 6.0, "damping": 0.0}))
	# A smooth exciter, so that the string is smooth and a step in it stands out.
	config.mod_update_rate = 1
	config.amplitude_modulation.source.attack = 0.02
	# Near a crest of the old string.
	var on := int(0.3 * SR) + 50
	# One voice: the second note takes it while the first rings.
	for second: int in [60, 52]:
		var s := mix(config, [[0, 4 * SR, 57], [on, 4 * SR, second]], on + SR / 2, 1)
		var alone := mix(config, [[on, 4 * SR, second]], on + SR / 2, 1)
		# Without the new note's own sound, what is left is the old string going.
		var rest := PackedFloat32Array()
		for i in s.size():
			rest.append(s[i] - alone[i])
		var before := roughness(rest, on - 4000, on)
		check("the old string still sounds when taken for note %d" % second, peak(rest, on - 200, on) > 0.02, "%f" % peak(rest, on - 200, on))
		var worst := roughness(rest, on - 2, on + 600)
		check("no click when a voice is taken for note %d" % second, worst < before * 1.6 and before > 0.0,
				"%.5f at the steal, %.5f before" % [worst, before])
		var old := level_at(s, on + 2000, 8192, hertz(57))
		var new := level_at(s, on + 2000, 8192, hertz(second))
		check("the taken voice has a new string at note %d" % second, new > 0.01 and old < new * 0.05,
				"old pitch %.5f, new %.5f" % [old, new])
	# Nothing comes out of a new string before one period: the input alone.
	var first := mix(config, [[0, 4000, 57]], 150, 1)
	var plain := va(SINE, 0.02, 0.0)
	plain.mod_update_rate = 1
	plain.amplitude_modulation.source.attack = 0.02
	var dry := mix(plain, [[0, 4000, 57]], 150, 1)
	check("a note starts from silence", difference(first, dry) < 1.0e-7, "%f from the dry note" % difference(first, dry))

# Notes with controls, as [on, off, midi, seed]; seed 0 is none.
func seeded(config: SynthConfiguration, notes: Array, frames: int, polyphony := 1, block := 0) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, polyphony)
	for n: Array in notes:
		mixer.schedule_note(track, n[2], 1.0, n[0], n[1], {"seed": n[3]} if n[3] > 0 else {})
	if block <= 0:
		return mono(mixer.render(frames))
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(mixer.render(mini(block, frames - out.size())))
	return mono(out)

# A seeded note takes the voice of a ringing one: the old string still fades,
# and after that the note is the one it is alone.
func test_seeded_steal() -> void:
	for wave: int in [SINE, 7]:
		var config := va(wave, 0.02, 0.0, string_fx({"decay": 6.0, "damping": 0.0}))
		config.mod_update_rate = 1
		config.amplitude_modulation.source.attack = 0.02
		var on := int(0.3 * SR) + 50
		var s := seeded(config, [[0, 4 * SR, 57, 3], [on, 4 * SR, 60, 5]], on + SR / 2)
		var alone := seeded(config, [[on, 4 * SR, 60, 5]], on + SR / 2)
		var rest := PackedFloat32Array()
		for i in s.size():
			rest.append(s[i] - alone[i])
		if wave == SINE:
			var before := roughness(rest, on - 4000, on)
			var worst := roughness(rest, on - 2, on + 600)
			check("a seeded note lets the old string fade", peak(rest, on - 200, on) > 0.02 and worst < before * 1.6,
					"%.5f at the steal, %.5f before" % [worst, before])
		var from := on + int(0.005 * SR)
		check("a seeded note repeats exactly after a steal, wave %d" % wave, peak(rest, from) == 0.0 and peak(s, from) > 0.01,
				"%f apart" % peak(rest, from))

# A held smooth exciter, its voice taken by the next note: no step at the note,
# none a period later and none after that.
func test_held_takeover() -> void:
	for mode: int in [1, 0]: # Mono, and a stolen voice
		for damping: float in [0.1, 0.45]:
			for seed: int in [0, 4]:
				var config := va(SINE, 0.01, 0.5, string_fx({"decay": 1.0, "damping": damping}))
				config.voice_mode = mode
				config.mod_update_rate = 1
				config.headroom_db = 9.0
				var worst := 0.0
				var allowed := 0.0
				# Takeovers at several places of the old wave.
				for on: int in [22050, 22100, 22150, 22200]:
					var s := seeded(config, [[0, 2 * SR, 57, seed], [on, 2 * SR, 64, seed]], on + 2000)
					# The new note alone builds up as far as the level limit too.
					var alone := seeded(config, [[on, 2 * SR, 64, seed]], on + 2000)
					var before := roughness(s, on - 4000, on)
					# The note itself and one period (134 samples) later.
					var at := maxf(roughness(s, on - 2, on + 40), roughness(s, on + 100, on + 180))
					var after := roughness(s, on - 2, s.size())
					if at / before > worst / maxf(allowed, 1.0e-9) or allowed == 0.0:
						worst = at
						allowed = before
					check("no step later, mode %d, damping %s, seed %d, at %d" % [mode, damping, seed, on],
							after < maxf(before, roughness(alone, on, alone.size())) * 1.5, "%.5f" % after)
				check("no step when a held note is taken, mode %d, damping %s, seed %d" % [mode, damping, seed],
						worst < allowed * 1.3, "%.5f at the note or a period later, %.5f before" % [worst, allowed])

# The same with the string above its exciter, where the old string's period is
# shorter than the fade. A small corner is left there, so the step may be above
# the steady tone's, but it stays well under the signal: cutting the old input
# off makes it as large as the signal itself.
func test_transposed_takeover() -> void:
	for mode: int in [1, 0]:
		for transpose: float in [7.0, 12.0]:
			for damping: float in [0.1, 0.3]:
				for seed: int in [0, 4]:
					var config := va(SINE, 0.01, 0.5, string_fx({"decay": 1.0, "damping": damping, "transpose": transpose}))
					config.voice_mode = mode
					config.mod_update_rate = 1
					config.amplitude_modulation.mod_amount = 0.2
					config.amplitude_modulation.source.attack = 0.01
					var worst := 0.0
					for on: int in [22050, 22075, 22100, 22125]:
						var s := seeded(config, [[0, 2 * SR, 69, seed], [on, 2 * SR, 72, seed]], on + 2000)
						worst = maxf(worst, step(s, on - 2, on + 600) / peak(s, on - 4000, on))
					check("no click when a transposed string is taken, mode %d, transpose %s, damping %s, seed %d"
							% [mode, transpose, damping, seed], worst < 0.3, "step %.2f of the peak" % worst)

# Noise and a square have jumps of their own, which must not be carried on.
func test_rough_takeover() -> void:
	for wave: int in [7, 1]:
		for damping: float in [0.1, 0.3]:
			var config := va(wave, 0.05, 0.5, string_fx({"decay": 1.0, "damping": damping, "transpose": 12.0}))
			config.voice_mode = 1
			config.amplitude_modulation.mod_amount = 0.1
			config.headroom_db = 18.0
			var worst := 0.0
			for k in 40:
				var on := 22050 + k * 37
				var s := seeded(config, [[0, 2 * SR, 69, 5], [on, 2 * SR, 72, 5]], on + 4000)
				var held := maxf(peak(s, on - 4000, on), peak(s, on + 2000))
				worst = maxf(worst, peak(s, on, on + int(0.007 * SR)) / held)
			# The square's edge gives 1.9 also when nothing but the input's first
			# value is led over; noise stays well under that.
			check("no pop when a rough string is taken, wave %d, damping %s" % [wave, damping],
					worst < (1.5 if wave == 7 else 2.0), "%.2f times the held tones' peak" % worst)

# A pluck that leaves a little held behind: the next one keeps its attack.
func test_pluck_with_sustain() -> void:
	for sustain: float in [0.01, 0.05]:
		var config: VASynthConfiguration = load("res://addons/godot_synth/presets/synth/plucked_string.tres").duplicate(true)
		config.voice_mode = 1
		config.amplitude_modulation.source.sustain_level = sustain
		for on: int in [22050, 22137]:
			var s := seeded(config, [[0, 4 * SR, 60, 5], [on, 4 * SR, 67, 5]], on + SR / 2)
			var alone := seeded(config, [[on, 4 * SR, 67, 5]], on + SR / 2)
			for window: Array in [[0.009, 0.1], [0.2, 0.25]]:
				var from := on + int(window[0] * SR)
				var to := on + int(window[1] * SR)
				var off := linear_to_db(rms(s, from, to) / rms(alone, from, to))
				check("a pluck keeps its attack after a held one, sustain %s, at %d, %s s" % [sustain, on, window[1]],
						absf(off) < 1.0, "%.2f dB" % off)

# An exciter that has ended needs no leading over: a pluck that takes a loud
# string is the pluck alone, once the old string has faded.
func test_pluck_takeover() -> void:
	var config := va(1, 0.02, 0.0, string_fx({"decay": 6.0, "damping": 0.0}))
	config.reset_phase_on_note = true
	config.amplitude_modulation.mod_amount = 1.0
	config.amplitude_modulation.source.attack = 0.0
	var on := int(0.3 * SR)
	var s := mix(config, [[0, 4 * SR, 57], [on, 4 * SR, 60]], on + SR / 2, 1)
	var alone := mix(config, [[on, 4 * SR, 60]], on + SR / 2, 1)
	var from := on + int(0.005 * SR)
	var apart := difference(s.slice(from), alone.slice(from))
	check("a pluck that takes a loud string is not led over", apart == 0.0 and peak(s, on - 500, on) > 0.7,
			"%f apart, old peak %.3f" % [apart, peak(s, on - 500, on)])

# Both sides of a stereo voice start a seeded note with nothing left in them.
func test_seeded_stereo() -> void:
	var echo := DelayEffect.new()
	var config := va(SAW, 0.02, 0.0, echo)
	config.unison = 3
	config.unison_spread = 1.0
	var on := SR
	var render := func(notes: Array) -> PackedVector2Array:
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(config, 1)
		for n: Array in notes:
			mixer.schedule_note(track, n[1], 1.0, n[0], 4 * SR, {"seed": n[2]})
		return mixer.render(on + SR)
	var s: PackedVector2Array = render.call([[0, 45, 3], [on, 57, 5]])
	var alone: PackedVector2Array = render.call([[on, 57, 5]])
	var sides := Vector2.ZERO
	for i in range(on, s.size()):
		sides = sides.max((s[i] - alone[i]).abs())
	check("a seeded stereo note repeats on both sides", sides == Vector2.ZERO, str(sides))

# The harmonics of the highest notes must not grow at high rates.
func test_high_rates() -> void:
	for sr: int in [96000, 192000]:
		var s := pluck(string_fx({"damping": 0.0, "decay": 20.0}, sr), 127, 3.0, sr)
		var early := peak(s, sr / 2, sr)
		var late := peak(s, sr * 5 / 2)
		check("the highest note does not grow @%d" % sr, late <= early, "%.4f, later %.4f" % [early, late])

# The pitch an ADSR moves, heard in the string long after a short exciter.
func test_pitch_in_the_tail() -> void:
	var config := va(7, 0.02, 0.0, string_fx({"decay": 6.0}))
	config.amplitude_modulation.source.attack = 0.001
	var fall := ADSR.new()
	fall.attack = 0.0
	fall.decay = 0.5
	fall.sustain_level = 0.0
	config.pitch_modulation.mod_amount = 1.0
	config.pitch_modulation.mod_type = 2
	config.pitch_modulation.mod_min = 0.0
	config.pitch_modulation.mod_max = 12.0
	config.pitch_modulation.source = fall
	var s := seeded(config, [[0, 4 * SR, 60, 5]], 2 * SR)
	var off := cents(frequency(s, hertz(60), SR, 1.0), hertz(60))
	check("a seeded note's pitch goes on after the oscillator", absf(off) < 3.0, "%.2f cents" % off)
	var whole := seeded(config, [[0, 4 * SR, 60, 5]], SR)
	for block: int in [64, 977]:
		check("and the same for block size %d" % block, difference(seeded(config, [[0, 4 * SR, 60, 5]], SR, 1, block), whole) == 0.0)

# A layered sound publishes its glide, and a context used again forgets the pitch.
func test_layered_glide_and_reuse() -> void:
	var layer := SynthLayer.new()
	layer.configuration = va(SINE, 0.02, 1.0)
	var layered := SynthLayeredConfiguration.new()
	var layers: Array[SynthLayer] = [layer]
	layered.layers = layers
	layered.voice_mode = 2 # Legato
	layered.glide_time = 0.4
	var chain := EffectChain.new()
	chain.add_effect(string_fx({"decay": 6.0}))
	layered.effect_chain = chain
	# The layer is silent after its burst, so the string on the sum is heard alone.
	layer.configuration = va(7, 0.02, 0.002)
	var on := int(0.2 * SR)
	var s := mix(layered, [[0, 4 * SR, 57], [on, 4 * SR, 64]], SR)
	var half := level_at(s, on + int(0.17 * SR), 2048, hertz(60.5))
	var ends := maxf(level_at(s, on + int(0.17 * SR), 2048, hertz(57)), level_at(s, on + int(0.17 * SR), 2048, hertz(64)))
	check("the string on layers glides", half > ends * 1.5, "%.4f, at the ends %.4f" % [half, ends])
	var note := context(50)
	note.set_note(50.0)
	var bent := va(SINE, 0.02, 1.0)
	bent.pitch_modulation.base_value = 3.0
	var engine := bent.create_engine()
	engine.process_block(64, note, true)
	check("the engine publishes on the context", absf(note.get_sounding_note() - 53.0) < 0.01, str(note.get_sounding_note()))
	note.note_on(70, 1.0)
	check("a context used again has its new note's pitch", note.get_sounding_note() == 70.0, str(note.get_sounding_note()))

# --- level and the life of a voice ----------------------------------------

func test_level() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for decay: float in [0.05, 2.0, 20.0]:
		for kind: String in ["sine", "saw", "noise"]:
			var worst := 0.0
			for note: int in [28, 60, 96]:
				var fx := string_fx({"decay": decay, "damping": 0.0})
				var input := PackedFloat32Array()
				input.resize(SR)
				for i in SR:
					var phase := fposmod(hertz(note) * i / SR, 1.0)
					match kind:
						"sine": input[i] = sin(TAU * phase)
						"saw": input[i] = 2.0 * phase - 1.0
						_: input[i] = rng.randf_range(-1.0, 1.0)
				worst = maxf(worst, peak(run(fx, context(note), input, SR)))
			check("bounded: full scale %s, decay %s" % [kind, decay], worst < 3.0, "peak %.2f" % worst)
	# A quiet input at the resonance builds up well above itself: nothing limits it.
	var quiet := PackedFloat32Array()
	quiet.resize(SR)
	for i in SR:
		quiet[i] = 0.001 * sin(TAU * 220.0 * i / SR)
	var built := peak(run(string_fx({"decay": 1.0, "damping": 0.0}), context(57), quiet, SR))
	check("a sustained input builds up at the resonance", built > 0.02, "peak %.4f from 0.001" % built)
	var bad := string_fx()
	run(bad, context(60), PackedFloat32Array([NAN]), 100)
	bad.reset()
	check("reset() clears a bad value", peak(run(bad, context(60), soft_pulse(100), 1000)) <= 1.0)

func test_life() -> void:
	for decay: float in [0.3, 2.0]:
		var fx := string_fx({"decay": decay})
		check("tail is the decay @%s" % decay, fx.get_tail_length() >= decay and fx.get_tail_length() <= decay * 1.2 + 0.1,
				"%.3f" % fx.get_tail_length())
		# The envelope is over after 30 ms; the voice lives while the string does.
		var s := mix(va(SAW, 0.02, 0.0, fx), [[0, 1000, 45]], int((decay * 1.5 + 0.5) * SR))
		var last := s.size() - 1
		while last > 0 and s[last] == 0.0:
			last -= 1
		var seconds := float(last) / SR
		check("the voice ends when the string has faded, decay %s" % decay, seconds > decay * 0.6 and seconds < decay * 1.3 + 0.2,
				"last sound at %.2f s" % seconds)

func test_blocks_and_copies() -> void:
	var config := va(SAW, 0.02, 0.0, string_fx({"decay": 1.0, "position": 0.2, "transpose": 12.0}))
	config.pitch_modulation.base_value = 0.25
	var notes := [[0, 3000, 45], [5000, 9000, 52], [9100, 12000, 57]]
	var whole := mix(config, notes, 20000, 2)
	for block: int in [64, 977]:
		check("block size %d sounds the same" % block, difference(mix(config, notes, 20000, 2, block), whole) == 0.0)
	var offline := SynthOfflineRenderer.render_note(config, 45, 1.0, 0.4, 0.1)
	var live := mix(config, [[0, int(0.1 * SR), 45]], offline.size())
	check("renderer and mixer agree", difference(offline, live) < 1.0e-6, "%f" % difference(offline, live))

	var made := string_fx({"decay": 3.5, "damping": 0.6, "transpose": -5.0, "fine": 12.0, "position": 0.11, "mix": 0.8})
	var path := "user://string_resonator_test.tres"
	var holder := va(SAW, 0.02, 0.0, made)
	ResourceSaver.save(holder, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var back: SynthStringResonator = loaded.effect_chain.get_effects()[0]
	var kept: Array[String] = []
	for name: String in ["decay", "damping", "transpose", "fine", "position", "mix"]:
		if not is_equal_approx(back.get(name), made.get(name)):
			kept.append(name)
	check("saved and loaded", kept.is_empty(), "lost: %s" % [kept])
	DirAccess.remove_absolute(path)
	var copy := SynthOfflineRenderer.render_note(holder.duplicate(true), 45, 1.0, 0.4, 0.1)
	var same := SynthOfflineRenderer.render_note(loaded, 45, 1.0, 0.4, 0.1)
	check("copy and loaded file sound the same", difference(copy, same) == 0.0 and difference(copy, offline) > 0.01)

# A struck note whose envelope ends in the middle of a glide: the string goes on to the note.
func test_glide_in_the_tail() -> void:
	var config := va(7, 0.02, 0.0, string_fx({"decay": 6.0}))
	config.voice_mode = 1 # Mono
	config.glide_time = 0.4
	config.glide_mode = SynthConfiguration.GLIDE_ALWAYS
	var on := int(0.2 * SR)
	var s := mix(config, [[0, on - 100, 57], [on, 4 * SR, 64]], 2 * SR)
	var off := cents(frequency(s, hertz(64), SR, 1.0), hertz(64))
	check("a glide goes on after the oscillator has ended", absf(off) < 3.0, "%.2f cents" % off)

# --- the pitch of the engine ----------------------------------------------

func test_engine_pitch() -> void:
	# Pitch modulation, heard in the string that rings on after the burst.
	var config := va(7, 0.02, 0.0, string_fx({"decay": 4.0}))
	config.pitch_modulation.base_value = 7.0
	var s := mix(config, [[0, 2 * SR, 57]], SR / 2)
	var off := cents(frequency(s, hertz(64), SR, 0.15), hertz(64))
	check("the string follows the pitch parameter", absf(off) < 3.0, "%.2f cents" % off)

	# A faint hiss stays: a voice that had ended would get a new attack, not a glide.
	config = va(7, 0.02, 0.002, string_fx({"decay": 6.0}))
	config.voice_mode = 2 # Legato
	config.glide_time = 0.4
	var on := int(0.2 * SR)
	s = mix(config, [[0, 4 * SR, 57], [on, 4 * SR, 64]], 2 * SR)
	off = cents(frequency(s, hertz(64), SR, 1.0), hertz(64))
	check("the string ends a glide on the new note", absf(off) < 3.0, "%.2f cents" % off)
	var half := level_at(s, on + int(0.17 * SR), 2048, hertz(60.5))
	var ends := maxf(level_at(s, on + int(0.17 * SR), 2048, hertz(57)), level_at(s, on + int(0.17 * SR), 2048, hertz(64)))
	check("the string is between the notes midway", half > ends * 1.5, "%.4f, at the ends %.4f" % [half, ends])

# What a playing note publishes: every engine, and the player's pitch_scale.
func test_published_pitch() -> void:
	var plain := va(SINE, 0.02, 1.0)
	plain.pitch_modulation.base_value = 2.0
	var resonator := ResonatorSynthConfiguration.new()
	resonator.pitch_modulation = param(2.0, -24.0, 24.0)
	var layer := SynthLayer.new()
	layer.configuration = va(SINE, 0.02, 1.0)
	var layered := SynthLayeredConfiguration.new()
	var layers: Array[SynthLayer] = [layer]
	layered.layers = layers
	var sounds := {"virtual analog": [plain, 74.0], "resonator": [resonator, 74.0], "layered": [layered, 72.0]}
	for name: String in sounds:
		var player := AudioSynthPlayer.new()
		player.configuration = sounds[name][0]
		player.pitch_scale = 2.0
		root.add_child(player)
		await process_frame
		var note := player.get_context()
		note.note_on(60, 1.0)
		var tries := 0
		while tries < 600 and absf(note.get_sounding_note() - 60.0) < 0.5:
			tries += 1
			await process_frame
		check("%s publishes the pitch it sounds" % name, absf(note.get_sounding_note() - sounds[name][1]) < 0.05,
				"%.3f, expected %.1f" % [note.get_sounding_note(), sounds[name][1]])
		player.queue_free()
		await process_frame
	check("without an engine it is the note", context(47).get_sounding_note() == 47.0)

# --- key tracking ---------------------------------------------------------

func filter_classes() -> Array[String]:
	var out: Array[String] = []
	for type: String in ClassDB.get_inheriters_from_class("FilterEffect"):
		if ClassDB.can_instantiate(type) and type != "FormantFilter":
			out.append(type)
	out.sort()
	return out

func filter(type: String, cutoff: float, tracking: float) -> SynthAudioEffect:
	var fx: SynthAudioEffect = ClassDB.instantiate(type)
	fx.set("cutoff_base_value", cutoff)
	fx.set("resonance_base_value", 0.6)
	fx.set("gain_base_value", 9.0)
	fx.set("key_tracking", tracking)
	fx.set_sample_rate(SR)
	return fx

func test_key_tracking() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var noise := PackedFloat32Array()
	noise.resize(3000)
	for i in noise.size():
		noise[i] = rng.randf_range(-0.5, 0.5)
	var through := func(type: String, cutoff: float, tracking: float, note: float) -> PackedFloat32Array:
		return run(filter(type, cutoff, tracking), context(note), noise, noise.size())
	check("filter classes found", filter_classes().size() >= 8, str(filter_classes()))
	for type: String in filter_classes():
		var base: PackedFloat32Array = through.call(type, 800.0, 0.0, 60.0)
		var doubled: PackedFloat32Array = through.call(type, 1600.0, 0.0, 60.0)
		check("%s: the cutoff matters" % type, difference(base, doubled) > 0.01)
		check("%s: key_tracking 0 is bit identical on any note" % type, difference(through.call(type, 800.0, 0.0, 85.0), base) == 0.0)
		check("%s: an octave up is the cutoff an octave up" % type, difference(through.call(type, 800.0, 1.0, 72.0), doubled) == 0.0)
		check("%s: half tracking, two octaves" % type, difference(through.call(type, 800.0, 0.5, 84.0), doubled) == 0.0)
		check("%s: an octave down" % type, difference(through.call(type, 1600.0, 1.0, 48.0), base) == 0.0)
		# Through a voice: its copy of the effect and the engine's pitch.
		var tracked := va(SAW, 0.02, 1.0, filter(type, 800.0, 1.0))
		var fixed := va(SAW, 0.02, 1.0, filter(type, 1600.0, 0.0))
		check("%s: a voice tracks too" % type, difference(SynthOfflineRenderer.render_note(tracked, 72, 1.0, 0.1),
				SynthOfflineRenderer.render_note(fixed, 72, 1.0, 0.1)) < 1.0e-6)
	# Measured: the low-pass is 3 dB down an octave higher on the octave above.
	var gain := func(note: float, hz: float) -> float:
		var fx := filter("LowPassFilter", 1000.0, 1.0)
		fx.set("resonance_base_value", 0.0)
		var sine := PackedFloat32Array()
		sine.resize(6000)
		for i in sine.size():
			sine[i] = 0.5 * sin(TAU * hz * i / SR)
		return linear_to_db(level_at(run(fx, context(note), sine, 6000), 1900, 4096, hz) / 0.5)
	var at_60: float = gain.call(60.0, 1000.0)
	var at_72: float = gain.call(72.0, 2000.0)
	check("measured cutoff moves an octave", absf(at_60 + 3.0) < 0.3 and absf(at_72 - at_60) < 0.3,
			"%.2f dB at 1 kHz on note 60, %.2f dB at 2 kHz on note 72" % [at_60, at_72])
	var formant := FormantFilter.new()
	var hidden := true
	for info: Dictionary in formant.get_property_list():
		if info.name == "key_tracking":
			hidden = info.usage == PROPERTY_USAGE_NONE
	check("FormantFilter shows no key_tracking", hidden)

func _initialize() -> void:
	test_tuning()
	test_decay()
	test_tone()
	test_changes()
	test_new_notes()
	test_level()
	test_life()
	test_blocks_and_copies()
	test_engine_pitch()
	test_glide_in_the_tail()
	test_pitch_in_the_tail()
	test_layered_glide_and_reuse()
	test_seeded_steal()
	test_held_takeover()
	test_high_rates()
	test_transposed_takeover()
	test_rough_takeover()
	test_pluck_with_sustain()
	test_pluck_takeover()
	test_seeded_stereo()
	test_key_tracking()
	await test_published_pitch()
	print("%d failures" % failures.size())
	quit(0 if failures.is_empty() else 1)
