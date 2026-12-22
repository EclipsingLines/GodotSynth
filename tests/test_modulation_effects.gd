extends SceneTree
# The shared delay line (through the effects that use it), the ported delays,
# and chorus, flanger and phaser, at 44.1 and 48 kHz.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_modulation_effects.gd

const RATES: Array[int] = [44100, 48000]
const NEW_EFFECTS: Array[String] = ["Chorus", "Flanger", "Phaser"]

# First four echoes [sample, level] of an impulse at sample 100, wet only,
# recorded from the delays as they were before they moved to the shared delay
# line. FilteredDelay and TapeDelay were recorded again when their echo
# high-pass stopped being a second low-pass.
const ECHO_SETTINGS := {
	"DelayEffect": {"delay_time": 0.1, "feedback": 0.5, "mix": 1.0},
	"PingPongDelay": {"delay_time": 0.1, "offset": 0.5, "feedback": 0.6, "cross_feedback": 0.7, "mix": 1.0},
	"FilteredDelay": {"delay_time": 0.1, "feedback": 0.6, "lp_freq": 1.0, "hp_freq": 0.8, "resonance": 0.0, "mix": 1.0},
	"MultiTapDelay": {"base_delay": 0.1, "spread": 0.5, "taps": 3.0, "decay": 0.7, "feedback": 0.2, "mix": 1.0},
	"TapeDelay": {"delay_time": 0.1, "feedback": 0.5, "saturation": 0.0, "wow_amount": 0.0, "filtering": 1.0, "mix": 1.0},
	"ReverseDelay": {"delay_time": 0.1, "feedback": 0.5, "crossfade": 0.0, "mix": 1.0},
	"CombFilterDelay": {"delay_time": 0.01, "feedback": 0.8, "resonance": 0.5, "mix": 1.0},
}
const ECHOES := {
	"44100 DelayEffect": [[4510, 1.000000], [8920, 0.500000], [13330, 0.250000], [17740, 0.125000]],
	"44100 PingPongDelay": [[4510, 0.500000], [10022, 0.300000], [14432, 0.126000], [19944, 0.075600]],
	"44100 FilteredDelay": [[4510, 0.651744], [8920, 0.254863], [13330, 0.099663], [17740, 0.038973]],
	"44100 MultiTapDelay": [[4510, 1.000000], [6715, 0.700000], [8920, 0.690000], [11125, 0.280000]],
	"44100 TapeDelay": [[4510, 0.126873], [8924, 0.017713], [13337, 0.004154], [17771, -0.001274]],
	"44100 ReverseDelay": [[8718, 1.000000], [13128, 0.500000], [17538, 0.250000], [21948, 0.125000]],
	"44100 CombFilterDelay": [[100, 1.000000], [541, 1.000000], [982, 0.600000], [1423, 0.360000]],
	"48000 DelayEffect": [[4900, 1.000000], [9700, 0.500000], [14500, 0.250000], [19300, 0.125000]],
	"48000 PingPongDelay": [[4900, 0.500000], [10900, 0.300000], [15700, 0.126000], [21700, 0.075600]],
	"48000 FilteredDelay": [[4900, 0.642104], [9700, 0.247379], [14500, 0.095306], [19300, 0.036718]],
	"48000 MultiTapDelay": [[4900, 1.000000], [7300, 0.700000], [9700, 0.690000], [12100, 0.280000]],
	"48000 TapeDelay": [[4900, 0.117661], [9704, 0.016392], [14508, 0.003828], [19334, -0.001179]],
	"48000 ReverseDelay": [[9498, 1.000000], [14298, 0.500000], [19098, 0.250000], [23898, 0.125000]],
	"48000 CombFilterDelay": [[100, 1.000000], [580, 1.000000], [1060, 0.600000], [1540, 0.360000]],
}

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make_context() -> SynthNoteContext:
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	return context

# An effect with the given base values (mod ranges stay at their defaults).
func make_effect(type: String, settings: Dictionary, sample_rate: int) -> SynthAudioEffect:
	var effect: SynthAudioEffect = ClassDB.instantiate(type)
	for key: String in settings:
		var param: ModulatedParameter = effect.get_parameter(key)
		if param == null:
			check("%s has parameter %s" % [type, key], false, "missing")
			continue
		param.base_value = settings[key]
	effect.set_sample_rate(sample_rate)
	return effect

func run(effect: SynthAudioEffect, input: PackedFloat32Array) -> PackedFloat32Array:
	var context := make_context()
	var out := PackedFloat32Array()
	out.resize(input.size())
	for i in input.size():
		out[i] = effect.process_sample(input[i], context)
	return out

func sine(frequency: float, amplitude: float, count: int, sample_rate: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(count)
	for i in count:
		out[i] = amplitude * sin(TAU * frequency * i / sample_rate)
	return out

func noise(amplitude: float, count: int) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var out := PackedFloat32Array()
	out.resize(count)
	for i in count:
		out[i] = rng.randf_range(-amplitude, amplitude)
	return out

func peak(s: PackedFloat32Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(from, to):
		p = maxf(p, absf(s[i]))
	return p

func all_finite(s: PackedFloat32Array) -> bool:
	for v in s:
		if is_nan(v) or is_inf(v):
			return false
	return true

# Largest first or second difference in s[from, to).
func max_diff(s: PackedFloat32Array, order: int, from: int, to: int) -> float:
	var m := 0.0
	for i in range(from + order, to):
		var d := s[i] - s[i - 1] if order == 1 else s[i] - 2.0 * s[i - 1] + s[i - 2]
		m = maxf(m, absf(d))
	return m

# Magnitude of the frequency response at `frequency`, from an impulse response.
func response(impulse: PackedFloat32Array, frequency: float, sample_rate: int) -> float:
	var re := 0.0
	var im := 0.0
	for i in impulse.size():
		var phase := TAU * frequency * i / sample_rate
		re += impulse[i] * cos(phase)
		im -= impulse[i] * sin(phase)
	return sqrt(re * re + im * im)

func impulse_response(effect: SynthAudioEffect, count: int) -> PackedFloat32Array:
	var input := PackedFloat32Array()
	input.resize(count)
	input[0] = 1.0
	return run(effect, input)

# Largest deviation from the input sine delayed by `delay` samples.
func delayed_sine_error(out: PackedFloat32Array, frequency: float, delay: float, from: int, sample_rate: int) -> float:
	var error := 0.0
	for i in range(from, out.size()):
		error = maxf(error, absf(out[i] - sin(TAU * frequency * (i - delay) / sample_rate)))
	return error

func test_interpolation(sr: int) -> void:
	var frequency := 1000.0
	var w := TAU * frequency / sr
	var input := sine(frequency, 1.0, 3000, sr)

	# Integer read: a constant delay time reads whole samples, as before.
	var delay := make_effect("DelayEffect", {"delay_time": 0.0123456, "feedback": 0.0, "mix": 1.0}, sr)
	var whole := floorf(delay.get_parameter("delay_time").base_value * sr)
	var out := run(delay, input)
	var error := delayed_sine_error(out, frequency, whole, 1500, sr)
	# 1e-5: the input itself is stored as 32 bit floats.
	check("%d integer read" % sr, error < 1.0e-5, "error %s at %d samples" % [String.num_scientific(error), whole])

	# Linear read: while the delay time changes, the read follows its fraction.
	delay = make_effect("DelayEffect", {"delay_time": 0.0123456, "feedback": 0.0, "mix": 1.0}, sr)
	var param: ModulatedParameter = delay.get_parameter("delay_time")
	var bias: float = param.base_value * sr - whole
	var context := make_context()
	var positions := PackedFloat64Array()
	positions.resize(input.size())
	out = input.duplicate()
	for i in input.size():
		# 0.01 samples per sample, so the fraction runs through 30 cycles
		param.base_value = 0.0123456 + 0.01 * i / sr
		positions[i] = param.base_value * sr - bias
		out[i] = delay.process_sample(input[i], context)
	error = 0.0
	for i in range(1500, input.size()):
		error = maxf(error, absf(out[i] - sin(TAU * frequency * (i - positions[i]) / sr)))
	# Linear interpolation of a sine is off by at most w^2 / 8; 5% margin.
	var limit := w * w / 8.0 * 1.05
	check("%d linear read" % sr, error < limit, "error %s, limit %s" % [String.num_scientific(error), String.num_scientific(limit)])

	# Cubic read: a flanger that isn't sweeping is a plain fractional delay.
	var flanger := make_effect("Flanger", {"delay": 0.0023456, "depth": 0.0, "feedback": 0.0, "mix": 1.0}, sr)
	var position: float = flanger.get_parameter("delay").base_value * sr
	out = run(flanger, input)
	error = delayed_sine_error(out, frequency, position, 500, sr)
	# A four point Hermite read is about ten times closer than linear here
	# (third order in w): require better than a tenth of the linear bound.
	limit = w * w / 80.0
	check("%d cubic read" % sr, error < limit, "error %s, limit %s at %.3f samples" % [String.num_scientific(error), String.num_scientific(limit), position])

func test_echoes(sr: int) -> void:
	for type: String in ECHO_SETTINGS:
		var effect := make_effect(type, ECHO_SETTINGS[type], sr)
		var input := PackedFloat32Array()
		input.resize(24000)
		input[100] = 1.0
		var out := run(effect, input)
		var expected: Array = ECHOES["%d %s" % [sr, type]]
		var ok := true
		var found: Array[String] = []
		var previous := -200
		for echo: Array in expected:
			var at: int = echo[0]
			var level: float = echo[1]
			# 1e-5: rounding to six decimals, plus the tape delay, which now
			# works out its fraction from the delay, not a buffer position.
			if absf(out[at] - level) > 1.0e-5:
				ok = false
			# Nothing audible between the previous echo and this one. The
			# filtered echoes smear over a few dozen samples, hence the
			# margin; the tape echoes smear much further and are left out.
			if type != "ReverseDelay" and type != "TapeDelay" and at - previous > 200 and peak(out, previous + 200, at - 20) > 0.001:
				ok = false
			previous = at
			found.append("%d:%.6f" % [at, out[at]])
		check("%d %s echoes" % [sr, type], ok, " ".join(found))

# Delay time swept by 0.2 samples per sample under a 1 kHz sine. Reading whole
# samples repeats or skips one sample every few samples, which shows as a second
# difference of about A * w, seven times that of the sine itself.
func test_swept_delay(sr: int) -> void:
	var rate := 0.2
	var w := TAU * 1000.0 / sr
	var amplitude := 0.5
	var count := 8000
	var input := sine(1000.0, amplitude, count, sr)
	var cases := [
		["DelayEffect", "delay_time", 0.05, {"feedback": 0.0, "mix": 1.0}],
		["PingPongDelay", "delay_time", 0.06, {"feedback": 0.0, "mix": 1.0, "offset": 0.5}],
		["FilteredDelay", "delay_time", 0.05, {"feedback": 0.0, "mix": 1.0, "resonance": 0.0, "lp_freq": 1.0, "hp_freq": 0.8}],
		["MultiTapDelay", "base_delay", 0.06, {"feedback": 0.0, "mix": 1.0, "taps": 2.0, "spread": 0.5}],
		["TapeDelay", "delay_time", 0.05, {"feedback": 0.0, "mix": 1.0, "saturation": 0.0, "wow_amount": 0.0}],
		["ReverseDelay", "delay_time", 0.11, {"feedback": 0.9, "mix": 1.0}],
		["CombFilterDelay", "delay_time", 0.005, {"feedback": 0.0, "mix": 1.0}],
	]
	for case: Array in cases:
		var type: String = case[0]
		var effect := make_effect(type, case[3], sr)
		var param: ModulatedParameter = effect.get_parameter(case[1])
		var start: float = case[2]
		var context := make_context()
		var out := PackedFloat32Array()
		out.resize(count)
		for i in count:
			# MultiTap and PingPong have a second tap 1.5 times as far (rate 0.3).
			param.base_value = start + rate * i / sr
			out[i] = effect.process_sample(input[i], context)
		var limit := 0.0
		if type == "FilteredDelay" or type == "TapeDelay":
			# Their filters change the level: compare with the same effect at a
			# fixed delay. The delay is getting longer, so the sine is read at
			# 0.8 speed and second differences shrink to 0.64 of the fixed
			# ones; 0.85 leaves room for the interpolation. (The tape delay
			# always interpolated, so this only guards it.)
			var fixed: Dictionary = (case[3] as Dictionary).duplicate()
			fixed[case[1]] = start
			var still := run(make_effect(type, fixed, sr), input)
			limit = max_diff(still, 2, count / 2, count) * 0.85
		else:
			# A sine read at (1 + r) times speed has second differences of
			# A * (w * (1 + r))^2, r at most 0.3 in either direction; the comb
			# adds the dry sine. 50% margin.
			limit = amplitude * w * w * pow(1.3, 2) * 1.5
			if type == "CombFilterDelay":
				limit += amplitude * w * w * 1.5
			elif type == "MultiTapDelay":
				limit *= 1.7 # Two taps, at levels 1 and 0.7
		# The reverse delay only sounds after its first segment.
		var from := 6000 if type == "ReverseDelay" else count / 2
		var got := max_diff(out, 2, from, count)
		var level := peak(out, from, count)
		check("%d %s swept without steps" % [sr, type], got <= limit and level > 0.005, "second difference %.5f, limit %.5f, peak %.3f" % [got, limit, level])

# The reverse delay's crossfade depends on the segment length. Shortening the
# delay time while a segment plays must not move the fade under it.
func test_reverse_time_change(sr: int) -> void:
	var w := TAU * 1000.0 / sr
	var effect := make_effect("ReverseDelay", {"delay_time": 0.2, "crossfade": 0.5, "mix": 1.0}, sr)
	var input := sine(1000.0, 0.5, sr, sr)
	var context := make_context()
	var out := PackedFloat32Array()
	out.resize(input.size())
	var change := int(0.45 * sr) + sr / 4000 # Mid segment, sine at its crest
	for i in input.size():
		if i == change:
			effect.get_parameter("delay_time").base_value = 0.1
		out[i] = effect.process_sample(input[i], context)
	# Twice the slope of the sine.
	var limit := 2.0 * 0.5 * w
	var got := max_diff(out, 1, int(0.25 * sr), out.size())
	check("%d ReverseDelay time change mid segment" % sr, got < limit, "largest step %.4f, limit %.4f" % [got, limit])

# Every parameter at both ends of its range, in every combination.
func test_limits(sr: int) -> void:
	var names := {
		"Chorus": ["rate", "depth", "delay", "mix", "voices", "stereo_phase"],
		"Flanger": ["rate", "depth", "delay", "feedback", "mix", "stereo_phase"],
		"Phaser": ["rate", "depth", "center_frequency", "feedback", "mix", "stages", "stereo_phase"],
	}
	# Noise, then a constant (the worst case for positive feedback).
	var input := noise(0.5, 3000)
	for i in 3000:
		input.append(0.5)
	# Chorus: the cubic read can overshoot noise by a quarter (0.5 -> 0.625).
	# Flanger: feedback 0.95 gains at most 1 / (1 - 0.95) = 20 on 0.5, plus the
	# same overshoot. Phaser: the same loop gain bounds the energy, but all-pass
	# stages can peak above their input, so allow twice that. An unstable loop
	# would pass any such bound by orders of magnitude.
	var bounds := {"Chorus": 0.75, "Flanger": 12.5, "Phaser": 20.0}
	for type in NEW_EFFECTS:
		var keys: Array = names[type]
		var worst := 0.0
		var finite := true
		for combination in 1 << keys.size():
			var effect: SynthAudioEffect = ClassDB.instantiate(type)
			for k in keys.size():
				var param: ModulatedParameter = effect.get_parameter(keys[k])
				param.base_value = param.mod_max if combination & (1 << k) else param.mod_min
			effect.set_sample_rate(sr)
			var out := run(effect, input)
			finite = finite and all_finite(out)
			worst = maxf(worst, peak(out, 0, out.size()))
		check("%d %s finite and bounded at its limits" % [sr, type], finite and worst < bounds[type], "%d combinations, peak %.3f, bound %.2f" % [1 << keys.size(), worst, bounds[type]])

func make_config(master: SynthAudioEffect = null, voice: SynthAudioEffect = null) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 1.0
	amp.mod_type = 0
	var adsr := ADSR.new()
	adsr.attack = 0.01
	adsr.decay = 0.05
	adsr.sustain_level = 1.0
	adsr.release = 0.05
	amp.source = adsr
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	sound.pulse_width_modulation = ModulatedParameter.new()
	sound.top_waveform = 3
	sound.middle_waveform = 3
	sound.bottom_waveform = 3
	if master != null:
		var chain := EffectChain.new()
		chain.add_effect(master)
		sound.master_effect_chain = chain
	if voice != null:
		var chain := EffectChain.new()
		chain.add_effect(voice)
		sound.effect_chain = chain
	return sound

func test_stereo(sr: int) -> void:
	for type in NEW_EFFECTS:
		var config := make_config(ClassDB.instantiate(type))
		var out := SynthOfflineRenderer.render_note_stereo(config, 57.0, 1.0, 0.6, -1.0, sr)
		var side := 0.0
		var mid := 0.0
		for i in range(sr / 10, out.size()):
			side += pow(out[i].x - out[i].y, 2) / 4.0
			mid += pow(out[i].x + out[i].y, 2) / 4.0
		# Identical channels would give exactly zero. 0.05 (side 26 dB under
		# mid) is well clear of that; at the default settings the dry half is
		# all mid and the chorus, averaging three voices, is the narrowest.
		var ratio := sqrt(side / mid) if mid > 0.0 else 0.0
		check("%d %s left and right differ" % [sr, type], ratio > 0.05, "side/mid %.3f" % ratio)

		var param: ModulatedParameter = config.master_effect_chain.get_effects()[0].get_parameter("stereo_phase")
		param.base_value = 0.0
		out = SynthOfflineRenderer.render_note_stereo(config, 57.0, 1.0, 0.3, -1.0, sr)
		var widest := 0.0
		for frame in out:
			widest = maxf(widest, absf(frame.x - frame.y))
		check("%d %s with no phase offset is centred" % [sr, type], widest == 0.0, "largest left/right difference %s" % String.num_scientific(widest))

# The renderer builds its voice from a duplicate() of the chain, so wet output
# must equal the original effect run over the dry output.
func test_duplicate(sr: int) -> void:
	var settings := {
		"Chorus": {"rate": 3.1, "depth": 0.007, "delay": 0.009, "mix": 0.8, "voices": 2.0, "stereo_phase": 0.4},
		"Flanger": {"rate": 2.3, "depth": 0.9, "delay": 0.0004, "feedback": -0.8, "mix": 0.7, "stereo_phase": 0.4},
		"Phaser": {"rate": 2.7, "depth": 0.9, "center_frequency": 1500.0, "feedback": -0.7, "mix": 0.8, "stages": 10.0, "stereo_phase": 0.4},
	}
	var dry := SynthOfflineRenderer.render_note(make_config(), 57.0, 1.0, 0.3, -1.0, sr)
	for type: String in settings:
		var effect := make_effect(type, settings[type], sr)
		var wet := SynthOfflineRenderer.render_note(make_config(null, effect), 57.0, 1.0, 0.3, -1.0, sr)
		var direct := run(effect, dry)
		var difference := 0.0
		var changed := 0.0
		for i in wet.size():
			difference = maxf(difference, absf(wet[i] - direct[i]))
			changed = maxf(changed, absf(wet[i] - dry[i]))
		# Same code on the same floats: any difference is a lost setting.
		check("%d %s duplicate() gives equal output" % [sr, type], difference == 0.0 and changed > 0.05, "difference %s, effect changes the signal by %.3f" % [String.num_scientific(difference), changed])

		effect.reset()
		var again := run(effect, dry)
		check("%d %s reset() restarts it" % [sr, type], again == direct, "second run identical")

		# Saved resources hold the parameters as "<name>_parameter" properties.
		var saved := true
		for key: String in settings[type]:
			saved = saved and effect.get(key + "_parameter") == effect.get_parameter(key)
		var replacement := ModulatedParameter.new()
		effect.set("mix_parameter", replacement)
		saved = saved and effect.get_parameter("mix") == replacement
		check("%d %s parameter properties" % [sr, type], saved, "get and set")

func test_notches(sr: int) -> void:
	# Flanger, no sweep: x(t) + x(t - T) has notches at (2k + 1) / 2T.
	var flanger := make_effect("Flanger", {"delay": 0.001, "depth": 0.0, "feedback": 0.0, "mix": 0.5}, sr)
	var impulse := impulse_response(flanger, 512)
	var notches: Array[float] = []
	var teeth: Array[float] = []
	for k in 4:
		notches.append(response(impulse, 500.0 + 1000.0 * k, sr))
		teeth.append(response(impulse, 1000.0 * (k + 1), sr))
	# 0.01 is -40 dB. 20 Hz beside the first notch the gain is already 0.06, so
	# this pins it to within a few Hz. The cubic read loses a little at the top.
	check("%d flanger notches at 500, 1500, 2500, 3500 Hz" % sr, notches.max() < 0.01, "gains %s" % str(notches))
	check("%d flanger peaks between the notches" % sr, teeth.min() > 0.98, "gains %s" % str(teeth))

	# Phaser, no sweep: each all-pass turns the phase by -2 atan(t / tc) with
	# t = tan(pi f / sr); mixed half and half, N stages cancel where the total is
	# an odd multiple of pi, t = tc * tan((2k + 1) pi / 2N).
	var center := 1000.0
	for stages: int in [4, 7, 12]:
		var phaser := make_effect("Phaser", {"center_frequency": center, "depth": 0.0, "feedback": 0.0, "mix": 0.5, "stages": stages}, sr)
		impulse = impulse_response(phaser, 2048)
		var tc := tan(PI * center / sr)
		var at_notch := 0.0
		var beside := 1.0
		var at_peak := 1.0
		var found: Array[String] = []
		var k := 0
		while 2 * k + 1 < stages:
			var f := sr / PI * atan(tc * tan((2 * k + 1) * PI / (2.0 * stages)))
			at_notch = maxf(at_notch, response(impulse, f, sr))
			beside = minf(beside, minf(response(impulse, f * 0.97, sr), response(impulse, f * 1.03, sr)))
			found.append("%.1f" % f)
			k += 1
		for m in range(1, (stages - 1) / 2 + 1):
			var f := sr / PI * atan(tc * tan(m * PI / stages))
			at_peak = minf(at_peak, response(impulse, f, sr))
		# -40 dB at the notch, and more than that 3% either side of it.
		check("%d phaser %d stages notches" % [sr, stages], at_notch < 0.01 and beside > 0.015 and at_peak > 0.99, "at %s Hz: gain %.5f, 3%% away %.4f, peaks %.4f" % [", ".join(found), at_notch, beside, at_peak])

# After get_tail_length() of silence the output must be gone.
func test_tail(sr: int) -> void:
	var cases := [
		["Chorus", {}],
		["Chorus", {"delay": 0.03, "depth": 0.01}],
		["Flanger", {}],
		["Flanger", {"delay": 0.01, "feedback": 0.95, "mix": 1.0}],
		["Flanger", {"feedback": -0.95, "depth": 1.0}],
		["Phaser", {}],
		["Phaser", {"stages": 12.0, "center_frequency": 50.0, "depth": 1.0, "feedback": 0.95, "rate": 0.01}],
		["Phaser", {"stages": 12.0, "feedback": -0.95}],
	]
	for case: Array in cases:
		var effect := make_effect(case[0], case[1], sr)
		var tail := effect.get_tail_length()
		var burst := int(0.3 * sr)
		var start := burst + int(ceil(tail * sr))
		var input := noise(0.5, burst)
		input.resize(start + sr / 10)
		var out := run(effect, input)
		var before := peak(out, 0, burst)
		var after := peak(out, start, out.size())
		# -60 dB below the level while the input played, the usual tail length.
		check("%d %s %s tail ends in silence" % [sr, case[0], case[1]], after <= before * 0.001, "tail %.3f s, level %s of %.3f" % [tail, String.num_scientific(after), before])

# Changing rate or depth in one step while a sine plays.
func test_no_clicks(sr: int) -> void:
	var count := 12000
	var change := 6000
	var input := sine(440.0, 0.5, count, sr)
	var changes := [["rate", 0.5, 8.0], ["rate", 8.0, 0.5], ["depth", 0.0, 1.0], ["depth", 1.0, 0.0]]
	for type in NEW_EFFECTS:
		for c: Array in changes:
			var key: String = c[0]
			var full := 0.01 if type == "Chorus" else 1.0
			var from: float = c[1] * (full if key == "depth" else 1.0)
			var to: float = c[2] * (full if key == "depth" else 1.0)
			var settings := {key: from}
			if key == "depth":
				settings["rate"] = 2.0 # So the change lands well into the sweep
			if type != "Chorus":
				settings["feedback"] = 0.0 # Resonance would raise the slope
			var effect := make_effect(type, settings, sr)
			var context := make_context()
			var out := PackedFloat32Array()
			out.resize(count)
			for i in count:
				if i == change:
					effect.get_parameter(key).base_value = to
				out[i] = effect.process_sample(input[i], context)
			# A click shows in the second difference, which for the sine alone
			# is only A * w^2. A smoothed sweep reads up to twice as fast
			# (second differences up to 4 A w^2); twice that is the limit.
			var w := TAU * 440.0 / sr
			var limit := 8.0 * 0.5 * w * w
			var got := max_diff(out, 2, change - 100, count)
			check("%d %s %s %s -> %s without a click" % [sr, type, key, from, to], got < limit, "second difference %.5f, limit %.5f" % [got, limit])

# Impulse response from now on, after enough silence for the line to empty.
func later_impulse(effect: SynthAudioEffect, context: SynthNoteContext, silence: int) -> PackedFloat32Array:
	for i in silence:
		effect.process_sample(0.0, context)
	var out := PackedFloat32Array()
	out.resize(6000)
	for i in out.size():
		out[i] = effect.process_sample(1.0 if i == 0 else 0.0, context)
	return out

func difference(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	var m := 0.0
	for i in a.size():
		m = maxf(m, absf(a[i] - b[i]))
	return m

# Once a delay time holds again it must sound like an effect that never had
# another one: after a jump at once, after steps of less than a sample and after
# sweeps once the read has glided onto a whole sample (at most 1000 samples).
func test_time_change(sr: int) -> void:
	# The times have different fractions of a sample at both rates.
	var cases := [
		["DelayEffect", "delay_time", 0.0201, {"feedback": 0.5, "mix": 1.0}],
		["PingPongDelay", "delay_time", 0.0201, {"feedback": 0.5, "mix": 1.0}],
		["FilteredDelay", "delay_time", 0.0201, {"feedback": 0.3, "mix": 1.0, "resonance": 0.0}],
		["MultiTapDelay", "base_delay", 0.0601, {"feedback": 0.1, "mix": 1.0, "taps": 3.0}],
		["CombFilterDelay", "delay_time", 0.00201041, {"feedback": 0.5, "mix": 1.0}],
	]
	# Each is [name, times before the final one as [offset in samples, how long]]
	var histories := {
		"a jump": [[217.3, 3000]],
		"a jump of 1.4 samples": [[1.4, 3000]],
		"a step of 0.4 samples": [[0.4, 3000]],
		"a slow sweep": [],
		"a stepped control": [[30.7, 256], [20.3, 256], [10.6, 256]],
	}
	for i in 3000:
		histories["a slow sweep"].append([(3000 - i) * 0.003, 1])
	for case: Array in cases:
		var type: String = case[0]
		var settings: Dictionary = (case[3] as Dictionary).duplicate()
		settings[case[1]] = case[2]
		var context := make_context()
		var fresh := later_impulse(make_effect(type, settings, sr), context, 0)
		for history: String in histories:
			var effect := make_effect(type, settings, sr)
			var param: ModulatedParameter = effect.get_parameter(case[1])
			for step: Array in histories[history]:
				param.base_value = case[2] + step[0] / sr
				for i in int(step[1]):
					effect.process_sample(0.0, context)
			param.base_value = case[2]
			# The filtered delay's filters are silent by then too.
			var got := difference(later_impulse(effect, context, 8000), fresh)
			# 1e-6: only the filtered delay's filters may keep a trace.
			check("%d %s constant time after %s" % [sr, type, history], got < 1.0e-6, "difference %s" % String.num_scientific(got))

# A jump must take effect at once, not glide: the second sample after it already
# reads whole samples. (A tuned comb keeps any treble lost in its loop.)
func test_jump_snaps(sr: int) -> void:
	var effect := make_effect("DelayEffect", {"delay_time": 0.0201, "feedback": 0.0, "mix": 1.0}, sr)
	var param: ModulatedParameter = effect.get_parameter("delay_time")
	var context := make_context()
	var input := noise(0.5, 4000)
	var out := PackedFloat32Array()
	out.resize(input.size())
	for i in input.size():
		if i == 2000:
			param.base_value = 0.0100105
		out[i] = effect.process_sample(input[i], context)
	var whole := int(floorf(param.base_value * sr))
	var error := 0.0
	for i in range(2001, out.size()):
		error = maxf(error, absf(out[i] - input[i - whole]))
	check("%d delay time jump reads whole samples at once" % sr, error == 0.0, "largest difference %s" % String.num_scientific(error))

# Sweeps the constant-time logic could mistake for a hold or a jump: a very slow
# one, whose float delay holds for several samples at a time, and one faster than
# a sample per sample.
func test_extreme_sweeps(sr: int) -> void:
	var w := TAU * 200.0 / sr
	var input := sine(200.0, 0.5, sr, sr)
	# [name, start in seconds, seconds per second]
	for case: Array in [["very slow", 1.5, 0.0001], ["very fast", 1.8, -1.5]]:
		var effect := make_effect("DelayEffect", {"delay_time": case[1], "feedback": 0.0, "mix": 1.0}, sr)
		var param: ModulatedParameter = effect.get_parameter("delay_time")
		var context := make_context()
		var out := PackedFloat32Array()
		out.resize(input.size())
		var count := input.size()
		# Fill the line first, so there is signal to read from the start.
		for i in sr * 2:
			effect.process_sample(input[i % sr], context)
		for i in count:
			param.base_value = case[1] + case[2] * i / sr
			out[i] = effect.process_sample(input[i], context)
		# Read speed is |1 - rate|; 50% margin. Whole samples would give a
		# second difference of about A * w.
		var speed := maxf(absf(1.0 - case[2]), 1.0)
		var limit := 0.5 * w * w * speed * speed * 1.5
		# The fast sweep only hears signal once the input is older than the delay.
		var from := 2
		var got := max_diff(out, 2, from, count)
		check("%d DelayEffect %s sweep without steps" % [sr, case[0]], got <= limit and peak(out, from, count) > 0.4, "second difference %s, limit %s" % [String.num_scientific(got), String.num_scientific(limit)])

# Two notes with different delay times on one pooled voice: the second must sound
# as it does on a voice that never played the first.
func test_reused_voice(sr: int) -> void:
	for case: Array in [["DelayEffect", 0.0201, 0.0300215, {"feedback": 0.8}], ["CombFilterDelay", 0.0051, 0.00201041, {"feedback": 0.9, "resonance": 1.0}]]:
		var type: String = case[0]
		var config := make_config(null, make_effect(type, case[3], sr))
		# Quiet enough that the resonating comb doesn't clip the mix
		config.amplitude_modulation.mod_amount = 0.02
		var renders: Array[PackedVector2Array] = []
		for reused: bool in [false, true]:
			var mixer := SynthOfflineMixer.new()
			mixer.init(sr)
			mixer.add_track(config, 1)
			if reused:
				mixer.schedule_note(0, 57.0, 1.0, 0, sr / 30, {"fx0.delay_time": case[1]})
			# 4 s later the first note has died away
			mixer.schedule_note(0, 57.0, 1.0, 4 * sr, 4 * sr + sr / 30, {"fx0.delay_time": case[2]})
			mixer.render(4 * sr)
			renders.append(mixer.render(sr / 2))
		# RMS of the first difference over RMS, a measure of treble
		var brightness: Array[float] = []
		for render in renders:
			var slope := 0.0
			var level := 0.0
			for i in range(sr / 25, sr * 7 / 100):
				slope += pow(render[i].x - render[i - 1].x, 2)
				level += pow(render[i].x, 2)
			brightness.append(sqrt(slope / level) if level > 0.0 else 0.0)
		# The oscillator is not restarted identically on a used voice, so
		# compare the spectrum, not samples; 5% is far below the 20% and more
		# that reading between samples loses.
		var ratio := brightness[1] / brightness[0] if brightness[0] > 0.0 else 0.0
		check("%d %s second note on a reused voice" % [sr, type], absf(ratio - 1.0) < 0.05, "brightness %.4f, on a fresh voice %.4f" % [brightness[1], brightness[0]])

# The default ranges allow a 15 s tap; the line stops at 5 s and later taps read
# there.
func test_multi_tap_cap(sr: int) -> void:
	var effect := make_effect("MultiTapDelay", {"base_delay": 1.0, "spread": 2.0, "taps": 4.0, "decay": 0.5, "feedback": 0.0, "mix": 1.0}, sr)
	var input := PackedFloat32Array()
	input.resize(sr * 8)
	input[0] = 1.0
	var out := run(effect, input)
	# Taps at 1, 3, 5 and 7 s, levels 1, 0.5, 0.25, 0.125: the last reads at 5 s.
	var ok := out[sr] == 1.0 and out[sr * 3] == 0.5 and out[sr * 5] == 0.375 and peak(out, sr * 5 + 1, out.size()) == 0.0
	check("%d MultiTapDelay taps clamp at 5 s" % sr, ok, "levels %.4f %.4f %.4f, later peak %.4f" % [out[sr], out[sr * 3], out[sr * 5], peak(out, sr * 5 + 1, out.size())])

# Chorus and flanger against the delays they should be reading, from a sine: this
# pins the sweep period, depth and the spacing of the chorus voices.
func test_sweep_shape(sr: int) -> void:
	var rate := 2.0
	var w := TAU * 500.0 / sr
	var input := sine(500.0, 1.0, sr, sr)
	for voices: int in [2, 3]:
		var effect := make_effect("Chorus", {"rate": rate, "depth": 0.004, "delay": 0.01, "mix": 1.0, "voices": voices}, sr)
		var out := run(effect, input)
		var error := 0.0
		for i in range(sr / 20, out.size()):
			var expected := 0.0
			for v in voices:
				var seconds := 0.01 + 0.004 * (0.5 + 0.5 * sin(TAU * (rate * i / sr + v / 3.0)))
				expected += sin(w * (i - seconds * sr)) / voices
			error = maxf(error, absf(out[i] - expected))
		# Cubic reads and float rounding; a wrong period or spacing is above 0.1.
		check("%d chorus %d voices sweep period and spacing" % [sr, voices], error < 0.002, "largest difference %s" % String.num_scientific(error))

	var flanger := make_effect("Flanger", {"rate": rate, "depth": 0.5, "delay": 0.002, "feedback": 0.0, "mix": 1.0}, sr)
	var swept := run(flanger, input)
	var worst := 0.0
	for i in range(sr / 20, swept.size()):
		var seconds := 0.002 + 0.5 * (0.01 - 0.002) * (0.5 - 0.5 * sin(TAU * (rate * i / sr + 0.25)))
		worst = maxf(worst, absf(swept[i] - sin(w * (i - seconds * sr))))
	check("%d flanger sweep period" % sr, worst < 0.002, "largest difference %s" % String.num_scientific(worst))

	# The phaser repeats after one period and not after half of one.
	var phaser := make_effect("Phaser", {"rate": rate, "depth": 1.0, "feedback": 0.0, "mix": 1.0}, sr)
	var out := run(phaser, input)
	var period := int(sr / rate)
	var again := 0.0
	var half := 0.0
	for i in range(sr / 10, sr / 2):
		again = maxf(again, absf(out[i + period] - out[i]))
		half = maxf(half, absf(out[i + period / 2] - out[i]))
	check("%d phaser sweep period" % sr, again < 0.002 and half > 0.1, "change after a period %s, after half of one %.3f" % [String.num_scientific(again), half])

# 100 samples of a NaN parameter must leave nothing behind.
func test_nan(sr: int) -> void:
	var names := {
		"Chorus": ["rate", "depth", "delay", "mix", "voices", "stereo_phase"],
		"Flanger": ["rate", "depth", "delay", "feedback", "mix", "stereo_phase"],
		"Phaser": ["rate", "depth", "center_frequency", "feedback", "mix", "stages", "stereo_phase"],
	}
	var input := sine(440.0, 0.5, 8000, sr)
	for type: String in names:
		for key: String in names[type]:
			var effect: SynthAudioEffect = ClassDB.instantiate(type)
			effect.set_sample_rate(sr)
			var param: ModulatedParameter = effect.get_parameter(key)
			var good := param.base_value
			var context := make_context()
			var out := PackedFloat32Array()
			out.resize(input.size())
			for i in input.size():
				if i == 2000:
					param.base_value = NAN
				elif i == 2100:
					param.base_value = good
				out[i] = effect.process_sample(input[i], context)
			# NaN from the first sample on, as well
			effect.reset()
			param.base_value = NAN
			var from_start := run(effect, input.slice(0, 100))
			param.base_value = good
			from_start.append_array(run(effect, input.slice(100)))
			var ok := all_finite(out) and all_finite(from_start) and peak(out, 0, out.size()) < 2.0 and peak(from_start, 0, from_start.size()) < 2.0
			check("%d %s recovers from a NaN %s" % [sr, type, key], ok, "peaks %.3f and %.3f" % [peak(out, 0, out.size()), peak(from_start, 0, from_start.size())])

# Switching the phaser's stage count while a sine plays.
func test_phaser_stage_change(sr: int) -> void:
	var input := sine(440.0, 0.5, 12000, sr)
	var w := TAU * 440.0 / sr
	for change: Array in [[6.0, 12.0], [12.0, 4.0], [4.0, 5.0]]:
		var effect := make_effect("Phaser", {"stages": change[0], "feedback": 0.0}, sr)
		var context := make_context()
		var out := PackedFloat32Array()
		out.resize(input.size())
		for i in input.size():
			if i == 6000:
				effect.get_parameter("stages").base_value = change[1]
			out[i] = effect.process_sample(input[i], context)
		# As for rate and depth changes above
		var limit := 8.0 * 0.5 * w * w
		var got := max_diff(out, 2, 5900, out.size())
		check("%d Phaser stages %d -> %d without a click" % [sr, change[0], change[1]], got < limit, "second difference %.5f, limit %.5f" % [got, limit])

func _initialize() -> void:
	for sr in RATES:
		test_interpolation(sr)
		test_time_change(sr)
		test_jump_snaps(sr)
		test_extreme_sweeps(sr)
		test_reused_voice(sr)
		test_multi_tap_cap(sr)
		test_sweep_shape(sr)
		test_nan(sr)
		test_phaser_stage_change(sr)
		test_echoes(sr)
		test_swept_delay(sr)
		test_reverse_time_change(sr)
		test_limits(sr)
		test_stereo(sr)
		test_duplicate(sr)
		test_notches(sr)
		test_tail(sr)
		test_no_clicks(sr)

	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
