extends SceneTree
# Sample engine: exact samples, pitch, formats against Godot's decoding, loops,
# one_shot, reverse, start, ends and clicks, voices, block sizes, glide, bad files,
# layers, saving and cue patches.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sample_engine.gd
# Exits with code 0 when every check passes, 1 otherwise.

const SR := 44100.0
const SCALE := 32767.0 # As Godot plays 16 bit.
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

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

# i-th frame is i + 1, so that every frame can be told apart.
func counting(n: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(n)
	for i in n:
		out[i] = (i + 1) * 100
	return out

# A sine that starts and ends at zero.
func sine(n: int, cycles: float, peak := 20000.0) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(n)
	for i in n:
		out[i] = roundi(peak * sin(TAU * cycles * i / (n - 1)))
	return out

# A sound that only plays the file: no envelope on the amplitude.
func make(stream: AudioStreamWAV, values := {}) -> SynthSampleConfiguration:
	var sound := SynthSampleConfiguration.new()
	sound.sample = stream
	sound.amplitude_modulation.source = null
	sound.amplitude_modulation.mod_type = 0
	for key: String in values:
		sound.set(key, values[key])
	return sound

func render(sound: SynthConfiguration, note := 60.0, seconds := 0.1, release_at := -1.0, block := 512, rate := SR) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, note, 1.0, seconds, release_at, rate, block)

# The output as the file's numbers.
func frames(samples: PackedFloat32Array, n: int, from := 0) -> Array:
	var out := []
	for i in range(from, from + n):
		out.append(roundi(samples[i] * SCALE / 100.0))
	return out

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

func rms(s: PackedFloat32Array, from: int, to: int) -> float:
	var sum := 0.0
	for i in range(from, to):
		sum += s[i] * s[i]
	return sqrt(sum / (to - from))

func largest_step(s: PackedFloat32Array, from := 1, to := -1) -> float:
	var largest := 0.0
	for i in range(maxi(from, 1), s.size() if to < 0 else to):
		largest = maxf(largest, absf(s[i] - s[i - 1]))
	return largest

# The frequency from the rising zero crossings.
func frequency(s: PackedFloat32Array, from: int, to: int) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i in range(from + 1, to):
		if s[i - 1] < 0.0 and s[i] >= 0.0:
			last = i - 1 + s[i - 1] / (s[i - 1] - s[i])
			if first < 0.0:
				first = last
			else:
				count += 1
	return count * SR / (last - first) if count > 0 else 0.0

func test_exact() -> void:
	var values := PackedInt32Array()
	var random := RandomNumberGenerator.new()
	random.seed = 7
	for i in 3000:
		values.append(random.randi_range(-32768, 32767))
	values[0] = 0
	values[2999] = 0
	var out := render(make(wav(values)))
	var worst := 0.0
	var expected := PackedFloat32Array()
	for i in 3000:
		expected.append(clampf(values[i] / SCALE, -1.0, 1.0))
		worst = maxf(worst, absf(out[i] - expected[i]))
	check("exact samples at the root note", worst == 0.0 and last_heard(out) == 2998, "worst %s, last heard %d" % [worst, last_heard(out)])
	var quiet := render(make(wav(values), {"amplitude": 0.5}))
	check("amplitude scales them", absf(quiet[1000] - out[1000] * 0.5) < 1.0e-7, str(quiet[1000]))
	var other := render(make(wav(values), {"root_note": 72}), 72.0)
	check("root_note is where the file has its own speed", other.slice(0, 3000) == out.slice(0, 3000), str(other[100]))

func test_pitch() -> void:
	var n := 44100
	var sound := make(wav(sine(n, 440.0, 16000.0)))
	for case: Array in [[60.0, 440.0, n], [72.0, 880.0, n / 2], [48.0, 220.0, n * 2], [67.0, 440.0 * pow(2.0, 7.0 / 12.0), int(n / pow(2.0, 7.0 / 12.0))]]:
		var out := render(sound, case[0], 2.5)
		var length: int = case[2]
		var measured := frequency(out, 500, mini(length - 500, 30000))
		var level := rms(out, 500, mini(length - 500, 30000)) / (16000.0 / SCALE / sqrt(2.0))
		check("note %d: pitch and level" % case[0], absf(measured / case[1] - 1.0) < 0.001 and absf(level - 1.0) < 0.01,
				"%.2f Hz, level %.4f" % [measured, level])
		check("note %d: the file's length" % case[0], absi(last_heard(out) - length) < 8, "%d of %d" % [last_heard(out), length])
	var shifted := render(make(wav(sine(n, 440.0)), {"pitch": 12.0}), 60.0, 0.6)
	check("pitch parameter in semitones", absf(frequency(shifted, 500, 20000) - 880.0) < 1.0, str(frequency(shifted, 500, 20000)))

func test_rates() -> void:
	for rate: int in [22050, 48000]:
		var out := render(make(wav(sine(rate, 440.0), rate)), 60.0, 1.2)
		var measured := frequency(out, 500, 40000)
		check("a %d Hz file" % rate, absf(measured - 440.0) < 0.5 and absi(last_heard(out) - 44100) < 8,
				"%.2f Hz, %d frames" % [measured, last_heard(out)])
	var host := render(make(wav(sine(44100, 440.0))), 60.0, 1.2, -1.0, 512, 48000.0)
	check("a 48000 Hz output", absi(last_heard(host) - 48000) < 8, str(last_heard(host)))

# What Godot's own playback gives, without its delay of two frames.
func godot_plays(stream: AudioStreamWAV, n: int) -> PackedVector2Array:
	var playback := stream.instantiate_playback()
	playback.start(0.0)
	var mixed := playback.mix_audio(AudioServer.get_mix_rate() / stream.mix_rate, n + 2)
	return mixed.slice(2)

func test_formats() -> void:
	var rate := int(AudioServer.get_mix_rate())
	var random := RandomNumberGenerator.new()
	random.seed = 3
	var n := 12000
	var l := PackedInt32Array()
	var r := PackedInt32Array()
	for i in n:
		l.append(clampi(roundi(12000.0 * sin(i * 0.05)) + random.randi_range(-2000, 2000), -32768, 32767))
		r.append(clampi(roundi(9000.0 * sin(i * 0.017)) + random.randi_range(-3000, 3000), -32768, 32767))
	l[n - 1] = 0
	r[n - 1] = 0
	for stereo: bool in [false, true]:
		var path := "user://sample_format.wav"
		wav(l, rate, r if stereo else PackedInt32Array()).save_to_wav(path)
		var bytes := FileAccess.get_file_as_bytes(path)
		var streams := {"16 bit": AudioStreamWAV.load_from_buffer(bytes, {"compress/mode": 0}),
				"IMA ADPCM": AudioStreamWAV.load_from_buffer(bytes, {"compress/mode": 1}),
				"QOA": AudioStreamWAV.load_from_buffer(bytes, {"compress/mode": 2})}
		var eight := AudioStreamWAV.new()
		eight.format = AudioStreamWAV.FORMAT_8_BITS
		eight.mix_rate = rate
		eight.stereo = stereo
		var small := PackedByteArray()
		for i in n:
			small.append((l[i] >> 8) & 255)
			if stereo:
				small.append((r[i] >> 8) & 255)
		eight.data = small
		streams["8 bit"] = eight
		var wanted_formats := {"8 bit": 0, "16 bit": 1, "IMA ADPCM": 2, "QOA": 3}
		for name: String in streams:
			var stream: AudioStreamWAV = streams[name]
			var theirs := godot_plays(stream, n - 100)
			var ours := SynthOfflineRenderer.render_note_stereo(make(stream), 60.0, 1.0, 0.4, -1.0, rate)
			var worst := 0.0
			var heard := 0.0
			for i in n - 100:
				worst = maxf(worst, maxf(absf(ours[i].x - clampf(theirs[i].x, -1.0, 1.0)), absf(ours[i].y - clampf(theirs[i].y, -1.0, 1.0))))
				heard = maxf(heard, absf(ours[i].x))
			check("%s %s decodes as Godot does" % [name, "stereo" if stereo else "mono"],
					stream.format == wanted_formats[name] and worst < 1.0e-4 and heard > 0.3, "worst %s, peak %.3f" % [worst, heard])

func test_stereo() -> void:
	var l := sine(8000, 50.0)
	var r := sine(8000, 130.0, 8000.0)
	var sound := make(wav(l, 44100, r))
	var out := SynthOfflineRenderer.render_note_stereo(sound, 60.0, 1.0, 0.1)
	var ok := true
	for i in 4000:
		ok = ok and absf(out[i].x - l[i] / SCALE) < 1.0e-7 and absf(out[i].y - r[i] / SCALE) < 1.0e-7
	check("a stereo file gives a stereo voice", ok, str(out[1000]))
	var mono := render(sound)
	check("its mono mix", absf(mono[1000] - 0.5 * (l[1000] + r[1000]) / SCALE) < 1.0e-6, str(mono[1000]))
	check("is_stereo() follows the file", sound.create_engine().get_class() == "SynthSampleEngine", "")

func looped(n: int, mode: int, begin: int, end: int, values := {}) -> Array:
	var stream := wav(counting(n))
	var all := values.duplicate()
	all.merge({"loop_mode": mode, "loop_begin": begin, "loop_end": end})
	return frames(render(make(stream, all), 60.0, 40.0 / SR), 24)

func test_loops() -> void:
	var forward := SynthSampleConfiguration.LOOP_FORWARD
	var pingpong := SynthSampleConfiguration.LOOP_PINGPONG
	var cases := [
		["forward loop", looped(10, forward, 3, 7), [1, 2, 3, 4, 5, 6, 7, 8, 5, 6, 7, 8, 5, 6, 7, 8, 5, 6, 7, 8, 5, 6, 7, 8]],
		["ping-pong loop", looped(10, pingpong, 3, 7), [1, 2, 3, 4, 5, 6, 7, 8, 7, 6, 5, 4, 5, 6, 7, 8, 7, 6, 5, 4, 5, 6, 7, 8]],
		["forward to the end of the file", looped(6, forward, 2, 0), [1, 2, 3, 4, 5, 6, 3, 4, 5, 6, 3, 4, 5, 6, 3, 4, 5, 6, 3, 4, 5, 6, 3, 4]],
		["ping-pong to the end of the file", looped(5, pingpong, 2, 99), [1, 2, 3, 4, 5, 5, 4, 3, 3, 4, 5, 5, 4, 3, 3, 4, 5, 5, 4, 3, 3, 4, 5, 5]],
		["a loop of one frame", looped(6, forward, 2, 3), [1, 2, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4]],
		["begin at or after end is no loop", looped(6, forward, 5, 3), [1, 2, 3, 4, 5, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
		["reverse with a forward loop", [], []],
	]
	for case: Array in cases:
		var wanted: Array = case[2]
		var got: Array = case[1]
		if wanted.is_empty():
			# The frames 95 to 98 of the file (counted from 1), met from the other side.
			var out := frames(render(make(wav(counting(100)), {"loop_mode": forward, "loop_begin": 93, "loop_end": 97, "reverse": true}), 60.0, 0.01), 12, 90)
			check(case[0], out == [98, 97, 96, 95, 98, 97, 96, 95, 98, 97, 96, 95], str(out))
			continue
		# The end fade takes the last 44 samples of a file that ends above zero.
		if case[0] == "begin at or after end is no loop":
			check(case[0], got.slice(6) == wanted.slice(6), str(got))
		else:
			check(case[0], got == wanted, str(got))
	var turned := frames(render(make(wav(counting(100)), {"loop_mode": pingpong, "loop_begin": 93, "loop_end": 97, "reverse": true}), 60.0, 0.01), 12, 90)
	check("reverse with a ping-pong loop", turned == [98, 97, 96, 95, 94, 95, 96, 97, 98, 97, 96, 95], str(turned))
	var file_loop := wav(counting(10))
	file_loop.loop_mode = AudioStreamWAV.LOOP_BACKWARD
	file_loop.loop_begin = 3
	file_loop.loop_end = 7
	var back := frames(render(make(file_loop), 60.0, 40.0 / SR), 20)
	check("a backward loop of the file", back == [1, 2, 3, 4, 5, 6, 7, 8, 7, 6, 5, 8, 7, 6, 5, 8, 7, 6, 5, 8], str(back))
	# Godot's own frames for the same file and points, past its two frames of delay.
	var rate := int(AudioServer.get_mix_rate())
	for mode: int in [AudioStreamWAV.LOOP_FORWARD, AudioStreamWAV.LOOP_PINGPONG]:
		var stream := wav(sine(1000, 3.0), rate)
		stream.loop_mode = mode
		stream.loop_begin = 101
		stream.loop_end = 737
		var theirs := godot_plays(stream, 6000)
		var ours := SynthOfflineRenderer.render_note(make(stream), 60.0, 1.0, 0.15, -1.0, rate)
		var worst := 0.0
		for i in 6000:
			worst = maxf(worst, absf(ours[i] - theirs[i].x))
		check("From File loop mode %d plays what Godot does" % mode, worst < 1.0e-4, "worst %s" % worst)
		var off := render(make(stream, {"loop_mode": SynthSampleConfiguration.LOOP_OFF}), 60.0, 0.1)
		check("Off over the file's loop %d" % mode, last_heard(off) < 1000, str(last_heard(off)))
	# A sine whose loop is whole periods: no step at the seam, pitched or not.
	var period := 100
	var values := PackedInt32Array()
	for i in 2000:
		values.append(roundi(20000.0 * sin(TAU * i / period)))
	# What follows the loop in the file is never heard, nor read across the seam.
	var spoiled := values.duplicate()
	for i in range(1501, 2000):
		spoiled[i] = 30000
	for note: float in [60.0, 63.3, 72.0]:
		var out := render(make(wav(spoiled), {"loop_mode": forward, "loop_begin": 500, "loop_end": 1500}), note, 0.5)
		var smooth := 20000.0 / SCALE * TAU / period * pow(2.0, (note - 60.0) / 12.0)
		check("no step at the loop seam, note %s" % note, largest_step(out) < smooth * 1.05 and rms(out, 15000, 20000) > 0.3,
				"%.5f against %.5f" % [largest_step(out), smooth])
	# Rates far above the loop's length, and loops of a few frames.
	for length: int in [1, 2, 3]:
		var out := render(make(wav(sine(50, 2.0)), {"loop_mode": pingpong, "loop_begin": 10, "loop_end": 10 + length, "pitch": 48.0}), 127.0, 0.05)
		var finite := true
		for v in out:
			finite = finite and is_finite(v) and absf(v) <= 1.0
		check("a loop of %d frames at a high rate" % length, finite, str(peak(out)))
	var beyond := render(make(wav(sine(1000, 10.0)), {"loop_mode": forward, "loop_begin": 100, "loop_end": 200, "start": 0.9}), 60.0, 0.1)
	check("a note that starts beyond the loop plays the loop", peak(beyond.slice(3000)) > 0.3, str(peak(beyond.slice(3000))))

func test_release_and_one_shot() -> void:
	var stream := wav(sine(44100, 441.0))
	var sound := SynthSampleConfiguration.new()
	sound.sample = stream
	var out := render(sound, 60.0, 1.0, 0.2)
	check("note-off releases", last_heard(out) > int(0.2 * SR) and last_heard(out) < int(0.27 * SR), str(last_heard(out)))
	sound.one_shot = true
	out = render(sound, 60.0, 1.2, 0.2)
	check("one_shot plays to the end after a note-off", absi(last_heard(out) - 44100) < 100 and rms(out, 30000, 40000) > 0.3,
			str(last_heard(out)))
	sound.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
	out = render(sound, 60.0, 1.5, 0.2)
	check("one_shot does not loop", last_heard(out) < 44100, str(last_heard(out)))
	var long := SynthSampleConfiguration.new()
	long.sample = wav(sine(int(SR) * 7, 700.0))
	long.one_shot = true
	out = render(long, 60.0, 7.5, 0.1)
	check("one_shot longer than the release limit", rms(out, int(6.5 * SR), int(6.8 * SR)) > 0.3, str(last_heard(out)))
	var layer := SynthLayer.new()
	layer.configuration = long
	var layered := SynthLayeredConfiguration.new()
	var one: Array[SynthLayer] = [layer]
	layered.layers = one
	out = render(layered, 60.0, 7.5, 0.1)
	check("and as a layer", rms(out, int(6.5 * SR), int(6.8 * SR)) > 0.3, str(last_heard(out)))
	# A hit: an envelope without sustain still ends a one-shot.
	var envelope: ADSR = long.amplitude_modulation.source
	envelope.decay = 0.2
	envelope.sustain_level = 0.0
	out = render(long, 60.0, 1.0, 0.05)
	check("one_shot follows a decaying envelope", last_heard(out) > int(0.15 * SR) and last_heard(out) < int(0.25 * SR), str(last_heard(out)))

func test_reverse_and_start() -> void:
	var values := sine(4000, 7.25)
	var out := render(make(wav(values), {"reverse": true}), 60.0, 0.1)
	var ok := true
	for i in range(100, 3800):
		ok = ok and absf(out[i] - values[3999 - i] / SCALE) < 1.0e-6
	check("reverse plays the file backwards", ok and last_heard(out) < 4000, str(last_heard(out)))
	check("and fades in from mid-wave", out[0] == 0.0 and largest_step(out) < 0.04, "%s %s" % [out[0], largest_step(out)])
	out = render(make(wav(values), {"start": 0.5}), 60.0, 0.1)
	ok = true
	for i in range(100, 1800):
		ok = ok and absf(out[i] - values[2000 + i] / SCALE) < 1.0e-6
	check("start begins inside the file", ok and last_heard(out) < 2000, str(last_heard(out)))
	var whole := PackedInt32Array()
	whole.resize(4000)
	whole.fill(20000)
	var cut := render(make(wav(whole), {"start": 0.5}), 60.0, 0.1)
	check("start fades in over a millisecond", cut[0] == 0.0 and largest_step(cut) < 0.02, "%s %s" % [cut[0], largest_step(cut)])
	check("a file that ends above zero fades out", cut[1999] < 0.001 and largest_step(cut) < 0.02 and cut[1900] > 0.6, str(cut[1999]))
	var plain := render(make(wav(whole)), 60.0, 0.1)
	check("at start 0 the file's first sample is heard", absf(plain[0] - 20000.0 / SCALE) < 1.0e-6, str(plain[0]))
	var fast := render(make(wav(whole)), 84.0, 0.1)
	check("the end fade is 1 ms of output at any pitch", largest_step(fast, 2) < 0.02, str(largest_step(fast, 2)))
	var by_velocity := make(wav(values))
	var from: ModulatedParameter = by_velocity.start_modulation
	from.source = VelocityModSource.new()
	from.mod_amount = 0.5
	var moved := SynthOfflineRenderer.render_note(by_velocity, 60.0, 1.0, 0.1)
	check("start takes modulation", last_heard(moved) < 2100, str(last_heard(moved)))

func test_end_and_voices() -> void:
	var voice := SynthVoice.new()
	voice.set_engine(make(wav(sine(4410, 44.0))).create_engine())
	var note := voice.get_context()
	note.note_on(60.0, 1.0)
	voice.process_block(2048, 0.0)
	var during := voice.is_active()
	voice.process_block(4096, 2048.0 / SR)
	check("the end of the file frees the voice", during and not voice.is_active() and note.is_note_finished(),
			"%s then %s" % [during, voice.is_active()])

# Two notes on one voice, the second p_at frames in.
func two_notes(sound: SynthConfiguration, second: int, at: int, total: int) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	var track := mixer.add_track(sound, 1)
	mixer.schedule_note(track, 60.0, 1.0, 0, total)
	mixer.schedule_note(track, second, 1.0, at, total)
	var out := PackedFloat32Array()
	for v: Vector2 in mixer.render(total):
		out.append(v.x)
	return out

func test_stealing() -> void:
	var whole := PackedInt32Array()
	whole.resize(44100)
	for i in 44100:
		whole[i] = roundi(16000.0 * sin(TAU * i / 200.0))
	for stereo: bool in [false, true]:
		var out := two_notes(make(wav(whole, 44100, whole if stereo else PackedInt32Array())), 60, 2050, 4000)
		var smooth := 16000.0 / SCALE * TAU / 200.0
		check("a stolen %s note fades" % ("stereo" if stereo else "mono"), largest_step(out) < smooth * 2.5 and peak(out.slice(3000)) > 0.3,
				"%.5f against %.5f" % [largest_step(out), smooth])

func test_blocks_and_glide() -> void:
	var values := sine(30000, 300.0)
	var sound := SynthSampleConfiguration.new()
	sound.sample = wav(values)
	sound.loop_mode = SynthSampleConfiguration.LOOP_PINGPONG
	sound.loop_begin = 1000
	sound.loop_end = 9000
	var wobble: ModulatedParameter = sound.pitch_modulation
	var lfo := LFO.new()
	lfo.rate = 9.0
	wobble.source = lfo
	wobble.mod_amount = 3.0
	var reference := render(sound, 64.0, 0.5, 0.3, 512)
	var same := true
	for block: int in [1, 7, 64]:
		same = same and render(sound, 64.0, 0.5, 0.3, block) == reference
	check("the same output at block sizes 1, 7, 64 and 512", same and peak(reference) > 0.3, str(peak(reference)))
	# The loop is 101 frames with the same first and last: its period is 100.
	var looping := make(wav(sine(101, 1.0)), {"loop_mode": SynthSampleConfiguration.LOOP_FORWARD})
	looping.voice_mode = SynthConfiguration.VOICE_MONO
	looping.glide_time = 0.5
	looping.glide_mode = SynthConfiguration.GLIDE_ALWAYS
	var out := two_notes(looping, 72, 4410, 48510).slice(4410)
	var early := frequency(out, 500, 5000)
	var late := frequency(out, 30000, 40000)
	check("glide slides the pitch", early < late * 0.75 and absf(late - 2.0 * SR / 101.0) < 10.0, "%.1f then %.1f Hz" % [early, late])

func test_bad_and_saving() -> void:
	var empty := AudioStreamWAV.new()
	for case: Array in [["no sample", null], ["an empty sample", empty]]:
		var out := render(make(case[1]), 60.0, 0.05)
		check(case[0] + " is silence", peak(out) == 0.0, str(peak(out)))
	var broken := AudioStreamWAV.new()
	broken.format = AudioStreamWAV.FORMAT_QOA
	broken.data = PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17])
	check("a broken QOA file is silence", peak(render(make(broken), 60.0, 0.05)) == 0.0, "")
	# A real file whose frame claims more samples than it holds, or more than a frame can.
	var path := "user://sample_broken.wav"
	wav(sine(12000, 9.0)).save_to_wav(path)
	var real := AudioStreamWAV.load_from_buffer(FileAccess.get_file_as_bytes(path), {"compress/mode": 2})
	for case: Array in [[12, 0xff, 0xff], [14, 0x00, 0x04], [12, 0x14, 0x01]]:
		var bytes := real.data
		bytes[case[0]] = case[1]
		bytes[case[0] + 1] = case[2]
		var bad := AudioStreamWAV.new()
		bad.format = AudioStreamWAV.FORMAT_QOA
		bad.data = bytes
		check("a QOA frame with wrong numbers %s is silence" % [case], peak(render(make(bad), 60.0, 0.05)) == 0.0, "")
	var cut_off := AudioStreamWAV.new()
	cut_off.format = AudioStreamWAV.FORMAT_QOA
	cut_off.data = real.data.slice(0, real.data.size() - 100)
	check("a cut off QOA file plays what is whole", peak(render(make(cut_off), 60.0, 0.05)) > 0.3, "")
	var voice := SynthVoice.new()
	voice.set_engine(make(empty).create_engine())
	var note := voice.get_context()
	note.note_on(60.0, 1.0)
	voice.process_block(2048, 0.0)
	check("a note of an empty sample ends", note.is_note_finished() and not voice.is_active(), str(note.is_note_finished()))

	var sound := make(wav(sine(2000, 5.0)), {"root_note": 48, "loop_mode": SynthSampleConfiguration.LOOP_PINGPONG,
			"loop_begin": 10, "loop_end": 900, "reverse": true, "start": 0.25, "pitch": 2.0})
	var before := render(sound, 55.0, 0.1)
	var copy: SynthSampleConfiguration = sound.duplicate(true)
	check("duplicate(true) sounds the same", render(copy, 55.0, 0.1) == before, "")
	ResourceSaver.save(sound, "user://sample_embedded.tres")
	var loaded: SynthSampleConfiguration = ResourceLoader.load("user://sample_embedded.tres", "", ResourceLoader.CACHE_MODE_IGNORE)
	check("saved with an embedded sample", loaded != null and render(loaded, 55.0, 0.1) == before and loaded.root_note == 48, "")
	ResourceSaver.save(sound.sample, "user://sample_data.res")
	sound.sample = load("user://sample_data.res")
	ResourceSaver.save(sound, "user://sample_external.tres")
	loaded = ResourceLoader.load("user://sample_external.tres", "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
	var text := FileAccess.get_file_as_string("user://sample_external.tres")
	check("saved with an external sample", loaded != null and render(loaded, 55.0, 0.1) == before and "sample_data.res" in text, "")

func cue(source: String, catalog: CueCatalog) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var result: Dictionary = RendererScript.render(source, {"duration_cycles": 1.0, "tail_sec": 0.2, "sample_rate": int(SR)}, catalog)
	if not bool(result["ok"]):
		check("cue renders", false, str(result["diagnostics"]))
		return out
	for v: Vector2 in result["frames"]:
		out.append(v.x)
	return out

func test_addon() -> void:
	var sound := SynthSampleConfiguration.new()
	sound.sample = wav(sine(88200, 100.0))
	var Audition = load("res://addons/godot_synth/audition/audition_player.gd")
	check("the play strip holds a recording to its end", absf(Audition.gate_times(sound).x - 2.05) < 0.01, str(Audition.gate_times(sound)))
	var varied := SynthSoundMutator.mutate(sound, 1.0, 4) as SynthSampleConfiguration
	check("variations keep the recording", varied != null and varied.sample == sound.sample, str(varied))
	var Bake = load("res://addons/godot_synth/bake/synth_bake.gd")
	var baked = Bake.new()
	baked.source = sound
	var before: String = baked.get_source_hash()
	var other := sine(88200, 101.0)
	sound.sample = wav(other)
	check("a bake sees new sample data", before != "" and baked.get_source_hash() != before, "")

func test_layer_and_catalog() -> void:
	var low := SynthLayer.new()
	low.configuration = make(wav(sine(44100, 200.0)))
	low.key_high = 59
	var high := SynthLayer.new()
	high.configuration = make(wav(sine(44100, 1000.0)), {"root_note": 72})
	high.key_low = 60
	var layered := SynthLayeredConfiguration.new()
	var both: Array[SynthLayer] = [low, high]
	layered.layers = both
	var under := frequency(render(layered, 48.0, 0.5), 500, 20000)
	var over := frequency(render(layered, 72.0, 0.5), 500, 20000)
	check("layers give key ranges", absf(under - 100.0) < 0.5 and absf(over - 1000.0) < 1.0, "%.1f and %.1f Hz" % [under, over])

	var patch := SynthSampleConfiguration.new()
	patch.sample = wav(sine(44100, 440.0))
	patch.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
	ResourceSaver.save(patch, "res://test_sample_patch.tres")
	var catalog: CueCatalog = CatalogScript.load_default()
	var path := "user://sample_catalog.json"
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify({"version": 1, "instruments": {"voice": {"config": "res://test_sample_patch.tres", "role": "lead"}}}))
	file.close()
	catalog = CatalogScript.load_file(path)
	var controls: Array = catalog.control_names("voice") if catalog != null else []
	check("a catalog patch gets controls", controls.has("attack") and controls.has("release") and controls.has("detune"),
			str(controls))
	var problems: Array = catalog.validate_presets()
	check("whose targets the sound has", problems.is_empty(), str(problems))
	var plain := cue("tempo 60\nstate calm:\n  note(\"a4\").s(\"voice\")\n", catalog)
	var sharp := cue("tempo 60\nstate calm:\n  note(\"a4\").s(\"voice\").detune(100)\n", catalog)
	var at_root := 440.0 * pow(2.0, 9.0 / 12.0)
	check("a cue plays it", plain.size() > 40000 and absf(frequency(plain, 1000, 30000) - at_root) < 1.0, "%.1f Hz" % frequency(plain, 1000, 30000))
	check("detune() bends it", absf(frequency(sharp, 1000, 30000) / frequency(plain, 1000, 30000) - pow(2.0, 1.0 / 12.0)) < 0.002,
			"%.1f Hz" % frequency(sharp, 1000, 30000))
	DirAccess.remove_absolute("res://test_sample_patch.tres")

func test_short_files() -> void:
	for n: int in [1, 3, 30]:
		var values := PackedInt32Array()
		values.resize(n)
		values.fill(20000)
		var out := render(make(wav(values)), 60.0, 0.01)
		check("a file of %d frames keeps its level" % n, absf(peak(out) - 20000.0 / SCALE) < 1.0e-6 and last_heard(out) < n, str(peak(out)))

# In mono, a glide from note 24 to note 84 under keyboard tracking.
func tracked(one_shot: bool) -> PackedFloat32Array:
	var sound := SynthSampleConfiguration.new()
	sound.sample = wav(sine(44100, 500.0))
	sound.one_shot = one_shot
	sound.voice_mode = SynthConfiguration.VOICE_MONO
	sound.glide_time = 0.3
	sound.amplitude_modulation.source = KeyboardTrackingModSource.new()
	var mixer := SynthOfflineMixer.new()
	mixer.init(int(SR))
	var track := mixer.add_track(sound, 1)
	mixer.schedule_note(track, 24.0, 1.0, 0, 40000)
	mixer.schedule_note(track, 84.0, 1.0, 10000, 40000)
	var out := PackedFloat32Array()
	for v: Vector2 in mixer.render(20000):
		out.append(v.x)
	return out

func test_one_shot_glide() -> void:
	var held := tracked(false)
	var once := tracked(true)
	var early := peak(once.slice(10200, 11200))
	check("a one-shot's keyboard tracking follows a glide", once.slice(10200, 17000) == held.slice(10200, 17000) and early < 0.1
			and peak(once.slice(16000, 17000)) > 0.15, "%.3f against %.3f" % [early, peak(held.slice(10200, 11200))])

func test_seed() -> void:
	var sound := make(wav(sine(8000, 37.0)))
	var from: ModulatedParameter = sound.start_modulation
	from.source = SynthRandomModSource.new()
	from.mod_amount = 0.5
	var takes := func(controls: Dictionary) -> Array:
		var mixer := SynthOfflineMixer.new()
		mixer.init(int(SR))
		var track := mixer.add_track(sound, 4)
		mixer.schedule_note(track, 60.0, 1.0, 0, 30000, controls)
		mixer.schedule_note(track, 60.0, 1.0, 10000, 30000, controls)
		var out := mixer.render(20000)
		return [out.slice(0, 8000), out.slice(10000, 18000)]
	var free: Array = takes.call({})
	var seeded: Array = takes.call({"seed": 5.0})
	check("two notes draw their own start", free[0] != free[1], "")
	check("a seed repeats it", seeded[0] == seeded[1], "")
	check("another seed draws another", takes.call({"seed": 6.0})[0] != seeded[0], "")

func test_changed_data() -> void:
	var stream := wav(sine(4000, 10.0))
	var sound := make(stream)
	var first := render(sound)
	stream.data = wav(sine(4000, 20.0)).data
	stream.emit_changed()
	var told := render(sound)
	check("new data is heard after the stream says it changed", told == render(make(wav(sine(4000, 20.0)))) and told != first, "")
	stream.data = wav(sine(4000, 30.0)).data
	sound.sample = stream
	check("and after the sample is assigned again", render(sound) == render(make(wav(sine(4000, 30.0)))), "")
	stream.mix_rate = 22050
	check("a new mix rate counts for the next engine", absi(last_heard(render(sound, 60.0, 0.3)) - 8000) < 8, "")
	var values := sine(4000, 10.0)
	var fast := make(wav(values))
	var slow := make(wav(values, 22050))
	check("the same data at two mix rates", absi(last_heard(render(fast, 60.0, 0.3)) - 4000) < 8
			and absi(last_heard(render(slow, 60.0, 0.3)) - 8000) < 8, str(last_heard(render(slow, 60.0, 0.3))))

func test_layered_release_limit() -> void:
	var sound := make(wav(sine(int(SR) * 7, 700.0)), {"one_shot": true})
	var layer := SynthLayer.new()
	layer.configuration = sound
	var layered := SynthLayeredConfiguration.new()
	var one: Array[SynthLayer] = [layer]
	layered.layers = one
	var voice := SynthVoice.new()
	voice.set_engine(layered.create_engine())
	var note := voice.get_context()
	note.note_on(60.0, 1.0)
	voice.process_block(512, 0.0)
	note.note_off(512.0 / SR)
	var out := PackedFloat32Array()
	while out.size() < int(6.0 * SR):
		out = voice.process_block(int(6.0 * SR), 0.0)
	# Still releasing, so that nothing takes it for over while it plays.
	check("a layer's one-shot holds the note past the release limit", note.get_note_state() == SynthNoteContext.NOTE_STATE_RELEASING
			and peak(out.slice(int(5.5 * SR))) > 0.3, "state %d, peak %s" % [note.get_note_state(), peak(out.slice(int(5.5 * SR)))])

func test_editor_side() -> void:
	var Thumbnail = load("res://addons/godot_synth/thumbnails/sound_thumbnail.gd")
	var sound := SynthSampleConfiguration.new()
	sound.root_note = 48
	check("a thumbnail shows the root note", Thumbnail.note_of(sound) == 48, str(Thumbnail.note_of(sound)))
	sound.set_meta("synth_note", 70)
	check("unless the sound names another", Thumbnail.note_of(sound) == 70, str(Thumbnail.note_of(sound)))

	var mono := SynthSampleConfiguration.new()
	mono.sample = wav(sine(100, 1.0))
	ResourceSaver.save(mono, "res://test_sample_poly.tres")
	mono.voice_mode = SynthConfiguration.VOICE_MONO
	ResourceSaver.save(mono, "res://test_sample_mono.tres")
	var catalog: CueCatalog = CatalogScript.from_dict({"version": 1, "instruments": {
			"poly": {"config": "res://test_sample_poly.tres"}, "mono": {"config": "res://test_sample_mono.tres"}}})
	check("a patch that slides has a glide control", catalog.control_names("mono").has("glide")
			and not catalog.control_names("poly").has("glide"), str(catalog.control_names("mono")))
	DirAccess.remove_absolute("res://test_sample_poly.tres")
	DirAccess.remove_absolute("res://test_sample_mono.tres")

	# As the editor's importer leaves a WAV: the game loads what "dest_files" names.
	var Export = load("res://addons/godot_synth/cue/cue_export_plugin.gd")
	var import := ConfigFile.new()
	import.set_value("deps", "dest_files", ["user://sample_imported.sample"])
	import.save("user://sample_imported.wav.import")
	var added: PackedStringArray = Export._additions({"user://sample_imported.wav": true, "user://patch.tres": true,
			"user://chosen.tres": true}, {"user://chosen.tres": true})
	check("an export adds a recording's import, not its source", added == PackedStringArray(["user://sample_imported.wav.import",
			"user://sample_imported.sample", "user://patch.tres"]), str(added))

# stop_all_notes() releases; a player's stop() is what ends a one-shot.
func test_stop() -> void:
	var player := AudioSynthPlayer.new()
	root.add_child(player)
	player.configuration = make(wav(sine(int(SR) * 60, 6000.0)), {"one_shot": true})
	await process_frame # The tree runs from the first frame on.
	player.play()
	var note := player.get_context()
	note.note_on_deferred(60.0, 1.0)
	var until := Time.get_ticks_msec() + 3000
	while player.get_mixed_frames() < 8192 and Time.get_ticks_msec() < until:
		await process_frame
	player.stop_all_notes()
	var from := player.get_mixed_frames()
	while player.get_mixed_frames() < from + 8192 and Time.get_ticks_msec() < until:
		await process_frame
	var sounding := not note.is_note_finished()
	player.stop()
	while not note.is_note_finished() and Time.get_ticks_msec() < until:
		await process_frame
	check("stop() ends a one-shot that stop_all_notes() leaves", sounding and note.is_note_finished(),
			"%s then %s" % [sounding, note.is_note_finished()])
	player.queue_free()

func _initialize() -> void:
	test_exact()
	test_pitch()
	test_rates()
	test_formats()
	test_stereo()
	test_loops()
	test_release_and_one_shot()
	test_reverse_and_start()
	test_end_and_voices()
	test_stealing()
	test_blocks_and_glide()
	test_bad_and_saving()
	test_layer_and_catalog()
	test_addon()
	test_short_files()
	test_one_shot_glide()
	test_seed()
	test_changed_data()
	test_layered_release_limit()
	test_editor_side()
	await test_stop()
	print("%d failure(s)" % failures.size())
	quit(0 if failures.is_empty() else 1)
