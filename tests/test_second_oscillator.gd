extends SceneTree
# Oscillator B (hard sync, ring, phase modulation) and the pink, brown and
# pitched noise of the virtual analog engine, checked on rendered audio.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_second_oscillator.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const TRIANGLE := 2
const SAW := 3
const NOISE := 7
const SUPER_SAW := 8
const SUB_SQUARE := 9
const PINK := 14
const BROWN := 15
const PITCHED := 16
const LEVEL := 0.4 # Amplitude of the test sounds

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

func lfo(rate: float) -> LFO:
	var source := LFO.new()
	source.rate = rate
	return source

# The inspector strips a group's prefix from the names; nothing may be left empty.
func test_labels() -> void:
	var prefix := ""
	var groups := 0
	var bad: Array[String] = []
	for info: Dictionary in VASynthConfiguration.new().get_property_list():
		if info.usage & PROPERTY_USAGE_GROUP:
			prefix = info.hint_string
			groups += int(info.name in ["Unison", "Oscillator B"])
		elif info.usage & PROPERTY_USAGE_CATEGORY:
			prefix = ""
		elif not prefix.is_empty():
			var name: String = info.name
			if not name.begins_with(prefix) and not prefix.begins_with(name):
				prefix = "" # The group ends here
			elif name.trim_prefix(prefix).is_empty():
				bad.append(name)
	check("inspector: every property of the two groups has a label", groups == 2 and bad.is_empty(), "%d groups, %s" % [groups, bad])

# A sound with `wave` in all three slots.
func sound(wave: int) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	config.waveform_modulation = param(0.5)
	config.amplitude_modulation = param(LEVEL)
	config.pitch_modulation = param(0.0, -48.0, 48.0)
	config.pulse_width_modulation = param(0.5)
	return config

# The same with oscillator B; settings: {property: value}.
func dual(wave: int, wave_b: int, settings := {}) -> VASynthConfiguration:
	var config := sound(wave)
	config.osc_b = true
	config.osc_b_waveform = wave_b
	for name: String in settings:
		config.set(name, settings[name])
	return config

func note_of(frequency: float) -> float:
	return 69.0 + 12.0 * log(frequency / 440.0) / log(2.0)

# A sound tuned to exactly `frequency` when played at note 69.
func tuned(config: VASynthConfiguration, frequency: float) -> VASynthConfiguration:
	config.pitch_modulation = param(note_of(frequency) - 69.0, -48.0, 48.0)
	return config

func render(config: SynthConfiguration, seconds := 0.5, note := 69.0, release := -1.0, block := 512) -> PackedFloat32Array:
	var frames := SynthOfflineRenderer.render_note_stereo(config, note, 1.0, seconds, release, SR, block)
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i in frames.size():
		out[i] = 0.5 * (frames[i].x + frames[i].y)
	return out

# notes: [note, on seconds, off seconds, controls].
func play(config: SynthConfiguration, notes: Array, seconds: float, changes: Array = [], polyphony := 4) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, polyphony)
	for note: Array in notes:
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

func rms(samples: PackedFloat32Array, from := 0, to := -1) -> float:
	var sum := 0.0
	var last := samples.size() if to < 0 else to
	for i in range(from, last):
		sum += samples[i] * samples[i]
	return sqrt(sum / maxi(last - from, 1))

func mean(samples: PackedFloat32Array) -> float:
	var sum := 0.0
	for v in samples:
		sum += v
	return sum / maxi(samples.size(), 1)

func apart(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	if a.size() != b.size():
		return INF
	var top := 0.0
	for i in a.size():
		top = maxf(top, absf(a[i] - b[i]))
	return top

func step(samples: PackedFloat32Array, from := 1, to := -1) -> float:
	var top := 0.0
	for i in range(maxi(from, 1), samples.size() if to < 0 else to):
		top = maxf(top, absf(samples[i] - samples[i - 1]))
	return top

func finite(samples: PackedFloat32Array) -> bool:
	for v in samples:
		if not is_finite(v):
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

# Power spectrum of the first `size` samples (a power of two), Hann window.
func spectrum(samples: PackedFloat32Array, size: int, from := 0) -> PackedFloat64Array:
	var re := PackedFloat64Array()
	var im := PackedFloat64Array()
	re.resize(size)
	im.resize(size)
	var j := 0
	for i in size:
		re[j] = samples[from + i] * (0.5 - 0.5 * cos(TAU * i / size))
		var bit := size >> 1
		while bit > 0 and j & bit:
			j ^= bit
			bit >>= 1
		j |= bit
	var length := 2
	while length <= size:
		for k in length / 2:
			var wr := cos(-TAU * k / length)
			var wi := sin(-TAU * k / length)
			for start in range(k, size, length):
				var other := start + length / 2
				var tr := re[other] * wr - im[other] * wi
				var ti := re[other] * wi + im[other] * wr
				re[other] = re[start] - tr
				im[other] = im[start] - ti
				re[start] += tr
				im[start] += ti
		length *= 2
	var out := PackedFloat64Array()
	out.resize(size / 2)
	for i in size / 2:
		out[i] = re[i] * re[i] + im[i] * im[i]
	return out

# Level in dB of what is not a harmonic of `fundamental`, against what is.
func aliasing(samples: PackedFloat32Array, fundamental: float) -> float:
	const SIZE := 16384
	var power := spectrum(samples, SIZE, 1000)
	var signal_power := 0.0
	var rest := 0.0
	for i in range(3, power.size()):
		var frequency := float(i) * SR / SIZE
		var off := absf(frequency - roundf(frequency / fundamental) * fundamental) * SIZE / SR
		if off <= 3.0:
			signal_power += power[i]
		else:
			rest += power[i]
	return 10.0 * log(rest / signal_power) / log(10.0)

# A saw that is reset the naive way: at the first sample after the master's wrap.
func naive_sync(fundamental: float, ratio: float, count: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(count)
	var a := 0.0
	var b := 0.0
	for i in count:
		out[i] = LEVEL * (2.0 * b - 1.0)
		a += fundamental / SR
		b = fposmod(b + ratio * fundamental / SR, 1.0)
		if a >= 1.0:
			a -= 1.0
			b = 0.0
	return out

func test_off_and_alone() -> void:
	var plain := render(sound(SAW))
	var off := sound(SAW)
	off.osc_b_pitch = 7.0
	off.osc_b_mix = 1.0
	off.osc_b_ring = 1.0
	off.osc_b_fm = 3.0
	off.osc_b_sync = true
	check("off: the settings of B change nothing", render(off) == plain)
	check("mix 0: A alone", render(dual(SAW, SINE, {"osc_b_mix": 0.0, "osc_b_pitch": 5.0})) == plain)
	for wave: int in [SINE, SQUARE, SAW, SUB_SQUARE]:
		for pitch: float in [-12.0, 7.0, 19.5]:
			var only_b := render(dual(SAW, wave, {"osc_b_mix": 1.0, "osc_b_pitch": pitch}), 0.3)
			var reference := sound(wave)
			reference.pitch_modulation = param(pitch, -48.0, 48.0)
			var wanted := render(reference, 0.3)
			var difference := PackedFloat32Array()
			difference.resize(wanted.size())
			for i in wanted.size():
				difference[i] = only_b[i] - wanted[i]
			var error := rms(difference) / rms(wanted)
			check("mix 1: wave %d at %+.1f semitones is B alone" % [wave, pitch], error < 0.02, str(error))
	var both := render(dual(SINE, SINE, {"osc_b_pitch": 12.0}))
	check("mix 0.5: half of each", absf(tone(both, 440.0) - 0.5 * LEVEL) < 0.01 and absf(tone(both, 880.0) - 0.5 * LEVEL) < 0.01,
			"%f %f" % [tone(both, 440.0), tone(both, 880.0)])
	var sub := render(dual(SINE, SUB_SQUARE, {"osc_b_mix": 1.0}))
	check("B: a sub square is an octave down", tone(sub, 220.0) > 0.4 and tone(sub, 440.0) < 0.02)
	# At half the sample rate a sine that starts at 0 is sampled at its zeros only.
	var top := render(dual(SINE, SINE, {"osc_b_mix": 1.0, "osc_b_pitch": 48.0}), 0.2, 108.0)
	check("B: stops at half the sample rate", finite(top) and rms(top) < 0.01, str(rms(top)))

func test_sync() -> void:
	for ratio: float in [2.3, 6.7]:
		var pitch := 12.0 * log(ratio) / log(2.0)
		for f: float in [1046.5, 2093.0]:
			var config := tuned(dual(SAW, SAW, {"osc_b_mix": 1.0, "osc_b_pitch": pitch, "osc_b_sync": true}), f)
			var out := render(config)
			var clean := aliasing(out, f)
			var naive := aliasing(naive_sync(f, ratio, out.size()), f)
			print("  sync %.0f Hz ratio %.1f: aliasing %.1f dB, naive %.1f dB" % [f, ratio, clean, naive])
			check("sync %.0f Hz ratio %.1f: below -15 dB and 10 dB under a naive reset" % [f, ratio],
					clean < -15.0 and clean < naive - 10.0, "%.1f, naive %.1f" % [clean, naive])
	for wave: int in [SINE, SQUARE, SAW, TRIANGLE]:
		var config := tuned(dual(SINE, wave, {"osc_b_mix": 1.0, "osc_b_pitch": 17.3, "osc_b_sync": true}), 441.0)
		var out := render(config)
		var period := 0.0
		for i in range(1000, 5000):
			period = maxf(period, absf(out[i + 100] - out[i]))
		check("sync wave %d: repeats with A's cycle" % wave, period < 0.01, str(period))
	var free := render(tuned(dual(SINE, SINE, {"osc_b_mix": 1.0, "osc_b_pitch": 17.3}), 441.0))
	check("sync: without it B runs free", absf(free[1100] - free[1000]) + absf(free[1125] - free[1025]) > 0.05)
	# The ratio sweeps two octaves: each cycle of A is nearly the one before.
	var sweep := tuned(dual(SINE, SINE, {"osc_b_mix": 1.0, "osc_b_sync": true}), 441.0)
	sweep.osc_b_pitch_modulation = param(12.0, -48.0, 48.0, lfo(0.5), 12.0)
	var swept := render(sweep, 2.0)
	var jump := 0.0
	for i in range(100, swept.size() - 100):
		jump = maxf(jump, absf(swept[i + 100] - swept[i]))
	check("sync: a slow sweep of the ratio has no clicks", jump < 0.2 * LEVEL, str(jump))

func test_ring_and_fm() -> void:
	var ratio := 12.0 * log(0.3) / log(2.0)
	var ring := render(tuned(dual(SINE, SINE, {"osc_b_ring": 1.0, "osc_b_pitch": ratio}), 1000.0))
	var half := 0.5 * LEVEL
	check("ring: sum and difference", absf(tone(ring, 700.0) - half) < 0.01 and absf(tone(ring, 1300.0) - half) < 0.01
			and tone(ring, 1000.0) < 0.005 and tone(ring, 300.0) < 0.005,
			"%f %f %f %f" % [tone(ring, 700.0), tone(ring, 1300.0), tone(ring, 1000.0), tone(ring, 300.0)])
	var fm := render(tuned(dual(SINE, SINE, {"osc_b_mix": 0.0, "osc_b_fm": 2.0, "osc_b_pitch": ratio}), 1000.0))
	# The Bessel functions of the first kind at 2.
	var bessel: Array[float] = [0.22389, 0.57672, 0.35283, 0.12894]
	var found: Array[float] = []
	var ok := true
	for k in 4:
		for sign: float in [-1.0, 1.0]:
			var level := tone(fm, 1000.0 + sign * k * 300.0) / LEVEL
			found.append(level)
			ok = ok and absf(level - bessel[k]) < 0.015
	check("fm: the sidebands of index 2", ok, str(found))
	check("ring: A's noise is in it", rms(render(dual(NOISE, SINE, {"osc_b_ring": 1.0}))) > 0.1)
	for wave: int in [SAW, SQUARE, SUB_SQUARE, SUPER_SAW, TRIANGLE]:
		var deep := render(dual(wave, SINE, {"osc_b_mix": 0.0, "osc_b_fm": 12.0, "osc_b_pitch": 19.0}), 0.3, 96.0)
		check("fm: wave %d at index 12 stays in range" % wave, finite(deep) and step(deep) <= 6.0 * LEVEL and rms(deep) > 0.01 and rms(deep) < 2.0 * LEVEL,
				"%f %f" % [step(deep), rms(deep)])

func test_fm_smoothing() -> void:
	# Both at one pitch, so every sideband is a harmonic and the rest is aliasing.
	# With a step width that ignores the modulation it is above -15 dB.
	for wave: int in [SAW, SQUARE]:
		var config := tuned(dual(wave, SINE, {"osc_b_mix": 0.0, "osc_b_fm": 5.0}), 446.0)
		var level := aliasing(render(config), 446.0)
		print("  fm on wave %d: aliasing %.1f dB" % [wave, level])
		check("fm: the steps of wave %d are smoothed at the speed of the read phase" % wave, level < -20.0, str(level))

# 1 copy against 2 to 7: the mean stays, and so does the level.
func test_unison_mean() -> void:
	var cases: Array = [
		["synced saw +7", SINE, SAW, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": 7.0}],
		["synced square +7", SINE, SQUARE, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": 7.0}],
		["synced sine -12", SINE, SINE, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": -12.0}],
		["synced sub square +17", SINE, SUB_SQUARE, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": 17.0}],
		["synced triangle +9", SINE, 2, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": 9.0}],
		["saws an octave apart", SAW, SAW, {"osc_b_pitch": 12.0}],
		["ring of noise and noise", NOISE, PINK, {"osc_b_ring": 1.0}],
	]
	for entry: Array in cases:
		var one := render(dual(entry[1], entry[2], entry[3]), 2.0, 57.0)
		var means: Array[float] = []
		var levels: Array[float] = []
		var ok := true
		for count in range(2, 8):
			var settings: Dictionary = (entry[3] as Dictionary).duplicate()
			settings["unison"] = count
			var out := render(dual(entry[1], entry[2], settings), 2.0, 57.0)
			means.append(snappedf((mean(out) - mean(one)) / LEVEL, 0.001))
			levels.append(snappedf(20.0 * log(rms(out) / rms(one)) / log(10.0), 0.01))
			ok = ok and absf(means.back()) < 0.05 and absf(levels.back()) < 1.0
		check("unison: %s keeps its mean and level" % entry[0], ok, "mean %s, dB %s" % [means, levels])

# The offset of synced ring stays in: nothing may switch on or off with FM or with
# a wave that comes into A's blend.
func test_unison_ring_no_switch() -> void:
	var decay := ADSR.new()
	decay.attack = 0.001
	decay.decay = 0.5
	decay.sustain_level = 0.0
	for blend: bool in [false, true]:
		var moves: Array[float] = []
		for count: int in [1, 7]:
			var config := dual(SINE, SINE, {"osc_b_ring": 1.0, "osc_b_sync": true, "unison": count})
			if blend:
				config.top_waveform = 10 # Pulse Train
				config.waveform_modulation = param(0.5, 0.0, 1.0, lfo(3.0), 0.3)
			else:
				config.osc_b_fm_modulation = param(0.0, 0.0, 12.0, decay, 2.0)
			var out := render(config, 1.0, 57.0)
			moves.append((low_jump(out) if blend else step(out, int(0.2 * SR))) / LEVEL)
		check("unison: synced ring has no step when %s" % ("a Pulse Train comes into A" if blend else "FM ends"),
				moves[1] <= sqrt(7.0) * moves[0] + 0.05, str(moves))

# The mean of a synced B is worked out again when the pitch or the width moves.
func test_unison_mean_follows() -> void:
	for entry: Array in [[SINE, -12.0, "osc_b_pitch", 7.0], [SQUARE, 7.0, "pulse_width", 0.8], [SAW, -5.0, "osc_b_pitch", 3.0]]:
		var means: Array[float] = []
		for count: int in [1, 7]:
			var config := dual(SINE, entry[0], {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": entry[1], "unison": count})
			var out := play(config, [[57, 0.0, 2.0]], 2.0, [[entry[2], entry[3], 0.5]])
			var sum := 0.0
			for i in range(int(0.6 * SR), out.size()):
				sum += 0.5 * (out[i].x + out[i].y)
			means.append(sum / (out.size() - int(0.6 * SR)) / LEVEL)
		check("unison: synced wave %d keeps its mean after %s moves" % [entry[0], entry[2]], absf(means[1] - means[0]) < 0.05, str(means))

# Pulse Train and Sync Saw have steps inside their cycle: synced too, their mean
# is left as that of a whole cycle.
func test_unison_many_steps() -> void:
	for wave: int in [10, 13]:
		for entry: Array in [[31.0, 0.5], [12.0, 0.8]]:
			var means: Array[float] = []
			for count: int in [1, 7]:
				var config := dual(SINE, wave, {"osc_b_mix": 1.0, "osc_b_sync": true, "osc_b_pitch": entry[0], "unison": count})
				config.pulse_width_modulation = param(entry[1])
				means.append(mean(render(config, 2.0, 57.0)) / LEVEL)
			check("unison: synced wave %d at %+.0f gains no offset" % [wave, entry[0]], absf(means[1] - means[0]) < 0.05, str(means))

# Nothing is predicted for the product: 7 copies have at most the offset that
# copies in step add up to.
func test_unison_free_ring() -> void:
	var cases: Array = [["ring after a change of pitch to 0", SINE, {"osc_b_pitch": 7.0}, [["osc_b_pitch", 0.0, 0.5]]]]
	for wave: int in [SINE, SQUARE, SAW]:
		cases.append(["ring with FM on wave %d" % wave, wave, {"osc_b_fm": 2.0}, []])
	cases.append(["ring of sines 3 cents apart", SINE, {"osc_b_pitch": 0.03}, []])
	cases.append(["ring of squares 3 cents apart", SQUARE, {"osc_b_pitch": 0.03}, []])
	for entry: Array in cases:
		var means: Array[float] = []
		for count: int in [1, 7]:
			var settings: Dictionary = (entry[2] as Dictionary).duplicate()
			settings.merge({"osc_b_ring": 1.0, "unison": count})
			var out := play(dual(entry[1], entry[1], settings), [[57, 0.0, 2.0]], 2.0, entry[3])
			var sum := 0.0
			for i in range(int(0.6 * SR), out.size()):
				sum += 0.5 * (out[i].x + out[i].y)
			means.append(sum / (out.size() - int(0.6 * SR)) / LEVEL)
		check("unison: %s gains no offset" % entry[0], absf(means[1]) <= sqrt(7.0) * absf(means[0]) + 0.05, str(means))

# The largest move of what is below about 60 Hz within 5 ms.
func low_jump(samples: PackedFloat32Array) -> float:
	var coefficient := 1.0 - exp(-TAU * 60.0 / SR)
	var first := 0.0
	var second := 0.0
	var low := PackedFloat32Array()
	for v in samples:
		first += coefficient * (v - first)
		second += coefficient * (first - second)
		low.append(second)
	var top := 0.0
	for i in range(int(0.2 * SR), low.size()):
		top = maxf(top, absf(low[i] - low[i - 220]))
	return top

func test_unison_synced_sweep() -> void:
	for wave: int in [SAW, SQUARE, 10, 13]:
		var jumps: Array[float] = []
		for count: int in [1, 7]:
			var config := dual(SINE, wave, {"osc_b_mix": 1.0, "osc_b_sync": true, "unison": count})
			config.osc_b_pitch_modulation = param(13.0, -48.0, 48.0, lfo(1.0), 9.0)
			jumps.append(low_jump(render(config, 1.5, 57.0)) / LEVEL)
		print("  sweep of wave %d: low band moves %f with 1 copy, %f with 7" % [wave, jumps[0], jumps[1]])
		check("unison: a sweep of synced wave %d makes no jumps in the low band" % wave, jumps[1] <= 1.5 * jumps[0] + 0.02, str(jumps))

func test_unison_and_glide() -> void:
	var config := dual(SINE, SINE, {"osc_b_mix": 1.0, "osc_b_pitch": 12.0, "unison": 3, "unison_detune": 100.0})
	var out := render(config, 2.0)
	var expected := LEVEL / sqrt(3.0)
	var found: Array[float] = []
	var ok := true
	for cents: float in [-100.0, 0.0, 100.0]:
		var level := tone(out, 880.0 * pow(2.0, cents / 1200.0))
		found.append(level)
		ok = ok and absf(level - expected) < 0.05 * expected
	check("unison: B follows each copy", ok, "%s, expected %f" % [found, expected])
	var synced := dual(SINE, SAW, {"osc_b_mix": 1.0, "osc_b_pitch": 17.3, "osc_b_sync": true, "unison": 3, "unison_detune": 100.0})
	var stack := render(synced, 2.0)
	found = []
	ok = true
	for cents: float in [-100.0, 0.0, 100.0]:
		var level := tone(stack, 440.0 * pow(2.0, cents / 1200.0))
		found.append(level)
		ok = ok and level > 0.015
	check("unison: each synced copy has its own fundamental", ok, str(found))
	var spread := dual(SAW, SQUARE, {"unison": 5, "unison_spread": 1.0, "osc_b_pitch": 7.0})
	var sides := play(spread, [[57, 0.0, 0.4]], 0.4)
	var differ := false
	for frame in sides:
		differ = differ or absf(frame.x - frame.y) > 0.01
	check("unison: spread stays stereo with B", differ)

	var glided: Array = []
	for with_b: bool in [false, true]:
		var mono := dual(SINE, SINE, {"osc_b_mix": 1.0}) if with_b else sound(SINE)
		mono.voice_mode = SynthConfiguration.VOICE_MONO
		mono.glide_time = 0.2
		glided.append(play(mono, [[57, 0.0, 0.3], [69, 0.2, 0.6]], 0.6))
	var difference := 0.0
	for i in mini(glided[0].size(), glided[1].size()):
		difference = maxf(difference, absf(glided[0][i].x - glided[1][i].x))
	check("glide: B glides as A does", difference < 0.01, str(difference))

func everything() -> VASynthConfiguration:
	var config := dual(SAW, PITCHED, {"osc_b_pitch": 7.0, "osc_b_ring": 0.3, "osc_b_fm": 1.0, "osc_b_sync": true})
	config.bottom_waveform = PINK
	config.middle_waveform = SAW
	config.top_waveform = BROWN
	config.waveform_modulation = param(0.5, 0.0, 1.0, lfo(3.0), 0.5)
	config.osc_b_pitch_modulation = param(7.0, -48.0, 48.0, lfo(2.0), 5.0)
	return config

func test_seed_and_voices() -> void:
	var config := everything()
	config.unison = 3
	var seeded: Array = [[50, 0.0, 0.3, {"seed": 7}]]
	var first := play(config, seeded, 0.4)
	check("seed: the same seed repeats sample for sample", first == play(config, seeded, 0.4))
	var unmodulated := sound(PINK)
	var one := play(unmodulated, seeded, 0.3)
	var two := play(unmodulated, [[50, 0.0, 0.3, {"seed": 8}]], 0.3)
	check("seed: another seed is another noise", one != two)
	check("seed: pink noise repeats", one == play(unmodulated, seeded, 0.3))
	check("seed: without one every note differs", render(sound(PINK), 0.1) != render(sound(PINK), 0.1))
	check("seed: block sizes agree without a seed too", render(dual(SAW, SAW, {"osc_b_sync": true, "osc_b_pitch": 9.0}), 0.3, 50.0, 0.2, 64)
			== render(dual(SAW, SAW, {"osc_b_sync": true, "osc_b_pitch": 9.0}), 0.3, 50.0, 0.2, 733))

	check("seed: B has noise of its own", play(dual(PINK, PINK, {"osc_b_mix": 1.0}), seeded, 0.3) != one)

	# A single voice is taken over: the old note fades out under the new one.
	var calm := dual(SINE, SINE, {"osc_b_pitch": 7.0})
	var attack := ADSR.new()
	attack.attack = 0.01
	attack.sustain_level = 1.0
	calm.amplitude_modulation = param(0.0, 0.0, 1.0, attack, LEVEL)
	var taken := play(calm, [[45, 0.0, 0.5], [52, 0.2035, 0.5]], 0.4, [], 1)
	var mono := PackedFloat32Array()
	for frame in taken:
		mono.append(frame.x)
	var around := step(mono, int(0.2 * SR), int(0.22 * SR))
	var usual := step(mono, int(0.1 * SR), int(0.2 * SR))
	check("steal: the fade has B in it, no step", around < 2.0 * maxf(usual, step(mono, int(0.25 * SR), int(0.35 * SR))), "%f, else %f" % [around, usual])

	var poly := dual(SAW, SINE, {"osc_b_pitch": 7.0, "osc_b_fm": 1.0, "osc_b_sync": true})
	var a := play(poly, [[48, 0.0, 0.3]], 0.3)
	var b := play(poly, [[55, 0.0, 0.3]], 0.3)
	var chord := play(poly, [[48, 0.0, 0.3], [55, 0.0, 0.3]], 0.3)
	var error := 0.0
	for i in chord.size():
		error = maxf(error, absf(chord[i].x - a[i].x - b[i].x))
	check("polyphony: voices do not share B", error < 1.0e-5, str(error))

# Blocks of a seeded note, cut at every other place by the events of another track.
func test_block_invariance() -> void:
	var results: Array = []
	for cuts: int in [0, 40]:
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(everything(), 2)
		var silent := sound(SINE)
		silent.amplitude_modulation = param(0.0)
		var cutter := mixer.add_track(silent, 2)
		mixer.schedule_note(track, 50, 1.0, 0, SR / 4, {"seed": 11})
		for i in cuts:
			mixer.schedule_note(cutter, 60, 1.0, 101 + i * 251, 150 + i * 251)
		results.append(mixer.render(SR / 3))
	check("seed: the same wherever the blocks begin", results[0] == results[1])

func test_bad_values() -> void:
	# NaN silences the voice and is counted; infinity is held to the range, as
	# for every parameter.
	for value: float in [NAN, INF, -INF]:
		for name: String in ["osc_b_pitch", "osc_b_mix", "osc_b_ring", "osc_b_fm"]:
			var config := dual(SAW, SAW, {"osc_b_sync": true})
			config.set(name, value)
			var before := SynthOfflineRenderer.get_non_finite_sample_count()
			var out := render(config, 0.1)
			if is_nan(value):
				check("bad values: %s NaN is reported and silent" % name,
						SynthOfflineRenderer.get_non_finite_sample_count() > before and finite(out) and rms(out) == 0.0, str(rms(out)))
			else:
				check("bad values: %s %s stays finite" % [name, value], finite(out) and rms(out) < 1.0, str(rms(out)))
	var mixed := play(dual(SAW, SAW), [[60, 0.0, 0.1], [60, 0.2, 0.3]], 0.3, [["osc_b_pitch", NAN, 0.0], ["osc_b_pitch", 3.0, 0.15]], 1)
	var rest := 0.0
	for i in range(int(0.22 * SR), int(0.28 * SR)):
		if is_finite(mixed[i].x):
			rest = maxf(rest, absf(mixed[i].x))
	check("bad values: the voice plays again after", rest > 0.05, str(rest))
	check("bad values: fm is held to 12", render(dual(SINE, SINE, {"osc_b_fm": 100.0}), 0.1) == render(dual(SINE, SINE, {"osc_b_fm": 12.0}), 0.1))

func test_files_and_names() -> void:
	var path := "user://test_second_oscillator.tres"
	ResourceSaver.save(sound(SAW), path)
	check("files: a sound without B saves nothing of it", not FileAccess.get_file_as_string(path).contains("osc_b"),
			FileAccess.get_file_as_string(path))
	var full := everything()
	full.osc_b_mix = 0.7
	ResourceSaver.save(full, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var seeded: Array = [[50, 0.0, 0.3, {"seed": 3}]]
	check("files: saved and loaded sound the same", loaded.osc_b and loaded.osc_b_sync and loaded.osc_b_waveform == PITCHED
			and is_equal_approx(loaded.osc_b_mix, 0.7) and loaded.bottom_waveform == PINK and play(loaded, seeded, 0.4) == play(full, seeded, 0.4))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

	var names: Array[String] = ["osc_b_pitch", "osc_b_mix", "osc_b_ring", "osc_b_fm"]
	var player := AudioSynthPlayer.new()
	player.configuration = dual(SAW, SAW)
	get_root().add_child(player)
	check("names: the player has them", names.all(func(name: String) -> bool: return player.has_parameter(name)))
	player.set_parameter("osc_b_pitch", 7.0)
	check("names: set_parameter is kept", is_equal_approx(player.configuration.osc_b_pitch, 7.0))
	player.free()
	var glide := play(dual(SINE, SINE, {"osc_b_mix": 1.0}), [[69, 0.0, 0.6]], 0.6, [["osc_b_pitch", 12.0, 0.1, 0.1]])
	var tail := PackedFloat32Array()
	for i in range(int(0.3 * SR), glide.size()):
		tail.append(glide[i].x)
	check("names: a ramp moves B", tone(tail, 880.0) > 0.35, str(tone(tail, 880.0)))
	var noted := play(dual(SINE, SINE, {"osc_b_mix": 1.0}), [[69, 0.0, 0.3, {"osc_b_pitch": 12.0}]], 0.3)
	tail = PackedFloat32Array()
	for frame in noted:
		tail.append(frame.x)
	check("names: a note's control sets B", tone(tail, 880.0) > 0.35, str(tone(tail, 880.0)))
	var Sound: GDScript = load("res://addons/godot_synth/cue/rack/rack_sound.gd")
	var listed: Array = Sound.targets(dual(SAW, SAW)).map(func(info: Dictionary) -> String: return info["target"])
	check("names: the Instruments dock offers them with B", names.all(func(name: String) -> bool: return name in listed), str(listed))
	var plain: Array = Sound.targets(sound(SAW)).map(func(info: Dictionary) -> String: return info["target"])
	check("names: and not without", not "osc_b_pitch" in plain, str(plain))
	var catalog: CueCatalog = Sound.catalog_of("x", {"preset": "BassPreset", "controls": {
			"detune": {"target": "osc_b_pitch", "lo": -12, "hi": 12, "curve": "linear", "out_lo": -12, "out_hi": 12}}})
	check("names: a cue control can target B's pitch", catalog.errors.is_empty() and catalog.warnings.is_empty(), str(catalog.errors + catalog.warnings))

	var layered := SynthLayeredConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = dual(SINE, SINE, {"osc_b_mix": 1.0, "osc_b_pitch": 12.0})
	layered.layers = [layer] as Array[SynthLayer]
	check("layers: B sounds in a layered sound", tone(render(layered), 880.0) > 0.35, str(tone(render(layered), 880.0)))

# The fall in dB per octave of a noise, from octave bands between 100 Hz and 6.4 kHz.
func slope(samples: PackedFloat32Array) -> float:
	const SIZE := 8192
	var bands: Array[float] = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	for block in samples.size() / SIZE:
		var power := spectrum(samples, SIZE, block * SIZE)
		for band in 6:
			var low := int(100.0 * pow(2.0, band) * SIZE / SR)
			for i in range(low, 2 * low):
				bands[band] += power[i] / low # Density
	var sum_x := 0.0
	var sum_y := 0.0
	var sum_xy := 0.0
	var sum_xx := 0.0
	for band in 6:
		var y := 10.0 * log(bands[band]) / log(10.0)
		sum_x += band
		sum_y += y
		sum_xy += band * y
		sum_xx += band * band
	return (6.0 * sum_xy - sum_x * sum_y) / (6.0 * sum_xx - sum_x * sum_x)

func noise(wave: int, seconds: float, note := 60.0, config: VASynthConfiguration = null) -> PackedFloat32Array:
	if config == null:
		config = sound(wave)
	config.amplitude_modulation = param(1.0)
	var out := PackedFloat32Array()
	for frame in play(config, [[note, 0.0, seconds, {"seed": 5}]], seconds):
		out.append(frame.x)
	return out

# Samples each value of the pitched noise is held. A held random value's
# autocorrelation falls by 1 / length for every sample of lag.
func held(note: float, config: VASynthConfiguration = null) -> float:
	var samples := noise(PITCHED, 4.0, note, config)
	var correlation: Array[float] = []
	for lag: int in [3, 7]:
		var sum := 0.0
		for i in range(lag, samples.size()):
			sum += samples[i] * samples[i - lag]
		correlation.append(sum / (samples.size() - lag) / pow(rms(samples), 2.0))
	return 4.0 / (correlation[0] - correlation[1])

func test_noise() -> void:
	var white := rms(noise(NOISE, 3.0))
	for entry: Array in [["pink", PINK, -3.0], ["brown", BROWN, -6.0]]:
		var samples := noise(entry[1], 3.0)
		var fall := slope(samples)
		var level := 20.0 * log(rms(samples) / white) / log(10.0)
		print("  %s: %.2f dB per octave, %.1f dB against white, mean %.4f" % [entry[0], fall, level, mean(samples)])
		check("noise: %s falls %d dB per octave" % [entry[0], -entry[2]], absf(fall - entry[2]) < 0.6, str(fall))
		check("noise: %s is about as loud as white" % entry[0], level > -6.0 and level < 0.0, str(level))
		check("noise: %s has no DC" % entry[0], absf(mean(samples)) < 0.05, str(mean(samples)))
	var long := noise(BROWN, 20.0)
	check("noise: brown does not drift", absf(mean(long)) < 0.02 and rms(long, long.size() - SR) < 0.8, "%f %f" % [mean(long), rms(long, long.size() - SR)])
	var low := held(45.0)
	var high := held(57.0)
	print("  pitched: held %.1f samples at note 45, %.1f at note 57" % [low, high])
	check("noise: pitched holds a sixteenth of the note's period", absf(low - 25.0) < 3.0 and absf(high - 12.5) < 1.5, "%f %f" % [low, high])
	var spans: Array[float] = []
	for pitch: float in [0.0, 12.0]:
		spans.append(held(45.0, dual(SINE, PITCHED, {"osc_b_mix": 1.0, "osc_b_pitch": pitch})))
	check("noise: pitched noise on B follows B's pitch", absf(spans[0] - 25.0) < 3.0 and absf(spans[1] - 12.5) < 1.5, str(spans))
	var pitched := 20.0 * log(rms(noise(PITCHED, 2.0, 57.0)) / white) / log(10.0)
	check("noise: pitched is about as loud as white", absf(pitched) < 2.0, str(pitched))
	check("noise: B can be pitched noise", rms(render(dual(SINE, PITCHED, {"osc_b_mix": 1.0}), 0.2)) > 0.15)
	for wave: int in [PINK, BROWN, PITCHED]:
		var source := lfo(3.0)
		source.wave_type = wave
		var config := sound(SAW)
		config.waveform_modulation = param(0.5, 0.0, 1.0, source, 0.5)
		config.pulse_width_modulation = param(0.5, 0.0, 1.0, source, 0.3)
		var out := render(config, 1.0)
		check("noise: an LFO of wave %d steps the same each time" % wave, finite(out) and out == render(config, 1.0))

func _initialize() -> void:
	test_labels()
	test_off_and_alone()
	test_sync()
	test_ring_and_fm()
	test_fm_smoothing()
	test_unison_mean()
	test_unison_many_steps()
	test_unison_free_ring()
	test_unison_ring_no_switch()
	test_unison_mean_follows()
	test_unison_synced_sweep()
	test_unison_and_glide()
	test_seed_and_voices()
	test_block_invariance()
	test_bad_values()
	test_files_and_names()
	test_noise()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
