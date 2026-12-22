extends SceneTree
# Resonator engine (plucked strings and struck objects): tuning, decay, damping,
# exciter, stability under modulation, note end, determinism, presets and the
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

func _initialize() -> void:
	test_tuning()
	test_decay()
	test_note_off()
	test_exciter()
	test_timbre()
	test_stability()
	test_note_end()
	test_persistence_and_determinism()
	test_presets()
	await test_live_player()
	await test_impacts()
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

func test_impacts() -> void:
	var world := Node3D.new()
	root.add_child(world)
	var floor_body := StaticBody3D.new()
	var floor_shape := CollisionShape3D.new()
	var slab := BoxShape3D.new()
	slab.size = Vector3(20, 1, 20)
	floor_shape.shape = slab
	floor_body.add_child(floor_shape)
	floor_body.position.y = -0.5
	world.add_child(floor_body)
	var hits: Array = []
	var bodies: Array = []
	for i in 2:
		var body: RigidBody3D = load("res://addons/godot_synth/impact/impact_body_3d.gd").new()
		var shape := CollisionShape3D.new()
		shape.shape = BoxShape3D.new()
		body.add_child(shape)
		var sounder := SynthImpactSounder.new()
		sounder.object_size = 1.0 if i == 0 else 2.0
		sounder.hit.connect(func(note: float, velocity: float) -> void: hits.append([i, note, velocity]))
		body.add_child(sounder)
		body.position = Vector3(i * 5.0, 2.0 if i == 0 else 5.0, 0.0)
		world.add_child(body)
		bodies.append(body)
	for i in 200:
		await physics_frame
	var by_body := [hits.filter(func(h: Array) -> bool: return h[0] == 0), hits.filter(func(h: Array) -> bool: return h[0] == 1)]
	var both: bool = not by_body[0].is_empty() and not by_body[1].is_empty()
	check("impact 3D: a falling body is heard", both, str(hits))
	if both:
		check("impact 3D: larger is lower", absf(by_body[0][0][1] - by_body[1][0][1] - 12.0) < 0.01, "%.1f and %.1f" % [by_body[0][0][1], by_body[1][0][1]])
		check("impact 3D: faster is louder", by_body[1][0][2] > by_body[0][0][2], "%.2f and %.2f" % [by_body[0][0][2], by_body[1][0][2]])
		check("impact 3D: resting is silent", hits.size() <= 6, "%d hits in 200 steps" % hits.size())
	world.free()

	# 2D, and the limit on hits per second.
	var sounder := SynthImpactSounder.new()
	sounder.substance = SynthImpactSounder.Substance.GLASS
	sounder.max_hits_per_second = 10.0
	root.add_child(sounder)
	var count := [0]
	sounder.hit.connect(func(_note: float, _velocity: float) -> void: count[0] += 1)
	for i in 60:
		sounder.report(500.0 if i % 2 == 0 else 0.0, 1.0 / 60.0, 40.0, 800.0)
	check("impact rate limit", count[0] >= 8 and count[0] <= 10, "%d hits in 1 s" % count[0])
	sounder.free()

	var floor_2d := StaticBody2D.new()
	var floor_2d_shape := CollisionShape2D.new()
	var floor_rectangle := RectangleShape2D.new()
	floor_rectangle.size = Vector2(2000, 40)
	floor_2d_shape.shape = floor_rectangle
	floor_2d.add_child(floor_2d_shape)
	floor_2d.position.y = 320
	root.add_child(floor_2d)
	var body_2d: RigidBody2D = load("res://addons/godot_synth/impact/impact_body_2d.gd").new()
	var square := CollisionShape2D.new()
	square.shape = RectangleShape2D.new()
	body_2d.add_child(square)
	root.add_child(body_2d)
	var count_2d := [0]
	body_2d.sounder.hit.connect(func(_note: float, _velocity: float) -> void: count_2d[0] += 1)
	for i in 120:
		await physics_frame
	check("impact 2D: a falling body is heard", count_2d[0] >= 1 and count_2d[0] <= 4, "%d hits" % count_2d[0])
	body_2d.free()
	floor_2d.free()
