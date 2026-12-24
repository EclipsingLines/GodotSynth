extends SceneTree
# Drum engine: pitch and sweep, decay, levels, aliasing, determinism, sample rates,
# one-shot ending, stealing, extreme values, control by name, saving, layers and baking.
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

func _initialize() -> void:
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
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
