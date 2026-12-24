extends SceneTree
# Drum engine: pitch and sweep, decay, levels, aliasing, determinism, sample rates,
# one-shot ending, mono and legato, the shot seed, stealing, extreme values, control by
# name, saving, layers and baking.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_drum_engine.gd
# Exits with code 0 when every check passes, 1 otherwise.

const SR := 44100.0
const MODELS: Array[String] = ["kick", "snare", "closed_hat", "open_hat", "clap", "tom", "rimshot", "cowbell", "cymbal"]
const NOTES: Array[int] = [36, 48, 60, 60, 60, 45, 60, 60, 60]
const PRESETS: Array[String] = ["SynthKickDeepPreset", "SynthKickPunchPreset", "SynthSnareTightPreset",
		"SynthClosedHatPreset", "SynthOpenHatPreset", "SynthClapPreset", "SynthTomPreset",
		"SynthRimshotPreset", "SynthCowbellPreset", "SynthCymbalPreset"]

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make(model: int, values := {}) -> SynthDrumConfiguration:
	var sound := SynthDrumConfiguration.new()
	sound.model = model
	for key: String in values:
		sound.set(key, values[key])
	return sound

func render(sound: SynthConfiguration, note: float, seconds: float, velocity := 1.0, release_at := -1.0, rate := SR, block := 512) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, note, velocity, seconds, release_at, rate, block)

func peak(s: PackedFloat32Array, from := 0, to := -1) -> float:
	var largest := 0.0
	for i in range(from, s.size() if to < 0 else mini(to, s.size())):
		largest = maxf(largest, absf(s[i]))
	return largest

func db(value: float) -> float:
	return linear_to_db(maxf(value, 1.0e-12))

func last_nonzero(s: PackedFloat32Array) -> int:
	for i in range(s.size() - 1, -1, -1):
		if s[i] != 0.0:
			return i
	return -1

func largest_step(s: PackedFloat32Array, from: int, to: int) -> float:
	var largest := 0.0
	for i in range(maxi(from, 1), mini(to, s.size())):
		largest = maxf(largest, absf(s[i] - s[i - 1]))
	return largest

func all_finite(s: PackedFloat32Array) -> bool:
	for v in s:
		if not is_finite(v):
			return false
	return true

# Frequency from the rising zero crossings between two times.
func pitch(s: PackedFloat32Array, from: float, to: float, rate := SR) -> float:
	var first := -1.0
	var latest := -1.0
	var cycles := -1
	for i in range(int(from * rate) + 1, mini(int(to * rate), s.size())):
		if s[i - 1] < 0.0 and s[i] >= 0.0:
			latest = i - 1 + s[i - 1] / (s[i - 1] - s[i])
			if first < 0.0:
				first = latest
			cycles += 1
	return 0.0 if cycles < 1 else cycles * rate / (latest - first)

# Time until the level of 10 ms windows stays 30 dB under the first ones, times 2: the T60.
func decay_time(s: PackedFloat32Array, rate := SR) -> float:
	var window := int(0.01 * rate)
	var levels: Array[float] = []
	for start in range(0, s.size() - window, window):
		var sum := 0.0
		for i in range(start, start + window):
			sum += s[i] * s[i]
		levels.append(10.0 * log(maxf(sum / window, 1.0e-20)) / log(10.0))
	# A straight line through the levels from 5 to 40 dB under the loudest.
	var top: float = levels.max()
	var from := levels.find(top)
	var n := 0
	var sx := 0.0
	var sy := 0.0
	var sxx := 0.0
	var sxy := 0.0
	for k in range(from, levels.size()):
		if levels[k] < top - 40.0:
			break
		if levels[k] > top - 5.0:
			continue
		var t := (k + 0.5) * window / rate
		n += 1
		sx += t
		sy += levels[k]
		sxx += t * t
		sxy += t * levels[k]
	if n < 3:
		return 0.0
	var slope := (n * sxy - sx * sy) / (n * sxx - sx * sx)
	return -60.0 / slope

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

func make_mixer(config: SynthConfiguration, polyphony := 16) -> SynthOfflineMixer:
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(config, polyphony)
	return mixer

func test_pitch() -> void:
	for entry: Array in [["kick", 0, 36, 50.0], ["tom", 5, 45, 110.0]]:
		var sound := make(entry[1], {"decay": 2.0, "tone": 0.0, "snap": 0.0, "sweep": 0.5, "drive": 0.0})
		var out := render(sound, entry[2], 1.6)
		var start := pitch(out, 0.0, 0.04)
		var end := pitch(out, 1.0, 1.5)
		check(entry[0] + " sweeps down", start > end * 1.3, "%.1f Hz at the start, %.1f Hz at the end" % [start, end])
		check(entry[0] + " ends on its pitch", absf(end / entry[3] - 1.0) < 0.01, "%.2f Hz, expected %.1f" % [end, entry[3]])
		var up := pitch(render(sound, entry[2] + 12, 1.6), 1.0, 1.5)
		check(entry[0] + " follows the note", absf(up / end - 2.0) < 0.02, "an octave up: %.2f Hz" % up)
		sound.pitch = -12.0
		var down := pitch(render(sound, entry[2], 1.6), 1.0, 1.5)
		check(entry[0] + " pitch parameter", absf(end / down - 2.0) < 0.02, "an octave down: %.2f Hz" % down)

func test_decay() -> void:
	# snap picks the part that lasts for `decay`.
	for model in MODELS.size():
		for wanted: float in [0.3, 1.5]:
			var snap := 1.0 if model == 1 else 0.0
			var out := render(make(model, {"decay": wanted, "snap": snap, "sweep": 0.0}), NOTES[model], wanted * 1.7 + 0.2)
			var measured := decay_time(out)
			check("%s decay %.1f s" % [MODELS[model], wanted], absf(measured / wanted - 1.0) < 0.1, "%.3f s" % measured)
			var last := last_nonzero(out)
			check("%s %.1f ends quietly" % [MODELS[model], wanted],
					last > 0 and last < int((wanted * 1.5 + 0.3) * SR) and db(peak(out, last - 200, last + 1)) < -80.0,
					"ends at %.3f s, %.1f dB" % [last / SR, db(peak(out, last - 200, last + 1))])

func test_levels() -> void:
	for model in MODELS.size():
		var out := render(make(model), NOTES[model], 1.0)
		check(MODELS[model] + " level", db(peak(out)) > -6.0 and db(peak(out)) < -0.5, "%.2f dBFS" % db(peak(out)))
		var loud := render(make(model, {"drive": 1.0, "tone": 1.0, "snap": 1.0, "sweep": 1.0, "decay": 6.0}), NOTES[model], 1.0)
		check(MODELS[model] + " does not clip", peak(loud) < 1.0, "%.3f" % peak(loud))
		var soft := render(make(model), NOTES[model], 1.0, 0.3)
		check(MODELS[model] + " velocity", db(peak(soft)) < db(peak(out)) - 6.0, "%.2f dBFS at 0.3" % db(peak(soft)))
		var sum := 0.0
		for v in out:
			sum += v
		check(MODELS[model] + " no DC", absf(sum / out.size()) < 1.0e-4, "%.7f" % (sum / out.size()))

# Folded harmonics of the squares, where no harmonic of theirs lies, against the
# strongest harmonic.
func alias_level(model: int, ratios: Array, note: int) -> float:
	var sound := make(model, {"decay": 6.0, "snap": 0.0, "drive": 0.0, "tone": 0.5})
	var out := render(sound, note, 1.3)
	var scale := pow(2.0, (note - 60) / 12.0)
	var real: Array[float] = []
	var folded: Array[float] = []
	for ratio: float in ratios:
		var f := ratio * scale
		for k in range(1, 400, 2):
			if k * f < SR / 2.0:
				real.append(k * f)
			elif k * f < 2.0 * SR:
				var a := fmod(k * f, SR)
				folded.append(minf(a, SR - a))
	real.sort()
	var strongest := 0.0
	for f in real:
		if f > 500.0:
			strongest = maxf(strongest, partial(out, f, SR, 2000, 44100))
	var worst := 0.0
	var tried := 0
	for f in folded:
		var at := real.bsearch(f)
		var clear := (at >= real.size() or real[at] - f > 4.0) and (at == 0 or f - real[at - 1] > 4.0)
		# Where the sound is: its own band.
		if clear and f > 2000.0 and f < 18000.0:
			worst = maxf(worst, partial(out, f, SR, 2000, 44100))
			tried += 1
			if tried >= 60:
				break
	return db(worst) - db(strongest)

func test_aliasing() -> void:
	var hat := [205.3, 304.4, 369.6, 522.7, 540.0, 800.0]
	for entry: Array in [["closed hat", 2, hat], ["cowbell", 7, [540.0, 800.0]]]:
		for note: int in [60, 72]:
			var level := alias_level(entry[1], entry[2], note)
			check("%s aliasing, note %d" % [entry[0], note], level < -30.0, "%.1f dB under the strongest harmonic" % -level)

func test_determinism() -> void:
	for model in MODELS.size():
		var sound := make(model)
		var a := render(sound, NOTES[model], 0.8)
		check(MODELS[model] + " renders repeat", a == render(sound, NOTES[model], 0.8), "two renders")
		check(MODELS[model] + " block size", a == render(sound, NOTES[model], 0.8, 1.0, -1.0, SR, 37), "512 and 37")
		check(MODELS[model] + " note-off does not cut", a == render(sound, NOTES[model], 0.8, 1.0, 0.01), "released at 10 ms")

func test_sample_rates() -> void:
	for model in MODELS.size():
		var sound := make(model, {"decay": 0.6, "sweep": 0.0, "tone": 0.3})
		var base := render(sound, NOTES[model], 1.1)
		for rate: float in [22050.0, 48000.0, 96000.0]:
			var out := render(sound, NOTES[model], 1.1, 1.0, -1.0, rate)
			var level := db(peak(out)) - db(peak(base))
			var time := decay_time(out, rate) / decay_time(base)
			check("%s at %d Hz" % [MODELS[model], int(rate)], absf(level) < 4.0 and absf(time - 1.0) < 0.12,
					"peak %+.2f dB, decay x%.3f" % [level, time])
	var tom := make(5, {"decay": 2.0, "tone": 0.0, "snap": 0.0})
	for rate: float in [22050.0, 96000.0]:
		var f := pitch(render(tom, 45, 1.6, 1.0, -1.0, rate), 1.0, 1.5, rate)
		check("tom pitch at %d Hz" % int(rate), absf(f / 110.0 - 1.0) < 0.01, "%.2f Hz" % f)

func test_extremes() -> void:
	var ok := true
	var detail := "all finite and within full scale"
	for model in MODELS.size():
		for note: float in [-10.0, 140.0, NAN]:
			for values: Array in [[-1000.0, 0.0], [1000.0, 1.0], [NAN, 0.5]]:
				var sound := make(model)
				for name: String in ["pitch", "decay", "tone", "snap", "sweep", "drive"]:
					sound.set(name, values[0])
				var out := render(sound, note, 0.1, 1.0, -1.0, 22050.0)
				if not all_finite(out) or peak(out) > 1.0:
					ok = false
					detail = "%s note %s value %s: %f" % [MODELS[model], note, values[0], peak(out)]
	check("extreme values", ok, detail)
	for name: String in ["pitch", "tone", "decay", "drive", "amplitude"]:
		var sound := make(1)
		var lfo := LFO.new()
		lfo.rate = 900.0
		var modulation: ModulatedParameter = sound.get(name + "_modulation")
		modulation.source = lfo
		modulation.mod_amount = modulation.mod_max - modulation.mod_min
		sound.mod_update_rate = 1
		var out := render(sound, 48, 0.3)
		check(name + " at audio rate", all_finite(out) and peak(out) <= 1.0, "peak %.3f" % peak(out))

func test_control() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = make(0)
	var missing: Array[String] = []
	for name: String in ["pitch", "amplitude", "decay", "tone", "snap", "sweep", "drive", "decay.note"]:
		if not player.has_parameter(name):
			missing.append(name)
	check("parameters by name", missing.is_empty(), "missing %s" % [missing])
	player.free()

	var long := make(5, {"decay": 0.2})
	var short_end := last_nonzero(render(long, 45, 2.0))
	var mixer := make_mixer(long)
	mixer.schedule_note(0, 45, 1.0, 0, 100, {"decay.note": 0.8})
	mixer.schedule_note(0, 45, 1.0, int(SR), int(SR) + 100)
	var out := mixer.render(int(2.0 * SR))
	var first := 0
	var second := 0
	for i in out.size():
		if absf(out[i].x) > 0.0:
			if i < SR:
				first = i
			else:
				second = i - int(SR)
	check("a note's own decay", first > short_end * 3 and absi(second - short_end) < 200,
			"%.3f s, then %.3f s (plain %.3f s)" % [first / SR, second / SR, short_end / SR])

	mixer = make_mixer(make(5, {"decay": 0.5, "tone": 0.0, "snap": 0.0, "sweep": 0.0}))
	mixer.schedule_note(0, 45, 1.0, 0, 100)
	mixer.schedule_parameter_ramp(0, "amplitude", 0.0, 0, 4410)
	var ramped := mixer.render(int(0.5 * SR))
	var loudest := 0.0
	for i in range(6000, ramped.size()):
		loudest = maxf(loudest, absf(ramped[i].x))
	check("a ramp reaches the hit", loudest < 0.001, "%.5f after a ramp to 0" % loudest)

	var sound := make(5, {"sweep": 0.0})
	var macro := SynthMacro.new()
	macro.name = "ring"
	macro.default_value = 0.0
	sound.macros = [macro]
	var source := SynthMacroModSource.new()
	source.macro = "ring"
	sound.decay = 0.2
	var decay: ModulatedParameter = sound.decay_modulation
	decay.source = source
	decay.mod_amount = 1.0
	var plain := last_nonzero(render(sound, 45, 3.0))
	macro.default_value = 1.0
	var held := last_nonzero(render(sound, 45, 3.0))
	check("a macro reaches decay", held > plain * 2, "%.2f s and %.2f s" % [plain / SR, held / SR])

# Voices are freed at the end of the hit, and a stolen one does not click.
func test_voices() -> void:
	var mixer := make_mixer(make(2, {"decay": 0.05}), 1)
	for k in 20:
		mixer.schedule_note(0, 60, 1.0, k * 4410, k * 4410 + 100)
	mixer.render(21 * 4410)
	check("repeats do not eat the voices", mixer.get_stolen_note_count() == 0, "%d stolen" % mixer.get_stolen_note_count())

	mixer = make_mixer(make(0, {"decay": 6.0}), 1)
	mixer.schedule_note(0, 36, 1.0, 0, 100)
	mixer.schedule_note(0, 36, 1.0, int(9.5 * SR), int(9.5 * SR) + 100)
	var out := mixer.render(int(7.0 * SR))
	var still := 0.0
	for i in range(int(5.9 * SR), int(6.0 * SR)):
		still = maxf(still, absf(out[i].x))
	check("a released long hit rings past the release limit", still > 1.0e-5, "%.1f dB at 6 s" % db(still))
	mixer.render(int(3.0 * SR))
	check("and its voice is free afterwards", mixer.get_stolen_note_count() == 0, "%d stolen" % mixer.get_stolen_note_count())

	mixer = make_mixer(make(5, {"decay": 1.0, "snap": 0.0, "sweep": 0.0}), 1)
	mixer.schedule_note(0, 45, 1.0, 0, 100)
	mixer.schedule_note(0, 45, 1.0, 5040, 5140)
	var taken := mixer.render(9000)
	var mono := PackedFloat32Array()
	for v in taken:
		mono.append(v.x)
	var usual := largest_step(mono, 2000, 5000)
	var there := largest_step(mono, 5030, 5300)
	check("a stolen voice does not click", there < usual * 3.0 + 0.01, "step %.4f, usual %.4f" % [there, usual])

func test_resource() -> void:
	for name: String in PRESETS:
		var sound := SynthDrumConfiguration.new()
		sound.preset = ClassDB.instantiate(name)
		var path := OS.get_temp_dir().path_join("godot_synth_drum_%d.tres" % OS.get_process_id())
		var saved := ResourceSaver.save(sound, path)
		var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthDrumConfiguration
		var copy: SynthDrumConfiguration = sound.duplicate(true)
		var out := render(sound, 60, 0.5)
		check(name + " save, load and duplicate", saved == OK and loaded != null and loaded.model == sound.model
				and render(loaded, 60, 0.5) == out and render(copy, 60, 0.5) == out, "the same samples")
		DirAccess.remove_absolute(path)
	var original := make(0)
	var separate: SynthDrumConfiguration = original.duplicate(true)
	separate.decay = 2.0
	check("duplicate(true) shares nothing", original.decay != 2.0, str(original.decay))

func test_layers_and_bake() -> void:
	var layer := SynthLayer.new()
	layer.configuration = make(0, {"decay": 0.5})
	var layered := SynthLayeredConfiguration.new()
	layered.layers = [layer]
	var alone := render(layer.configuration, 36, 1.0)
	var inside := render(layered, 36, 1.0, 1.0, 0.05)
	var difference := 0.0
	for i in alone.size():
		difference = maxf(difference, absf(alone[i] - inside[i]))
	check("as a layer, released early", difference < 0.01, "largest difference %.5f" % difference)

	var bake := SynthBake.new()
	bake.source = make(0, {"decay": 0.5})
	bake.notes = PackedInt32Array([36])
	bake.length = 0.1
	var folder := "res://drum_bake_test_%d" % OS.get_process_id()
	DirAccess.make_dir_recursive_absolute(folder)
	bake.set("output_path", folder.path_join("kick.wav"))
	var error := bake.bake()
	var files := bake.get_baked_files()
	var seconds := 0.0
	if error == OK and not files.is_empty():
		var wav := AudioStreamWAV.load_from_file(files[0])
		seconds = wav.get_length()
	check("a bake has the whole hit", seconds > 0.45 and seconds < 1.0, "error %d, %.3f s from a 0.1 s note" % [error, seconds])
	for file in DirAccess.get_files_at(folder):
		DirAccess.remove_absolute(folder.path_join(file))
	DirAccess.remove_absolute(folder)

# Share of the energy in the sample-to-sample difference: rises with brightness.
func brightness(s: PackedFloat32Array, from := 0.0, to := 0.3) -> float:
	var all := 0.0
	var high := 0.0
	for i in range(int(from * SR) + 1, mini(int(to * SR), s.size())):
		all += s[i] * s[i]
		high += (s[i] - s[i - 1]) * (s[i] - s[i - 1])
	return high / maxf(all, 1.0e-12)

func rms(s: PackedFloat32Array, from: float, to: float) -> float:
	var sum := 0.0
	for i in range(int(from * SR), mini(int(to * SR), s.size())):
		sum += s[i] * s[i]
	return sqrt(sum / ((to - from) * SR))

func minus(a: PackedFloat32Array, b: PackedFloat32Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for i in a.size():
		out.append(a[i] - b[i])
	return out

# A render of `model` with a long ring and no click, sweep or drive unless asked for.
func knob(model: int, values: Dictionary) -> PackedFloat32Array:
	var all := {"decay": 1.0, "tone": 0.5, "snap": 0.0, "sweep": 0.0, "drive": 0.0}
	all.merge(values, true)
	return render(make(model, all), NOTES[model], 0.4)

func lowpass(s: PackedFloat32Array) -> PackedFloat32Array:
	var out := s.duplicate()
	for pass_number in 3:
		var held := 0.0
		for i in out.size():
			held += (1.0 - exp(-TAU * 400.0 / SR)) * (out[i] - held)
			out[i] = held
	return out

# What the table in docs/engines.md says each knob does.
func test_knobs() -> void:
	# A frequency of each model's oscillators; 0: it has none.
	var tuned: Array[float] = [50.0, 180.0, 5600.0, 5600.0, 0.0, 110.0, 470.0, 800.0, 6041.0]
	var fifth := pow(2.0, 7.0 / 12.0)
	for model in MODELS.size():
		var name := MODELS[model]
		var plain := knob(model, {})
		var half := db(rms(knob(model, {"amplitude": 0.5}), 0.0, 0.3)) - db(rms(plain, 0.0, 0.3))
		check(name + " amplitude", absf(half + 6.02) < 0.2, "%.2f dB at a half" % half)

		var up := knob(model, {"pitch": 7.0})
		if tuned[model] == 0.0:
			check(name + " has no pitch", up == plain, "the same samples")
		else:
			var f := tuned[model]
			var there := partial(up, f * fifth, SR, 200, 13000) / partial(plain, f * fifth, SR, 200, 13000)
			var here := partial(plain, f, SR, 200, 13000) / partial(up, f, SR, 200, 13000)
			check(name + " pitch", there > 4.0 and here > 4.0, "x%.0f at the new frequency, x%.0f at the old" % [there, here])

		var dark := brightness(knob(model, {"tone": 0.0, "snap": 0.5}))
		var bright := brightness(knob(model, {"tone": 1.0, "snap": 0.5}))
		check(name + " tone", bright > dark * 1.1, "brightness %.5f to %.5f" % [dark, bright])

		# Full scale stays full scale and what is under it comes up.
		var clean := rms(plain, 0.0, 0.3)
		var fuller := rms(knob(model, {"drive": 1.0}), 0.0, 0.3)
		check(name + " drive", fuller > clean * 1.15, "rms %.4f to %.4f" % [clean, fuller])

		var swept := knob(model, {"sweep": 1.0})
		if name in ["kick", "snare", "tom"]:
			# Without the noise above it, the drum starts higher.
			var window := 0.025 if name == "snare" else 0.05 # The snare's drop is short.
			var before := pitch(lowpass(plain), 0.0, window)
			var after := pitch(lowpass(swept), 0.0, window)
			check(name + " sweep", after > before * 1.15, "%.0f to %.0f Hz at the start" % [before, after])
		else:
			check(name + " has no sweep", swept == plain, "the same samples")

		test_snap(model, plain, knob(model, {"snap": 1.0}))

func test_snap(model: int, plain: PackedFloat32Array, snapped: PackedFloat32Array) -> void:
	var name := MODELS[model]
	if name in ["kick", "tom", "rimshot"]:
		var click := minus(snapped, plain)
		var early := rms(click, 0.0, 0.01)
		var late := rms(click, 0.15, 0.2)
		check(name + " snap is a click", early > 0.01 and late < early * 0.05, "%.4f at the start, %.5f later" % [early, late])
	elif name in ["snare", "closed_hat", "open_hat", "cymbal"]:
		var f := 180.0 if name == "snare" else (6041.0 if name == "cymbal" else 7200.0)
		var before := partial(plain, f, SR, 200, 13000) / rms(plain, 0.0, 0.3)
		var after := partial(snapped, f, SR, 200, 13000) / rms(snapped, 0.0, 0.3)
		check(name + " snap is noise", after < before * 0.6, "share of the tone %.3f to %.3f" % [before, after])
	else:
		# The attack against what follows it.
		var before := rms(plain, 0.0, 0.025) / rms(plain, 0.15, 0.25)
		var after := rms(snapped, 0.0, 0.025) / rms(snapped, 0.15, 0.25)
		check(name + " snap is the attack", after > before * 1.3, "attack against ring %.2f to %.2f" % [before, after])

func test_start() -> void:
	for model in MODELS.size():
		var out := render(make(model, {"snap": 0.5}), NOTES[model], 0.05)
		check(MODELS[model] + " starts from zero", out[0] == 0.0 and peak(out, 0, 3) < 0.05,
				"%.4f, %.4f within 3 samples" % [out[0], peak(out, 0, 3)])

# The largest step within 300 samples of a change of one parameter on a ringing hit.
func step_at_change(model: int, parameter: String, from: float, to: float) -> Array[float]:
	var values := {"decay": 3.0, "tone": 0.3, "snap": 0.3, "sweep": 0.3, "drive": 0.0}
	var changed := 0.0
	var usual := 0.0
	for at: int in [4405, 4505, 4605, 4705, 4805]:
		var renders: Array[PackedFloat32Array] = []
		# Changed on the way, held at the old value, held at the new one.
		for held: Array in [[from, true], [from, false], [to, false]]:
			values[parameter] = held[0]
			var mixer := make_mixer(make(model, values))
			mixer.schedule_note(0, NOTES[model], 1.0, 0, 100)
			if held[1]:
				mixer.schedule_parameter(0, parameter, to, at)
			var mono := PackedFloat32Array()
			for v in mixer.render(at + 300):
				mono.append(v.x)
			renders.append(mono)
		changed = maxf(changed, largest_step(renders[0], at, at + 300))
		usual = maxf(usual, maxf(largest_step(renders[1], at, at + 300), largest_step(renders[2], at, at + 300)))
	return [changed, usual]

func test_changes() -> void:
	var changes := {"drive": [0.0, 1.0], "tone": [0.0, 1.0], "snap": [0.0, 1.0], "sweep": [0.0, 1.0],
			"pitch": [0.0, 12.0], "decay": [3.0, 0.5], "amplitude": [1.0, 0.0]}
	for model in MODELS.size():
		for parameter: String in changes:
			for way: Array in [changes[parameter], [changes[parameter][1], changes[parameter][0]]]:
				var steps := step_at_change(model, parameter, way[0], way[1])
				check("%s %s %s to %s without a click" % [MODELS[model], parameter, way[0], way[1]],
						steps[0] < steps[1] * 1.6 + 0.01, "step %.4f, usual %.4f" % steps)

func test_player_side() -> void:
	# A layered sound's "pitch" moves its layers as a player's pitch_scale does.
	var layer := SynthLayer.new()
	layer.configuration = make(5, {"decay": 2.0, "tone": 0.0, "snap": 0.0, "sweep": 0.0})
	var layered := SynthLayeredConfiguration.new()
	layered.layers = [layer]
	var mixer := make_mixer(layered)
	mixer.schedule_parameter(0, "pitch", 12.0, 0)
	mixer.schedule_note(0, 45, 1.0, 0, 100)
	var mono := PackedFloat32Array()
	for v in mixer.render(int(1.6 * SR)):
		mono.append(v.x)
	var f := pitch(mono, 1.0, 1.5)
	check("the engine's pitch offset", absf(f / 220.0 - 1.0) < 0.01, "%.2f Hz an octave up" % f)

	# Two hits of one voice, the second after the first is over.
	mixer = make_mixer(make(4, {"decay": 0.1}), 1)
	mixer.schedule_note(0, 60, 1.0, 0, 100)
	mixer.schedule_note(0, 60, 1.0, int(SR), int(SR) + 100)
	var out := mixer.render(int(1.3 * SR))
	var difference := 0.0
	for i in 4410:
		difference = maxf(difference, absf(out[i].x - out[i + int(SR)].x))
	check("noise differs from hit to hit", difference > 0.05, "largest difference %.3f" % difference)

	var sound := make(2)
	var without := brightness(render(sound, 60, 0.3))
	var low := LowPassFilter.new()
	var cutoff := ModulatedParameter.new()
	cutoff.mod_min = 20.0
	cutoff.mod_max = 20000.0
	cutoff.base_value = 800.0
	low.cutoff_parameter = cutoff
	var chain := EffectChain.new()
	chain.add_effect(low)
	sound.effect_chain = chain
	var with := brightness(render(sound, 60, 0.3))
	check("voice effects are heard", with < without * 0.5, "brightness %.4f to %.4f" % [without, with])

# An envelope on amplitude used as a gate: once it has closed, the voice is free.
func test_gate() -> void:
	var sound := make(5, {"decay": 6.0, "snap": 0.0, "sweep": 0.0})
	var envelope := ADSR.new()
	envelope.attack = 0.001
	envelope.decay = 0.01
	envelope.sustain_level = 1.0
	envelope.release = 0.05
	var amplitude: ModulatedParameter = sound.amplitude_modulation
	amplitude.source = envelope
	amplitude.mod_amount = 1.0
	amplitude.mod_type = 2 # Absolute
	var mixer := make_mixer(sound, 1)
	mixer.schedule_note(0, 45, 1.0, 0, 4410)
	mixer.schedule_note(0, 45, 1.0, int(SR), int(SR) + 4410)
	var out := mixer.render(int(1.2 * SR))
	var again := 0.0
	for i in range(int(SR), int(SR) + 4000):
		again = maxf(again, absf(out[i].x))
	check("a closed gate frees the voice", mixer.get_stolen_note_count() == 0 and again > 0.1,
			"%d stolen, the next hit %.3f" % [mixer.get_stolen_note_count(), again])

# A source for `parameter` of a model that does nothing but what the envelope does.
func enveloped(model: int, values: Dictionary, parameter: String, type: int, attack := 0.0) -> SynthDrumConfiguration:
	var sound := make(model, values)
	var envelope := ADSR.new()
	envelope.attack = attack
	envelope.decay = 0.01
	envelope.sustain_level = 1.0
	envelope.release = 0.05
	var modulated: ModulatedParameter = sound.get(parameter + "_modulation")
	modulated.source = envelope
	modulated.mod_amount = 1.0
	modulated.mod_type = type
	return sound

func test_envelopes() -> void:
	var values := {"decay": 1.0, "snap": 0.0, "sweep": 0.0, "drive": 0.0}
	for model: int in [0, 5, 6]:
		var none := render(make(model, values), NOTES[model], 0.05)
		var constant := values.duplicate()
		constant["snap"] = 1.0
		var full := rms(minus(render(make(model, constant), NOTES[model], 0.05), none), 0.0, 0.01)
		var shaped := rms(minus(render(enveloped(model, values, "snap", 2), NOTES[model], 0.05), none), 0.0, 0.01)
		check(MODELS[model] + " click under an envelope", shaped > full * 0.95 and shaped < full * 1.05,
				"%.4f, %.4f without" % [shaped, full])
	# A change of the settings under an envelope still makes no step.
	for parameter: String in ["drive", "tone"]:
		var sound := enveloped(0, {"decay": 3.0, "tone": 0.0, "snap": 0.0, "drive": 0.0}, parameter, 0)
		var modulated: ModulatedParameter = sound.get(parameter + "_modulation")
		modulated.mod_amount = 0.0
		var changed := 0.0
		var usual := 0.0
		for at: int in [4405, 4605, 4805]:
			var mixer := make_mixer(sound)
			mixer.schedule_note(0, 36, 1.0, 0, int(SR))
			mixer.schedule_parameter(0, parameter, 1.0, at)
			var mono := PackedFloat32Array()
			for v in mixer.render(at + 2000):
				mono.append(v.x)
			changed = maxf(changed, largest_step(mono, at, at + 300))
			usual = maxf(usual, largest_step(mono, at + 600, at + 2000))
		check(parameter + " changed under an envelope", changed < usual * 1.6 + 0.01, "step %.4f, usual %.4f" % [changed, usual])

# A knob turned during a hit arrives: later the hit is as one that had the value from the start.
func test_arrival() -> void:
	for parameter: String in ["tone", "snap", "drive"]:
		var worst := 0.0
		var where := ""
		for model in MODELS.size():
			var renders: Array[PackedVector2Array] = []
			for start: float in [0.0, 1.0]:
				var mixer := make_mixer(make(model, {"decay": 3.0, "tone": 0.3, "snap": 0.3, "drive": 0.0, parameter: start}))
				mixer.schedule_note(0, NOTES[model], 1.0, 0, 100)
				if start == 0.0:
					mixer.schedule_parameter(0, parameter, 1.0, 4410)
				renders.append(mixer.render(13230))
			for i in range(8820, 13230):
				var difference := absf(renders[0][i].x - renders[1][i].x)
				if difference > worst:
					worst = difference
					where = MODELS[model]
		check(parameter + " turned during a hit arrives", worst < 0.001, "off by %.5f %s" % [worst, where])

# Only an envelope that alone sets the amplitude ends a hit: added to a base value
# of 0, the hit is silent after the release and comes back when the base is raised.
func test_not_a_gate() -> void:
	var sound := enveloped(5, {"decay": 6.0, "snap": 0.0, "sweep": 0.0}, "amplitude", 0, 0.001)
	sound.amplitude = 0.0
	var mixer := make_mixer(sound)
	mixer.schedule_note(0, 45, 1.0, 0, 4410)
	mixer.schedule_parameter(0, "amplitude", 1.0, 22050)
	var out := mixer.render(26460)
	var silent := 0.0
	var back := 0.0
	for i in range(17640, 22050):
		silent = maxf(silent, absf(out[i].x))
	for i in range(22050, 26460):
		back = maxf(back, absf(out[i].x))
	check("an added envelope is no gate", silent < 0.001 and back > 0.1, "%.4f, then %.3f" % [silent, back])

const DRUMS := "res://addons/godot_synth/presets/drums/"

func chained(sound: SynthConfiguration, effect: SynthAudioEffect) -> SynthConfiguration:
	var chain := EffectChain.new()
	chain.add_effect(effect)
	sound.effect_chain = chain
	return sound

# In mono and legato, a hit that ends by itself ends the notes held under it too:
# nothing is struck again, also not while a voice effect rings on.
func test_mono_hits() -> void:
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		for effect: String in ["", "HighPassFilter", "LowPassFilter"]:
			for entry: Array in [["open_hat", 60, 8], ["tom", 45, 2]]:
				var sound: SynthConfiguration = load(DRUMS + entry[0] + ".tres").duplicate(true)
				sound.voice_mode = mode
				if effect != "":
					chained(sound, ClassDB.instantiate(effect))
				var mixer := make_mixer(sound)
				for i: int in entry[2]:
					mixer.schedule_note(0, entry[1], 0.9, i * 5512, -1)
				var out := mixer.render(int(7.0 * SR))
				# The last hit is over 1.5 times its decay after it started.
				var over := int((entry[2] - 1) * 5512 + (1.5 * sound.decay + 0.3) * SR)
				var after := 0.0
				for i in range(over, out.size()):
					after = maxf(after, absf(out[i].x))
				check("%s %s %s: no hit nobody played" % ["mono" if mode == SynthConfiguration.VOICE_MONO else "legato",
						entry[0], effect], after < 0.001, "%.5f after %.2f s" % [after, over / SR])

# Renders two hits of `sound`, a second apart, with a seed control each (-1: none).
func two_hits(sound: SynthConfiguration, note: int, first: int, second: int, polyphony := 1) -> Array[PackedVector2Array]:
	var mixer := make_mixer(sound, polyphony)
	for i in 2:
		var hit_seed: int = [first, second][i]
		mixer.schedule_note(0, note, 1.0, i * int(SR), i * int(SR) + 100, {"seed": hit_seed} if hit_seed >= 0 else {})
	var out := mixer.render(int(2.0 * SR))
	return [out.slice(0, int(SR)), out.slice(int(SR))]

func apart(a: PackedVector2Array, b: PackedVector2Array) -> float:
	var largest := 0.0
	for i in mini(a.size(), b.size()):
		largest = maxf(largest, absf(a[i].x - b[i].x))
	return largest

func layered(layers: int) -> SynthLayeredConfiguration:
	var list: Array[SynthLayer] = []
	for i in layers:
		var layer := SynthLayer.new()
		layer.configuration = make(1, {"snap": 1.0, "decay": 0.3})
		list.append(layer)
	var sound := SynthLayeredConfiguration.new()
	sound.layers = list
	return sound

func test_seed() -> void:
	for model: int in [0, 1, 4]:
		for polyphony: int in [1, 4]:
			var same := two_hits(make(model), NOTES[model], 7, 7, polyphony)
			check("%s: a seed repeats the hit, %d voices" % [MODELS[model], polyphony],
					peak(render(make(model), NOTES[model], 0.1)) > 0.1 and same[0] == same[1], "%.5f apart" % apart(same[0], same[1]))
		var other := two_hits(make(model), NOTES[model], 7, 8)
		check(MODELS[model] + ": another seed, another hit", apart(other[0], other[1]) > 0.01, "%.4f apart" % apart(other[0], other[1]))
	# A control stays on its voice until it is set again, as on virtual analog.
	var off := two_hits(make(4), 60, 7, 0)
	check("a seed of 0 turns it off", apart(off[0], off[1]) > 0.05, "%.3f apart" % apart(off[0], off[1]))

	var mono := make(4)
	mono.voice_mode = SynthConfiguration.VOICE_MONO
	var held := two_hits(mono, 60, 7, 7)
	check("a seed in mono", held[0] == held[1] and held[0] == two_hits(make(4), 60, 7, 7)[0], "%.5f apart" % apart(held[0], held[1]))

	var source := SynthRandomModSource.new()
	source.min_value = -12.0
	source.max_value = 12.0
	var wandering := make(5)
	var bend: ModulatedParameter = wandering.pitch_modulation
	bend.source = source
	bend.mod_amount = 1.0
	var drawn := two_hits(wandering, 45, 7, 7)
	check("a seed repeats a random source", drawn[0] == drawn[1], "%.5f apart" % apart(drawn[0], drawn[1]))

	for hit_seed: int in [7, -1]:
		var alone := two_hits(layered(1), 48, hit_seed, hit_seed)
		var both := two_hits(layered(2), 48, hit_seed, hit_seed)
		var doubled := 0.0
		for i in 4410:
			doubled = maxf(doubled, absf(both[0][i].x - 2.0 * alone[0][i].x))
		check("two layers draw their own noise, %s" % ("seed 7" if hit_seed > 0 else "no seed"), doubled > 0.05, "%.3f from one layer doubled" % doubled)
		if hit_seed > 0:
			check("a seed repeats a layered hit", both[0] == both[1], "%.5f apart" % apart(both[0], both[1]))

	for name: String in ["clap", "snare_tight", "kick_punch"]:
		var recipe := SynthSfxRecipe.new()
		recipe.configuration = load(DRUMS + name + ".tres")
		recipe.note = 48
		check(name + " recipe: the same seed, the same samples", recipe.render(7) == recipe.render(7), "two renders")
		check(name + " recipe: another seed differs", recipe.render(1) != recipe.render(2), "seeds 1 and 2")

	var bake := SynthBake.new()
	bake.source = load(DRUMS + "clap.tres")
	bake.notes = PackedInt32Array([60])
	bake.takes = 3
	var folder := "res://drum_takes_test_%d" % OS.get_process_id()
	DirAccess.make_dir_recursive_absolute(folder)
	bake.set("output_path", folder.path_join("clap.wav"))
	var error := bake.bake()
	var takes: Array[PackedByteArray] = []
	for file: String in bake.get_baked_files():
		if file.ends_with(".wav"):
			takes.append(AudioStreamWAV.load_from_file(file).data)
	check("three takes are three claps", error == OK and takes.size() == 3 and takes[0] != takes[1]
			and takes[0] != takes[2] and takes[1] != takes[2], "error %d, %d files" % [error, takes.size()])
	for file in DirAccess.get_files_at(folder):
		DirAccess.remove_absolute(folder.path_join(file))
	DirAccess.remove_absolute(folder)

# What a voice's effects kept of earlier hits does not reach a seeded one.
func test_seed_effects() -> void:
	for effect: String in ["Chorus", "Phaser", "BitcrushDistortion", "DelayEffect"]:
		var sound := chained(make(4), ClassDB.instantiate(effect))
		var mixer := make_mixer(sound, 1)
		for i in 3:
			mixer.schedule_note(0, 60, 1.0, i * 30000, i * 30000 + 100, {"seed": [7, 8, 7][i]})
		var out := mixer.render(90000)
		var first := out.slice(0, 30000)
		var again := out.slice(60000)
		check("a seeded hit on a used voice, %s" % effect, first == again, "%.5f apart" % apart(first, again))

# When the oscillator has gone through its first cycle.
func first_cycle(s: PackedFloat32Array) -> float:
	for i in range(1, s.size()):
		if s[i - 1] < 0.0 and s[i] >= 0.0:
			return i / SR
	return 0.0

func test_voicing() -> void:
	# 6 times the pitch above it, gone 60 dB in 0.1 s: the first cycle takes 3.1 ms.
	var kick := render(make(0, {"tone": 0.0, "snap": 0.0, "sweep": 1.0, "drive": 0.0}), 36, 0.05)
	var cycle := first_cycle(kick)
	check("the depth of the kick's sweep", absf(cycle / 0.0031 - 1.0) < 0.15, "first cycle %.2f ms" % (cycle * 1000.0))

	var snare := render(make(1, {"decay": 2.0, "snap": 0.0, "sweep": 0.0}), 48, 0.6)
	var tuned := 0.0
	var loudest := 0.0
	for f in range(160, 211):
		var level := partial(snare, f, SR, 200, 22000)
		if level > loudest:
			loudest = level
			tuned = f
	check("the snare's natural pitch", absf(tuned - 180.0) <= 2.0, "%d Hz" % int(tuned))

	for model: int in [1, 4, 8]:
		var hard := brightness(render(make(model), NOTES[model], 0.3))
		var soft := brightness(render(make(model), NOTES[model], 0.3, 0.2))
		check(MODELS[model] + ": a soft hit is darker", soft < hard * 0.97, "brightness %.4f, %.4f soft" % [hard, soft])

	# A released hit 60 dB down gives its voice away without counting as stolen.
	for entry: Array in [["quiet", 4.5, 0], ["loud", 1.0, 1]]:
		var mixer := make_mixer(make(5, {"decay": 4.0}), 1)
		mixer.schedule_note(0, 45, 1.0, 0, 100)
		mixer.schedule_note(0, 45, 1.0, int(entry[1] * SR), int(entry[1] * SR) + 100)
		mixer.render(int(5.0 * SR))
		check("a %s released hit: stolen notes" % entry[0], mixer.get_stolen_note_count() == entry[2],
				"%d" % mixer.get_stolen_note_count())

# A hit that ends inside a block leaves its note released, not finished, while a
# voice effect can still ring.
func test_tail() -> void:
	for echoing: bool in [true, false]:
		var sound := make(5, {"decay": 0.05})
		if echoing:
			var echo := DelayEffect.new()
			echo.delay_time = 0.4
			chained(sound, echo)
		var engine: AudioStreamGeneratorEngine = sound.create_engine()
		var context := SynthNoteContext.new()
		context.note_on(45, 1.0)
		engine.process_block(int(0.25 * SR), context, true)
		if echoing:
			check("the note waits for the effect's tail", context.is_note_released() and not context.is_note_finished(),
					context.get_note_state_name())
			var out := render(sound, 45, 1.0)
			check("the echo sounds after the hit", peak(out, int(0.4 * SR), int(0.5 * SR)) > 0.05,
					"%.3f" % peak(out, int(0.4 * SR), int(0.5 * SR)))
		else:
			check("without effects the note is finished", context.is_note_finished(), context.get_note_state_name())

func _initialize() -> void:
	test_envelopes()
	test_arrival()
	test_not_a_gate()
	test_knobs()
	test_start()
	test_changes()
	test_player_side()
	test_gate()
	test_pitch()
	test_decay()
	test_levels()
	test_aliasing()
	test_determinism()
	test_sample_rates()
	test_extremes()
	test_control()
	test_voices()
	test_resource()
	test_layers_and_bake()
	test_mono_hits()
	test_seed()
	test_seed_effects()
	test_voicing()
	test_tail()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
