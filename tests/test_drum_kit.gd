extends SceneTree
# Drum kits (SynthDrumKitConfiguration and SynthDrumKitPiece), checked on rendered audio.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_drum_kit.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const Thumbnail = preload("res://addons/godot_synth/thumbnails/sound_thumbnail.gd")
const SoundIndex = preload("res://addons/godot_synth/browser/sound_index.gd")
const Traces = preload("res://addons/godot_synth/view/sound_traces.gd")
const Audition = preload("res://addons/godot_synth/audition/audition_player.gd")
const Mutator = preload("res://addons/godot_synth/variations/synth_sound_mutator.gd")

const SR := 44100
const SINE := 0
const SAW := 3
# 5 ms at SR, as the engine rounds it.
const CHOKE := 221
const KIT_PATH := "res://addons/godot_synth/presets/drums/drum_kit.tres"
const SAVE_PATH := "user://test_drum_kit.tres"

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

# A plain voice that holds its level until note-off.
func va(wave := SINE, level := 0.2, release := 0.05) -> VASynthConfiguration:
	var envelope := ADSR.new()
	envelope.attack = 0.002
	envelope.decay = 0.02
	envelope.sustain_level = 1.0
	envelope.release = release
	var config := VASynthConfiguration.new()
	config.bottom_waveform = wave
	config.middle_waveform = wave
	config.top_waveform = wave
	config.waveform_modulation = param(0.5)
	config.amplitude_modulation = param(0.0, 0.0, level, envelope, 1.0)
	config.amplitude_modulation.mod_type = 2 # Absolute
	config.pitch_modulation = param(0.0, -48.0, 48.0)
	config.pulse_width_modulation = param(0.5)
	return config

func drum(model: int, decay := 0.4) -> SynthDrumConfiguration:
	var config := SynthDrumConfiguration.new()
	config.model = model
	config.decay = decay
	return config

func sample() -> SynthSampleConfiguration:
	var data := PackedByteArray()
	data.resize(SR * 2)
	for i in SR:
		data.encode_s16(i * 2, int(6000.0 * sin(TAU * 440.0 * i / SR)))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SR
	wav.data = data
	var config := SynthSampleConfiguration.new()
	config.sample = wav
	config.one_shot = true
	return config

func delay(seconds: float, feedback: float) -> EffectChain:
	var echo := DelayEffect.new()
	echo.delay_time_parameter = param(seconds, 0.001, 2.0)
	echo.feedback_parameter = param(feedback, 0.0, 0.95)
	echo.mix_parameter = param(0.5)
	var chain := EffectChain.new()
	chain.add_effect(echo)
	return chain

func piece(key: int, config: SynthConfiguration, settings := {}) -> SynthDrumKitPiece:
	var result := SynthDrumKitPiece.new()
	result.key = key
	result.configuration = config
	for name: String in settings:
		result.set(name, settings[name])
	return result

func kit(pieces: Array) -> SynthDrumKitConfiguration:
	var config := SynthDrumKitConfiguration.new()
	var typed: Array[SynthDrumKitPiece] = []
	typed.assign(pieces)
	config.pieces = typed
	return config

func frame(seconds: float) -> int:
	return int(seconds * SR)

func mono(frames: PackedVector2Array, side := 0) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i in frames.size():
		out[i] = frames[i][side]
	return out

func render(config: SynthConfiguration, note := 60.0, seconds := 0.3, velocity := 1.0) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(config, note, velocity, seconds, seconds * 0.8, SR)

func stereo(config: SynthConfiguration, note := 60.0, seconds := 0.3) -> PackedVector2Array:
	return SynthOfflineRenderer.render_note_stereo(config, note, 1.0, seconds, seconds * 0.8, SR)

# Notes as [note, velocity, on_frame, off_frame].
func offline(config: SynthConfiguration, notes: Array, frames: int, polyphony := 8) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(config, polyphony, 0)
	for n: Array in notes:
		mixer.schedule_note(0, n[0], n[1], n[2], n[3])
	return mixer.render(frames)

# The same notes on a player, mixed in blocks of `block` frames. The voices left
# at the end are in `voices_left`.
var voices_left := 0
func live(config: SynthConfiguration, notes: Array, frames: int, block := 512, polyphony := 8) -> PackedVector2Array:
	var player := AudioSynthPlayer.new()
	player.configuration = config
	player.polyphony = polyphony
	root.add_child(player)
	AudioServer.lock()
	player.restart_stream()
	for n: Array in notes:
		player.schedule_note(n[0], n[1], n[2], n[3])
	var playback := player.get_stream_playback() as SynthAudioStreamPlayback
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(playback.render_offline(mini(block, frames - out.size())))
	voices_left = playback.get_active_voice_count()
	AudioServer.unlock()
	player.free()
	return out

func difference(a: PackedFloat32Array, b: PackedFloat32Array, from := 0, to := -1) -> float:
	if a.size() != b.size():
		return INF
	var worst := 0.0
	for i in range(from, a.size() if to < 0 else to):
		var d := absf(a[i] - b[i])
		if is_nan(d):
			return INF
		worst = maxf(worst, d)
	return worst

func peak(samples: PackedFloat32Array, from := 0, to := -1) -> float:
	var top := 0.0
	for i in range(from, samples.size() if to < 0 else mini(to, samples.size())):
		top = maxf(top, absf(samples[i]))
	return top

# The largest step from one sample to the next.
func step(samples: PackedFloat32Array, from := 1, to := -1) -> float:
	var top := 0.0
	for i in range(maxi(from, 1), samples.size() if to < 0 else mini(to, samples.size())):
		top = maxf(top, absf(samples[i] - samples[i - 1]))
	return top

func _initialize() -> void:
	# Players need the tree to be running.
	await process_frame
	test_keys()
	test_levels()
	test_choke()
	test_choke_engines()
	test_choke_effects()
	test_steal_in_fade()
	test_choke_blocks()
	test_kit_chain_sides()
	test_after_choke()
	test_pools()
	test_same_frame()
	test_blocks_and_voices()
	test_modes()
	test_names()
	test_resources()
	test_preset()
	test_editor()
	test_cue()
	print("%d failures" % failures.size())
	quit(1 if not failures.is_empty() else 0)

func test_keys() -> void:
	var kick := drum(SynthDrumEngine.MODEL_KICK)
	var snare := drum(SynthDrumEngine.MODEL_SNARE)
	var tone := va(SAW)
	var sound := kit([piece(36, kick), piece(38, snare), piece(72, tone), piece(73, tone, {"play_note": 45})])
	for case: Array in [[36, kick, 36.0], [38, snare, 48.0], [72, tone, 72.0], [73, tone, 45.0]]:
		var got := render(sound, case[0])
		check("key %d plays its piece and nothing else" % case[0], difference(got, render(case[1], case[2])) == 0.0 and peak(got) > 0.05,
				"differs by %f, peak %f" % [difference(got, render(case[1], case[2])), peak(got)])
	var marked := drum(SynthDrumEngine.MODEL_TOM)
	marked.set_meta("synth_note", 50)
	check("the natural note: synth_note, then the model's, then the key",
			piece(60, marked).get_sounding_note() == 50.0 and piece(60, kick).get_sounding_note() == 36.0
			and piece(60, va()).get_sounding_note() == 60.0 and piece(60, marked, {"play_note": 30}).get_sounding_note() == 30.0)
	check("an unknown key is silent", peak(render(sound, 40)) == 0.0 and peak(render(sound, 37)) == 0.0 and peak(render(sound, 127)) == 0.0)
	live(sound, [[40, 1.0, 0, -1], [41, 1.0, 100, -1]], 1024)
	check("an unknown key holds no voice", voices_left == 0, str(voices_left))
	var ends := kit([piece(0, va(), {"play_note": 57}), piece(127, va(), {"play_note": 69})])
	check("a piece on key 0 plays on key 0 only", peak(render(ends, 0)) > 0.1 and peak(render(ends, 1)) == 0.0)
	check("a piece on key 127 plays on key 127 only", peak(render(ends, 127)) > 0.1 and peak(render(ends, 126)) == 0.0
			and peak(render(ends, 128)) == 0.0)
	var two := kit([piece(36, va(SINE)), piece(36, va(SAW), {"play_note": 48})])
	var sum := render(va(SINE), 36)
	var other := render(va(SAW), 48)
	for i in sum.size():
		sum[i] += other[i]
	check("two pieces on a key both play", difference(render(two, 36), sum) < 1.0e-6, str(difference(render(two, 36), sum)))
	var noisy := kit([piece(38, snare), piece(38, snare)])
	var alone := render(snare, 48)
	var doubled := render(noisy, 38)
	for i in alone.size():
		alone[i] *= 2.0
	check("two pieces on a key draw their own noise", difference(doubled, alone) > 0.05, str(difference(doubled, alone)))
	var off := kit([piece(36, kick, {"enabled": false}), piece(38, snare)])
	check("a piece that is off is silent", peak(render(off, 36)) == 0.0 and peak(render(off, 38)) > 0.1)
	# A piece that is not a one-shot is released with its note.
	var held := offline(kit([piece(60, va())]), [[60, 1.0, 0, frame(0.1)]], frame(0.3))
	check("a piece with an envelope is released at note-off", peak(mono(held), 0, frame(0.1)) > 0.1 and peak(mono(held), frame(0.17)) == 0.0)

func test_levels() -> void:
	var centre := mono(stereo(kit([piece(60, va())])))
	var plain := mono(stereo(va()))
	check("a centred piece is as loud as the plain sound", difference(centre, plain) == 0.0)
	var quiet := mono(stereo(kit([piece(60, va(), {"volume_db": -6.0})])))
	check("volume_db turns a piece down", absf(peak(quiet) / peak(plain) - db_to_linear(-6.0)) < 0.001, str(peak(quiet) / peak(plain)))
	for pan: float in [0.0, 0.25, 1.0]:
		var out := stereo(kit([piece(60, va(), {"pan": pan})]))
		var left := peak(mono(out, 0)) / peak(plain)
		var right := peak(mono(out, 1)) / peak(plain)
		check("pan %.2f is equal power" % pan, absf(left - sqrt(2.0) * cos(pan * PI / 2)) < 0.001
				and absf(right - sqrt(2.0) * sin(pan * PI / 2)) < 0.001, "%f, %f" % [left, right])
	var mixed := stereo(kit([piece(60, va(), {"pan": 0.0}), piece(61, va())]), 61)
	check("a centred piece beside a panned one stays in the middle",
			difference(mono(mixed, 0), mono(mixed, 1)) == 0.0 and absf(peak(mono(mixed)) - peak(mono(stereo(va(), 61)))) < 1.0e-6)

# A sine that holds in group 1 on key 60, and a silent piece of the group on 61:
# what is heard after the second note is the first one's fade.
func choke_kit(config: SynthConfiguration = null, group := 1) -> SynthDrumKitConfiguration:
	return kit([
		piece(60, va() if config == null else config, {"choke_group": 1, "play_note": 57}),
		piece(61, va(), {"choke_group": group, "volume_db": -80.0}),
	])

func test_choke() -> void:
	var at := frame(0.1) + 37
	var end := frame(0.25)
	var whole := mono(offline(choke_kit(), [[60, 1.0, 0, -1]], end))
	var cut := mono(offline(choke_kit(), [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end))
	check("a choked piece is the same up to the hit", difference(cut, whole, 0, at + 1) == 0.0 and peak(whole, at) > 0.1,
			str(difference(cut, whole, 0, at + 1)))
	check("the fade starts on the hit's sample", absf(cut[at + 20]) < absf(whole[at + 20]) or absf(cut[at + 60]) < absf(whole[at + 60]))
	var ramp := 0.0
	for i in CHOKE:
		ramp = maxf(ramp, absf(cut[at + i] - whole[at + i] * (float(CHOKE - i) / CHOKE)))
	check("the fade is 5 ms, straight", ramp < 1.0e-6, str(ramp))
	check("6 ms after the hit it is silent", peak(cut, at + frame(0.006)) == 0.0 and peak(cut, at + CHOKE) == 0.0, str(peak(cut, at + CHOKE)))
	check("no step", step(cut) <= step(whole) + peak(whole) / CHOKE, "%f against %f" % [step(cut), step(whole)])
	# The second note is released, so that only the held first one could be left.
	var silent_voice := live(choke_kit(), [[60, 1.0, 0, -1], [61, 1.0, at, at + 10]], end)
	check("the choked note ends and its voice is free", voices_left == 0 and peak(mono(silent_voice), at + CHOKE) == 0.0, str(voices_left))
	for group: int in [0, 2]:
		var kept := mono(offline(choke_kit(null, group), [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end))
		check("group %d chokes nothing of group 1" % group, difference(kept, whole) == 0.0, str(difference(kept, whole)))
	var none := kit([piece(60, va(), {"play_note": 57}), piece(61, va(), {"volume_db": -80.0})])
	check("pieces in no group choke nothing", difference(mono(offline(none, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end)), whole) == 0.0)
	var silent := mono(offline(choke_kit(), [[60, 1.0, 0, -1], [61, 0.0, at, -1]], end))
	check("a note of velocity 0 chokes nothing", difference(silent, whole) == 0.0)
	var same := mono(offline(choke_kit(), [[60, 1.0, 0, -1], [60, 1.0, at, -1]], end))
	var second := mono(offline(choke_kit(), [[60, 1.0, at, -1]], end))
	check("a piece cuts its own last hit", difference(same, second, at + CHOKE) < 1.0e-6 and peak(second, at + CHOKE) > 0.1,
			str(difference(same, second, at + CHOKE)))
	# The other piece of the chopped note goes on.
	var layered := kit([piece(60, va(), {"choke_group": 1, "play_note": 57}), piece(60, va(SAW), {"play_note": 45}),
			piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
	var rest := mono(offline(layered, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end))
	var saw := mono(offline(kit([piece(60, va(SAW), {"play_note": 45})]), [[60, 1.0, 0, -1]], end))
	check("the other pieces of the choked note go on", difference(rest, saw, at + CHOKE) < 1.0e-6 and peak(saw, at + CHOKE) > 0.1,
			str(difference(rest, saw, at + CHOKE)))
	var self_group := kit([piece(60, va(), {"choke_group": 1, "play_note": 57}), piece(60, va(), {"choke_group": 1, "play_note": 45})])
	var both := mono(offline(self_group, [[60, 1.0, 0, -1]], end))
	check("pieces of one hit do not choke each other", peak(both, frame(0.2)) > 0.25, str(peak(both, frame(0.2))))
	# Two pools do not choke each other.
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(choke_kit(), 4, 0)
	mixer.add_track(choke_kit(), 4, 0)
	mixer.schedule_note(0, 60, 1.0, 0, -1)
	mixer.schedule_note(1, 61, 1.0, at, -1)
	check("another player's kit chokes nothing", difference(mono(mixer.render(end)), whole) == 0.0)

func test_choke_engines() -> void:
	var at := frame(0.1)
	var sounds := {"drum": drum(SynthDrumEngine.MODEL_OPEN_HAT, 1.0), "sample": sample(),
			"resonator": ResonatorSynthConfiguration.new(), "formant": SynthFormantConfiguration.new()}
	for name: String in sounds:
		var config := choke_kit(sounds[name])
		var whole := mono(offline(config, [[60, 1.0, 0, -1]], frame(0.2)))
		var cut := mono(offline(config, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], frame(0.2)))
		check("a %s piece is choked" % name, difference(cut, whole, 0, at) == 0.0 and peak(whole, at + CHOKE) > 0.001
				and peak(cut, at + CHOKE) == 0.0 and step(cut) <= step(whole) + 0.01,
				"before %f, whole %f, after %f" % [difference(cut, whole, 0, at), peak(whole, at + CHOKE), peak(cut, at + CHOKE)])

func test_choke_effects() -> void:
	var at := frame(0.1)
	var wet := va()
	wet.effect_chain = delay(0.15, 0.4)
	var config := choke_kit(wet)
	var cut := mono(offline(config, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], frame(1.0)))
	# The echo of the first 100 ms is heard from 150 to 250 ms, then nothing until
	# the echo of that one.
	check("the effects of a choked piece ring out", peak(cut, at + CHOKE, frame(0.149)) == 0.0 and peak(cut, frame(0.16), frame(0.24)) > 0.05
			and peak(cut, frame(0.31), frame(0.39)) > 0.01, "%f, %f, %f" % [peak(cut, at + CHOKE, frame(0.149)),
			peak(cut, frame(0.16), frame(0.24)), peak(cut, frame(0.31), frame(0.39))])
	check("and only what went in before the choke", peak(cut, frame(0.26), frame(0.29)) == 0.0, str(peak(cut, frame(0.26), frame(0.29))))
	var whole := mono(offline(config, [[60, 1.0, 0, -1]], frame(1.0)))
	check("with no step", step(cut, 200) <= step(whole, 200) + 0.002, "%f against %f" % [step(cut, 200), step(whole, 200)])
	live(config, [[60, 1.0, 0, -1], [61, 1.0, at, at + 10]], frame(3.0))
	check("its voice is free once the echoes are gone", voices_left == 0, str(voices_left))
	var panned := kit([piece(60, wet, {"choke_group": 1, "pan": 0.2}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
	var sides := offline(panned, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], frame(0.3))
	check("a panned piece with effects is choked the same", peak(mono(sides, 0), at + CHOKE, frame(0.149)) == 0.0
			and peak(mono(sides, 1), frame(0.16), frame(0.24)) > 0.02)
	var own := va()
	var outer := choke_kit(own)
	outer.effect_chain = delay(0.15, 0.0)
	var after := mono(offline(outer, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], frame(0.4)))
	check("the kit's own effects ring out too", peak(after, at + CHOKE, frame(0.149)) == 0.0 and peak(after, frame(0.16), frame(0.24)) > 0.05)

# A voice taken 10 to 200 frames into a choke: the fade goes on under the new
# note, so the output is that of the two notes alone.
func test_steal_in_fade() -> void:
	var at := frame(0.1)
	var end := frame(0.25)
	var long_sample := sample()
	var sounds := {"virtual analog": va(SINE, 0.5), "drum": drum(SynthDrumEngine.MODEL_KICK), "sample": long_sample}
	for name: String in sounds:
		for wet: bool in [false, true]:
			var config: SynthConfiguration = sounds[name].duplicate(true)
			if wet:
				config.effect_chain = delay(0.01, 0.4)
			var sound := kit([piece(60, config, {"choke_group": 1, "play_note": 57 if name != "drum" else -1}),
					piece(61, va(), {"choke_group": 1, "volume_db": -80.0}), piece(62, va(), {"volume_db": -80.0})])
			var two := mono(offline(sound, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end, 2))
			var worst := 0.0
			var steps := 0.0
			for gap: int in [10, 50, 75, 100, 150, 200]:
				var three := mono(offline(sound, [[60, 1.0, 0, -1], [61, 1.0, at, -1], [62, 1.0, at + gap, -1]], end, 2))
				worst = maxf(worst, difference(three, two, at - 5))
				steps = maxf(steps, step(three, at - 5) - step(two, at - 5))
			check("a voice taken in the choke fade goes on fading (%s%s)" % [name, ", with a delay" if wet else ""],
					worst < 1.0e-5 and peak(two, at) > 0.01, "differs by %f, step larger by %f" % [worst, steps])
	# The new note plays the choked piece itself. A kick without its noise click is
	# the same on every hit, so the three notes are the two and the third alone.
	for wet: bool in [false, true]:
		var same := drum(SynthDrumEngine.MODEL_KICK)
		same.snap = 0.0
		if wet:
			same.effect_chain = delay(0.01, 0.4)
		var sound := kit([piece(60, same, {"choke_group": 1}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
		var two := mono(offline(sound, [[60, 1.0, 0, -1], [61, 1.0, at, -1]], end, 2))
		var worst := 0.0
		for gap: int in [10, 50, 100, 200]:
			var sum := mono(offline(sound, [[60, 1.0, at + gap, -1]], end, 2))
			for i in sum.size():
				sum[i] += two[i]
			worst = maxf(worst, difference(mono(offline(sound, [[60, 1.0, 0, -1], [61, 1.0, at, -1], [60, 1.0, at + gap, -1]], end, 2)), sum, at - 5))
		check("the same piece takes its choked voice and the fade goes on" + (" (delay)" if wet else ""), worst < 1.0e-5, str(worst))
	# A seeded hit starts with empty effects, but not while a fade goes through them.
	var kick := drum(SynthDrumEngine.MODEL_KICK)
	kick.effect_chain = delay(0.01, 0.4)
	var seeded := kit([piece(60, kick, {"choke_group": 1}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0}),
			piece(62, va(), {"volume_db": -80.0})])
	var heard: Array[PackedFloat32Array] = []
	for third: bool in [false, true]:
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		mixer.add_track(seeded, 2, 0)
		mixer.schedule_note(0, 60, 1.0, 0, -1)
		mixer.schedule_note(0, 61, 1.0, at, -1)
		if third:
			mixer.schedule_note(0, 62, 1.0, at + 50, -1, {"seed": 5})
		heard.append(mono(mixer.render(end)))
	check("a seeded note in a choke fade leaves the fade alone", difference(heard[1], heard[0]) < 1.0e-5, str(difference(heard[1], heard[0])))

# Live playback in any block size is the offline render, sample for sample.
func test_choke_blocks() -> void:
	for wet: bool in [false, true]:
		# With the delay the voice is used again while it still rings: once a voice
		# has left a ring-out, what stayed in its delay line depends on the blocks,
		# for every sound.
		var again := 8000 if wet else 20000
		var notes := [[60, 1.0, 0, -1], [61, 1.0, 5000, 5100], [60, 1.0, again, -1], [60, 1.0, again + 1000, -1]]
		var saw := va(SAW, 0.3)
		if wet:
			saw.effect_chain = delay(0.02, 0.5)
		var sound := kit([piece(60, saw, {"choke_group": 1, "play_note": 57}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
		var reference := mono(offline(sound, notes, 30000, 2))
		for block: int in [64, 333, 4096]:
			var d := difference(mono(live(sound, notes, 30000, block, 2)), reference)
			check("after a choke, blocks of %d are as offline%s" % [block, " (delay)" if wet else ""], d < 1.0e-6 and peak(reference) > 0.1, str(d))

# A kit with effects of its own has two sides from the start: a pan moved on it
# does not drop the echoes of one side.
func test_kit_chain_sides() -> void:
	var sound := kit([piece(60, va(SINE, 0.5), {"play_note": 45})])
	sound.effect_chain = delay(0.05, 0.5)
	var centred := offline(sound, [[60, 1.0, 0, frame(0.24)]], frame(0.6))
	var plain := va(SINE, 0.5)
	plain.effect_chain = delay(0.05, 0.5)
	var alone := offline(plain, [[45, 1.0, 0, frame(0.24)]], frame(0.6))
	check("a centred kit with effects is the same on both sides and as loud as before",
			difference(mono(centred, 0), mono(centred, 1)) == 0.0 and difference(mono(centred), mono(alone)) < 1.0e-6,
			"%f %f" % [difference(mono(centred, 0), mono(centred, 1)), difference(mono(centred), mono(alone))])
	var worst := 0.0
	for i in 10:
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		mixer.add_track(sound, 4, 0)
		mixer.schedule_note(0, 60, 1.0, 0, frame(0.24))
		mixer.schedule_parameter(0, "piece0.pan", 0.51, 13230 + i * 10)
		var out := mixer.render(frame(0.4))
		worst = maxf(worst, step(mono(out, 1), 12000) - step(mono(centred, 1), 12000, frame(0.4)))
	check("a pan first moved on a kit with effects makes no step", worst < 0.01, str(worst))

# The piece and its voice are as new after a choke.
func test_after_choke() -> void:
	var wet := sample()
	wet.effect_chain = delay(0.01, 0.2)
	var sound := kit([piece(60, wet, {"choke_group": 1}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
	var again := frame(0.6)
	var out := mono(offline(sound, [[60, 1.0, 0, -1], [61, 1.0, frame(0.1), frame(0.11)], [60, 1.0, again, -1]], again + frame(0.1), 2))
	var first := out.slice(0, frame(0.09))
	var second := out.slice(again, again + frame(0.09))
	check("a choked piece with effects sounds as at first when hit again", difference(first, second) < 1.0e-5 and peak(first) > 0.05,
			"%f, peaks %f %f" % [difference(first, second), peak(first), peak(second)])
	# A drum remembers its last sample for the next hit of the voice.
	var kick := drum(SynthDrumEngine.MODEL_KICK)
	kick.effect_chain = delay(0.3, 0.0)
	var other := kit([piece(60, kick, {"choke_group": 1}), piece(61, va(), {"choke_group": 1, "volume_db": -80.0})])
	var quiet := 0.0
	for i in 8:
		var at := 2000 + i * 137
		# The third, silent note takes the choked piece's voice, which rings.
		var two := mono(offline(other, [[60, 1.0, 0, -1], [61, 1.0, at, at + 10]], at + 1400, 2))
		var three := mono(offline(other, [[60, 1.0, 0, -1], [61, 1.0, at, at + 10], [61, 1.0, at + 1000, -1]], at + 1400, 2))
		quiet = maxf(quiet, difference(three, two))
	check("a choked source leaves nothing for the next hit of its voice", quiet < 1.0e-6, str(quiet))
	# The fade is 5 ms at every rate.
	for rate: int in [22050, 48000]:
		var mixer := SynthOfflineMixer.new()
		mixer.init(rate)
		mixer.add_track(choke_kit(), 8, 0)
		mixer.schedule_note(0, 60, 1.0, 0, -1)
		mixer.schedule_note(0, 61, 1.0, 4000, -1)
		var cut := mono(mixer.render(6000))
		var length := roundi(rate * 0.005)
		check("the fade is 5 ms at %d Hz" % rate, peak(cut, 4000 + length) == 0.0 and peak(cut, 4000 + length - 30, 4000 + length) > 0.0
				and peak(cut, 3000, 4000) > 0.1, str(peak(cut, 4000 + length - 30)))

# Old and new voices of one player are of two pools.
func test_pools() -> void:
	var player := AudioSynthPlayer.new()
	# A long release, as a new configuration releases the old notes.
	player.configuration = choke_kit(va(SINE, 0.2, 5.0))
	root.add_child(player)
	AudioServer.lock()
	player.restart_stream()
	var playback := player.get_stream_playback() as SynthAudioStreamPlayback
	player.schedule_note(60, 1.0, 0, -1)
	playback.render_offline(4096)
	player.configuration = choke_kit()
	player.schedule_note(61, 1.0, playback.get_mixed_frames(), -1)
	var out := mono(playback.render_offline(4096))
	var same := player.get_stream_playback() == playback
	AudioServer.unlock()
	player.free()
	check("new hits do not choke the notes of an earlier configuration", same and peak(out, 2000) > 0.1, "%s %f" % [same, peak(out, 2000)])

func test_same_frame() -> void:
	var pieces := [piece(60, va(), {"choke_group": 1, "play_note": 57}), piece(61, va(SAW), {"choke_group": 1, "play_note": 45})]
	var config := kit(pieces)
	var at := frame(0.05)
	var end := frame(0.2)
	var low := mono(offline(config, [[61, 1.0, at, -1]], end))
	var high := mono(offline(config, [[60, 1.0, at, -1]], end))
	for polyphony: int in [8, 1]:
		var later_low := mono(offline(config, [[60, 1.0, at, -1], [61, 1.0, at, -1]], end, polyphony))
		var later_high := mono(offline(config, [[61, 1.0, at, -1], [60, 1.0, at, -1]], end, polyphony))
		check("two notes on one frame: the later one wins (polyphony %d)" % polyphony,
				difference(later_low, low) < 1.0e-6 and difference(later_high, high) < 1.0e-6 and peak(low) > 0.1,
				"%f, %f" % [difference(later_low, low), difference(later_high, high)])
	live(config, [[60, 1.0, at, -1], [61, 1.0, at, -1]], at + 512)
	check("the one that lost holds no voice", voices_left == 1, str(voices_left))

func test_blocks_and_voices() -> void:
	var wet := drum(SynthDrumEngine.MODEL_OPEN_HAT, 0.8)
	wet.effect_chain = delay(0.03, 0.5)
	var config := kit([
		piece(36, drum(SynthDrumEngine.MODEL_KICK)),
		piece(42, drum(SynthDrumEngine.MODEL_CLOSED_HAT, 0.1), {"choke_group": 1, "pan": 0.7}),
		piece(46, wet, {"choke_group": 1, "pan": 0.7}),
		piece(49, sample(), {"choke_group": 2}),
	])
	var notes := []
	for i in 12:
		notes.append([[36, 46, 42, 49][i % 4], 0.9, i * 1003 + 17, -1])
	var frames := frame(0.6)
	var reference := offline(config, notes, frames)
	check("the pattern sounds", peak(mono(reference)) > 0.1)
	for block: int in [64, 333, 4096]:
		var out := live(config, notes, frames, block)
		var d := maxf(difference(mono(out, 0), mono(reference, 0)), difference(mono(out, 1), mono(reference, 1)))
		check("a player in blocks of %d is as the offline mixer" % block, d < 1.0e-5, str(d))
	for polyphony: int in [1, 2]:
		var out := mono(offline(config, notes, frames, polyphony))
		check("polyphony %d: stealing and choking together" % polyphony, peak(out) > 0.1 and peak(out) < 1.5 and step(out) < 0.6,
				"peak %f, step %f" % [peak(out), step(out)])
	var held := kit([piece(60, va(), {"choke_group": 1}), piece(61, va(), {"choke_group": 1})])
	var stolen := mono(offline(held, [[60, 1.0, 0, -1], [61, 1.0, frame(0.1), -1]], frame(0.2), 1))
	var plain_stolen := mono(offline(va(), [[60, 1.0, 0, -1], [61, 1.0, frame(0.1), -1]], frame(0.2), 1))
	check("a stolen voice makes no larger step than a plain sound's", step(stolen) <= step(plain_stolen) + 0.005 and peak(stolen, frame(0.15)) > 0.1, "%f against %f" % [step(stolen), step(plain_stolen)])
	# Pitch and seed.
	var one := kit([piece(36, drum(SynthDrumEngine.MODEL_SNARE))])
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(one, 4, 0)
	mixer.schedule_note(0, 36, 1.0, 0, -1, {"seed": 7})
	mixer.schedule_note(0, 36, 1.0, frame(1.0), -1, {"seed": 7})
	var hits := mono(mixer.render(frame(2.0)))
	check("a seed repeats a hit", difference(hits.slice(0, frame(0.5)), hits.slice(frame(1.0), frame(1.5))) == 0.0 and peak(hits) > 0.1)
	var bent := mixer_controls(kit([piece(60, va(), {"play_note": 57})]), {"pitch": 12.0})
	check("pitch bends the pieces", difference(bent, mixer_controls(va(), {}, 69), frame(0.01)) < 0.02, str(difference(bent, mixer_controls(va(), {}, 69), frame(0.01))))

func mixer_controls(config: SynthConfiguration, controls: Dictionary, note := 60) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(config, 4, 0)
	mixer.schedule_note(0, note, 1.0, 0, -1, controls)
	return mono(mixer.render(frame(0.1)))

func test_modes() -> void:
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var name := "mono" if mode == SynthConfiguration.VOICE_MONO else "legato"
		var config := kit([piece(60, va(), {"play_note": 57, "choke_group": 1}), piece(64, va(), {"play_note": 69})])
		config.voice_mode = mode
		config.glide_time = 0.1
		var out := mono(offline(config, [[60, 1.0, 0, frame(0.5)], [64, 1.0, frame(0.1), frame(0.3)]], frame(0.7)))
		check(name + ": each note strikes its own drum, one at a time", absf(hz(out, 0.02, 0.1) - 220.0) < 3.0
				and absf(hz(out, 0.15, 0.3) - 440.0) < 3.0 and absf(hz(out, 0.35, 0.5) - 220.0) < 3.0 and peak(out, frame(0.62)) == 0.0,
				"%f %f %f" % [hz(out, 0.02, 0.1), hz(out, 0.15, 0.3), hz(out, 0.35, 0.5)])

# From the rising zero crossings.
func hz(samples: PackedFloat32Array, from: float, to: float) -> float:
	var first := -1
	var last := -1
	var count := 0
	for i in range(frame(from) + 1, frame(to)):
		if samples[i - 1] <= 0.0 and samples[i] > 0.0:
			if first < 0:
				first = i
			last = i
			count += 1
	return float(count - 1) * SR / (last - first) if count > 1 else 0.0

func test_names() -> void:
	var pieces := []
	for i in 12:
		var filtered := va()
		var low := LowPassFilter.new()
		low.cutoff_parameter = param(8000.0, 20.0, 20000.0)
		filtered.effect_chain = EffectChain.new()
		filtered.effect_chain.add_effect(low)
		pieces.append(piece(40 + i, filtered, {"play_note": 57}))
	var config := kit(pieces)
	var player := AudioSynthPlayer.new()
	player.configuration = config
	root.add_child(player)
	var good := true
	for name: String in ["piece0.volume", "piece11.volume", "piece0.pan", "piece11.pan", "piece3.amplitude", "piece10.fx0.cutoff",
			"piece10.fx0.cutoff.note", "piece1.amplitude.source.release", "piece2.pitch.note", "seed", "pitch", "pan"]:
		if not player.has_parameter(name):
			good = false
			print("  missing ", name)
	check("parameters by piece", good)
	var wrong := false
	for name: String in ["piece12.volume", "piece.volume", "piece100.volume", "piece0.nothing", "layer0.volume", "piece0.piece0.volume"]:
		wrong = wrong or player.has_parameter(name)
	check("no parameters of pieces that are not there", not wrong)
	player.set_parameter("piece11.volume", 0.5)
	player.set_parameter("piece11.pan", 0.0)
	check("set_parameter is the resource's value", absf(config.pieces[11].volume_db + 6.0206) < 0.001 and config.pieces[11].pan == 0.0,
			"%f %f" % [config.pieces[11].volume_db, config.pieces[11].pan])
	player.free()
	# A pan moved on a kit that started in the middle.
	var centred := kit([piece(60, va())])
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(centred, 4, 0)
	mixer.schedule_note(0, 60, 1.0, 0, -1)
	mixer.schedule_parameter(0, "piece0.pan", 1.0, frame(0.1))
	var out := mixer.render(frame(0.2))
	check("a pan moved by name on a sounding hit", peak(mono(out, 0), 0, frame(0.1)) > 0.1 and peak(mono(out, 0), frame(0.15)) < 0.001
			and peak(mono(out, 1), frame(0.15)) > 0.2 and step(mono(out, 0), 200) < 0.02 and step(mono(out, 1), 200) < 0.02,
			"%f %f" % [peak(mono(out, 0), frame(0.15)), peak(mono(out, 1), frame(0.15))])
	mixer = SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(kit([piece(60, va())]), 4, 0)
	mixer.schedule_note(0, 60, 1.0, 0, -1, {"piece0.volume": 0.25, "piece0.pan.note": 0.0})
	var noted := mixer.render(frame(0.1))
	check("a note's own volume and pan", absf(peak(mono(noted, 0)) - 0.25 * sqrt(2.0) * peak(render(va(), 60))) < 0.002
			and peak(mono(noted, 1)) < 1.0e-6, "%f %f" % [peak(mono(noted, 0)), peak(mono(noted, 1))])
	# Macros that only a piece declares.
	var driven := va()
	var macro := SynthMacro.new()
	macro.name = "wobble"
	driven.macros = [macro] as Array[SynthMacro]
	var macro_player := AudioSynthPlayer.new()
	macro_player.configuration = kit([piece(60, driven)])
	root.add_child(macro_player)
	check("a piece's macro is the kit's", macro_player.has_parameter("macro.wobble"))
	macro_player.free()

func test_resources() -> void:
	var sound := kit([piece(36, drum(SynthDrumEngine.MODEL_KICK), {"volume_db": -3.0}),
			piece(46, va(), {"pan": 0.8, "choke_group": 1, "play_note": 50, "enabled": false}), null, piece(50, null),
			SynthDrumKitPiece.new()])
	check("empty pieces are silent", peak(render(sound, 50)) == 0.0 and peak(render(sound, 36)) > 0.1)
	check("no pieces is silence", peak(render(SynthDrumKitConfiguration.new(), 36)) == 0.0)
	ResourceSaver.save(sound, SAVE_PATH)
	var loaded := ResourceLoader.load(SAVE_PATH, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthDrumKitConfiguration
	var second := loaded.pieces[1] if loaded != null else null
	check("saved and loaded", second != null and second.key == 46 and second.choke_group == 1 and second.play_note == 50
			and not second.enabled and absf(second.pan - 0.8) < 1.0e-6 and absf(loaded.pieces[0].volume_db + 3.0) < 0.001
			and difference(render(loaded, 36), render(sound, 36)) == 0.0)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	var many := []
	for i in 33:
		many.append(piece(40 + i, va()))
	var big := kit(many)
	check("32 pieces play, the 33rd does not", peak(render(big, 71)) > 0.1 and peak(render(big, 72)) == 0.0)
	var wrapped := SynthDrumKitPiece.new()
	Engine.print_error_messages = false
	wrapped.configuration = SynthLayeredConfiguration.new()
	var no_layered := wrapped.configuration == null
	wrapped.configuration = SynthDrumKitConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = SynthDrumKitConfiguration.new()
	Engine.print_error_messages = true
	check("no sound inside a sound", no_layered and wrapped.configuration == null and layer.configuration == null)
	var range_piece := piece(200, null, {"choke_group": 40, "pan": 3.0, "play_note": -7})
	check("values are held to their ranges", range_piece.key == 127 and range_piece.choke_group == 16 and range_piece.pan == 1.0 and range_piece.play_note == -1)

func test_preset() -> void:
	var config := load(KIT_PATH) as SynthDrumKitConfiguration
	check("the kit preset loads", config != null and config.pieces.size() == 11)
	if config == null:
		return
	var silent := []
	for key: int in [36, 37, 38, 39, 42, 45, 46, 47, 49, 50, 56]:
		if peak(mono(stereo(config, key))) < 0.05:
			silent.append(key)
	check("every key of the kit sounds", silent.is_empty(), str(silent))
	check("its closed hat chokes its open one", config.pieces[4].key == 42 and config.pieces[6].key == 46
			and config.pieces[4].choke_group == 1 and config.pieces[6].choke_group == 1)
	var bare := kit([piece(50, va())])
	check("a kit without synth_note is shown on its first key", Thumbnail.note_of(bare) == 50 and Thumbnail.note_of(config) == 36)
	var audition := Audition.new()
	root.add_child(audition)
	audition.activate(bare)
	check("the play strip starts on a key that sounds", audition.last_note == 50, str(audition.last_note))
	audition.free()
	var mutated := Mutator.mutate(config, 0.4, 3) as SynthDrumKitConfiguration
	check("a variation of the kit", mutated != null and mutated.pieces.size() == 11 and mutated.pieces[0] != config.pieces[0]
			and mutated.pieces[0].key == 36 and peak(mono(stereo(mutated, 36))) > 0.05)

# What the editor does with a kit.
func test_editor() -> void:
	var low := va()
	low.amplitude_modulation.source.attack = 1.5
	var sound := kit([piece(50, va()), piece(52, low, {"volume_db": 20.0})])
	var baker := SynthBake.new()
	baker.source = sound
	check("a bake of a kit takes a key with a piece", Array(baker.get_bake_notes()) == [50], str(baker.get_bake_notes()))
	var index := SoundIndex.new()
	var entry := SoundIndex.Entry.new()
	entry.kind = SoundIndex.Kind.SOUND
	index._take(entry, sound)
	check("the sound browser plays a kit on a key with a piece", entry.note == 50, str(entry.note))
	check("the play strip holds as long as the slowest piece", Audition.gate_times(sound).x == Audition.gate_times(low).x
			and Audition.gate_times(low).x > Audition.gate_times(va()).x, str(Audition.gate_times(sound)))
	var wobble := va()
	wobble.pitch_modulation.source = LFO.new()
	wobble.pitch_modulation.mod_amount = 1.0
	var two := kit([piece(50, wobble), piece(52, wobble)])
	var names := Traces.collect(two, 52.0, 1.0, PackedStringArray()).map(func(e: Dictionary) -> String: return e.name)
	check("the curves are those of the note's piece", names.has("piece1.pitch") and not names.has("piece0.pitch"), str(names))
	var preset := load(KIT_PATH) as SynthDrumKitConfiguration
	var worst := 0.0
	var changed := 0
	var original: Array = preset.pieces.map(func(p: SynthDrumKitPiece) -> float: return piece_level(p))
	for seed_value: int in [1, 5]:
		var out := Mutator.mutate(preset, 0.4, seed_value) as SynthDrumKitConfiguration
		for i in out.pieces.size():
			worst = maxf(worst, absf(piece_level(out.pieces[i]) - original[i]))
			if out.pieces[i].configuration.get("decay") != preset.pieces[i].configuration.get("decay"):
				changed += 1
	check("a variation moves the pieces and keeps each at its loudness", changed > 5 and worst < 3.0, "%d pieces, %f dB" % [changed, worst])
	# A quiet kit is turned up by its pieces, over their whole range.
	var loud := kit([piece(50, va(), {"volume_db": 14.0})])
	Mutator._apply_gain(loud, 4.0, PackedStringArray())
	check("a piece is turned up past a layer's range", absf(loud.pieces[0].volume_db - 18.0) < 0.001, str(loud.pieces[0].volume_db))

func piece_level(of: SynthDrumKitPiece) -> float:
	return Mutator.measure(kit([of])).get("level", -100.0)

func test_cue() -> void:
	var catalog := CueCatalog.from_dict({"version": 1, "instruments": {"drums": {"config": KIT_PATH, "role": "drums", "default_note": 36}}})
	var problems := catalog.validate_presets()
	check("a kit in a cue catalog", catalog.errors.is_empty() and problems.is_empty()
			and catalog.create_configuration("drums") is SynthDrumKitConfiguration, str(catalog.errors) + str(problems))
	var cue := "tempo 120\nstate a:\n  note(\"36 [42 42] 38 46\").s(\"drums\")\n"
	var result: Dictionary = RendererScript.render(cue, {"duration_cycles": 1, "sample_rate": SR, "tail_sec": 0.3}, catalog)
	var notes: Array = (result.get("events", []) as Array).filter(func(e: Dictionary) -> bool: return e.get("type") == "note")
	check("a cue plays the kit", result.ok and notes.map(func(e: Dictionary) -> int: return int(e.note)) == [36, 42, 42, 38, 46],
			str(result.get("diagnostics")) + str(notes.map(func(e: Dictionary) -> Variant: return e.note)))
	if result.ok and notes.size() == 5:
		var heard := mono(result.frames)
		var quiet := []
		for note: Dictionary in notes:
			if peak(heard, int(note.on_frame), int(note.on_frame) + 2000) < 0.03:
				quiet.append(int(note.note))
		check("every hit of the cue is heard", quiet.is_empty(), str(quiet))
