extends SceneTree
# Formant engine: pitch, formants, the knobs, singers, level, aliasing, sample rates,
# determinism, clicks, mono and legato, stealing, envelopes, bad values, presets, cue
# control, saving, layers and baking.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_formant_engine.gd
# Exits with code 0 when every check passes, 1 otherwise.

const SR := 44100.0
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const PRESET_DIR := "res://addons/godot_synth/presets/voice/"
const PRESETS: Array[String] = ["SynthChoirAahPreset", "SynthChoirOohPreset", "SynthMonsterRoarPreset",
		"SynthCreatureGrowlPreset", "SynthGhostOohPreset", "SynthRobotVoicePreset", "SynthCritterChirpPreset"]
const VOWELS: Array[String] = ["a", "e", "i", "o", "u"]
# The first three formants of each vowel, as the engine's table has them.
const FORMANTS := [[650.0, 1080.0, 2650.0], [400.0, 1700.0, 2600.0], [290.0, 1870.0, 2800.0],
		[400.0, 800.0, 2600.0], [350.0, 600.0, 2700.0]]
# Every knob at rest, so that a test hears one thing.
const PLAIN := {"breath": 0.0, "vibrato": 0.0}

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make(values := {}) -> SynthFormantConfiguration:
	var sound := SynthFormantConfiguration.new()
	for key: String in PLAIN:
		sound.set(key, PLAIN[key])
	for key: String in values:
		sound.set(key, values[key])
	return sound

func render(sound: SynthConfiguration, note: float, seconds: float, velocity := 1.0, release_at := -1.0, rate := SR, block := 512) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, note, velocity, seconds, release_at, rate, block)

func hertz(note: float) -> float:
	return 440.0 * pow(2.0, (note - 69.0) / 12.0)

func db(value: float) -> float:
	return linear_to_db(maxf(value, 1.0e-12))

func rms(s: PackedFloat32Array, from := 0.2, to := -1.0, rate := SR) -> float:
	var first := int(from * rate)
	var last := s.size() if to < 0.0 else mini(int(to * rate), s.size())
	var sum := 0.0
	for i in range(first, last):
		sum += s[i] * s[i]
	return sqrt(sum / maxi(last - first, 1))

func peak(s: PackedFloat32Array) -> float:
	var largest := 0.0
	for v in s:
		largest = maxf(largest, absf(v))
	return largest

func largest_step(s: PackedFloat32Array, from := 1, to := -1) -> float:
	var largest := 0.0
	for i in range(maxi(from, 1), s.size() if to < 0 else mini(to, s.size())):
		largest = maxf(largest, absf(s[i] - s[i - 1]))
	return largest

func all_finite(s: PackedFloat32Array) -> bool:
	for v in s:
		if not is_finite(v):
			return false
	return true

func last_heard(s: PackedFloat32Array) -> float:
	for i in range(s.size() - 1, -1, -1):
		if absf(s[i]) > 1.0e-4:
			return i / SR
	return 0.0

func left(frames: PackedVector2Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i in frames.size():
		out[i] = frames[i].x
	return out

# Hann-windowed DFT at one frequency: (amplitude, phase at `from`).
func dft(s: PackedFloat32Array, frequency: float, from: int, count: int, rate := SR) -> Vector2:
	count = mini(count, s.size() - from)
	var step := TAU * frequency / rate
	var window := TAU / count
	var re := 0.0
	var im := 0.0
	for i in count:
		var v := s[from + i] * (0.5 - 0.5 * cos(window * i))
		re += v * cos(step * (from + i))
		im -= v * sin(step * (from + i))
	return Vector2(4.0 * sqrt(re * re + im * im) / count, atan2(im, re))

func partial(s: PackedFloat32Array, frequency: float, rate := SR, from := 8820, count := 22050) -> float:
	return dft(s, frequency, from, count, rate).x

# The frequency near `about` from how the phase moves between two windows.
func measured(s: PackedFloat32Array, about: float, at: float, gap := 0.05, length := 0.1) -> float:
	var a := dft(s, about, int(at * SR), int(length * SR))
	var b := dft(s, about, int((at + gap) * SR), int(length * SR))
	return about + wrapf(b.y - a.y, -PI, PI) / (TAU * int(gap * SR) / SR)

func test_pitch() -> void:
	var worst := 0.0
	var where := 0
	for note: int in [24, 31, 36, 45, 52, 60, 69, 76, 84, 91, 96]:
		var out := render(make(), note, 0.8)
		var cents := absf(1200.0 * log(measured(out, hertz(note), 0.3) / hertz(note)) / log(2.0))
		if cents > worst:
			worst = cents
			where = note
	check("pitch from MIDI 24 to 96", worst < 3.0, "%.3f cents off at note %d" % [worst, where])
	var shifted := render(make({"pitch": 7.0}), 60, 0.8)
	var f := measured(shifted, hertz(67), 0.3)
	check("pitch parameter", absf(f / hertz(67) - 1.0) < 0.002, "%.2f Hz" % f)
	var throat: Array[float] = []
	for size: float in [0.5, 1.0, 2.0]:
		throat.append(measured(render(make({"size": size}), 57, 0.8), hertz(57), 0.3))
	check("size leaves the pitch", absf(throat.max() - throat.min()) < 0.3, str(throat))

# The peak of a 55 Hz note's harmonics closest to `about`: one that is higher
# than both its neighbours.
func formant_at(s: PackedFloat32Array, about: float) -> float:
	var f0 := hertz(33)
	var found := 0.0
	for k in range(maxi(int(about * 0.8 / f0), 2), int(about * 1.25 / f0) + 2):
		var level := partial(s, k * f0, SR, 8820, 44100)
		if level > partial(s, (k - 1) * f0, SR, 8820, 44100) and level >= partial(s, (k + 1) * f0, SR, 8820, 44100):
			if absf(k * f0 - about) < absf(found - about):
				found = k * f0
	return found

func test_formants() -> void:
	for vowel in 5:
		for size: float in [0.6, 1.0, 1.8]:
			var out := render(make({"vowel": vowel, "size": size}), 33, 1.3)
			var off: Array[String] = []
			# F3 of "o" and "u" is one hump with the F4 next to it: not looked for.
			for i in 3 if vowel < 3 else 2:
				var wanted: float = FORMANTS[vowel][i] / size
				var found := formant_at(out, wanted)
				if absf(found - wanted) > 56.0 + 0.02 * wanted:
					off.append("F%d %.0f for %.0f" % [i + 1, found, wanted])
			check("formants of '%s', size %.1f" % [VOWELS[vowel], size], off.is_empty(), str(off))
	# Half way between two vowels, half way in log frequency.
	var between := render(make({"vowel": 0.5}), 33, 1.3)
	var wanted := sqrt(650.0 * 400.0)
	check("between two vowels", absf(formant_at(between, wanted) - wanted) < 66.0, "%.0f Hz for %.0f" % [formant_at(between, wanted), wanted])

# Level of the harmonics between two frequencies.
func band(s: PackedFloat32Array, f0: float, from: float, to: float, offset := 0.0) -> float:
	var sum := 0.0
	for k in range(1, 200):
		var f := (k + offset) * f0
		if f >= from and f < to:
			sum += pow(partial(s, f), 2.0)
	return sqrt(sum)

func test_knobs() -> void:
	var f0 := hertz(45)
	var tilt: Array[float] = []
	for tension: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
		var out := render(make({"tension": tension}), 45, 0.8)
		tilt.append(db(band(out, f0, 2000.0, 4000.0) / band(out, f0, 50.0, 800.0)))
	var rising := true
	for i in range(1, tilt.size()):
		rising = rising and tilt[i] > tilt[i - 1] + 1.0
	check("tension brightens step by step", rising, str(tilt))

	var air: Array[float] = []
	for breath: float in [0.0, 0.3, 0.7, 1.0]:
		var out := render(make({"breath": breath}), 45, 0.8)
		air.append(db(band(out, f0, 400.0, 1400.0, 0.5) / maxf(band(out, f0, 400.0, 1400.0), 1.0e-9)))
	check("breath adds noise between the harmonics", air[0] < -50.0 and air[1] > air[0] + 15.0 and air[2] > air[1] + 6.0 and air[3] > -6.0, str(air))
	var whisper := render(make({"breath": 1.0}), 45, 2.0)
	var loudness := db(rms(whisper) / rms(render(make(), 45, 2.0)))
	check("a whisper is softer but heard", loudness < -2.0 and loudness > -10.0, "%.1f dB" % loudness)

	# A period of 200 samples exactly.
	var note := 69.0 + 12.0 * log(220.5 / 440.0) / log(2.0)
	var differs: Array[float] = []
	for growl: float in [0.0, 0.3, 1.0]:
		var out := render(make({"growl": growl}), note, 1.0)
		var sum := 0.0
		var total := 0.0
		for i in range(22050, 33075):
			sum += pow(out[i + 200] - out[i], 2.0)
			total += out[i] * out[i]
		differs.append(sqrt(sum / total))
	check("growl 0 is periodic, more growl is less so", differs[0] < 0.01 and differs[1] > 0.05 and differs[2] > differs[1] * 1.5, str(differs))
	var growled := render(make({"growl": 1.0}), note, 1.0)
	var subharmonic := db(partial(growled, 110.25 * 5.0) / partial(growled, 220.5 * 3.0))
	check("growl has an octave below", subharmonic > -25.0, "%.1f dB" % subharmonic)

func test_vibrato() -> void:
	var out := render(make({"vibrato": 0.5}), 69, 2.6)
	var cents: Array[float] = []
	for k in 250:
		cents.append(1200.0 * log(measured(out, 440.0, 0.02 + k * 0.01, 0.01, 0.03) / 440.0) / log(2.0))
	var early := 0.0
	var late := 0.0
	var crossings := 0
	for k in cents.size():
		if k < 25:
			early = maxf(early, absf(cents[k]))
		elif k >= 70:
			late = maxf(late, absf(cents[k]))
			if k > 70 and cents[k - 1] < 0.0 and cents[k] >= 0.0:
				crossings += 1
	check("vibrato waits", early < 5.0, "%.1f cents in the first 0.25 s" % early)
	check("vibrato depth", late > 40.0 and late < 56.0, "%.1f cents for 50" % late)
	var rate := crossings / 1.8
	check("vibrato rate", rate > 4.5 and rate < 6.5, "%.2f Hz" % rate)

func test_singers() -> void:
	for note: int in [48, 60]:
		var levels: Array[float] = []
		for count in range(1, 7):
			levels.append(db(rms(render(make({"singers": count}), note, 6.0), 0.2)))
		check("singers are as loud as one, note %d" % note, levels.max() - levels.min() < 1.2, str(levels))
	var one := render(make(), 57, 1.0)
	var choir := render(make({"singers": 4}), 57, 1.0)
	check("singers differ from one voice", one != choir and peak(choir) < 1.0, "peak %.3f" % peak(choir))
	check("singers are kept in range", make({"singers": 40}).singers == 6 and make({"singers": -1}).singers == 1, "1 to 6")

func test_levels() -> void:
	var lowest := 100.0
	var highest := -100.0
	var largest := 0.0
	for note: int in [36, 41, 47, 54, 60, 65, 72, 77, 84]:
		for vowel: float in [0.0, 1.0, 1.5, 2.0, 3.0, 4.0]:
			var sound := make({"vowel": vowel, "breath": 0.1})
			var out := render(sound, note, 0.7)
			var level := db(rms(out))
			lowest = minf(lowest, level)
			highest = maxf(highest, level)
			largest = maxf(largest, peak(out))
	check("level is even over vowels and notes", highest - lowest < 4.0, "%.2f to %.2f dB" % [lowest, highest])
	check("below full scale", largest < 0.95, "peak %.3f" % largest)
	# A bright voice on a small throat, where the upper formants count most: every
	# harmonic under them is added up, and for the lowest notes, which have more
	# than are added one by one, an estimate stands in for the rest.
	var off := 0.0
	var loud := -100.0
	for size: float in [0.4, 0.6]:
		for vowel in 5:
			var sound := make({"size": size, "vowel": vowel, "tension": 1.0})
			for note: int in [45, 57]:
				off = maxf(off, absf(db(rms(render(sound, note, 0.6))) + 15.92))
			for note: int in [24, 28]:
				loud = maxf(loud, db(rms(render(sound, note, 0.6))))
	check("bright small throats are at the level", off < 0.25, "%.2f dB off" % off)
	check("and their lowest notes are not louder", loud < -15.6, "%.2f dBFS" % loud)
	var growls: Array[float] = []
	for note: int in [38, 50, 62]:
		growls.append(db(rms(render(make({"growl": 0.9, "vowel": 3.4}), note, 1.5))))
	check("a growl is about as loud", growls.max() < -12.0 and growls.min() > -20.0, str(growls))
	var soft := db(rms(render(make(), 57, 0.7, 0.5)) / rms(render(make(), 57, 0.7)))
	check("velocity", absf(soft + 6.02) < 0.5, "%.2f dB at half" % soft)

# The same over every note and throat: a high note on a small or a large one is
# where a correction that misses a formant shows.
func test_level_range() -> void:
	for rate: float in [44100.0, 48000.0]:
		var lowest := Vector2(100.0, 0.0)
		var highest := Vector2(-100.0, 0.0)
		var where := ["", ""]
		var largest := 0.0
		for size: float in [0.4, 0.5, 0.6, 0.8, 1.0, 1.5, 2.0, 2.5]:
			for vowel in 5:
				var sound := make({"size": size, "vowel": vowel})
				for note in range(36, 109):
					var out := render(sound, note, 0.25, 1.0, -1.0, rate)
					var level := db(rms(out, 0.1, -1.0, rate))
					var at := "size %.1f %s note %d" % [size, VOWELS[vowel], note]
					if level < lowest.x:
						lowest.x = level
						where[0] = at
					if level > highest.x:
						highest.x = level
						where[1] = at
					# The lowest notes are spiky and reach the bend at 0.9.
					if note >= 60 and peak(out) > largest:
						largest = peak(out)
						where.append(at)
		check("level over all notes, sizes and vowels, %d Hz" % int(rate), highest.x - lowest.x < 4.0,
				"%.2f dB (%s) to %.2f dB (%s)" % [lowest.x, where[0], highest.x, where[1]])
		check("no note from middle C up near full scale, %d Hz" % int(rate), largest < 0.9, "peak %.3f at %s" % [largest, where.back()])

# The loudest 5 ms (RMS) and the peak between two times.
func loudest(s: PackedFloat32Array, from: float, to: float) -> Vector2:
	var window := int(0.005 * SR)
	var best := 0.0
	var top := 0.0
	var sum := 0.0
	var first := int(from * SR)
	for i in range(first, mini(int(to * SR), s.size())):
		sum += s[i] * s[i]
		top = maxf(top, absf(s[i]))
		if i - first >= window:
			sum -= s[i - window] * s[i - window]
		if i - first >= window - 1:
			best = maxf(best, sum / window)
	return Vector2(sqrt(maxf(best, 0.0)), top)

# How far the change at 0.3 s goes over the louder of the steady sound before and
# after it: (dB of 5 ms RMS, peak). The old note ringing on under the new one
# makes 3 dB; a little more is allowed.
func burst(s: PackedFloat32Array) -> Vector2:
	var before := loudest(s, 0.15, 0.3)
	var after := loudest(s, 0.5, 0.65)
	var during := loudest(s, 0.29, 0.45)
	return Vector2(db(during.x / maxf(before.x, after.x)), during.y)

func moved(sound: SynthConfiguration, note: int, second: int, parameter := "", value := 0.0) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(sound, 4)
	mixer.schedule_note(0, note, 1.0, 0, -1)
	if parameter.is_empty():
		mixer.schedule_note(0, second, 1.0, int(0.3 * SR), -1)
	else:
		mixer.schedule_parameter(0, parameter, value, int(0.3 * SR))
	return left(mixer.render(int(0.66 * SR)))

func test_moves() -> void:
	for glide: float in [0.0, 0.03, 0.2]:
		var worst := Vector2(-100.0, 0.0)
		var where := ""
		for size: float in [0.5, 1.0, 2.0]:
			for vowel: int in [0, 2, 4]:
				var sound := make({"size": size, "vowel": vowel})
				sound.voice_mode = SynthConfiguration.VOICE_LEGATO
				sound.glide_time = glide
				for note in range(60, 101, 3):
					for step: int in [1, 2, 5, -4]:
						var found := burst(moved(sound, note, note + step))
						if found.x > worst.x:
							worst.x = found.x
							where = "size %.1f %s %d to %d" % [size, VOWELS[vowel], note, note + step]
						worst.y = maxf(worst.y, found.y)
		check("legato, glide %.2f s: no burst" % glide, worst.x < 4.0 and worst.y < 0.9,
				"%+.2f dB (%s), peak %.3f" % [worst.x, where, worst.y])
	for entry: Array in [["pitch", 2.0], ["pitch", -5.0], ["pitch", 12.0], ["size", 0.45], ["size", 0.6], ["size", 2.5], ["vowel", 4.0], ["vowel", 0.0]]:
		var worst := Vector2(-100.0, 0.0)
		var where := ""
		for size: float in [0.6, 1.0, 2.5]:
			for vowel: int in [0, 4]:
				for note in range(60, 101, 3):
					var found := burst(moved(make({"size": size, "vowel": vowel}), note, 0, entry[0], entry[1]))
					if found.x > worst.x:
						worst.x = found.x
						where = "size %.1f %s note %d" % [size, VOWELS[vowel], note]
					worst.y = maxf(worst.y, found.y)
		check("jump of %s to %s: no burst" % entry, worst.x < 4.0 and worst.y < 0.9,
				"%+.2f dB (%s), peak %.3f" % [worst.x, where, worst.y])

# A pitch that changes at once takes the first formant with it above middle C or
# so: the output must not step where its filter moves.
func test_pitch_steps() -> void:
	# The old note rings on under the new one for a moment, which makes the steps
	# of the two add up: some way over either is no step of its own.
	for legato: bool in [true, false]:
		var worst := 0.0
		var where := ""
		for vowel: int in [0, 2, 4]:
			var sound := make({"vowel": vowel})
			if legato:
				sound.voice_mode = SynthConfiguration.VOICE_LEGATO
			for pair: Array in [[84, 72], [72, 60], [60, 72], [72, 84], [87, 75], [57, 69], [69, 67], [76, 81], [81, 76]]:
				var out := moved(sound, pair[0], pair[1]) if legato else moved(sound, pair[0], 0, "pitch", pair[1] - pair[0])
				var held := maxf(largest_step(out, int(0.15 * SR), int(0.29 * SR)), largest_step(out, int(0.5 * SR), int(0.65 * SR)))
				var ratio := largest_step(out, int(0.299 * SR), int(0.33 * SR)) / held
				if ratio > worst:
					worst = ratio
					where = "%s %d to %d" % [VOWELS[vowel], pair[0], pair[1]]
		check("%s: no step in the output" % ("legato" if legato else "pitch jumps"), worst < 1.6, "%.2f times the held notes' (%s)" % [worst, where])

# A strong vibrato takes a high note on and off a formant.
func test_high_vibrato() -> void:
	var widest := 0.0
	var largest := 0.0
	var where := ""
	for depth: float in [0.15, 1.0]:
		for note: int in [76, 81, 88, 93, 100]:
			for vowel: int in [0, 2, 4]:
				var out := render(make({"vibrato": depth, "vowel": vowel}), note, 1.6)
				var lowest := 1.0e9
				var highest := 0.0
				var window := int(0.02 * SR)
				for start in range(int(0.7 * SR), out.size() - window, window):
					var level := rms(out, start / SR, (start + window) / SR)
					lowest = minf(lowest, level)
					highest = maxf(highest, level)
				largest = maxf(largest, peak(out))
				if db(highest / lowest) > widest:
					widest = db(highest / lowest)
					where = "%s note %d, depth %.2f" % [VOWELS[vowel], note, depth]
	check("vibrato does not swing the level of high notes", widest < 4.0 and largest < 0.9,
			"%.1f dB (%s), peak %.3f" % [widest, where, largest])

# What a note does in its first moments, and what a copy of the engine keeps.
func test_details() -> void:
	var sharp := make()
	(sharp.amplitude_modulation.source as ADSR).attack = 0.0
	var start := render(sharp, 60, 0.2)
	check("a note without an attack still rises", loudest(start, 0.0, 0.0006).y < 0.15 * peak(start),
			"%.4f in the first 0.6 ms, peak %.4f" % [loudest(start, 0.0, 0.0006).y, peak(start)])
	var engine: Object = make({"singers": 4}).create_engine()
	check("a copy of the engine keeps its singers", engine.clone().get_singers() == 4, str(engine.clone().get_singers()))
	var mono := make()
	mono.voice_mode = SynthConfiguration.VOICE_MONO
	var path := "res://formant_cue_test_%d.tres" % OS.get_process_id()
	ResourceSaver.save(mono, path)
	var catalog := CatalogScript.from_dict({"version": 1, "instruments": {"solo": {"config": path}}})
	check("a mono formant sound has a glide control", catalog.control_names("solo").has("glide"), str(catalog.control_names("solo")))
	DirAccess.remove_absolute(path)

func test_aliasing() -> void:
	for note: int in [84, 96, 108]:
		for tension: float in [0.5, 1.0]:
			var out := render(make({"tension": tension}), note, 1.3)
			var f0 := hertz(note)
			var strongest := 0.0
			for k in range(1, int(20000.0 / f0) + 1):
				strongest = maxf(strongest, partial(out, k * f0, SR, 8820, 44100))
			var worst := 0.0
			var at := 61.0
			while at < 21000.0:
				if absf(at - roundf(at / f0) * f0) > 30.0 or at < f0 * 0.5:
					worst = maxf(worst, partial(out, at, SR, 8820, 44100))
				at += 89.0
			var level := db(worst / strongest)
			check("aliasing, note %d, tension %.1f" % [note, tension], level < -80.0, "%.1f dB under the strongest harmonic" % -level)

func test_sample_rates() -> void:
	for breath: float in [0.0, 1.0]:
		var sound := make({"breath": breath})
		var base := render(sound, 45, 1.5)
		for rate: float in [22050.0, 48000.0, 96000.0]:
			var out := render(sound, 45, 1.5, 1.0, -1.0, rate)
			var level := db(rms(out, 0.2, -1.0, rate) / rms(base))
			var shape := 0.0
			for f: float in [650.0, 1080.0, 2650.0]:
				var from := int(0.2 * rate)
				var here := 0.0
				var there := 0.0
				# Noise has no lines to pick: many frequencies around the formant.
				var spread := 2 if breath == 0.0 else 40
				for k in range(-spread, spread + 1):
					var line := (roundf(f / 110.0) + k) * 110.0 if breath == 0.0 else f + k * 4.0
					here += pow(partial(out, line, rate, from, int(rate)), 2.0)
					there += pow(partial(base, line, SR, 8820, 44100), 2.0)
				shape = maxf(shape, absf(10.0 * log(here / there) / log(10.0)))
			check("%d Hz, breath %.0f" % [int(rate), breath], absf(level) < 1.0 and shape < (1.5 if breath == 0.0 else 3.0),
					"level %+.2f dB, formants within %.2f dB" % [level, shape])
	var small := render(make({"size": 0.4}), 57, 0.5, 1.0, -1.0, 8000.0)
	check("formants above the band are left out", all_finite(small) and peak(small) < 1.0, "8 kHz, peak %.3f" % peak(small))

func test_determinism() -> void:
	var sound := make({"breath": 0.4, "vibrato": 0.3, "growl": 0.5, "singers": 3})
	var out := render(sound, 50, 1.0)
	check("renders repeat", out == render(sound, 50, 1.0), "two renders")
	check("block size", out == render(sound, 50, 1.0, 1.0, -1.0, SR, 37), "512 and 37")
	var seeded := func(seed_value: int, polyphony: int) -> PackedFloat32Array:
		var mixer := SynthOfflineMixer.new()
		mixer.init(int(SR))
		mixer.add_track(sound, polyphony)
		if polyphony > 1:
			mixer.schedule_note(0, 72, 0.0, 0, 100)
		mixer.schedule_note(0, 50, 1.0, 0, -1, {"seed": seed_value})
		return left(mixer.render(int(SR)))
	check("a seed repeats a note", seeded.call(7, 1) == seeded.call(7, 4), "another voice")
	check("another seed differs", seeded.call(7, 1) != seeded.call(8, 1), "7 and 8")
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(make({"breath": 1.0}), 1)
	mixer.schedule_note(0, 50, 1.0, 0, 4410)
	mixer.schedule_note(0, 50, 1.0, int(SR), int(SR) + 4410)
	var two := left(mixer.render(int(1.5 * SR)))
	check("noise differs from note to note", two.slice(0, 4410) != two.slice(int(SR), int(SR) + 4410), "without a seed")

func test_clicks() -> void:
	var usual := 0.0
	for vowel: float in [0.0, 1.0, 2.0, 3.0, 4.0]:
		for size: float in [0.6, 1.8]:
			for tension: float in [0.0, 1.0]:
				usual = maxf(usual, largest_step(render(make({"vowel": vowel, "size": size, "tension": tension}), 45, 0.8), 8820))
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(make(), 1)
	mixer.schedule_note(0, 45, 1.0, 0, -1)
	for k in 60:
		mixer.schedule_parameter(0, "vowel", float((k * 3) % 5), 4410 + k * 700)
		mixer.schedule_parameter(0, "size", 0.6 if k % 2 == 0 else 1.8, 4410 + k * 700 + 350)
		mixer.schedule_parameter(0, "tension", float(k % 3) / 2.0, 4410 + k * 700 + 500)
	var jumping := left(mixer.render(int(1.2 * SR)))
	check("jumps of vowel, size and tension do not click", largest_step(jumping, 4400) < usual * 1.5,
			"step %.4f, standing %.4f" % [largest_step(jumping, 4400), usual])
	check("and stay in bounds", peak(jumping) < 1.0, "peak %.3f" % peak(jumping))

	var fast := make()
	for name: String in ["vowel", "size"]:
		var lfo := LFO.new()
		lfo.rate = 40.0
		var modulation: ModulatedParameter = fast.get(name + "_modulation")
		modulation.source = lfo
		modulation.mod_amount = 1.5
	var wobble := render(fast, 45, 1.0)
	check("vowel and size at 40 Hz", largest_step(wobble, 100) < usual * 1.6 and peak(wobble) < 1.0, "step %.4f" % largest_step(wobble, 100))

	var sharp := make()
	(sharp.amplitude_modulation.source as ADSR).attack = 0.0
	var start := render(sharp, 45, 0.3)
	var first := 0.0
	for i in 8:
		first = maxf(first, absf(start[i]))
	check("a note starts from rest", first < 0.01 and largest_step(start, 1, 200) < usual, "%.5f in the first 8 samples" % first)

func test_voices() -> void:
	var sound := make()
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(sound, 1)
	mixer.schedule_note(0, 45, 1.0, 0, -1)
	mixer.schedule_note(0, 52, 1.0, 22050, -1)
	var out := left(mixer.render(33075))
	var usual := largest_step(out, 8820, 22000)
	var there := largest_step(out, 22030, 22400)
	check("a stolen voice does not click", there < usual * 1.3, "step %.4f, usual %.4f" % [there, usual])
	# Taken by a note too soft to hear: what follows is the old one dying away.
	mixer = SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(sound, 1)
	mixer.schedule_note(0, 45, 1.0, 0, -1)
	mixer.schedule_note(0, 52, 0.001, 22050, -1)
	var taken := left(mixer.render(26460))
	var before := rms(taken, 0.49, 0.5)
	var dying := rms(taken, 0.5, 0.501)
	var gone := rms(taken, 0.51, 0.52)
	check("and it dies away over a few milliseconds", dying > before * 0.3 and gone < before * 0.02,
			"%.4f before, %.4f in the next ms, %.5f after" % [before, dying, gone])

	mixer = SynthOfflineMixer.new()
	mixer.init(int(SR))
	mixer.add_track(sound, 1)
	for k in 20:
		mixer.schedule_note(0, 57, 1.0, k * 11025, k * 11025 + 2000)
	mixer.render(21 * 11025)
	check("released notes free their voice", mixer.get_stolen_note_count() == 0, "%d stolen" % mixer.get_stolen_note_count())

	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var mono := make()
		mono.voice_mode = mode
		mono.glide_time = 0.2
		mixer = SynthOfflineMixer.new()
		mixer.init(int(SR))
		mixer.add_track(mono, 4)
		mixer.schedule_note(0, 45, 1.0, 0, 33075)
		mixer.schedule_note(0, 57, 1.0, 22050, 44100)
		var slide := left(mixer.render(48510))
		var name := "mono" if mode == SynthConfiguration.VOICE_MONO else "legato"
		var halfway := measured(slide, hertz(51), 0.58, 0.01, 0.04)
		var arrived := measured(slide, hertz(57), 0.8)
		check(name + " glides", halfway > hertz(48) and halfway < hertz(54) and absf(arrived / 220.0 - 1.0) < 0.003,
				"%.1f Hz half way, %.2f Hz at the end" % [halfway, arrived])
		check(name + " glides without a click", largest_step(slide, 21900, 32000) < usual * 1.6, "step %.4f" % largest_step(slide, 21900, 32000))

func test_envelopes() -> void:
	var sound := make()
	var envelope := sound.amplitude_modulation.source as ADSR
	envelope.attack = 0.4
	envelope.release = 0.2
	var out := render(sound, 57, 2.0, 1.0, 1.0)
	check("attack", db(rms(out, 0.02, 0.07) / rms(out, 0.6, 0.9)) < -12.0, "%.1f dB early" % db(rms(out, 0.02, 0.07) / rms(out, 0.6, 0.9)))
	var end := last_heard(out)
	check("note-off releases and ends the voice", end > 1.05 and end < 1.35, "last heard at %.3f s" % end)
	var bare := make()
	bare.amplitude_modulation = ModulatedParameter.new()
	bare.amplitude = 1.0
	end = last_heard(render(bare, 57, 1.0, 1.0, 0.5))
	check("without an envelope a note-off still ends it", end > 0.49 and end < 0.53, "%.3f s" % end)

func test_bad_values() -> void:
	var bad: Array[String] = []
	var names := ["pitch", "amplitude", "vowel", "size", "tension", "breath", "growl", "vibrato",
			"mouth", "nasal", "hiss", "hiss_tone"]
	for value: float in [NAN, INF, -INF, 1.0e30, -1.0e30]:
		for name: String in names:
			var mixer := SynthOfflineMixer.new()
			mixer.init(int(SR))
			mixer.add_track(make({"breath": 0.2}), 1)
			mixer.schedule_note(0, 50, 1.0, 0, -1)
			mixer.schedule_parameter(0, name, value, 4410)
			mixer.schedule_parameter(0, name, {"amplitude": 1.0, "size": 1.0, "mouth": 1.0}.get(name, 0.0), 13230)
			var out := left(mixer.render(33075))
			# While it is broken a number is its default: only a broken level is silence.
			var during := rms(out, 0.15, 0.29)
			if not all_finite(out) or peak(out) >= 1.0 or rms(out, 0.5) < 0.02 or (not name in ["amplitude", "mouth"] and during < 0.02):
				bad.append("%s %s: peak %.3f, after %.4f" % [name, value, peak(out), rms(out, 0.5)])
	check("broken numbers give finite sound and the voice recovers", bad.is_empty(), str(bad))
	var odd := true
	for note: float in [-10.0, 0.0, 140.0, NAN]:
		var out := render(make({"singers": 6, "growl": 1.0}), note, 0.2)
		odd = odd and all_finite(out) and peak(out) < 1.0
	check("notes out of range", odd, "-10, 0, 140, NaN")

func test_presets() -> void:
	for cls: String in PRESETS:
		var sound := SynthFormantConfiguration.new()
		sound.preset = ClassDB.instantiate(cls)
		var file := PRESET_DIR + cls.trim_prefix("Synth").trim_suffix("Preset").to_snake_case() + ".tres"
		var note := int(load(file).get_meta("synth_note"))
		var out := render(sound, note, 1.5, 1.0, 1.0)
		check(cls + " is heard and in bounds", all_finite(out) and peak(out) > 0.1 and peak(out) < 0.98, "peak %.3f" % peak(out))
		var path := OS.get_temp_dir().path_join("godot_synth_formant_%d.tres" % OS.get_process_id())
		var saved := ResourceSaver.save(sound, path)
		var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthFormantConfiguration
		var copy: SynthFormantConfiguration = sound.duplicate(true)
		check(cls + " save, load and duplicate", saved == OK and loaded != null and loaded.singers == sound.singers
				and render(loaded, note, 0.6) == render(sound, note, 0.6) and render(copy, note, 0.6) == render(sound, note, 0.6), "the same samples")
		DirAccess.remove_absolute(path)
	var chirp: SynthConfiguration = load(PRESET_DIR + "critter_chirp.tres")
	check("the chirp ends by itself", last_heard(render(chirp, 81, 1.5)) < 0.4, "%.2f s" % last_heard(render(chirp, 81, 1.5)))
	var roar: SynthConfiguration = load(PRESET_DIR + "monster_roar.tres")
	var out := render(roar, 40, 3.0)
	check("the roar ends by itself", last_heard(out) > 0.8 and last_heard(out) < 2.2, "%.2f s" % last_heard(out))
	var high := measured(out, hertz(46), 0.1, 0.01, 0.04)
	var low := measured(out, hertz(41), 1.0, 0.01, 0.04)
	check("the roar falls", high > low * 1.15, "%.1f Hz, then %.1f Hz" % [high, low])

func cue(source: String, catalog: CueCatalog) -> PackedFloat32Array:
	var result: Dictionary = RendererScript.render(source, {"duration_cycles": 1.0, "tail_sec": 0.2, "sample_rate": int(SR)}, catalog)
	if not bool(result["ok"]):
		check("cue renders", false, str(result["diagnostics"]))
		return PackedFloat32Array()
	return left(result["frames"])

func test_cue() -> void:
	var catalog := CatalogScript.from_dict({"version": 1, "instruments": {
		"choir": {"config": PRESET_DIR + "choir_aah.tres", "role": "pad"},
		"mouth": {"config": PRESET_DIR + "robot_voice.tres", "role": "lead",
				"controls": {"vowel": {"target": "vowel", "lo": 0, "hi": 1, "out_lo": 0, "out_hi": 4}}},
	}})
	check("catalog entries load", catalog.errors.is_empty() and catalog.warnings.is_empty(), "%s %s" % [catalog.errors, catalog.warnings])
	check("a saved formant sound has a vowel control", catalog.create_configuration("choir") != null
			and catalog.control_names("choir").has("vowel") and catalog.control_range("choir", "vowel") == Vector2(0, 4),
			str(catalog.control_names("choir")))
	var head := "tempo 60\nstate calm:\n  note(\"a2 a2\").s(\"choir\")"
	var moving := cue(head + ".vowel(\"0 4\")\n", catalog)
	var standing := cue(head + ".vowel(0)\n", catalog)
	if moving.is_empty() or standing.is_empty():
		return
	var same := moving.slice(8820, int(1.9 * SR)) == standing.slice(8820, int(1.9 * SR))
	# "u" has far less at 1080 Hz than "a".
	var fall := db(partial(moving, 1100.0, SR, int(2.8 * SR), 44100) / partial(standing, 1100.0, SR, int(2.8 * SR), 44100))
	check("a cue pattern moves the vowel", same and fall < -8.0, "first note alike %s, 1100 Hz %.1f dB" % [same, fall])
	var mapped := cue("tempo 60\nstate calm:\n  note(\"a2\").s(\"mouth\").vowel(1)\n", catalog)
	var direct := cue("tempo 60\nstate calm:\n  note(\"a2\").s(\"mouth\").vowel(0)\n", catalog)
	check("a control of the catalog is mapped", mapped != direct, "vowel 1 of 0..1 and vowel 0")
	var named := CheckerScript.check_source("let vowel = note(\"a2\")\nstate calm:\n  vowel.s(\"choir\")\n",
			"test.cue", catalog.validator_catalog())
	check("'vowel' stays a free name", named["ok"], str(named["diagnostics"]))

func test_player_side() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = make()
	var missing: Array[String] = []
	for name: String in ["pitch", "amplitude", "vowel", "size", "tension", "breath", "growl", "vibrato",
			"vowel.note", "amplitude.source.release"]:
		if not player.has_parameter(name):
			missing.append(name)
	check("parameters by name", missing.is_empty(), "missing %s" % [missing])
	player.free()

	var layer := SynthLayer.new()
	layer.configuration = make({"singers": 2})
	var layered := SynthLayeredConfiguration.new()
	layered.layers = [layer]
	var inside := render(layered, 50, 0.6)
	check("as a layer", rms(inside) > 0.05 and absf(db(rms(inside) / rms(render(layer.configuration, 50, 0.6)))) < 1.0, "%.3f" % rms(inside))

	var chain := EffectChain.new()
	var low := LowPassFilter.new()
	low.cutoff_base_value = 300.0
	chain.add_effect(low)
	var filtered := make()
	filtered.effect_chain = chain
	check("voice effects are heard", band(render(filtered, 45, 0.8), 110.0, 2000.0, 4000.0) < band(render(make(), 45, 0.8), 110.0, 2000.0, 4000.0) * 0.3, "low-pass")

	var recipe := SynthSfxRecipe.new()
	recipe.configuration = make({"breath": 0.5})
	check("sfx recipe repeats a shot", recipe.render(3) == recipe.render(3) and recipe.render(3) != recipe.render(4)
			and recipe.get_problems().is_empty(), str(recipe.get_problems()))

	(recipe.configuration as SynthFormantConfiguration).vowel = 2.0 # Room to move both ways.
	var varied := SynthSfxGenerator.mutate(recipe, 1.0, 5)
	var other: SynthFormantConfiguration = varied.configuration
	var before: SynthFormantConfiguration = recipe.configuration
	check("a variation turns the knobs", other.vowel != before.vowel and other.size != before.size and other.tension != before.tension
			and other.growl == 0.0 and before.size == 1.0, "vowel %.2f, size %.2f, tension %.2f" % [other.vowel, other.size, other.tension])

	var bake := SynthBake.new()
	bake.source = make()
	bake.notes = PackedInt32Array([50])
	bake.length = 0.3
	var folder := "res://formant_bake_test_%d" % OS.get_process_id()
	DirAccess.make_dir_recursive_absolute(folder)
	bake.set("output_path", folder.path_join("voice.wav"))
	var error := bake.bake()
	var files := bake.get_baked_files()
	var seconds := 0.0
	if error == OK and not files.is_empty():
		seconds = AudioStreamWAV.load_from_file(files[0]).get_length()
	check("bake", seconds > 0.3 and seconds < 1.0, "error %d, %.3f s" % [error, seconds])
	for file in DirAccess.get_files_at(folder):
		DirAccess.remove_absolute(folder.path_join(file))
	DirAccess.remove_absolute(folder)

# Power per bin of a Hann window of 8192 samples from `from` (a plain radix 2 FFT).
func spectrum(s: PackedFloat32Array, from := 8820) -> PackedFloat64Array:
	var n := 8192
	var re := PackedFloat64Array()
	var im := PackedFloat64Array()
	re.resize(n)
	im.resize(n)
	for i in n:
		var j := 0
		for bit in 13:
			j |= ((i >> bit) & 1) << (12 - bit)
		re[j] = s[from + i] * (0.5 - 0.5 * cos(TAU * i / n))
	var size := 2
	while size <= n:
		var half := size / 2
		for k in half:
			var c := cos(-TAU * k / size)
			var d := sin(-TAU * k / size)
			for start in range(k, n, size):
				var x := re[start + half] * c - im[start + half] * d
				var y := re[start + half] * d + im[start + half] * c
				re[start + half] = re[start] - x
				im[start + half] = im[start] - y
				re[start] += x
				im[start] += y
		size *= 2
	var power := PackedFloat64Array()
	power.resize(n / 2)
	for i in n / 2:
		power[i] = re[i] * re[i] + im[i] * im[i]
	return power

# The share of the power from `from` to `to` Hz in what is at or above `floor_hz`.
func share(power: PackedFloat64Array, from: float, to: float, floor_hz := 0.0) -> float:
	var inside := 0.0
	var all := 0.0
	for i in power.size():
		var f := i * SR / 8192.0
		if f >= floor_hz:
			all += power[i]
			if f >= from and f < to:
				inside += power[i]
	return inside / maxf(all, 1.0e-30)

func test_mouth_defaults() -> void:
	var values := {"breath": 0.4, "vibrato": 0.3, "growl": 0.5, "singers": 3}
	var never := render(make(values), 50, 1.0)
	var said := values.duplicate()
	said.merge({"mouth": 1.0, "nasal": 0.0, "hiss": 0.0, "hiss_tone": 1.0})
	check("an open mouth, no nose and no hiss change nothing", render(make(said), 50, 1.0) == never, "the same samples")
	var sound := SynthFormantConfiguration.new()
	check("their defaults", sound.mouth == 1.0 and sound.nasal == 0.0 and sound.hiss == 0.0 and sound.hiss_tone == 0.5,
			"%s %s %s %s" % [sound.mouth, sound.nasal, sound.hiss, sound.hiss_tone])

func test_closed_mouth() -> void:
	var closed: Array[float] = []
	var hum: Array[float] = []
	for note: int in [33, 45, 52, 57, 64, 69, 76]:
		for vowel in 5:
			var open := rms(render(make({"vowel": vowel}), note, 0.6))
			closed.append(db(rms(render(make({"vowel": vowel, "mouth": 0.0}), note, 0.6)) / open))
			hum.append(db(rms(render(make({"vowel": vowel, "mouth": 0.0, "nasal": 1.0}), note, 0.6)) / open))
	check("a closed mouth is at least 15 dB down, and still murmurs", closed.max() < -15.0 and closed.min() > -36.0,
			"%.1f to %.1f dB" % [closed.min(), closed.max()])
	check("a hum is quieter than a vowel and louder than closed lips", hum.max() < 0.0 and hum.min() > -20.0 and hum.min() > closed.min(),
			"%.1f to %.1f dB" % [hum.min(), hum.max()])

func test_nose() -> void:
	for note: int in [45, 57]:
		var power := spectrum(render(make({"mouth": 0.0, "nasal": 1.0}), note, 0.6))
		var open := spectrum(render(make(), note, 0.6))
		check("a hum's energy is below 500 Hz, note %d" % note, share(power, 0.0, 500.0) > 0.9 and share(open, 0.0, 500.0) < 0.7,
				"%.3f, an open a %.3f" % [share(power, 0.0, 500.0), share(open, 0.0, 500.0)])
	var nasalised := render(make({"nasal": 1.0}), 45, 0.6)
	check("the nose changes an open vowel", nasalised != render(make(), 45, 0.6) and rms(nasalised) > 0.04, "rms %.3f" % rms(nasalised))

func test_hiss() -> void:
	var breathed := rms(render(make({"breath": 1.0}), 45, 1.2))
	var heard := {}
	var levels := {}
	# No amplitude of the voice is left out: the hiss alone, by taking the murmur away.
	var murmur := render(make({"mouth": 0.0}), 45, 1.2)
	for entry: Array in [["f", 0.0], ["sh", 0.5], ["s", 1.0]]:
		var out := render(make({"mouth": 0.0, "hiss": 1.0, "hiss_tone": entry[1]}), 45, 1.2)
		for i in out.size():
			out[i] -= murmur[i]
		levels[entry[0]] = rms(out)
		heard[entry[0]] = spectrum(out)
	check("an s is above 3.5 kHz", share(heard.s, 3500.0, SR) > 0.9, "%.3f" % share(heard.s, 3500.0, SR))
	check("a sh lies between", share(heard.sh, 1800.0, 3800.0) > 0.7, "%.3f from 1.8 to 3.8 kHz" % share(heard.sh, 1800.0, 3800.0))
	var bands: Array[float] = []
	for low: float in [500.0, 2500.0, 4500.0, 6500.0]:
		bands.append(10.0 * log(share(heard.f, low, low + 2000.0)) / log(10.0))
	check("an f is flat", bands.max() - bands.min() < 5.0, str(bands))
	check("and quieter", db(levels.f / levels.s) < -4.0, "%.1f dB" % db(levels.f / levels.s))
	check("a full s and sh are as loud as full breath", absf(db(levels.s / breathed)) < 2.0 and absf(db(levels.sh / breathed)) < 2.0,
			"s %+.1f, sh %+.1f dB" % [db(levels.s / breathed), db(levels.sh / breathed)])
	for rate: float in [22050.0, 96000.0]:
		var out := render(make({"mouth": 0.0, "hiss": 1.0, "hiss_tone": 0.5}), 45, 1.0, 1.0, -1.0, rate)
		var level := db(rms(out, 0.2, -1.0, rate) / breathed)
		check("the hiss's level at %d Hz" % int(rate), absf(level) < 2.0, "%+.1f dB" % level)
	var small := spectrum(render(make({"mouth": 0.0, "hiss": 1.0, "size": 0.5}), 45, 0.6))
	var large := spectrum(render(make({"mouth": 0.0, "hiss": 1.0, "size": 2.0}), 45, 0.6))
	check("a small head hisses higher", share(small, 3200.0, SR, 1000.0) > share(large, 3200.0, SR, 1000.0) + 0.15,
			"%.3f and %.3f above 3.2 kHz" % [share(small, 3200.0, SR, 1000.0), share(large, 3200.0, SR, 1000.0)])
	var voiced := spectrum(render(make({"hiss": 1.0, "hiss_tone": 1.0}), 45, 0.6))
	check("a z is voice and hiss", share(voiced, 0.0, 1500.0) > 0.2 and share(voiced, 4000.0, SR) > 0.1,
			"%.3f low, %.3f high" % [share(voiced, 0.0, 1500.0), share(voiced, 4000.0, SR)])

# The largest sample after a two-pole high-pass at 8 kHz.
func top_end(s: PackedFloat32Array, from: int, to: int) -> float:
	var w := TAU * 8000.0 / SR
	var alpha := sin(w) / sqrt(2.0)
	var a0 := 1.0 + alpha
	var b0 := (1.0 + cos(w)) / 2.0 / a0
	var a1 := -2.0 * cos(w) / a0
	var a2 := (1.0 - alpha) / a0
	var x1 := 0.0
	var x2 := 0.0
	var y1 := 0.0
	var y2 := 0.0
	var largest := 0.0
	for i in to:
		var y := b0 * (s[i] - 2.0 * x1 + x2) - a1 * y1 - a2 * y2
		x2 = x1
		x1 = s[i]
		y2 = y1
		y1 = y
		if i >= from:
			largest = maxf(largest, absf(y))
	return largest

func test_mouth_moves() -> void:
	var step := 0.0
	var high := 0.0
	var late: Array[String] = []
	var at := int(0.3 * SR)
	for note: int in [36, 45, 57, 69]:
		for vowel in 5:
			var open := render(make({"vowel": vowel}), note, 0.6)
			var mixer := SynthOfflineMixer.new()
			mixer.init(int(SR))
			mixer.add_track(make({"vowel": vowel, "mouth": 0.0}), 1)
			mixer.schedule_note(0, note, 1.0, 0, -1)
			mixer.schedule_parameter(0, "mouth", 1.0, at)
			var out := left(mixer.render(int(0.6 * SR)))
			step = maxf(step, largest_step(out, at - 100, at + 2000) / largest_step(open, at))
			high = maxf(high, top_end(out, at - 100, at + 2000) / top_end(open, at, at + 8000))
			# A period or two from 15 ms on, against the same stretch once settled.
			var period := int(SR / hertz(note))
			var length := period * maxi(1, int(0.008 * SR) / period)
			var soon := rms(out, (at + 660) / SR, (at + 660 + length) / SR)
			var settled := rms(out, (at + 660 + length * 12) / SR, (at + 660 + length * 13) / SR)
			if db(soon / settled) < -3.0:
				late.append("%d/%d %.1f dB" % [note, vowel, db(soon / settled)])
	check("lips open without a click", step < 1.3 and high < 1.5, "step %.2f, above 8 kHz %.2f times the open voice's" % [step, high])
	check("and are open within 15 ms", late.is_empty(), str(late))

	# A long control period: a mouth level that jumped at its start would be heard.
	var coarse := make({"vowel": 4.0, "tension": 0.0})
	coarse.mod_update_rate = 64
	var moving := SynthOfflineMixer.new()
	moving.init(int(SR))
	moving.add_track(coarse, 1)
	moving.schedule_note(0, 36, 1.0, 0, -1)
	for k in 8:
		moving.schedule_parameter(0, "mouth", float(k % 2), at + k * 1003)
	var flapping := left(moving.render(int(0.6 * SR)))
	var still := render(coarse, 36, 0.6)
	var ratio := top_end(flapping, at - 100, at + 8100) / top_end(still, at - 100, at + 8100)
	check("the mouth's level moves on a ramp", ratio < 1.5, "%.2f times the still voice's above 8 kHz" % ratio)

	var sound := make({"breath": 0.3, "singers": 2})
	for entry: Array in [["mouth", 11.0, -1.0], ["nasal", 7.0, 1.0], ["hiss", 9.0, 1.0], ["hiss_tone", 5.0, 0.5]]:
		var lfo := LFO.new()
		lfo.rate = entry[1]
		var modulation: ModulatedParameter = sound.get(entry[0] + "_modulation")
		modulation.source = lfo
		modulation.mod_amount = entry[2]
	var one := render(sound, 50, 1.0)
	check("moving mouth, nose and hiss: block size", one == render(sound, 50, 1.0, 1.0, -1.0, SR, 37), "512 and 37")
	check("and renders repeat", one == render(sound, 50, 1.0), "two renders")

func test_mouth_extremes() -> void:
	var bad: Array[String] = []
	var loudest_peak := 0.0
	for rate: float in [22050.0, 44100.0, 48000.0, 96000.0]:
		for note: int in [24, 57, 96]:
			for size: float in [0.4, 2.5]:
				var sound := make({"size": size, "growl": 1.0, "singers": 6, "breath": 0.5, "mouth": 0.5, "nasal": 0.5, "hiss": 0.5})
				for entry: Array in [["mouth", 97.0], ["nasal", 131.0], ["hiss", 53.0], ["hiss_tone", 71.0], ["vowel", 43.0]]:
					var lfo := LFO.new()
					lfo.rate = entry[1]
					lfo.wave_type = 1
					var modulation: ModulatedParameter = sound.get(entry[0] + "_modulation")
					modulation.source = lfo
					modulation.mod_amount = 4.0
				var out := render(sound, note, 0.3, 1.0, -1.0, rate)
				loudest_peak = maxf(loudest_peak, peak(out))
				if not all_finite(out) or peak(out) >= 1.0:
					bad.append("%d Hz note %d size %s: %.3f" % [int(rate), note, size, peak(out)])
	check("fast jumps of everything stay finite and under 1", bad.is_empty(), "peak %.3f %s" % [loudest_peak, str(bad)])

func _initialize() -> void:
	test_pitch()
	test_formants()
	test_knobs()
	test_vibrato()
	test_singers()
	test_levels()
	test_level_range()
	test_moves()
	test_pitch_steps()
	test_high_vibrato()
	test_details()
	test_aliasing()
	test_sample_rates()
	test_determinism()
	test_clicks()
	test_voices()
	test_envelopes()
	test_bad_values()
	test_presets()
	test_cue()
	test_player_side()
	test_mouth_defaults()
	test_closed_mouth()
	test_nose()
	test_hiss()
	test_mouth_moves()
	test_mouth_extremes()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
