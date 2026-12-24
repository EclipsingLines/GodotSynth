extends SceneTree
# Resonator engine (plucked strings and struck objects): tuning, decay, damping,
# pluck, DC, exciter, materials, stability under modulation, note end, determinism, presets and the
# impact helper.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_resonator_engine.gd
# Exits with code 0 when every check passes, 1 otherwise.

const STRING := 0
const MODAL := 1
const PRESETS := ["NylonStringPreset", "HarpPreset", "MarimbaPreset", "BellPreset", "GlassPreset"]
# name: [lowest, highest]
const RANGES := {
	"pitch": [-24.0, 24.0], "amplitude": [0.0, 1.0], "decay": [0.01, 30.0], "damping": [0.0, 1.0],
	"release": [0.005, 2.0], "brightness": [0.0, 1.0], "noise": [0.0, 1.0], "pick_position": [0.0, 0.5],
	"stiffness": [0.0, 1.0], "material": [0.0, 5.0], "strike_position": [0.0, 1.0],
}

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make(mode: int, values := {}) -> ResonatorSynthConfiguration:
	var sound := ResonatorSynthConfiguration.new()
	sound.mode = mode
	for key in values:
		sound.set(key, values[key])
	return sound

func render(sound: SynthConfiguration, note: float, seconds: float, velocity := 1.0, release_at := -1.0, rate := 44100.0, block := 512) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, note, velocity, seconds, release_at, rate, block)

func hertz(note: float) -> float:
	return 440.0 * pow(2.0, (note - 69.0) / 12.0)

func rms(s: PackedFloat32Array, from: int, to: int) -> float:
	var sum := 0.0
	to = mini(to, s.size())
	for i in range(from, to):
		sum += s[i] * s[i]
	return sqrt(sum / maxi(to - from, 1))

func peak(s: PackedFloat32Array, from := 0, to := -1) -> float:
	var largest := 0.0
	for i in range(from, s.size() if to < 0 else mini(to, s.size())):
		largest = maxf(largest, absf(s[i]))
	return largest

func largest_step(s: PackedFloat32Array, from := 1, to := -1) -> float:
	var largest := 0.0
	for i in range(maxi(from, 1), s.size() if to < 0 else mini(to, s.size())):
		largest = maxf(largest, absf(s[i] - s[i - 1]))
	return largest

func is_finite_buffer(s: PackedFloat32Array) -> bool:
	for v in s:
		if not is_finite(v):
			return false
	return true

func last_nonzero(s: PackedFloat32Array) -> int:
	for i in range(s.size() - 1, -1, -1):
		if s[i] != 0.0:
			return i
	return -1

# Amplitude of a Hann-windowed DFT at one frequency.
func partial(s: PackedFloat32Array, frequency: float, rate: float, from: int, count: int) -> float:
	count = mini(count, s.size() - from)
	var step := TAU * frequency / rate
	var window := TAU / count
	var re := 0.0
	var im := 0.0
	for i in count:
		var v := s[from + i] * (0.5 - 0.5 * cos(window * i))
		re += v * cos(step * i)
		im += v * sin(step * i)
	return 4.0 * sqrt(re * re + im * im) / count

# Frequency of the strongest component within 60 cents of `expected`.
func measure_pitch(s: PackedFloat32Array, expected: float, rate: float) -> float:
	var from := int(0.05 * rate)
	var count := int(0.8 * rate)
	var best := 0.0
	var best_cents := 0.0
	for c in range(-60, 61, 12):
		var a := partial(s, expected * pow(2.0, c / 1200.0), rate, from, count)
		if a > best:
			best = a
			best_cents = c
	var width := 12.0
	for i in 7:
		width *= 0.5
		for c in [best_cents - width, best_cents + width]:
			var a := partial(s, expected * pow(2.0, c / 1200.0), rate, from, count)
			if a > best:
				best = a
				best_cents = c
	return expected * pow(2.0, best_cents / 1200.0)

# Share of the energy in the sample-to-sample difference: rises with brightness.
func brightness_of(s: PackedFloat32Array, count: int) -> float:
	var all := 0.0
	var high := 0.0
	for i in range(1, mini(count, s.size())):
		all += s[i] * s[i]
		high += (s[i] - s[i - 1]) * (s[i] - s[i - 1])
	return high / maxf(all, 1e-12)

# In mono and legato, a note that rings out while a later one is held under it
# takes it along, also while a voice effect rings on: nothing is played again.
func test_mono_ring_out() -> void:
	for voice_mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		for effect: bool in [false, true]:
			var sound := make(MODAL, {"decay": 0.3})
			sound.voice_mode = voice_mode
			if effect:
				var chain := EffectChain.new()
				chain.add_effect(HighPassFilter.new())
				sound.effect_chain = chain
			var mixer := SynthOfflineMixer.new()
			mixer.init(44100)
			mixer.add_track(sound, 8)
			mixer.schedule_note(0, 60, 1.0, 0, -1)
			mixer.schedule_note(0, 64, 1.0, 4410, -1)
			var out := mixer.render(44100 * 4)
			var after := 0.0
			# The second note is over by then.
			for i in range(26460, out.size()):
				after = maxf(after, absf(out[i].x))
			check("a note that rang out stays out, mode %d, effect %s" % [voice_mode, effect], after < 0.001,
					"%.5f after 0.6 s" % after)

func _initialize() -> void:
	test_tuning()
	test_short_decay_tuning()
	test_pluck()
	test_dc()
	test_noise_levels()
	test_partial_decays()
	test_materials()
	test_nan_parameters()
	test_small_fixes()
	test_decay()
	test_note_off()
	test_exciter()
	test_timbre()
	test_stability()
	test_note_end()
	test_mono_ring_out()
	test_persistence_and_determinism()
	test_presets()
	test_preset_attack_and_velocity()
	await test_live_player()
	await test_voice_reuse()
	await test_impacts()
	await test_impacts_at_rest()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func test_tuning() -> void:
	# The pitch meter itself must see a 2 cent offset.
	for note in [24.0, 96.0]:
		var detuned := render(make(STRING, {"pick_position": 0.0, "decay": 8.0, "pitch": 0.02}), note, 0.9)
		var read := 1200.0 * log(measure_pitch(detuned, hertz(note), 44100.0) / hertz(note)) / log(2.0)
		check("pitch meter resolves 2 cents at note %d" % note, absf(read - 2.0) < 0.3, "read %.2f" % read)
	var variants := {
		"plain": {"pick_position": 0.0, "decay": 8.0, "damping": 0.2},
		"damped, stiff": {"pick_position": 0.0, "decay": 3.0, "damping": 0.6, "stiffness": 1.0},
	}
	for variant in variants:
		var sound := make(STRING, variants[variant])
		for rate in [44100.0, 48000.0, 96000.0]:
			var worst := 0.0
			var worst_note := 0.0
			for note in [24.0, 31.0, 43.0, 55.0, 61.5, 69.0, 77.0, 84.0, 91.0, 96.0]:
				var s := render(sound, note, 0.9, 1.0, -1.0, rate)
				var cents := 1200.0 * log(measure_pitch(s, hertz(note), rate) / hertz(note)) / log(2.0)
				if absf(cents) > absf(worst):
					worst = cents
					worst_note = note
			check("tuning %s at %d Hz" % [variant, rate], absf(worst) < 3.0, "worst %.2f cents at note %.1f" % [worst, worst_note])
	# Modal mode: the first mode is the note.
	for note in [36.0, 72.0]:
		var s := render(make(MODAL, {"decay": 4.0}), note, 0.9)
		var cents := 1200.0 * log(measure_pitch(s, hertz(note), 44100.0) / hertz(note)) / log(2.0)
		check("modal tuning note %d" % note, absf(cents) < 3.0, "%.2f cents" % cents)
	# Pitch is added to the note.
	var up := render(make(STRING, {"pitch": 12.0, "pick_position": 0.0}), 57.0, 0.9)
	var measured := measure_pitch(up, hertz(69.0), 44100.0)
	check("pitch parameter", absf(measured - 440.0) < 1.0, "%.2f Hz" % measured)
	# Above the string's range the pitch is held at rate / 10.
	var high := render(make(STRING, {"pick_position": 0.0, "decay": 8.0, "damping": 0.0}), 127.0, 0.9)
	var limit := measure_pitch(high, 4410.0, 44100.0)
	check("string range top", absf(limit - 4410.0) < 25.0 and peak(high) > 0.05, "%.1f Hz, peak %.2f" % [limit, peak(high)])
	var low := render(make(STRING), 0.0, 0.5)
	check("string range bottom", is_finite_buffer(low) and peak(low) > 0.1 and peak(low) <= 1.01, "peak %.2f" % peak(low))

# T60 of the fundamental, from its level at two times.
func measure_t60(s: PackedFloat32Array, frequency: float, first: float, second: float, window: float) -> float:
	var a := partial(s, frequency, 44100.0, int(first * 44100), int(window * 44100))
	var b := partial(s, frequency, 44100.0, int(second * 44100), int(window * 44100))
	return 60.0 * (second - first) / (20.0 * log(a / b) / log(10.0))

func test_decay() -> void:
	for note in [28.0, 48.0, 72.0, 96.0]:
		for damping in [0.1, 0.7]:
			var sound := make(STRING, {"decay": 2.0, "damping": damping, "pick_position": 0.0})
			var t60 := measure_t60(render(sound, note, 1.4), hertz(note), 0.1, 0.9, 0.4)
			check("string decay note %d damping %.1f" % [note, damping], absf(t60 - 2.0) < 0.2, "T60 %.2f s, asked 2" % t60)
	for note in [48.0, 84.0]:
		var sound := make(MODAL, {"decay": 2.0, "material": 1.0})
		var t60 := measure_t60(render(sound, note, 1.4), hertz(note), 0.1, 0.9, 0.4)
		check("modal decay note %d" % note, absf(t60 - 2.0) < 0.1, "T60 %.2f s, asked 2" % t60)
	for mode in [STRING, MODAL]:
		var dull := render(make(mode, {"damping": 0.9, "material": 1.0}), 48.0, 0.8)
		var open := render(make(mode, {"damping": 0.0, "material": 1.0}), 48.0, 0.8)
		var from := int(0.4 * 44100)
		var dull_tail := brightness_of(dull.slice(from), 8000)
		var open_tail := brightness_of(open.slice(from), 8000)
		check("damping darkens mode %d" % mode, dull_tail < open_tail * 0.6, "%.5f vs %.5f" % [dull_tail, open_tail])

func test_note_off() -> void:
	for mode in [STRING, MODAL]:
		for note in [33.0, 69.0]:
			var sound := make(mode, {"decay": 8.0, "release": 0.1, "brightness": 0.3, "noise": 0.0})
			var held := render(sound, note, 1.0)
			var released := render(sound, note, 1.0, 1.0, 0.5)
			var off := int(0.5 * 44100)
			var after := rms(released, off + 6600, off + 11000) / rms(held, off + 6600, off + 11000)
			# Not cut: still there shortly after note-off.
			var early := rms(released, off, off + 1400) / rms(held, off, off + 1400)
			check("note-off damps mode %d note %d" % [mode, note], after < 0.05 and early > 0.4, "early %.2f, after %.4f" % [early, after])
			var step := largest_step(released, off - 100, off + 3000)
			var before := largest_step(held, off - 3000, off + 3000)
			check("note-off has no click mode %d note %d" % [mode, note], step <= before * 1.1, "step %.4f, held %.4f" % [step, before])
			var rung := render(sound, note, 1.0, 1.0, 0.2)
			check("released note ends mode %d note %d" % [mode, note], last_nonzero(rung) < int(0.6 * 44100), "last sample %.3f s" % (last_nonzero(rung) / 44100.0))

func test_exciter() -> void:
	for mode in [STRING, MODAL]:
		var sound := make(mode, {"material": 1.0, "noise": 0.5})
		var soft := render(sound, 48.0, 0.5, 0.2)
		var hard := render(sound, 48.0, 0.5, 1.0)
		var ratio := brightness_of(hard, 4000) / brightness_of(soft, 4000)
		check("velocity brightens mode %d" % mode, ratio > 1.5, "ratio %.2f" % ratio)
		var level := rms(hard, 0, 8000) / rms(soft, 0, 8000)
		check("velocity sets level mode %d" % mode, level > 2.5, "ratio %.2f" % level)
		var mallet := render(make(mode, {"material": 1.0, "brightness": 0.1}), 48.0, 0.5)
		var pick := render(make(mode, {"material": 1.0, "brightness": 1.0}), 48.0, 0.5)
		check("brightness parameter mode %d" % mode, brightness_of(pick, 4000) > brightness_of(mallet, 4000) * 1.5,
				"%.5f vs %.5f" % [brightness_of(pick, 4000), brightness_of(mallet, 4000)])
		var zero := render(sound, 48.0, 0.3, 0.0)
		check("velocity 0 is silent mode %d" % mode, peak(zero) == 0.0, "peak %f" % peak(zero))

# Level of the partial at `ratio` relative to the fundamental.
func relative(s: PackedFloat32Array, note: float, ratio: float) -> float:
	return partial(s, hertz(note) * ratio, 44100.0, 0, 8192) / maxf(partial(s, hertz(note), 44100.0, 0, 8192), 1e-9)

func test_timbre() -> void:
	var note := 57.0
	var wood := render(make(MODAL, {"material": 0.0}), note, 0.4)
	var metal := render(make(MODAL, {"material": 1.0}), note, 0.4)
	var between := render(make(MODAL, {"material": 0.5}), note, 0.4)
	check("wood has its 4x mode", relative(wood, note, 4.0) > 5.0 * relative(metal, note, 4.0), "%.3f vs %.3f" % [relative(wood, note, 4.0), relative(metal, note, 4.0)])
	check("metal has its 2.756x mode", relative(metal, note, 2.756) > 5.0 * relative(wood, note, 2.756), "%.3f vs %.3f" % [relative(metal, note, 2.756), relative(wood, note, 2.756)])
	check("material interpolates", relative(between, note, 3.378) > 5.0 * maxf(relative(wood, note, 3.378), relative(metal, note, 3.378)), "%.3f at 3.378x" % relative(between, note, 3.378))
	var edge := render(make(MODAL, {"material": 1.0, "strike_position": 0.1}), note, 0.4)
	var centre := render(make(MODAL, {"material": 1.0, "strike_position": 1.0}), note, 0.4)
	check("centre strike removes the second mode", relative(centre, note, 2.756) < 0.1 * relative(edge, note, 2.756), "%.4f vs %.4f" % [relative(centre, note, 2.756), relative(edge, note, 2.756)])
	var bright := {"noise": 1.0, "brightness": 0.9, "damping": 0.1}
	var middle := render(make(STRING, bright.merged({"pick_position": 0.5})), note, 0.4)
	var bridge := render(make(STRING, bright.merged({"pick_position": 0.13})), note, 0.4)
	var middle_even := relative(middle, note, 2.0)
	var bridge_even := relative(bridge, note, 2.0)
	check("pick at the middle removes the 2nd partial", middle_even < 0.1 * bridge_even, "%.4f vs %.4f" % [middle_even, bridge_even])
	var soft_string := render(make(STRING, {"pick_position": 0.0}), 36.0, 1.0)
	var stiff_string := render(make(STRING, {"pick_position": 0.0, "stiffness": 1.0}), 36.0, 1.0)
	var target := hertz(36.0) * 12.0
	var sharp := measure_pitch(stiff_string, target * pow(2.0, 20.0 / 1200.0), 44100.0)
	var plain := measure_pitch(soft_string, target, 44100.0)
	check("stiffness sharpens upper partials", sharp > plain * 1.003, "12th partial %.2f vs %.2f Hz" % [sharp, plain])
	# A mode above Nyquist is left out, not folded back.
	var tall := render(make(MODAL, {"material": 1.0, "brightness": 1.0}), 108.0, 0.4)
	var folded := partial(tall, 44100.0 - hertz(108.0) * 8.933, 44100.0, 0, 8192) if hertz(108.0) * 8.933 < 44100.0 else 0.0
	var folded_second := partial(tall, absf(44100.0 - hertz(108.0) * 5.404), 44100.0, 0, 8192)
	check("modes above Nyquist are silent", folded < 1e-3 and folded_second < 1e-3, "%.6f %.6f" % [folded, folded_second])

func lfo_parameter(name: String, wave: int, rate: float) -> ModulatedParameter:
	var bounds: Array = RANGES[name]
	var lfo := LFO.new()
	lfo.wave_type = wave
	lfo.rate = rate
	lfo.amplitude = 1.0
	var param := ModulatedParameter.new()
	param.mod_min = bounds[0]
	param.mod_max = bounds[1]
	param.base_value = (bounds[0] + bounds[1]) * 0.5
	param.mod_amount = (bounds[1] - bounds[0]) * 0.5
	param.source = lfo
	return param

func test_stability() -> void:
	# Every parameter swept (sine) and switched (square) over its whole range.
	for mode in [STRING, MODAL]:
		var worst_peak := 0.0
		var worst_step := 0.0
		for wave in [0, 1]:
			for name in RANGES:
				var sound := make(mode, {"decay": 4.0, "brightness": 0.3, "noise": 0.0, "material": 1.0})
				sound.set(name + "_modulation", lfo_parameter(name, wave, 17.0))
				var s := render(sound, 45.0, 0.6)
				var step := largest_step(s, 2000)
				worst_peak = maxf(worst_peak, peak(s))
				worst_step = maxf(worst_step, step)
				if not (is_finite_buffer(s) and peak(s) < 1.2 and step < 0.35):
					check("sweep %s mode %d wave %d" % [name, mode, wave], false, "peak %.3f step %.3f" % [peak(s), step])
		check("LFO sweeps stay bounded mode %d" % mode, not failures.any(func(f: String) -> bool: return f.begins_with("sweep") and f.contains("mode %d " % mode)),
				"every parameter, worst peak %.3f step %.3f" % [worst_peak, worst_step])
	# All of them at once, with random jumps every 32 frames.
	for mode in [STRING, MODAL]:
		var random := RandomNumberGenerator.new()
		random.seed = 7 + mode
		var mixer := SynthOfflineMixer.new()
		mixer.init(44100)
		var track := mixer.add_track(make(mode, {"amplitude": 0.2}), 4)
		for n in 4:
			mixer.schedule_note(track, 36.0 + 19.0 * n, 1.0, n * 2000, -1)
		for frame in range(0, 44100, 32):
			for name in RANGES:
				if name != "amplitude":
					mixer.schedule_parameter(track, name, random.randf_range(RANGES[name][0], RANGES[name][1]), frame)
		var out := mixer.render(44100)
		var largest := 0.0
		var finite := true
		for v in out:
			finite = finite and is_finite(v.x)
			largest = maxf(largest, absf(v.x))
		var step := 0.0
		for i in range(1, out.size()):
			step = maxf(step, absf(out[i].x - out[i - 1].x))
		# Four voices at 0.2: under 0.8 each voice stayed within its normal range.
		check("random jumps stay bounded mode %d" % mode, finite and largest < 0.8, "peak %.3f, step %.3f" % [largest, step])
	# Vibrato and a bend.
	for mode in [STRING, MODAL]:
		var sound := make(mode, {"brightness": 0.3, "noise": 0.0})
		var still := render(sound, 57.0, 0.8)
		var vibrato := lfo_parameter("pitch", 0, 6.0)
		vibrato.mod_amount = 0.5
		sound.pitch_modulation = vibrato
		var s := render(sound, 57.0, 0.8)
		check("vibrato mode %d" % mode, largest_step(s) < largest_step(still) * 1.5 and rms(s, 8000, 30000) > 0.3 * rms(still, 8000, 30000),
				"step %.4f vs %.4f, rms %.3f vs %.3f" % [largest_step(s), largest_step(still), rms(s, 8000, 30000), rms(still, 8000, 30000)])
	# The loop never gains energy: the longest decay only falls.
	var long := render(make(STRING, {"decay": 30.0, "damping": 0.0}), 96.0, 4.0)
	check("loop gain below 1", rms(long, 3 * 44100, 4 * 44100) < rms(long, 0, 44100), "%.4f then %.4f" % [rms(long, 0, 44100), rms(long, 3 * 44100, 4 * 44100)])

func mix_left(mixer: SynthOfflineMixer, frames: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for v in mixer.render(frames):
		out.append(v.x)
	return out

func test_note_end() -> void:
	for mode in [STRING, MODAL]:
		var sound := make(mode, {"decay": 0.4})
		var playback := SynthAudioStreamPlayback.new()
		playback.sample_rate = 44100.0
		var context := playback.queue_note(sound, 60.0, 1.0)
		var samples := PackedFloat32Array()
		var ended_at := -1
		for i in 200:
			for v in playback.render_offline(512):
				samples.append(v.x)
			if ended_at < 0 and context.is_note_finished():
				ended_at = samples.size()
		var last := last_nonzero(samples)
		check("note ends without note-off mode %d" % mode, context.is_note_finished() and playback.get_active_voice_count() == 0,
				"finished at %.3f s, %d voices" % [ended_at / 44100.0, playback.get_active_voice_count()])
		check("not ended while audible mode %d" % mode, peak(samples, maxi(last - 2000, 0), last + 1) < 1e-4, "last 45 ms peak %.6f" % peak(samples, maxi(last - 2000, 0), last + 1))
		check("not busy after silence mode %d" % mode, ended_at >= last and ended_at - last < 1024 and last < int(1.0 * 44100),
				"last sample %.3f s, finished %.3f s" % [last / 44100.0, ended_at / 44100.0])
		# One voice, reused and then stolen: from 30 ms on it sounds like a fresh one.
		for gap in [2000, 40000]:
			var mixer := SynthOfflineMixer.new()
			mixer.init(44100)
			var track := mixer.add_track(sound, 1)
			mixer.schedule_note(track, 43.0, 1.0, 0, -1)
			mixer.schedule_note(track, 67.0, 0.7, gap, -1)
			var mixed := mix_left(mixer, gap + 12000)
			var fresh := render(sound, 67.0, 12000 / 44100.0, 0.7)
			var difference := 0.0
			for i in range(1323, 12000):
				difference = maxf(difference, absf(mixed[gap + i] - fresh[i]))
			var what := "stolen" if gap == 2000 else "reused"
			check("%s voice mode %d" % [what, mode], difference < 1e-5, "difference %.7f" % difference)
			check("%s voice has no click mode %d" % [what, mode], absf(mixed[gap] - mixed[gap - 1]) < 0.3, "step %.4f" % absf(mixed[gap] - mixed[gap - 1]))
		# Stolen at a loud moment, the old sample fades out instead of stopping.
		var old := render(make(mode, {"decay": 4.0}), 43.0, 0.2)
		var at := 2000
		for i in range(2000, 4000):
			if absf(old[i - 1]) > absf(old[at - 1]):
				at = i
		var thief := SynthOfflineMixer.new()
		thief.init(44100)
		var stolen_track := thief.add_track(make(mode, {"decay": 4.0}), 1)
		thief.schedule_note(stolen_track, 43.0, 1.0, 0, -1)
		thief.schedule_note(stolen_track, 67.0, 0.05, at, -1)
		var taken := mix_left(thief, at + 2000)
		var jump := absf(taken[at] - taken[at - 1])
		check("a stolen voice fades out mode %d" % mode, absf(old[at - 1]) > 0.2 and jump < 0.2 * absf(old[at - 1]),
				"was %.3f, step %.4f" % [old[at - 1], jump])
		# An amplitude envelope on top: its release ends the note early.
		var adsr := ADSR.new()
		adsr.attack = 0.005
		adsr.decay = 0.05
		adsr.sustain_level = 0.5
		adsr.release = 0.05
		var enveloped := make(mode, {"decay": 8.0})
		enveloped.amplitude_modulation = envelope(adsr)
		var shaped := render(enveloped, 60.0, 1.0, 1.0, 0.3)
		check("envelope release ends the note mode %d" % mode, peak(shaped, 0, 8000) > 0.05 and last_nonzero(shaped) < int(0.4 * 44100), "last sample %.3f s" % (last_nonzero(shaped) / 44100.0))
		check("envelope release has no click mode %d" % mode, largest_step(shaped, int(0.3 * 44100)) <= largest_step(shaped, int(0.25 * 44100), int(0.3 * 44100)),
				"step %.4f" % largest_step(shaped, int(0.3 * 44100)))
		var cut := render(enveloped, 60.0, 1.0, 1.0, 8192 / 44100.0, 44100.0, 1)
		check("block size with an envelope release mode %d" % mode, render(enveloped, 60.0, 1.0, 1.0, 8192 / 44100.0, 44100.0, 4096) == cut, "blocks 1 and 4096")
		adsr.sustain_level = 0.0
		var silent := SynthAudioStreamPlayback.new()
		silent.sample_rate = 44100.0
		var held := silent.queue_note(enveloped, 60.0, 1.0)
		silent.render_offline(8192)
		check("decayed envelope frees the voice mode %d" % mode, held.is_note_finished() and silent.get_active_voice_count() == 0, held.get_note_state_name())
		# A delay tail rings on after the object is silent.
		var echo := DelayEffect.new()
		var time := ModulatedParameter.new()
		time.mod_max = 2.0
		time.base_value = 0.5
		echo.set_parameter("delay_time", time)
		var chain := EffectChain.new()
		chain.add_effect(echo)
		var delayed := make(mode, {"decay": 0.1})
		delayed.effect_chain = chain
		var tail := SynthAudioStreamPlayback.new()
		tail.sample_rate = 44100.0
		tail.queue_note(delayed, 60.0, 1.0)
		var echoed := PackedFloat32Array()
		for v in tail.render_offline(44100):
			echoed.append(v.x)
		check("effect tail survives the note end mode %d" % mode, peak(echoed, int(0.5 * 44100), int(0.6 * 44100)) > 0.01, "echo peak %.3f" % peak(echoed, int(0.5 * 44100), int(0.6 * 44100)))

func envelope(adsr: ADSR) -> ModulatedParameter:
	var param := ModulatedParameter.new()
	param.mod_type = 2 # Absolute
	param.mod_amount = 1.0
	param.source = adsr
	return param

func test_persistence_and_determinism() -> void:
	for mode in [STRING, MODAL]:
		var sound := make(mode, {"decay": 1.5, "damping": 0.4, "stiffness": 0.5, "material": 2.5, "pick_position": 0.3, "strike_position": 0.7, "noise": 0.8})
		var vibrato := lfo_parameter("pitch", 0, 5.0)
		vibrato.mod_amount = 0.3
		sound.pitch_modulation = vibrato
		var reference := render(sound, 52.0, 0.5, 0.8)
		check("same note renders the same mode %d" % mode, render(sound, 52.0, 0.5, 0.8) == reference, "bit identical")
		check("duplicate() mode %d" % mode, render(sound.duplicate(true), 52.0, 0.5, 0.8) == reference, "bit identical")
		var path := "user://resonator_test_%d.tres" % mode
		var error := ResourceSaver.save(sound, path)
		var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as ResonatorSynthConfiguration
		check("save and load mode %d" % mode, error == OK and loaded != null and loaded.mode == mode and render(loaded, 52.0, 0.5, 0.8) == reference, "bit identical")
		DirAccess.remove_absolute(path)

		var differing: Array[int] = []
		for block in [1, 7, 64, 333, 4096]:
			if render(sound, 52.0, 0.5, 0.8, -1.0, 44100.0, block) != reference:
				differing.append(block)
		check("block size does not matter mode %d" % mode, differing.is_empty(), "differing: %s" % str(differing))
		var release := 8192.0 / 44100.0
		check("block size with note-off mode %d" % mode,
				render(sound, 52.0, 0.5, 0.8, release, 44100.0, 1) == render(sound, 52.0, 0.5, 0.8, release, 44100.0, 4096), "blocks 1 and 4096")

		var mixer := SynthOfflineMixer.new()
		mixer.init(44100)
		mixer.schedule_note(mixer.add_track(sound, 2), 52.0, 0.8, 0, 8192)
		var released := render(sound, 52.0, 0.5, 0.8, release)
		check("offline mixer equals renderer mode %d" % mode, mix_left(mixer, released.size()) == released, "bit identical")

		var playback := SynthAudioStreamPlayback.new()
		playback.sample_rate = 44100.0
		playback.queue_note_at(sound, 52.0, 0.8, 0, 8192)
		var live := PackedFloat32Array()
		while live.size() < released.size():
			for v in playback.render_offline(mini(471, released.size() - live.size())):
				live.append(v.x)
		check("live mix equals renderer mode %d" % mode, live == released, "bit identical")

		# The engine's own copy.
		var engine: AudioStreamGeneratorEngine = sound.create_engine()
		var copy: AudioStreamGeneratorEngine = engine.clone()
		var outputs: Array[PackedFloat32Array] = []
		for e in [engine, copy]:
			var context := SynthNoteContext.new()
			context.note_on(52.0, 0.8)
			outputs.append(e.process_block(4096, context, true))
		check("engine copy mode %d" % mode, outputs[0] == outputs[1] and peak(outputs[0]) > 0.05, "peak %.3f" % peak(outputs[0]))

func test_presets() -> void:
	var levels := {}
	for preset in PRESETS:
		var sound := ResonatorSynthConfiguration.new()
		sound.preset = ClassDB.instantiate(preset)
		var lowest := INF
		var highest := 0.0
		var loudest := 0.0
		for note in [36.0, 60.0, 84.0]:
			var s := render(sound, note, 0.6)
			var level := rms(s, 0, 22050)
			lowest = minf(lowest, level)
			highest = maxf(highest, level)
			loudest = maxf(loudest, peak(s))
		levels[preset] = rms(render(sound, 60.0, 0.5), 0, 22050)
		check("%s audible, no clipping" % preset, lowest > 0.05 and loudest <= 1.0, "rms %.3f..%.3f, peak %.3f" % [lowest, highest, loudest])
	var quietest: float = levels.values().min()
	var loudest_preset: float = levels.values().max()
	check("presets are at similar loudness", loudest_preset / quietest < 4.0, str(levels))

# A real AudioSynthPlayer on the audio server, recorded from its bus.
func test_live_player() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "Record")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(bus, capture)
	var sound := make(STRING, {"decay": 0.5})
	sound.output_bus = "Record"
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	root.add_child(player)
	var limit := Time.get_ticks_msec() + 5000
	while player.get_mixed_frames() == 0 and Time.get_ticks_msec() < limit:
		await process_frame
	capture.clear_buffer()
	var rate := AudioServer.get_mix_rate()
	player.schedule_note(57, 0.8, player.get_mixed_frames() + int(0.2 * rate), -1)
	var recorded := PackedFloat32Array()
	limit = Time.get_ticks_msec() + 8000
	while recorded.size() < int(rate) and Time.get_ticks_msec() < limit:
		await process_frame
		for v in capture.get_buffer(capture.get_frames_available()):
			recorded.append(v.x)
	var expected := render(sound, 57.0, 0.4, 0.8, -1.0, rate)
	var start := -1
	for i in recorded.size():
		if recorded[i] != 0.0:
			start = i
			break
	var first := 0
	while first < expected.size() and expected[first] == 0.0:
		first += 1
	var difference := INF
	if start >= 0 and start - first + expected.size() <= recorded.size():
		difference = 0.0
		for i in range(first, expected.size()):
			difference = maxf(difference, absf(recorded[start - first + i] - expected[i]))
	check("live player equals offline render", difference < 1e-4, "largest difference %f, %d frames" % [difference, recorded.size()])
	player.free()
	AudioServer.remove_bus(bus)

# Frequency of the fundamental from the advance of its phase, in cents off
# `frequency`. Unlike measure_pitch() it works on notes of a few periods.
func decaying_cents(s: PackedFloat32Array, frequency: float, decay: float) -> float:
	var window := int(minf(maxf(6.0 / frequency, decay * 0.25), 0.5) * 44100)
	var hop := window / 4
	var phases: Array[float] = []
	for from in [441, 441 + hop]:
		var re := 0.0
		var im := 0.0
		for i in window:
			var v := s[from + i] * (0.5 - 0.5 * cos(TAU / window * i))
			re += v * cos(TAU * frequency * (from + i) / 44100.0)
			im -= v * sin(TAU * frequency * (from + i) / 44100.0)
		phases.append(atan2(im, re))
	var actual := frequency + wrapf(phases[1] - phases[0], -PI, PI) / (TAU * hop / 44100.0)
	return 1200.0 * log(actual / frequency) / log(2.0)

func test_short_decay_tuning() -> void:
	for row in [[24.0, 0.3, 0.6], [24.0, 0.3, 1.0], [36.0, 0.3, 1.0], [37.0, 0.1, 1.0], [60.0, 0.3, 1.0], [84.0, 0.3, 0.6]]:
		var sound := make(STRING, {"decay": row[1], "damping": row[2], "pick_position": 0.0})
		var cents := decaying_cents(render(sound, row[0], 0.6), hertz(row[0]), row[1])
		check("tuning note %d decay %.1f damping %.1f" % [row[0], row[1], row[2]], absf(cents) < 5.0, "%.1f cents" % cents)

# The pluck fills the whole loop, filters included, and starts near zero.
func test_pluck() -> void:
	var s := render(make(STRING, {"noise": 0.0, "brightness": 0.0, "pick_position": 0.2}), 60.0, 0.5)
	var fundamental := partial(s, hertz(60.0), 44100.0, 0, 8192)
	var highest := -INF
	for k in range(4, 13):
		highest = maxf(highest, 20.0 * log(partial(s, hertz(60.0) * k, 44100.0, 0, 8192) / fundamental) / log(10.0))
	check("a soft pluck has no hole in its period", highest < -45.0, "harmonics 4..12 at most %.1f dB" % highest)
	# The offset of a muted pluck, right after it.
	var plucked := render(make(STRING, {"decay": 1.0, "pick_position": 0.2}), 60.0, 0.5)
	var sum := 0.0
	for i in range(4410, 8820):
		sum += plucked[i]
	check("a pluck leaves little offset", absf(sum / 4410.0) < 0.002, "%.5f" % (sum / 4410.0))

# No DC stays in the string loop: a fully damped note frees its voice.
func test_dc() -> void:
	for row in [[1.0, 0.9, 2.5], [1.0, 1.0, 2.5], [3.0, 0.95, 6.0], [3.0, 1.0, 6.0]]:
		var slowest := 0.0
		for note in [52.0, 60.0, 76.0, 84.0]:
			var playback := SynthAudioStreamPlayback.new()
			playback.sample_rate = 44100.0
			var context := playback.queue_note(make(STRING, {"decay": row[0], "damping": row[1]}), note, 1.0)
			var frames := 0
			while frames < 12 * 44100 and not context.is_note_finished():
				frames += playback.render_offline(4410).size()
			slowest = maxf(slowest, frames / 44100.0 if context.is_note_finished() else INF)
		check("damped note is freed, decay %.0f damping %.2f" % [row[0], row[1]], slowest <= row[2], "after %.1f s at most" % slowest)

func level_db(s: PackedFloat32Array) -> float:
	return 20.0 * log(maxf(rms(s, 0, 22050), 1e-9)) / log(10.0)

# `noise` must not make single notes of the modal mode nearly vanish.
func test_noise_levels() -> void:
	for row in [[0.0, 0.5], [1.0, 0.5], [4.0, 0.5], [0.0, 0.3], [4.0, 0.3], [0.0, 1.0], [1.0, 1.0]]:
		var sound := make(MODAL, {"material": row[0], "noise": row[1]})
		var previous := 0.0
		var jump := 0.0
		var at := 0
		for note in range(36, 97):
			var level := level_db(render(sound, note, 0.5))
			if note > 36 and absf(level - previous) > jump:
				jump = absf(level - previous)
				at = note
			previous = level
		check("chromatic scale is even, material %.0f noise %.1f" % [row[0], row[1]], jump < 3.0, "largest step %.1f dB at note %d" % [jump, at])

# Upper partials decay in decay / (1 + 0.98 damping^2 (k^2 - 1)) seconds.
func test_partial_decays() -> void:
	var share := 0.98 * 0.7 * 0.7
	var string := render(make(STRING, {"decay": 4.0, "damping": 0.7, "pick_position": 0.0, "brightness": 1.0}), 45.0, 1.0)
	var asked := 4.0 / (1.0 + share * 8.0)
	var got := measure_t60(string, hertz(45.0) * 3.0, 0.05, 0.45, 0.1)
	check("string damping: 3rd partial", absf(got - asked) < 0.2 * asked, "T60 %.2f s, asked %.2f" % [got, asked])
	var metal := render(make(MODAL, {"decay": 4.0, "damping": 0.7, "material": 1.0, "brightness": 1.0}), 45.0, 1.0)
	asked = 4.0 * 0.8 / (1.0 + share * (2.756 * 2.756 - 1.0))
	got = measure_t60(metal, hertz(45.0) * 2.756, 0.05, 0.45, 0.1)
	check("modal damping: 2nd mode", absf(got - asked) < 0.05 * asked, "T60 %.2f s, asked %.2f" % [got, asked])
	# `release` is the T60 after note-off.
	for mode in [STRING, MODAL]:
		var released := render(make(mode, {"decay": 8.0, "release": 0.4, "material": 1.0}), 57.0, 0.7, 1.0, 0.2)
		got = measure_t60(released, hertz(57.0), 0.25, 0.45, 0.1)
		check("release time mode %d" % mode, absf(got - 0.4) < 0.05, "T60 %.3f s, asked 0.4" % got)

# Every material's modes sit at its ratios, also between two rows.
func test_materials() -> void:
	var tables := [
		[4.0, 10.0], [2.756, 5.404, 8.933], [2.32, 4.25, 6.63], [2.0, 2.5, 3.0],
		[1.594, 2.296, 2.918], [3.0, 5.0, 7.0]]
	for material in tables.size():
		# Short burst, no damping; the edge strike keeps every mode.
		var s := render(make(MODAL, {"material": material, "brightness": 1.0, "noise": 0.0, "damping": 0.0,
				"decay": 8.0, "strike_position": 0.11}), 69.0, 0.3)
		var found: Array[String] = []
		var missing := 0
		for ratio: float in tables[material]:
			var at := hertz(69.0) * ratio
			var here := partial(s, at, 44100.0, 0, 4096)
			# A peak: above what lies 35 Hz to either side.
			if not (here > 0.004 and here > 2.0 * partial(s, at - 35.0, 44100.0, 0, 4096) and here > 2.0 * partial(s, at + 35.0, 44100.0, 0, 4096)):
				missing += 1
			found.append("%.3fx %.4f" % [ratio, here])
		check("material %d has its modes" % material, missing == 0, ", ".join(found))
	# Halfway between rows the ratios are halfway too.
	for material in tables.size() - 1:
		var low: float = tables[material][0]
		var high: float = tables[material + 1][0]
		var s := render(make(MODAL, {"material": material + 0.5, "brightness": 1.0, "noise": 0.0, "damping": 0.0,
				"decay": 8.0, "strike_position": 0.11}), 69.0, 0.3)
		# Row 3 starts with the hum: its first mode above the note is its 3rd.
		if material == 2:
			low = 4.25
			high = 1.2
		elif material == 3:
			low = 1.2
			high = 2.136
		var at := hertz(69.0) * (low + high) * 0.5
		var here := partial(s, at, 44100.0, 0, 4096)
		check("material %.1f interpolates" % (material + 0.5), here > 0.004 and here > 2.0 * partial(s, at - 35.0, 44100.0, 0, 4096)
				and here > 2.0 * partial(s, at + 35.0, 44100.0, 0, 4096), "%.4f at %.3fx" % [here, (low + high) * 0.5])

# A NaN parameter value lands on the parameter's minimum.
func test_nan_parameters() -> void:
	for mode in [STRING, MODAL]:
		var differing: Array[String] = []
		for name: String in RANGES:
			var bad := render(make(mode, {name: NAN}), 57.0, 0.1)
			var lowest := render(make(mode, {name: RANGES[name][0]}), 57.0, 0.1)
			if not (is_finite_buffer(bad) and bad == lowest):
				differing.append(name)
		check("NaN parameters read as the minimum mode %d" % mode, differing.is_empty(), "differing: %s" % str(differing))

func test_small_fixes() -> void:
	# Negative and NaN notes are played at note 0 and free their voice.
	for mode in [STRING, MODAL]:
		var playback := SynthAudioStreamPlayback.new()
		playback.sample_rate = 44100.0
		var context := playback.queue_note(make(mode, {"decay": 0.2}), -15.9, 1.0)
		playback.render_offline(3 * 44100)
		check("a negative note is freed mode %d" % mode, context.is_note_finished() and playback.get_active_voice_count() == 0, context.get_note_state_name())
		var engine: AudioStreamGeneratorEngine = make(mode, {"decay": 0.2}).create_engine()
		var nan_note := SynthNoteContext.new()
		nan_note.note_on(NAN, 1.0)
		var out := PackedFloat32Array()
		for i in 40:
			out.append_array(engine.process_block(4096, nan_note, true))
		check("a NaN note is freed mode %d" % mode, nan_note.is_note_finished() and is_finite_buffer(out), nan_note.get_note_state_name())

		# The engine's copy keeps the update rate.
		engine.set_mod_update_rate(3)
		check("engine copy keeps mod_update_rate mode %d" % mode, engine.clone().get_mod_update_rate() == 3, str(engine.clone().get_mod_update_rate()))

		# A runaway effect resets the voice: the note ends, the next one is clean.
		var delay := DelayEffect.new()
		delay.delay_time_parameter.base_value = 0.01
		delay.feedback_parameter.mod_max = 100.0
		delay.feedback_parameter.base_value = 10.0
		var chain := EffectChain.new()
		chain.add_effect(delay)
		var hot := make(mode, {"decay": 8.0})
		hot.effect_chain = chain
		var runaway := SynthAudioStreamPlayback.new()
		runaway.sample_rate = 44100.0
		var hot_context := runaway.queue_note(hot, 57.0, 1.0)
		runaway.render_offline(44100)
		check("a runaway voice is freed mode %d" % mode, runaway.get_non_finite_sample_count() > 0 and hot_context.is_note_finished()
				and runaway.get_active_voice_count() == 0, "%d bad, %s" % [runaway.get_non_finite_sample_count(), hot_context.get_note_state_name()])

	# Parameters exist from the start, so set_parameter() is kept.
	var sound := ResonatorSynthConfiguration.new()
	var missing: Array[String] = []
	for name: String in RANGES:
		if sound.get(name + "_modulation") == null:
			missing.append(name)
	check("a new configuration has every parameter", missing.is_empty(), str(missing))
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	root.add_child(player)
	player.set_parameter("decay", 7.0)
	player.polyphony = 3
	check("set_parameter is kept by the configuration", is_equal_approx(sound.decay, 7.0), "%.2f" % sound.decay)
	player.free()

	# The bell has its nominal, an octave above the prime.
	var preset := ResonatorSynthConfiguration.new()
	preset.preset = BellPreset.new()
	for row in [["preset", preset], ["default strike position", make(MODAL, {"material": 3.0})]]:
		var s := render(row[1], 60.0, 0.4)
		var nominal := 20.0 * log(partial(s, hertz(72.0), 44100.0, 0, 8192) / partial(s, hertz(60.0), 44100.0, 0, 8192)) / log(10.0)
		check("bell nominal, %s" % row[0], nominal > -8.0, "%.1f dB re prime" % nominal)

	# An envelope that decays to mod_min above 0 does not end the note.
	var adsr := ADSR.new()
	adsr.attack = 0.005
	adsr.decay = 0.05
	adsr.sustain_level = 0.0
	var floored := envelope(adsr)
	floored.mod_min = 0.3
	for mode in [STRING, MODAL]:
		var held := make(mode, {"decay": 3.0})
		held.amplitude_modulation = floored
		var s := render(held, 60.0, 0.5)
		check("envelope with a floor keeps ringing mode %d" % mode, last_nonzero(s) > int(0.45 * 44100), "last sample %.3f s" % (last_nonzero(s) / 44100.0))

	# Decayed resonators are flushed to zero long before they are denormal.
	var engine: AudioStreamGeneratorEngine = make(MODAL, {"decay": 2.0, "damping": 0.0}).create_engine()
	var context := SynthNoteContext.new()
	context.note_on(48.0, 1.0)
	engine.process_block(256, context, true)
	var at_start: int = engine.get_ringing_modes()
	engine.process_block(int(0.5 * 44100), context, true)
	check("dead modes are flushed", at_start == 10 and engine.get_ringing_modes() <= 5, "%d, then %d modes" % [at_start, engine.get_ringing_modes()])

# Every preset starts without a step and is brighter when hit harder.
func test_preset_attack_and_velocity() -> void:
	for preset: String in PRESETS:
		var sound := ResonatorSynthConfiguration.new()
		sound.preset = ClassDB.instantiate(preset)
		var worst_start := 0.0
		var dull: Array[int] = []
		for note in range(36, 97):
			var soft := render(sound, note, 0.1, 0.2)
			var hard := render(sound, note, 0.1, 1.0)
			worst_start = maxf(worst_start, maxf(absf(soft[0]) / peak(soft), absf(hard[0]) / peak(hard)))
			# On a string by enough to hear, also where a period is shorter
			# than the longest pick.
			var margin := 1.015 if sound.mode == STRING else 1.0
			if not brightness_of(hard, 2205) > margin * brightness_of(soft, 2205):
				dull.append(note)
		check("%s starts without a step" % preset, worst_start < 0.08, "first sample at most %.0f %% of the peak" % (100.0 * worst_start))
		check("%s is brighter when harder, notes 36..96" % preset, dull.is_empty(), "not at %s" % str(dull))

# A stolen voice fades out its old sound; a voice whose sound ended with stop() or
# restart_stream() has nothing to fade from. Neither may step.
func test_voice_reuse() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, "Reuse")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 2.0
	AudioServer.add_bus_effect(bus, capture)
	var sound := make(MODAL)
	sound.output_bus = "Reuse"
	for way: String in ["restart_stream()", "stop()", "stolen twice before the next mix"]:
		var player := AudioSynthPlayer.new()
		player.polyphony = 1
		player.configuration = sound
		root.add_child(player)
		var largest := 0.0
		var heard := true
		for trial in 3:
			var limit := Time.get_ticks_msec() + 5000
			while player.get_mixed_frames() == 0 and Time.get_ticks_msec() < limit:
				await process_frame
			player.get_context().note_on_deferred(33.0, 1.0)
			await wait_seconds(0.15)
			if way == "restart_stream()":
				player.restart_stream()
				await wait_seconds(0.3)
			elif way == "stop()":
				player.stop()
				await wait_seconds(0.3)
			capture.clear_buffer()
			if way.begins_with("stolen"):
				player.get_context() # its note never starts
			player.get_context().note_on_deferred(60.0, 0.01)
			await wait_seconds(0.3)
			var recorded := capture.get_buffer(capture.get_frames_available())
			var peak := 0.0
			for i in range(1, recorded.size()):
				peak = maxf(peak, absf(recorded[i].x))
				largest = maxf(largest, absf(recorded[i].x - recorded[i - 1].x))
			heard = heard and peak > 0.0
		check("no step on a voice used again: %s" % way, heard and largest < 0.03, "largest %.4f%s" % [largest, "" if heard else ", nothing heard"])
		player.free()
	AudioServer.remove_bus(bus)

func wait_seconds(seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until:
		await process_frame

# A floor, falling boxes with a SynthImpactSounder child, and the hits heard.
func box_3d(world: Node3D, at: Vector3, mass: float, hits: Array, size := 1.0) -> RigidBody3D:
	var body := RigidBody3D.new()
	body.mass = mass
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	body.add_child(shape)
	var sounder := SynthImpactSounder.new()
	sounder.object_size = size
	var index := hits.size()
	hits.append([])
	sounder.hit.connect(func(note: float, velocity: float) -> void: hits[index].append([note, velocity]))
	body.add_child(sounder)
	body.position = at
	world.add_child(body)
	return body

func floor_3d() -> Node3D:
	var world := Node3D.new()
	var floor_body := StaticBody3D.new()
	var floor_shape := CollisionShape3D.new()
	var slab := BoxShape3D.new()
	slab.size = Vector3(40, 1, 40)
	floor_shape.shape = slab
	floor_body.add_child(floor_shape)
	floor_body.position.y = -0.5
	world.add_child(floor_body)
	root.add_child(world)
	return world

func floor_2d() -> Node2D:
	var world := Node2D.new()
	var floor_body := StaticBody2D.new()
	var shape := CollisionShape2D.new()
	var rectangle := RectangleShape2D.new()
	rectangle.size = Vector2(4000, 40)
	shape.shape = rectangle
	floor_body.add_child(shape)
	floor_body.position.y = 320
	world.add_child(floor_body)
	root.add_child(world)
	return world

func box_2d(world: Node2D, at: Vector2, mass: float, hits: Array) -> RigidBody2D:
	var body := RigidBody2D.new()
	body.mass = mass
	var square := CollisionShape2D.new()
	square.shape = RectangleShape2D.new()
	body.add_child(square)
	var sounder := SynthImpactSounder.new()
	var index := hits.size()
	hits.append([])
	sounder.hit.connect(func(note: float, velocity: float) -> void: hits[index].append([note, velocity]))
	body.add_child(sounder)
	body.position = at
	world.add_child(body)
	return body

func test_impacts() -> void:
	var world := floor_3d()
	var hits: Array = []
	box_3d(world, Vector3(0, 2, 0), 1.0, hits)
	var scripted := GDScript.new()
	scripted.source_code = "extends RigidBody3D\nvar steps := 0\nfunc _integrate_forces(_state: PhysicsDirectBodyState3D) -> void:\n\tsteps += 1\n"
	scripted.reload()
	var own := box_3d(world, Vector3(5, 5, 0), 1.0, hits, 2.0)
	own.set_script(scripted)
	for i in 200:
		await physics_frame
	var both: bool = not hits[0].is_empty() and not hits[1].is_empty()
	check("impact 3D: a falling body is heard", both, str(hits))
	if both:
		check("impact 3D: larger is lower", absf(hits[0][0][0] - hits[1][0][0] - 12.0) < 0.01, "%.1f and %.1f" % [hits[0][0][0], hits[1][0][0]])
		check("impact 3D: faster is louder", hits[1][0][1] > hits[0][0][1], "%.2f and %.2f" % [hits[0][0][1], hits[1][0][1]])
		check("impact 3D: resting is silent", hits[0].size() + hits[1].size() <= 6, str(hits))
	check("impact 3D: the body's own script runs", own.get_script() == scripted and own.get("steps") > 0, "%s steps" % str(own.get("steps")))
	world.free()

	# 2D.
	var flat := floor_2d()
	var hits_2d: Array = []
	var body_2d := box_2d(flat, Vector2.ZERO, 1.0, hits_2d)
	for i in 120:
		await physics_frame
	check("impact 2D: a falling body is heard", hits_2d[0].size() >= 1 and hits_2d[0].size() <= 4, "%d hits" % hits_2d[0].size())
	check("impact 2D: the body keeps no script", body_2d.get_script() == null, str(body_2d.get_script()))
	flat.free()

	# The limit on hits per second, through report().
	var sounder := SynthImpactSounder.new()
	sounder.substance = SynthImpactSounder.Substance.GLASS
	sounder.max_hits_per_second = 10.0
	root.add_child(sounder)
	var count := [0]
	sounder.hit.connect(func(_note: float, _velocity: float) -> void: count[0] += 1)
	for i in 60:
		sounder.report(500.0 if i % 2 == 0 else 0.0, 1.0 / 60.0, 40.0, 800.0)
	check("impact rate limit", count[0] >= 8 and count[0] <= 10, "%d hits in 1 s" % count[0])
	# A resting 100 kg body whose contacts drop out for a step is not hit when
	# they come back, nor by the solver's jitter; a real hit on it plays.
	var support := 100.0 * 9.8 / 60.0
	for i in 12:
		sounder._feel(support, 9.8, 0.01, 1.0 / 60.0, 0.5, 10.0)
	count[0] = 0
	for impulse in [0.0, support * 1.01, support, support * 1.6, support]:
		for i in 6:
			sounder._feel(impulse, 9.8, 0.01, 1.0 / 60.0, 0.5, 10.0)
	check("impact: a resting weight is not a hit", count[0] == 0, "%d hits" % count[0])
	sounder._feel(support * 5.0, 9.8, 0.01, 1.0 / 60.0, 0.5, 10.0)
	check("impact: a hit on a heavy body plays", count[0] == 1, "%d hits" % count[0])
	sounder.base_note = 24.0
	sounder.object_size = 10.0
	check("impact note stays in range", sounder.get_note() == 0.0, "%.2f" % sounder.get_note())
	sounder.free()

# Bodies that rest when the scene starts do not play, however heavy.
func test_impacts_at_rest() -> void:
	var world := floor_3d()
	var hits: Array = []
	box_3d(world, Vector3(0, 0.5, 0), 100.0, hits)
	box_3d(world, Vector3(4, 0.5, 0), 100.0, hits)
	box_3d(world, Vector3(4, 1.5, 0), 100.0, hits)
	var flat := floor_2d()
	var hits_2d: Array = []
	box_2d(flat, Vector2(0, 290), 20.0, hits_2d)
	box_2d(flat, Vector2(100, 290), 100.0, hits_2d)
	box_2d(flat, Vector2(100, 270), 100.0, hits_2d)
	for i in 150:
		await physics_frame
	check("impact 3D: bodies at rest are silent", hits.all(func(h: Array) -> bool: return h.is_empty()), str(hits))
	check("impact 2D: bodies at rest are silent", hits_2d.all(func(h: Array) -> bool: return h.is_empty()), str(hits_2d))
	# Once settled, something that lands on a resting body is still heard.
	var dropped: Array = []
	box_3d(world, Vector3(0, 3, 0), 1.0, dropped)
	for i in 90:
		await physics_frame
	check("impact 3D: a hit on a resting body is heard", not dropped[0].is_empty() and not hits[0].is_empty(), "%s and %s" % [str(dropped), str(hits[0])])
	world.free()
	flat.free()
