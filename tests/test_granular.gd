extends SceneTree
# Granular playback of the sample engine: the recording itself at speed 1, speed
# without pitch and pitch without speed, freeze, position, level against overlap,
# spray, spread, ends and clicks, voices, seeds, block sizes, extreme values,
# saving, layers.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_granular.gd
# Exits with code 0 when every check passes, 1 otherwise.

const SR := 44100.0
const SCALE := 32767.0

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func wav(values: PackedInt32Array, rate := 44100, right := PackedInt32Array()) -> AudioStreamWAV:
	var channels := 1 if right.is_empty() else 2
	var bytes := PackedByteArray()
	bytes.resize(values.size() * 2 * channels)
	for i in values.size():
		bytes.encode_s16(i * 2 * channels, values[i])
		if channels == 2:
			bytes.encode_s16(i * 4 + 2, right[i])
	var out := AudioStreamWAV.new()
	out.format = AudioStreamWAV.FORMAT_16_BITS
	out.mix_rate = rate
	out.stereo = channels == 2
	out.data = bytes
	return out

# A sine of p_hertz at p_rate.
func sine(n: int, hertz: float, peak := 12000.0, rate := SR) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(n)
	for i in n:
		out[i] = roundi(peak * sin(TAU * hertz * i / rate))
	return out

func noise(n: int) -> PackedInt32Array:
	var random := RandomNumberGenerator.new()
	random.seed = 5
	var out := PackedInt32Array()
	out.resize(n)
	for i in n:
		out[i] = random.randi_range(-8000, 8000)
	return out

# A sound that only plays the file: no envelope on the amplitude.
func make(stream: AudioStreamWAV, values := {}) -> SynthSampleConfiguration:
	var sound := SynthSampleConfiguration.new()
	sound.sample = stream
	sound.granular = true
	sound.amplitude_modulation.source = null
	for key: String in values:
		sound.set(key, values[key])
	return sound

func render(sound: SynthConfiguration, seconds := 0.5, note := 60.0, release_at := -1.0, block := 512) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, note, 1.0, seconds, release_at, SR, block)

func stereo(sound: SynthConfiguration, seconds := 0.5) -> PackedVector2Array:
	return SynthOfflineRenderer.render_note_stereo(sound, 60.0, 1.0, seconds)

func last_heard(s: PackedFloat32Array) -> int:
	for i in range(s.size() - 1, -1, -1):
		if absf(s[i]) > 1.0e-5:
			return i
	return -1

func peak(s: PackedFloat32Array) -> float:
	var largest := 0.0
	for v in s:
		largest = maxf(largest, absf(v))
	return largest

func rms(s: PackedFloat32Array, from := 0, to := -1) -> float:
	var end := s.size() if to < 0 else to
	var sum := 0.0
	for i in range(from, end):
		sum += s[i] * s[i]
	return sqrt(sum / maxi(end - from, 1))

func db(value: float, reference: float) -> float:
	return 20.0 * log(maxf(value, 1.0e-9) / reference) / log(10.0)

func largest_step(s: PackedFloat32Array, from := 1) -> float:
	var largest := 0.0
	for i in range(from, s.size()):
		largest = maxf(largest, absf(s[i] - s[i - 1]))
	return largest

func finite(s: PackedFloat32Array, bound := 1.0) -> bool:
	for v in s:
		if not is_finite(v) or absf(v) > bound:
			return false
	return true

# The amplitude of one frequency in s, through a Hann window.
func tone(s: PackedFloat32Array, hertz: float, from: int, n: int) -> float:
	var re := 0.0
	var im := 0.0
	for i in n:
		var w := 0.5 - 0.5 * cos(TAU * i / n)
		re += s[from + i] * w * cos(TAU * hertz * i / SR)
		im += s[from + i] * w * sin(TAU * hertz * i / SR)
	return 4.0 * sqrt(re * re + im * im) / n

# The strongest frequency between 100 and 1500 Hz, in steps of 5.
func strongest(s: PackedFloat32Array, from: int, n := 8192) -> float:
	var best := 0.0
	var at := 0.0
	for step in range(20, 301):
		var found := tone(s, 5.0 * step, from, n)
		if found > best:
			best = found
			at = 5.0 * step
	return at

func difference(a: PackedFloat32Array, b: PackedFloat32Array, from: int, to: int) -> float:
	var worst := 0.0
	for i in range(from, to):
		worst = maxf(worst, absf(a[i] - b[i]))
	return worst

func test_coherent() -> void:
	var n := 44100
	for case: Array in [["noise", noise(n)], ["a sine", sine(n, 440.0)]]:
		var stream := wav(case[1])
		var plain := make(stream, {"granular": false})
		for overlap: float in [1.3333, 2.0, 2.7, 4.0, 8.0]:
			var out := render(make(stream, {"overlap": overlap}), 0.8)
			var worst := difference(out, render(plain, 0.8), 0, out.size())
			check("speed 1 is the recording itself: %s, overlap %s" % [case[0], overlap], worst < 1.0e-4, "worst %s" % worst)
	var one := render(make(wav(sine(n, 440.0)), {"overlap": 1.0}), 0.8)
	var level := db(rms(one, 2000), 12000.0 / SCALE / sqrt(2.0))
	check("overlap 1 keeps the level within 1 dB", absf(level) < 1.0, "%.2f dB" % level)
	var short := render(make(wav(noise(1300))), 0.1)
	var short_file := render(make(wav(noise(1300)), {"granular": false}), 0.1)
	check("a file shorter than a grain too", difference(short, short_file, 0, 1100) < 1.0e-4, str(difference(short, short_file, 0, 1100)))
	var whole := render(make(wav(noise(8000))), 0.3)
	var file := render(make(wav(noise(8000)), {"granular": false}), 0.3)
	check("up to the end of the file", last_heard(whole) == last_heard(file) and difference(whole, file, 0, 7800) < 1.0e-4,
			"%d and %d" % [last_heard(whole), last_heard(file)])

func test_time_and_pitch() -> void:
	var stream := wav(sine(22050, 440.0))
	for case: Array in [[0.5, 44100], [2.0, 11025], [1.0, 22050]]:
		var out := render(make(stream, {"speed": case[0]}), 1.3)
		var length: int = case[1]
		var at := strongest(out, length / 4)
		var level := db(rms(out, 2000, length - 2000), 12000.0 / SCALE / sqrt(2.0))
		check("speed %s: length" % case[0], absi(last_heard(out) - length) < 200, "%d of %d" % [last_heard(out), length])
		check("speed %s: the pitch stays" % case[0], absf(at - 440.0) <= 5.0 and absf(level) < 0.5, "%.0f Hz, %.2f dB" % [at, level])
	var high := render(make(stream, {}), 1.0, 72.0)
	var octave := strongest(high, 5000)
	check("an octave up keeps the length", absi(last_heard(high) - 22050) < 200 and absf(octave - 880.0) <= 15.0, "%d, %.0f Hz" % [last_heard(high), octave])
	for rate: int in [22050, 48000]:
		var out := render(make(wav(sine(rate, 440.0, 12000.0, rate), rate), {"speed": 0.5}), 2.3)
		check("a %d Hz file" % rate, absi(last_heard(out) - 88200) < 200 and tone(out, 440.0, 20000, 8192) > 0.2,
				"%d, %.3f" % [last_heard(out), tone(out, 440.0, 20000, 8192)])

# A voice-like tone: 180 Hz with harmonics. Slowed, stretched or frozen it must
# keep its pitch and level: grains are lined up with each other.
func test_lined_up() -> void:
	var values := PackedInt32Array()
	values.resize(44100)
	for i in values.size():
		var v := 0.0
		for h in range(1, 9):
			v += sin(TAU * 180.0 * h * i / SR + h * h) / h
		values[i] = roundi(6000.0 * v)
	var stream := wav(values)
	var plain := render(make(stream, {"granular": false}), 0.9)
	var reference := rms(plain, 2000)
	for speed: float in [0.5, 0.9, 1.7, 0.0]:
		var out := render(make(stream, {"speed": speed, "start": 0.1}), 0.5)
		var level := db(rms(out, 4000), reference)
		var kept: float = tone(out, 180.0, 4000, 16384) / tone(plain, 180.0, 4000, 16384)
		check("a tone with harmonics at speed %s" % speed, absf(level) < 0.7 and kept > 0.9 and kept < 1.1,
				"%.2f dB, fundamental %.3f of the recording's" % [level, kept])

func test_freeze() -> void:
	# 0.5 s of 300 Hz, then 0.5 s of 1000 Hz.
	var values := sine(22050, 300.0)
	values.append_array(sine(22050, 1000.0))
	var stream := wav(values)
	var sound := make(stream, {"speed": 0.0, "start": 0.25, "spray": 0.01})
	var held := render(sound, 4.0)
	check("frozen goes on and on", rms(held, held.size() - 8000) > 0.1, str(rms(held, held.size() - 8000)))
	check("and sounds like its place", tone(held, 300.0, 80000, 16384) > 4.0 * tone(held, 1000.0, 80000, 16384),
			"%.4f at 300, %.4f at 1000" % [tone(held, 300.0, 80000, 16384), tone(held, 1000.0, 80000, 16384)])
	for case: Array in [["position", {"speed": 0.0, "position": 0.75}], ["start and position", {"speed": 0.0, "start": 0.5, "position": 0.25}],
			["a negative position", {"speed": 0.0, "start": 1.0, "position": -0.25}]]:
		var out := render(make(stream, case[1]), 1.0)
		check("frozen by %s" % case[0], tone(out, 1000.0, 20000, 16384) > 4.0 * tone(out, 300.0, 20000, 16384) and rms(out, 20000) > 0.1,
				"%.4f at 1000" % tone(out, 1000.0, 20000, 16384))
	var released := make(stream, {"speed": 0.0})
	released.amplitude_modulation.source = ADSR.new()
	released.amplitude_modulation.source.release = 0.1
	var out := render(released, 1.5, 60.0, 0.5)
	check("frozen ends on release", last_heard(out) > 22050 and last_heard(out) < 32000, str(last_heard(out)))
	released.one_shot = true
	out = render(released, 1.5, 60.0, 0.5)
	check("a frozen one_shot is released too", last_heard(out) < 32000, str(last_heard(out)))
	released.speed = 2.0
	out = render(released, 1.5, 60.0, 0.05)
	check("a moving one_shot plays to its end", absi(last_heard(out) - 22050) < 200, str(last_heard(out)))

func test_backwards_and_ends() -> void:
	var values := sine(22050, 300.0)
	values.append_array(sine(22050, 1000.0))
	var stream := wav(values)
	var out := render(make(stream, {"speed": -1.0}), 1.5)
	check("speed -1 starts at the end", absf(strongest(out, 4000) - 1000.0) <= 30.0 and absf(strongest(out, 30000) - 300.0) <= 30.0
			and absi(last_heard(out) - 44100) < 200, str(last_heard(out)))
	out = render(make(stream, {"speed": -1.0, "start": 0.75}), 1.0)
	check("and start counts from there", absi(last_heard(out) - 11025) < 200, str(last_heard(out)))
	# reverse mirrors the file: forwards through it meets the 1000 Hz first.
	out = render(make(stream, {"reverse": true, "speed": 0.5}), 2.2)
	check("reverse with speed", absf(strongest(out, 10000) - 1000.0) <= 30.0 and absf(strongest(out, 70000) - 300.0) <= 30.0, str(last_heard(out)))
	for loop: int in [SynthSampleConfiguration.LOOP_FORWARD, SynthSampleConfiguration.LOOP_PINGPONG]:
		for speed: float in [2.0, -2.0]:
			out = render(make(stream, {"loop_mode": loop, "speed": speed}), 3.0)
			check("loop %d never ends at speed %s" % [loop, speed], rms(out, out.size() - 8000) > 0.1 and finite(out), str(rms(out, out.size() - 8000)))
	var moved := make(stream, {"speed": 0.0})
	var lfo := LFO.new()
	lfo.rate = 0.7
	moved.speed_modulation.source = lfo
	moved.speed_modulation.mod_amount = 4.0
	out = render(moved, 4.0)
	check("a modulated speed waits at the ends", finite(out) and rms(out, out.size() - 44100) > 0.05, str(rms(out, out.size() - 44100)))

func test_level_and_scatter() -> void:
	var tonal := sine(88200, 440.0)
	var random := noise(88200)
	for material: Array in [["noise", random, 1.3], ["a sine", tonal, 2.5]]:
		var stream := wav(material[1])
		var reference := rms(render(make(stream, {"granular": false}), 1.0))
		for spray: float in [0.0, 0.05]:
			var levels: Array[float] = []
			for overlap: float in [1.0, 2.0, 4.0, 8.0]:
				# Frozen: no grain is a copy of another.
				var out := render(make(stream, {"overlap": overlap, "spray": spray, "speed": 0.0, "start": 0.3}), 3.0)
				levels.append(db(rms(out, 8000), reference))
			print("levels %s spray %s: %s" % [material[0], spray, levels])
			var lowest: float = levels.min()
			var highest: float = levels.max()
			check("frozen %s, spray %s: the same level at overlap 1, 2, 4, 8" % [material[0], spray],
					highest - lowest < material[2] and lowest > -material[2] - 0.6 and highest < material[2], str(levels))
	# A frozen sine keeps its energy at its own frequency: no buzz at the grain rate.
	var frozen := render(make(wav(tonal), {"speed": 0.0, "start": 0.3}), 3.0)
	var own := tone(frozen, 440.0, 20000, 65536)
	var worst := 0.0
	for k in range(1, 12):
		for side: float in [-1.0, 1.0]:
			worst = maxf(worst, tone(frozen, 440.0 + side * (50.0 * k + 25.0), 20000, 65536))
	check("a frozen sine has no sidebands to speak of", db(worst, own) < -20.0, "%.1f dB" % db(worst, own))
	var cloud := render(make(wav(tonal), {"pitch_spray": 12.0, "grain_size": 0.02, "spray": 0.1, "speed": 0.0, "start": 0.3}), 1.0)
	check("pitch_spray scatters the pitch", tone(cloud, 440.0, 8000, 16384) < 0.5 * own and finite(cloud) and rms(cloud, 8000) > 0.1,
			"%.3f of %.3f" % [tone(cloud, 440.0, 8000, 16384), own])

func test_stereo() -> void:
	var values := sine(44100, 440.0)
	var centre := stereo(make(wav(values), {"speed": 0.0, "start": 0.2}))
	var mono := true
	for v in centre:
		mono = mono and v.x == v.y
	check("a mono file without spread stays mono", mono, "")
	var wide := stereo(make(wav(values), {"speed": 0.0, "start": 0.2, "grain_spread": 1.0, "grain_size": 0.02}), 2.0)
	var apart := 0.0
	var left := 0.0
	var right := 0.0
	for v in wide:
		apart = maxf(apart, absf(v.x - v.y))
		left += v.x * v.x
		right += v.y * v.y
	check("grain_spread pans the grains, both sides alike in all", apart > 0.1 and absf(db(sqrt(left), sqrt(right))) < 2.0,
			"apart %.3f, %.2f dB" % [apart, db(sqrt(left), sqrt(right))])
	# A mono voice stays mono when its spread is moved while it plays: nothing
	# of it may be lost to a side that is not there.
	var voice := SynthVoice.new()
	voice.set_engine(make(wav(values), {"speed": 0.0, "start": 0.2}).create_engine())
	voice.get_engine().get_parameter("grain_spread").base_value = 1.0
	var note := voice.get_context()
	note.note_on(60.0, 1.0)
	var block := voice.process_block(20000, 0.0)
	check("spread moved on a mono voice changes nothing", absf(db(rms(block, 4000), 12000.0 / SCALE / sqrt(2.0))) < 0.5,
			"%.2f dB" % db(rms(block, 4000), 12000.0 / SCALE / sqrt(2.0)))
	var power := 0.0
	for v in wide:
		power += v.x * v.x + v.y * v.y
	var middle := 0.0
	for v in stereo(make(wav(values), {"speed": 0.0, "start": 0.2, "grain_size": 0.02}), 2.0):
		middle += v.x * v.x + v.y * v.y
	check("the pan is of equal power", absf(db(sqrt(power), sqrt(middle))) < 0.8, "%.2f dB" % db(sqrt(power), sqrt(middle)))
	var two := stereo(make(wav(values, 44100, sine(44100, 1000.0, 6000.0))), 0.3)
	var ok := true
	for i in 10000:
		ok = ok and absf(two[i].x - values[i] / SCALE) < 1.0e-4 and absf(two[i].y - roundi(6000.0 * sin(TAU * 1000.0 * i / SR)) / SCALE) < 1.0e-4
	check("a stereo file keeps its sides", ok, str(two[1000]))

# The largest step against the steepest the sine itself has.
func steps(s: PackedFloat32Array) -> float:
	return largest_step(s) / (12000.0 / SCALE * TAU * 440.0 / SR)

func test_clicks_and_voices() -> void:
	var stream := wav(sine(44100, 440.0))
	for case: Array in [["at the start of a frozen note", {"speed": 0.0, "start": 0.2501, "spray": 0.01}, 2.5],
			["with position and spray", {"position": 0.37, "spray": 0.02}, 2.5],
			["at overlap 1", {"speed": 0.0, "overlap": 1.0, "start": 0.3}, 2.5],
			["with the shortest grains", {"speed": 0.3, "grain_size": 0.005, "overlap": 1.5}, 3.0],
			["at the end of the file", {"speed": 1.7}, 2.5],
			["at the end, slowly", {"speed": 0.3, "start": 0.8}, 2.5]]:
		var out := render(make(stream, case[1]), 1.0)
		check("no click " + case[0], steps(out) < case[2] and peak(out) > 0.2, "%.2f times the sine's" % steps(out))
	var sound := SynthSampleConfiguration.new()
	sound.sample = stream
	sound.granular = true
	sound.speed = 0.0
	sound.start = 0.3
	var out := render(sound, 1.0, 60.0, 0.4)
	check("no click on release", steps(out) < 2.5, "%.2f" % steps(out))
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	var track := mixer.add_track(make(stream, {"speed": 0.0, "start": 0.3}), 1)
	mixer.schedule_note(track, 60.0, 1.0, 0, 30000)
	mixer.schedule_note(track, 60.0, 1.0, 10050, 30000)
	var stolen := PackedFloat32Array()
	for v: Vector2 in mixer.render(20000):
		stolen.append(v.x)
	check("a stolen note fades", steps(stolen) < 3.0 and rms(stolen, 15000) > 0.1, "%.2f" % steps(stolen))
	var many := SynthOfflineMixer.new()
	many.init(int(SR))
	var full := many.add_track(make(stream, {"speed": 0.0, "amplitude": 0.05, "grain_spread": 1.0, "overlap": 8.0}), 32)
	for i in 48:
		many.schedule_note(full, 36 + i, 1.0, i * 100, 20000)
	var chord := many.render(20000)
	var ok := true
	for v in chord:
		ok = ok and is_finite(v.x) and is_finite(v.y)
	check("32 voices and more notes than that", ok and chord.size() == 20000, str(chord[15000]))
	# Mono and glide: the grains follow the pitch.
	var glide := make(wav(sine(44100, 441.0)), {"speed": 0.0, "start": 0.3})
	glide.voice_mode = SynthConfiguration.VOICE_MONO
	glide.glide_time = 0.3
	glide.glide_mode = SynthConfiguration.GLIDE_ALWAYS
	var mono := SynthOfflineMixer.new()
	mono.init(int(SR))
	var line := mono.add_track(glide, 1)
	mono.schedule_note(line, 60.0, 1.0, 0, 40000)
	mono.schedule_note(line, 72.0, 1.0, 10000, 30000)
	var slid := PackedFloat32Array()
	for v: Vector2 in mono.render(36000):
		slid.append(v.x)
	check("a glide is smooth and arrives", largest_step(slid) < 12000.0 / SCALE * TAU * 882.0 / SR * 2.0 and tone(slid, 882.0, 26000, 8192) > 0.15,
			"%.4f, %.3f" % [largest_step(slid), tone(slid, 882.0, 26000, 8192)])

func test_repeats() -> void:
	var stream := wav(noise(44100))
	var sound := make(stream, {"speed": 0.4, "spray": 0.05, "pitch_spray": 2.0, "grain_spread": 0.5, "position": 0.1})
	var reference := render(sound, 0.5, 63.0, 0.3)
	var same := true
	for block: int in [1, 7, 64]:
		same = same and render(sound, 0.5, 63.0, 0.3, block) == reference
	check("the same output at block sizes 1, 7, 64 and 512", same and peak(reference) > 0.1, str(peak(reference)))
	check("offline renders repeat", render(sound, 0.5, 63.0, 0.3) == reference, "")
	var voice := SynthVoice.new()
	voice.set_engine(sound.create_engine())
	var takes: Array[PackedFloat32Array] = []
	for seed: float in [0.0, 0.0, 7.0, 0.0, 7.0, 8.0]:
		var note := voice.get_context()
		note.note_on(60.0, 1.0)
		voice.get_engine().get_parameter("seed").base_value = seed
		voice.get_engine().reset()
		takes.append(voice.process_block(4096, 0.0))
	voice.set_engine(sound.create_engine())
	var unseeded: Array[PackedFloat32Array] = []
	for i in 2:
		var note := voice.get_context()
		note.note_on(60.0, 1.0)
		unseeded.append(voice.process_block(4096, 0.0))
		voice.process_block(4096, 0.0)
	check("unseeded notes differ", unseeded[0] != unseeded[1], "")
	# Past the fade of the note before, a seeded note is the same.
	check("a seed repeats a note", takes[2].slice(500) == takes[4].slice(500) and takes[4].slice(500) != takes[5].slice(500), "")

func test_extremes() -> void:
	var names: Array[String] = ["pitch", "amplitude", "start", "speed", "position", "grain_size", "overlap", "spray", "pitch_spray", "grain_spread"]
	for value: float in [0.0, NAN, INF, -INF, 1.0e9, -1.0e9]:
		var sound := make(wav(sine(4000, 440.0)))
		for name in names:
			sound.set(name, value)
		sound.amplitude = 1.0
		var out := render(sound, 0.2)
		check("every parameter at %s stays finite and bounded" % value, finite(out, 6.0), str(peak(out)))
	var wild := make(wav(noise(4000)), {"speed": 4.0, "overlap": 8.0, "spray": 1.0, "pitch_spray": 24.0, "grain_size": 1.0})
	var lfo := LFO.new()
	lfo.rate = 37.0
	for name in ["position", "grain_size", "speed", "overlap"]:
		var parameter: ModulatedParameter = wild.get(name + "_modulation")
		parameter.source = lfo
		parameter.mod_amount = 1.0e6
	var out := render(wild, 1.0, 127.0)
	check("huge modulation stays finite", finite(out, 6.0), str(peak(out)))
	for frames: int in [1, 2, 10]:
		var values := PackedInt32Array()
		values.resize(frames)
		values.fill(10000)
		for extra: Dictionary in [{}, {"speed": 0.0}, {"speed": -1.0}, {"loop_mode": SynthSampleConfiguration.LOOP_FORWARD, "pitch": 48.0}]:
			out = render(make(wav(values), extra), 0.1)
			check("a file of %d frames %s" % [frames, extra], finite(out), str(peak(out)))
	check("no sample is silence", peak(render(make(null), 0.05)) == 0.0, "")
	check("an empty sample is silence", peak(render(make(AudioStreamWAV.new()), 0.05)) == 0.0, "")

func test_saving_and_addon() -> void:
	var sound := make(wav(noise(8000)), {"speed": 0.5, "position": 0.1, "grain_size": 0.03, "overlap": 3.0, "spray": 0.02,
			"pitch_spray": 1.0, "grain_spread": 0.3})
	var before := render(sound, 0.3)
	ResourceSaver.save(sound, "user://granular.tres")
	var loaded: SynthSampleConfiguration = ResourceLoader.load("user://granular.tres", "", ResourceLoader.CACHE_MODE_IGNORE)
	check("saved and loaded", loaded != null and loaded.granular and loaded.overlap == 3.0 and render(loaded, 0.3) == before, "")
	check("duplicate(true) sounds the same", render(sound.duplicate(true), 0.3) == before, "")
	check("a variation at 0 keeps the grains", render(SynthSoundMutator.mutate(sound, 0.0, 1), 0.3) == before, "")
	var shown := func(config: SynthSampleConfiguration) -> bool:
		for property: Dictionary in config.get_property_list():
			if property.name == "overlap":
				return (property.usage & PROPERTY_USAGE_EDITOR) != 0
		return false
	var off := make(wav(noise(100)), {"granular": false, "overlap": 3.0})
	check("grain settings show only while granular, and keep their values", shown.call(sound) and not shown.call(off) and off.overlap == 3.0, "")
	var relative := SynthSoundMutator.mutate(off, 1.0, 3) as SynthSampleConfiguration
	check("variations leave the grains of a plain sound alone", relative.overlap == 3.0 and relative.speed == 1.0, "")
	var Audition = load("res://addons/godot_synth/audition/audition_player.gd")
	var slow := make(wav(sine(44100, 440.0)), {"speed": 0.5})
	check("the play strip holds a slowed recording to its end", absf(Audition.gate_times(slow).x - 2.05) < 0.01, str(Audition.gate_times(slow)))
	slow.speed = 0.0
	check("and a frozen one not for ever", Audition.gate_times(slow).x < 5.0, str(Audition.gate_times(slow)))
	var layer := SynthLayer.new()
	layer.configuration = make(wav(sine(22050, 440.0)), {"speed": 0.5, "grain_spread": 0.5})
	var layered := SynthLayeredConfiguration.new()
	var one: Array[SynthLayer] = [layer]
	layered.layers = one
	var out := render(layered, 1.2)
	check("as a layer", absi(last_heard(out) - 44100) < 200 and rms(out, 0, 30000) > 0.1, str(last_heard(out)))

# A tone with p_hertz on the given sides.
func tone_file(hertz: float, rate := 44100.0, harmonics := 1, seconds := 2.0, right_only := false) -> AudioStreamWAV:
	var values := PackedInt32Array()
	values.resize(int(seconds * rate))
	for i in values.size():
		var v := 0.0
		for h in range(1, harmonics + 1):
			v += sin(TAU * hertz * h * i / rate + h * h - 1) / h
		values[i] = roundi(8000.0 * v)
	if right_only:
		var silent := PackedInt32Array()
		silent.resize(values.size())
		return wav(silent, int(rate), values)
	return wav(values, int(rate))

# Milliseconds to mix 16 voices for a second, the best of a few runs.
func cost(stream: AudioStreamWAV, values: Dictionary) -> float:
	var best := INF
	for run in 3:
		var sound := make(stream, values)
		sound.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
		var mixer := SynthOfflineMixer.new()
		mixer.init(int(SR))
		var track := mixer.add_track(sound, 16)
		for i in 16:
			mixer.schedule_note(track, 48 + i, 0.5, 0, 88200)
		var began := Time.get_ticks_usec()
		mixer.render(22050)
		best = minf(best, (Time.get_ticks_usec() - began) / 500.0)
	return best

# Lining up may not cost many times what the grains themselves do.
func test_cost() -> void:
	for material: Array in [["a tone", wav(sine(44100, 440.0))], ["noise", wav(noise(44100))]]:
		for size: float in [0.005, 0.02, 0.08]:
			var values := {"speed": 0.5, "overlap": 8.0, "grain_size": size}
			var lined := cost(material[1], values)
			values["spray"] = 0.01
			var scattered := cost(material[1], values)
			check("lining up %s in grains of %s s costs within reason" % [material[0], size], lined < 3.0 * scattered,
					"%.0f ms/s against %.0f ms/s with spray" % [lined, scattered])

# Level in windows of 50 ms against a level, lowest and highest, in dB.
func span(s: PackedFloat32Array, from: int, to: int, reference: float) -> Array[float]:
	var lowest := INF
	var highest := -INF
	for at in range(from, to - 2204, 2205):
		var level := db(rms(s, at, at + 2205), reference)
		lowest = minf(lowest, level)
		highest = maxf(highest, level)
	return [lowest, highest]

func test_inside_the_file() -> void:
	var stream := wav(sine(44100, 440.0))
	var reference := 12000.0 / SCALE / sqrt(2.0)
	for size: float in [0.005, 0.01, 0.02, 0.08]:
		var out := render(make(stream, {"speed": 0.0, "start": 1.0, "grain_size": size}), 1.0)
		var found := span(out, 4410, 44100, reference)
		check("frozen at the end with grains of %s s" % size, found[0] > -1.5 and found[1] < 1.5, "%.1f to %.1f dB" % found)
	var slow := render(make(stream, {"speed": 0.25, "start": 0.9, "grain_size": 0.005}), 0.5)
	var tail := db(rms(slow, 17640 - 1100, 17640 - 200), reference)
	check("a slowed note is heard to its end", tail > -3.0, "%.1f dB" % tail)
	for frames: int in [100, 200, 400]:
		var out := render(make(wav(sine(frames, 44100.0 / 50.0)), {"speed": 0.0}), 0.5)
		var plain := rms(render(make(wav(sine(frames, 44100.0 / 50.0)), {"granular": false, "loop_mode": SynthSampleConfiguration.LOOP_FORWARD}), 0.5), 4410)
		check("a file of %d frames frozen stays" % frames, db(rms(out, 11025), plain) > -6.0, "%.1f dB" % db(rms(out, 11025), plain))

# A note whose speed is set at the top of a wave, the first after frame `after`:
# at a zero crossing a cut could not be heard. "frame" says where it was.
func changed(values: Dictionary, speed: float, after: int, length: int, off: int, envelope := false) -> Dictionary:
	var sound := make(wav(sine(44100, 440.0)), values)
	if envelope:
		sound.amplitude_modulation.source = ADSR.new()
	var at := after
	var out := PackedFloat32Array()
	for pass_number in 2:
		var mixer := SynthOfflineMixer.new()
		mixer.init(int(SR))
		var track := mixer.add_track(sound, 1)
		mixer.schedule_note(track, 60.0, 1.0, 0, off)
		if pass_number == 1:
			mixer.schedule_parameter(track, "speed", speed, at)
		out = PackedFloat32Array()
		for v: Vector2 in mixer.render(length):
			out.append(v.x)
		if pass_number == 0:
			for i in range(after, after + 200):
				if absf(out[i]) > absf(out[at]):
					at = i
	return {"out": out, "frame": at}

func test_uneven_end() -> void:
	# A file that stops in the middle of a wave: grains that reach it fade.
	var values := PackedInt32Array()
	values.resize(22050)
	for i in values.size():
		values[i] = roundi(12000.0 * cos(TAU * 440.0 * (i - values.size() + 1) / SR))
	# Frozen at the end, then pitched up: sounding grains read on past the file.
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	var track := mixer.add_track(make(wav(values), {"speed": 0.0, "start": 1.0, "grain_size": 0.1}), 1)
	mixer.schedule_note(track, 60.0, 1.0, 0, 30000)
	mixer.schedule_parameter(track, "pitch", 12.0, 11025)
	var out := PackedFloat32Array()
	for v: Vector2 in mixer.render(22050):
		out.append(v.x)
	check("no click where grains meet an end that is not zero", largest_step(out) < 2.0 * 12000.0 / SCALE * TAU * 880.0 / SR,
			"%.2f times the sine's an octave up" % (largest_step(out) / (12000.0 / SCALE * TAU * 880.0 / SR)))

func test_speed_changes() -> void:
	for case: Array in [["from frozen at the start to backwards", {"speed": 0.0}, -0.5],
			["from frozen at the end to forwards", {"speed": 0.0, "start": 1.0}, 1.0]]:
		var found := changed(case[1], case[2], 11025, 22050, 22050)
		var out: PackedFloat32Array = found.out
		var at: int = found.frame
		check("no click " + case[0], steps(out) < 2.0 and absf(out[at - 1]) > 0.1, "%.2f times the sine's" % steps(out))
		check("and the note ends " + case[0], last_heard(out) < at + 500, str(last_heard(out)))
	for envelope: bool in [false, true]:
		var after := int(6.0 * SR)
		var found := changed({"one_shot": true, "speed": 0.05}, 0.0, after, after + 22050, 4410, envelope)
		var out: PackedFloat32Array = found.out
		var at: int = found.frame
		check("no click when a one_shot released long ago is frozen%s" % (", with an envelope" if envelope else ""),
				steps(out) < 2.0 and absf(out[at - 1]) > 0.1, "%.2f times the sine's" % steps(out))
		check("and it ends%s" % (", with an envelope" if envelope else ""), last_heard(out) < at + 2205, str(last_heard(out) - at))

# The limits the docs give for low tones, at every speed.
func test_limits() -> void:
	for case: Array in [[0.005, 200.0], [0.01, 110.0], [0.02, 50.0], [0.08, 40.0]]:
		# One second holds whole periods.
		var sound := make(tone_file(case[1], 44100.0, 1, 1.0), {"loop_mode": SynthSampleConfiguration.LOOP_FORWARD})
		var plain := tone(render(sound, 1.2), case[1], 8820, 44100)
		sound.grain_size = case[0]
		var worst := 0.0
		var at := 0.0
		for speed: float in [0.0, 0.25, 0.5, 0.8, 1.25, 2.0, -0.5, -1.0]:
			sound.speed = speed
			# Frozen away from the start of the file, where a grain can move either way.
			sound.start = 0.3 if speed == 0.0 else 0.0
			var kept := db(tone(render(sound, 1.2), case[1], 8820, 44100), plain)
			if absf(kept) > absf(worst):
				worst = kept
				at = speed
		check("a %d Hz tone in grains of %s s at any speed" % [case[1], case[0]], absf(worst) < 1.0, "%.1f dB at speed %s" % [worst, at])

func test_low_and_sides() -> void:
	for hertz: float in [40.0, 55.0, 70.0, 82.0]:
		var stream := tone_file(hertz)
		var plain := render(make(stream, {"granular": false}), 1.8)
		var out := render(make(stream, {"speed": 0.5}), 1.8)
		var kept := db(tone(out, hertz, 8820, 66150), tone(plain, hertz, 8820, 66150))
		check("a %d Hz tone at speed 0.5" % hertz, absf(kept) < 1.0, "%.1f dB of its own frequency" % kept)
		var frozen := render(make(stream, {"speed": 0.0, "start": 0.2}), 1.5)
		var found := span(frozen, 8820, 66150, rms(plain, 4410, 70560))
		check("a %d Hz tone frozen" % hertz, found[0] > -1.0 and found[1] < 1.0, "%.1f to %.1f dB" % found)
	# Short grains, one after another: no drift from rounding to whole frames.
	for hertz: float in [220.0, 440.0]:
		var stream := tone_file(hertz)
		var short := render(make(stream, {"speed": 0.5, "grain_size": 0.01}), 1.8)
		var kept := db(tone(short, hertz, 8820, 66150), tone(render(make(stream, {"granular": false}), 1.8), hertz, 8820, 66150))
		check("the pitch of %d Hz stays exact in short grains" % hertz, absf(kept) < 0.5, "%.1f dB" % kept)
	var deep := tone_file(55.0, 44100.0, 8)
	var out := render(make(deep, {"speed": 0.5}), 1.8)
	var kept := db(tone(out, 55.0, 8820, 66150), tone(render(make(deep, {"granular": false}), 1.8), 55.0, 8820, 66150))
	check("a 55 Hz tone with harmonics keeps its fundamental", absf(kept) < 1.0, "%.1f dB" % kept)
	var sided := tone_file(180.0, 44100.0, 1, 2.0, true)
	var both := stereo(make(sided, {"speed": 0.5}), 1.8)
	var right := PackedFloat32Array()
	for v in both:
		right.append(v.y)
	var found := span(right, 4410, 66150, 8000.0 / SCALE / sqrt(2.0))
	check("a tone only on the right side", found[0] > -1.0 and found[1] < 1.0, "%.1f to %.1f dB" % found)
	for case: Array in [[2000.0, 8000.0], [5512.0, 22050.0], [5000.0, 44100.0], [11025.0, 44100.0]]:
		var stream := tone_file(case[0], case[1])
		var high := render(make(stream, {"speed": 0.5}), 1.8)
		var level := db(rms(high, 4410, 66150), rms(render(make(stream, {"granular": false}), 1.8), 4410, 66150))
		check("a %d Hz tone in a %d Hz file" % case, absf(level) < 1.5, "%.1f dB" % level)

func test_unheld() -> void:
	var stream := wav(sine(44100, 440.0))
	var sound := make(stream, {"one_shot": true})
	sound.amplitude_modulation.source = ADSR.new()
	sound.amplitude_modulation.source.release = 0.05
	var lfo := LFO.new()
	lfo.rate = 0.5
	sound.speed_modulation.source = lfo
	sound.speed_modulation.mod_amount = 0.5
	var out := render(sound, 4.0, 60.0, 0.3)
	check("a one_shot with a modulated speed obeys note-off", last_heard(out) > 11025 and last_heard(out) < 22050, str(last_heard(out)))
	sound.speed_modulation.mod_amount = 0.0
	out = render(sound, 2.0, 60.0, 0.3)
	check("a speed source with no amount is no modulation", absi(last_heard(out) - 44100) < 300, str(last_heard(out)))
	var full := PackedInt32Array()
	full.resize(44100)
	for i in 44100:
		full[i] = roundi(12000.0 * cos(TAU * 440.0 * i / SR))
	for case: Array in [["position", {"position": 0.5}], ["spray", {"spray": 0.05}]]:
		var begun := render(make(wav(full), case[1]), 0.1)
		check("a note with %s fades in from its first sample" % case[0],
				absf(begun[0]) < 0.005 and largest_step(begun) < 0.05 and peak(begun) > 0.2, "%.4f, step %.4f" % [begun[0], largest_step(begun)])
	# 300 Hz in the first half, 1000 Hz in the loop that is the second.
	var values := sine(22050, 300.0)
	values.append_array(sine(22050, 1000.0))
	for start: float in [0.0, 1.0]:
		var looped := render(make(wav(values), {"loop_mode": SynthSampleConfiguration.LOOP_FORWARD, "loop_begin": 22050,
				"speed": -1.0, "start": start}), 2.0)
		check("backwards it stays in a loop that begins inside the file, start %s" % start,
				absf(strongest(looped, 66150) - 1000.0) <= 30.0, "%.0f Hz" % strongest(looped, 66150))

func _initialize() -> void:
	test_coherent()
	test_time_and_pitch()
	test_lined_up()
	test_freeze()
	test_backwards_and_ends()
	test_level_and_scatter()
	test_stereo()
	test_clicks_and_voices()
	test_repeats()
	test_extremes()
	test_saving_and_addon()
	test_inside_the_file()
	test_uneven_end()
	test_speed_changes()
	test_low_and_sides()
	test_limits()
	test_unheld()
	test_cost()
	print("test_granular: %d failed" % failures.size())
	quit(0 if failures.is_empty() else 1)
