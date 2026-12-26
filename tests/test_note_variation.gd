extends SceneTree
# Note variation (vary_pitch, vary_volume, vary_tone): measured note by note for every engine,
# layered sounds and drum kits, repeatability, mono and legato, bad numbers.
# Run: bash tests/verify.sh --no-build tests/test_note_variation.gd

const RATE := 44100
const NOTES := 40
const SPACING := 11025 # Frames from note to note
const HELD := 8820
const WAVE_SAW := 3
const MUTATOR_PATH := "res://addons/godot_synth/variations/synth_sound_mutator.gd"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func _initialize() -> void:
	test_settings()
	test_zero()
	test_engines()
	test_tone()
	test_seed_and_repeat()
	test_layers()
	test_kit()
	test_mono()
	test_overlap_glide()
	test_echoes()
	test_stereo()
	test_left_alone()
	test_resonator_seed()
	test_renderer()
	test_running_player.call_deferred()

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# --- sounds ---------------------------------------------------------------------------------

func make_va(wave: int = 0) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 0.4
	amp.mod_type = 0
	var adsr := ADSR.new()
	adsr.attack = 0.002
	adsr.decay = 0.002
	adsr.sustain_level = 1.0
	adsr.release = 0.005
	amp.source = adsr
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.5 # A sine is a sine only here
	sound.pulse_width_modulation = width
	sound.top_waveform = wave
	sound.middle_waveform = wave
	sound.bottom_waveform = wave
	sound.reset_phase_on_note = true
	return sound

func make_sample(granular: bool) -> SynthSampleConfiguration:
	# One second of a 441 Hz sine.
	var data := PackedByteArray()
	data.resize(RATE * 2)
	for i: int in RATE:
		data.encode_s16(i * 2, int(sin(TAU * 441.0 * i / RATE) * 12000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.data = data
	var sound := SynthSampleConfiguration.new()
	sound.sample = wav
	sound.granular = granular
	return sound

func make_drum(model: int) -> SynthDrumConfiguration:
	var sound := SynthDrumConfiguration.new()
	sound.model = model
	# A plain tone, so that its pitch can be measured.
	for name: String in ["tone", "snap", "drive", "sweep"]:
		sound.get_parameter(name).base_value = 0.0
	sound.get_parameter("decay").base_value = 0.2
	return sound

func layered(sounds: Array[SynthConfiguration]) -> SynthLayeredConfiguration:
	var out := SynthLayeredConfiguration.new()
	var layers: Array[SynthLayer] = []
	for sound: SynthConfiguration in sounds:
		var layer := SynthLayer.new()
		layer.configuration = sound
		layers.append(layer)
	out.layers = layers
	return out

func filtered(cutoff: float) -> VASynthConfiguration:
	var sound := make_va(WAVE_SAW)
	var filter := LowPassFilter.new()
	filter.cutoff_base_value = cutoff
	var chain := EffectChain.new()
	chain.add_effect(filter)
	sound.effect_chain = chain
	return sound

# --- rendering and measuring ----------------------------------------------------------------

func play(sound: SynthConfiguration, count: int = NOTES, note: float = 60.0, controls: Array = []) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	var track := mixer.add_track(sound)
	for k: int in count:
		var sent: Dictionary = controls[k % controls.size()] if not controls.is_empty() else {}
		mixer.schedule_note(track, note, 1.0, k * SPACING, k * SPACING + HELD, sent)
	var frames := mixer.render(count * SPACING)
	var out := PackedFloat32Array()
	out.resize(frames.size())
	for i: int in frames.size():
		out[i] = frames[i].x
	return out

func part(audio: PackedFloat32Array, k: int) -> PackedFloat32Array:
	return audio.slice(k * SPACING, (k + 1) * SPACING)

func rms(audio: PackedFloat32Array, from: int = 200, to: int = 6000) -> float:
	var sum := 0.0
	for i: int in range(from, to):
		sum += audio[i] * audio[i]
	return sqrt(sum / (to - from))

# How much of the signal is high: the level of its differences over its own.
func brightness(audio: PackedFloat32Array) -> float:
	var sum := 0.0
	for i: int in range(500, 6000):
		sum += (audio[i] - audio[i - 1]) ** 2
	return sqrt(sum / 5500.0) / maxf(rms(audio, 500, 6000), 1.0e-9)

func likeness(audio: PackedFloat32Array, lag: int) -> float:
	var sum := 0.0
	var first := 0.0
	var second := 0.0
	for i: int in range(200, 3200):
		sum += audio[i] * audio[i + lag]
		first += audio[i] * audio[i]
		second += audio[i + lag] * audio[i + lag]
	return sum / maxf(sqrt(first * second), 1.0e-12)

# The period in samples near `about`, by autocorrelation.
func period(audio: PackedFloat32Array, about: float) -> float:
	var best := 0
	var score := -2.0
	for lag: int in range(int(about * 0.93), int(about * 1.07) + 2):
		var found := likeness(audio, lag)
		if found > score:
			score = found
			best = lag
	var before := likeness(audio, best - 1)
	var after := likeness(audio, best + 1)
	var bend := before - 2.0 * score + after
	return best + (0.5 * (before - after) / bend if bend != 0.0 else 0.0)

# Cents from each plain note to the varied one.
func cents(plain: PackedFloat32Array, varied: PackedFloat32Array, about: float, count: int = NOTES) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	for k: int in count:
		out.append(1200.0 * log(period(part(plain, k), about) / period(part(varied, k), about)) / log(2.0))
	return out

func decibels(plain: PackedFloat32Array, varied: PackedFloat32Array, count: int = NOTES) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	for k: int in count:
		out.append(linear_to_db(rms(part(varied, k)) / maxf(rms(part(plain, k)), 1.0e-9)))
	return out

func lowest(values: PackedFloat64Array) -> float:
	var out := values[0]
	for value: float in values:
		out = minf(out, value)
	return out

func highest(values: PackedFloat64Array) -> float:
	var out := values[0]
	for value: float in values:
		out = maxf(out, value)
	return out

func mean(values: PackedFloat64Array) -> float:
	var sum := 0.0
	for value: float in values:
		sum += value
	return sum / values.size()

func summary(values: PackedFloat64Array) -> String:
	return "%.2f to %.2f, mean %.2f" % [lowest(values), highest(values), mean(values)]

func apart(a: PackedFloat64Array, b: PackedFloat64Array) -> float:
	var out := 0.0
	for i: int in a.size():
		out = maxf(out, absf(a[i] - b[i]))
	return out

# --- tests ----------------------------------------------------------------------------------

func test_settings() -> void:
	var sound := make_va()
	check("all three are off by default", sound.vary_pitch == 0.0 and sound.vary_volume == 0.0 and sound.vary_tone == 0.0)
	sound.vary_pitch = 20.0
	sound.vary_volume = 3.0
	sound.vary_tone = 0.5
	for bad: float in [NAN, INF, -INF]:
		sound.vary_pitch = bad
		sound.vary_volume = bad
		sound.vary_tone = bad
	check("NaN and infinity are refused", sound.vary_pitch == 20.0 and sound.vary_volume == 3.0 and sound.vary_tone == 0.5)
	sound.vary_pitch = -5.0
	sound.vary_volume = -1.0
	sound.vary_tone = -1.0
	check("negatives are clamped to 0", sound.vary_pitch == 0.0 and sound.vary_volume == 0.0 and sound.vary_tone == 0.0)
	sound.vary_pitch = 1.0e9
	sound.vary_volume = 100.0
	sound.vary_tone = 100.0
	check("the upper limits", sound.vary_pitch == 4800.0 and sound.vary_volume == 12.0 and sound.vary_tone == 2.0)
	var copy := sound.duplicate() as VASynthConfiguration
	check("duplicate() copies them", copy.vary_pitch == 4800.0 and copy.vary_volume == 12.0 and copy.vary_tone == 2.0)
	var mutator: GDScript = load(MUTATOR_PATH)
	var relative: SynthConfiguration = mutator.mutate(sound, 1.0, 3)
	check("SynthSoundMutator keeps them and leaves them alone",
			relative.vary_pitch == 4800.0 and relative.vary_volume == 12.0 and relative.vary_tone == 2.0)

func test_zero() -> void:
	var sound := filtered(1500.0)
	var before := play(sound, 4)
	sound.vary_pitch = 30.0
	sound.vary_volume = 6.0
	sound.vary_tone = 1.0
	var varied := play(sound, 4)
	sound.vary_pitch = 0.0
	sound.vary_volume = 0.0
	sound.vary_tone = 0.0
	check("back at 0 the samples are the same again", play(sound, 4) == before)
	check("and they differ while on", varied != before)

func test_engines() -> void:
	# [name, sound, note, rough period in samples]
	var sounds := [
		["virtual analog", make_va(), 60.0, RATE / 261.63],
		["sample", make_sample(false), 60.0, 100.0],
		["granular sample", make_sample(true), 60.0, 100.0],
		["drum", make_drum(SynthDrumEngine.MODEL_TOM), 45.0, 0.0],
		["formant", SynthFormantConfiguration.new(), 48.0, RATE / 130.81],
		["resonator", ResonatorSynthConfiguration.new(), 60.0, RATE / 261.63],
	]
	for entry: Array in sounds:
		var name: String = entry[0]
		var sound: SynthConfiguration = entry[1]
		var note: float = entry[2]
		var plain := play(sound, NOTES, note)
		var about: float = entry[3] if entry[3] > 0.0 else strongest_period(part(plain, 0))

		sound.vary_volume = 6.0
		var level := decibels(plain, play(sound, NOTES, note))
		# A granular sound places its grains by chance, so its level is rougher.
		var slack := 1.5 if name == "granular sample" else 0.1
		check(name + ": vary_volume is only quieter, up to its size",
				lowest(level) >= -6.0 - slack and highest(level) <= slack and highest(level) - lowest(level) > 3.0
				and absf(mean(level) + 3.0) < 1.2, summary(level))
		sound.vary_volume = 0.0

		sound.vary_pitch = 50.0
		var pitch := cents(plain, play(sound, NOTES, note), about)
		# Noise and strings are measured less exactly than a plain wave.
		var margin := 4.0 if name in ["virtual analog", "sample"] else 12.0
		check(name + ": vary_pitch is up to that far, both ways",
				lowest(pitch) >= -50.0 - margin and highest(pitch) <= 50.0 + margin
				and lowest(pitch) < -20.0 and highest(pitch) > 20.0 and absf(mean(pitch)) < 18.0, summary(pitch))
		sound.vary_pitch = 0.0

func strongest_period(audio: PackedFloat32Array) -> float:
	var crossings := 0
	var first := -1
	var last := -1
	for i: int in range(1500, 6000):
		if audio[i - 1] < 0.0 and audio[i] >= 0.0:
			if first < 0:
				first = i
			else:
				crossings += 1
			last = i
	return float(last - first) / maxi(crossings, 1)

func test_tone() -> void:
	var sound := filtered(1200.0)
	var plain := play(sound)
	sound.vary_tone = 1.0
	var varied := play(sound)
	var ratios := PackedFloat64Array()
	for k: int in NOTES:
		ratios.append(brightness(part(varied, k)) / brightness(part(plain, k)))
	check("vary_tone moves a filter's cutoff both ways",
			lowest(ratios) < 0.8 and highest(ratios) > 1.2 and lowest(ratios) > 0.4 and highest(ratios) < 2.2, summary(ratios))

	# A cutoff sent with the note still counts, with the variation on top.
	var controls := [{"fx0.cutoff": 400.0}]
	var low := play(sound, NOTES, 60.0, controls)
	var lower := 0
	for k: int in NOTES:
		if brightness(part(low, k)) < brightness(part(varied, k)):
			lower += 1
	check("per-note controls still work with vary_tone", lower >= NOTES - 4 and low != play(filtered(400.0)), str(lower))

	var top := filtered(20000.0)
	top.vary_tone = 2.0
	var finite := true
	for value: float in play(top, 8):
		finite = finite and is_finite(value) and absf(value) <= 1.0
	check("a cutoff at the top of its range stays clean", finite)

	var bare := make_va(WAVE_SAW)
	var before := play(bare, 8)
	bare.vary_tone = 2.0
	check("without a filter vary_tone changes nothing", play(bare, 8) == before)

func test_seed_and_repeat() -> void:
	var sound := make_va()
	var plain := play(sound)
	sound.vary_volume = 12.0
	var once := play(sound)
	check("an offline render repeats", once == play(sound))
	var level := decibels(plain, once)
	var distinct := {}
	for value: float in level:
		distinct[snappedf(value, 0.01)] = true
	check("different notes differ", distinct.size() > NOTES - 4, str(distinct.size()))

	var seeded := decibels(plain, play(sound, NOTES, 60.0, [{"seed": 5}]))
	check("the same seed repeats exactly", highest(seeded) - lowest(seeded) < 0.001, summary(seeded))
	var two := decibels(plain, play(sound, 2, 60.0, [{"seed": 5}, {"seed": 6}]), 2)
	check("another seed differs", absf(two[0] - two[1]) > 0.01, str(two))

	# Its own draws, not those of a random source on the same note.
	var random := SynthRandomModSource.new()
	random.min_value = 0.0
	random.max_value = 1.0
	var with_source := make_va()
	with_source.amplitude_modulation.source = random
	var drawn := decibels(plain, play(with_source))
	var same := 0
	for k: int in NOTES:
		# Both as the number from 0 to 1 they drew.
		if absf(db_to_linear(drawn[k]) - (-level[k] / 12.0)) < 0.001:
			same += 1
	check("the draws are not those of a SynthRandomModSource", same < 3, str(same))

	sound.vary_pitch = 50.0
	sound.vary_volume = 12.0
	var both_level := decibels(plain, play(sound))
	var both_pitch := cents(plain, play(sound), RATE / 261.63)
	var matching := 0.0
	for k: int in NOTES:
		matching += (both_pitch[k] / 50.0) * (both_level[k] / 6.0 + 1.0)
	check("pitch and volume are drawn apart", absf(matching / NOTES) < 0.2, str(matching / NOTES))

	var bright := filtered(1200.0)
	var dull := play(bright)
	bright.vary_tone = 1.0
	var toned := play(bright)
	bright.vary_tone = 0.0
	bright.vary_pitch = 50.0
	var moved := cents(dull, play(bright), RATE / 261.63)
	matching = 0.0
	for k: int in NOTES:
		matching += (moved[k] / 50.0) * log(brightness(part(toned, k)) / brightness(part(dull, k)))
	check("pitch and tone are drawn apart", absf(matching / NOTES) < 0.1, str(matching / NOTES))

func test_layers() -> void:
	var first := make_va()
	var second := make_va()
	var about := RATE / 261.63
	var both := layered([first, second])
	var layers: Array[SynthLayer] = both.layers
	# Each layer alone, the other silent.
	var alone := func(index: int) -> PackedFloat32Array:
		layers[1 - index].volume_db = -80.0
		var out := play(both)
		layers[1 - index].volume_db = 0.0
		return out
	var plain_first: PackedFloat32Array = alone.call(0)
	var plain_second: PackedFloat32Array = alone.call(1)

	both.vary_pitch = 40.0
	var outer_first := cents(plain_first, alone.call(0), about)
	var outer_second := cents(plain_second, alone.call(1), about)
	check("the outer sound moves all layers together",
			apart(outer_first, outer_second) < 3.0 and highest(outer_first) > 20.0 and lowest(outer_first) < -20.0,
			"%s apart %.2f" % [summary(outer_first), apart(outer_first, outer_second)])

	both.vary_pitch = 0.0
	first.vary_pitch = 40.0
	var own_first := cents(plain_first, alone.call(0), about)
	var own_second := cents(plain_second, alone.call(1), about)
	check("a layer's own setting moves only that layer",
			highest(own_first) > 20.0 and lowest(own_first) < -20.0 and highest(own_second) < 1.0 and lowest(own_second) > -1.0,
			summary(own_first) + " / " + summary(own_second))

	check("the outer sound draws apart from its first layer", apart(outer_first, own_first) > 20.0,
			str(apart(outer_first, own_first)))

	both.vary_pitch = 40.0
	var sum_first := cents(plain_first, alone.call(0), about)
	var error := 0.0
	for k: int in NOTES:
		error = maxf(error, absf(sum_first[k] - outer_first[k] - own_first[k]))
	check("and the two add up", error < 4.0, str(error))

	first.vary_pitch = 0.0
	both.vary_pitch = 0.0
	both.vary_volume = 6.0
	var quieter := decibels(plain_first, alone.call(0))
	check("vary_volume of the outer sound", lowest(quieter) >= -6.1 and highest(quieter) <= 0.1
			and highest(quieter) - lowest(quieter) > 3.0, summary(quieter))

	var dark := layered([filtered(1200.0)])
	var plain := play(dark)
	dark.vary_tone = 1.0
	var varied := play(dark)
	var ratios := PackedFloat64Array()
	for k: int in NOTES:
		ratios.append(brightness(part(varied, k)) / brightness(part(plain, k)))
	check("vary_tone of the outer sound reaches a layer's filter", lowest(ratios) < 0.8 and highest(ratios) > 1.2, summary(ratios))

func test_kit() -> void:
	var drum := make_drum(SynthDrumEngine.MODEL_TOM)
	var kit := SynthDrumKitConfiguration.new()
	var piece := SynthDrumKitPiece.new()
	piece.configuration = drum
	piece.key = 45
	piece.play_note = 45
	var pieces: Array[SynthDrumKitPiece] = [piece]
	kit.pieces = pieces
	var plain := play(kit, NOTES, 45.0)
	var about := strongest_period(part(plain, 0))
	for entry: Array in [["the kit", kit], ["a piece", drum]]:
		var sound: SynthConfiguration = entry[1]
		sound.vary_pitch = 50.0
		var pitch := cents(plain, play(kit, NOTES, 45.0), about)
		check("vary_pitch of " + entry[0], lowest(pitch) < -20.0 and highest(pitch) > 20.0
				and lowest(pitch) > -62.0 and highest(pitch) < 62.0, summary(pitch))
		sound.vary_pitch = 0.0
		sound.vary_volume = 6.0
		var level := decibels(plain, play(kit, NOTES, 45.0))
		check("vary_volume of " + entry[0], lowest(level) >= -6.1 and highest(level) <= 0.1
				and highest(level) - lowest(level) > 3.0, summary(level))
		sound.vary_volume = 0.0

# A held sine with a second note on top of it, in a mono or legato sound.
func overlap(sound: SynthConfiguration, second: float, polyphony: int = 16) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	var track := mixer.add_track(sound, polyphony)
	for k: int in 12:
		var at := k * 22050
		mixer.schedule_note(track, 60.0, 1.0, at, at + 17640)
		mixer.schedule_note(track, second, 1.0, at + 8820, at + 13230)
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(12 * 22050):
		out.append(frame.x)
	return out

# The largest step from one sample to the next, where notes change.
func steepest(audio: PackedFloat32Array) -> float:
	var out := 0.0
	for k: int in 12:
		for from: int in [k * 22050 + 8600, k * 22050 + 13000]:
			for i: int in range(from, from + 600):
				out = maxf(out, absf(audio[i] - audio[i - 1]))
	return out

func test_mono() -> void:
	var sound := make_va()
	sound.voice_mode = SynthConfiguration.VOICE_LEGATO
	var plain_step := steepest(overlap(sound, 67.0))
	sound.vary_pitch = 40.0
	sound.vary_volume = 12.0
	sound.vary_tone = 1.0
	var legato := overlap(sound, 67.0)
	check("a legato note makes no click", steepest(legato) <= plain_step * 1.05, "%f against %f" % [steepest(legato), plain_step])
	var held := 0.0
	for k: int in 12:
		var at := k * 22050
		held = maxf(held, absf(linear_to_db(rms(legato.slice(at, at + 22050), 9500, 12500)
				/ rms(legato.slice(at, at + 22050), 4000, 7000))))
	check("and keeps the level of the note it took over", held < 0.1, "%.3f dB" % held)

	for entry: Array in [["mono", SynthConfiguration.VOICE_MONO, 16], ["stolen", SynthConfiguration.VOICE_POLY, 1]]:
		var other := make_va()
		other.voice_mode = entry[1]
		var plain := steepest(overlap(other, 67.0, entry[2]))
		other.vary_volume = 12.0
		var step := steepest(overlap(other, 67.0, entry[2]))
		check("a %s voice moves to the new level without a click" % entry[0], step <= plain * 1.05,
				"%f against %f" % [step, plain])

	test_glide()

# The length in cents (above `about`) of each whole cycle between two frames.
func cycles(audio: PackedFloat32Array, from: int, to: int, about: float) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	var last := -1.0
	for i: int in range(from, to):
		if audio[i - 1] < 0.0 and audio[i] >= 0.0:
			var at := float(i - 1) + audio[i - 1] / (audio[i - 1] - audio[i])
			if last >= 0.0:
				out.append(1200.0 * log(about / (at - last)) / log(2.0))
			last = at
	return out

# The same note again and again, gliding: all that moves is the variation.
func test_glide() -> void:
	var sound := make_va()
	sound.vary_pitch = 100.0
	sound.glide_time = 0.05
	sound.glide_mode = SynthConfiguration.GLIDE_ALWAYS
	var audio := play(sound, 12)
	var jump := 0.0 # From one cycle to the next, inside a note
	var seam := 0.0 # From the end of a note to the start of the next
	var moved := 0.0
	var ended := 0.0
	for k: int in 12:
		var found := cycles(audio, k * SPACING + 100, k * SPACING + HELD, RATE / 261.63)
		for i: int in range(1, found.size()):
			jump = maxf(jump, absf(found[i] - found[i - 1]))
		if k > 0:
			seam = maxf(seam, absf(found[0] - ended))
			moved = maxf(moved, absf(found[found.size() - 1] - found[0]))
		ended = found[found.size() - 1]
	check("a glide starts at the pitch heard and ends on the varied one without a step",
			jump < 26.0 and seam < 26.0 and moved > 60.0,
			"largest step %.1f cents, between notes %.1f, moved %.1f" % [jump, seam, moved])

# Two of the same note, the second while the first sounds: the glide starts where
# the pitch is, whatever each has drawn.
func test_overlap_glide() -> void:
	var outer := make_va()
	var inner := make_va()
	var sounds := {
		"a mono glide": [outer, outer],
		"a mono glide of a layered sound": [layered([make_va()]), null],
		"a mono glide of a layer's own setting": [layered([inner]), inner],
	}
	sounds["a mono glide of a layered sound"][1] = sounds["a mono glide of a layered sound"][0]
	for name: String in sounds:
		var sound: SynthConfiguration = sounds[name][0]
		var varied: SynthConfiguration = sounds[name][1]
		sound.voice_mode = SynthConfiguration.VOICE_MONO
		sound.glide_time = 1.0
		varied.vary_pitch = 100.0
		var audio := overlap(sound, 60.0)
		var step := 0.0
		for k: int in 12:
			var at := k * 22050 + 8820
			var before := cycles(audio, at - 1500, at - 100, RATE / 261.63)
			var after := cycles(audio, at + 400, at + 1100, RATE / 261.63)
			step = maxf(step, absf(mean(after) - mean(before)))
		check(name + " starts at the pitch heard", step < 12.0, "%.1f cents" % step)

# --- echoes ---------------------------------------------------------------------------------

func with_delay(sound: SynthConfiguration) -> SynthConfiguration:
	var delay := PingPongDelay.new()
	delay.get_parameter("delay_time").base_value = 0.4
	delay.get_parameter("feedback").base_value = 0.9
	delay.get_parameter("mix").base_value = 0.5
	var chain := EffectChain.new()
	chain.add_effect(delay)
	sound.effect_chain = chain
	return sound

# One loud note, then quiet ones on the same voice while its echoes ring.
func echoes(sound: SynthConfiguration, polyphony: int) -> PackedFloat32Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	var track := mixer.add_track(sound, polyphony)
	mixer.schedule_note(track, 60.0, 1.0, 0, 4410)
	for k: int in range(1, 9):
		mixer.schedule_note(track, 60.0, 0.001, k * 22050, k * 22050 + 4410)
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(9 * 22050):
		out.append(frame.x + frame.y)
	return out

func test_echoes() -> void:
	var mono := with_delay(make_va())
	mono.voice_mode = SynthConfiguration.VOICE_MONO
	var on_layer := layered([with_delay(make_va())])
	on_layer.voice_mode = SynthConfiguration.VOICE_MONO
	var on_sum := with_delay(layered([make_va()]))
	on_sum.voice_mode = SynthConfiguration.VOICE_MONO
	for entry: Array in [["a mono voice", mono, 16], ["a stolen voice", with_delay(make_va()), 1],
			["a layer's effects", on_layer, 16], ["a layered sound's effects", on_sum, 16]]:
		var sound: SynthConfiguration = entry[1]
		var plain := echoes(sound, entry[2])
		sound.vary_volume = 12.0
		var varied := echoes(sound, entry[2])
		# Wherever an echo of the loud note is heard: the quiet notes are far below.
		var found := PackedFloat64Array()
		for from: int in range(8820, plain.size() - 2205, 2205):
			if rms(plain, from, from + 2205) > 0.002:
				found.append(window(plain, varied, from, from + 2205))
		check("what still rings keeps its level: " + entry[0], found.size() > 8 and highest(found) - lowest(found) < 0.3, summary(found))

# --- the rest -------------------------------------------------------------------------------

func test_stereo() -> void:
	for with_effects: bool in [false, true]:
		var sound := make_va()
		sound.unison = 3
		sound.unison_spread = 1.0
		if with_effects:
			var chain := EffectChain.new()
			chain.add_effect(LowPassFilter.new())
			sound.effect_chain = chain
		var plain := SynthOfflineRenderer.render_note_stereo(sound, 60.0, 1.0, 0.2, 0.15, RATE)
		sound.vary_volume = 12.0
		var varied := SynthOfflineRenderer.render_note_stereo(sound, 60.0, 1.0, 0.2, 0.15, RATE)
		var sides: Array[float] = []
		for side: int in 2:
			var sums: Array[float] = [0.0, 0.0]
			for i: int in range(500, 6000):
				sums[0] += plain[i][side] ** 2
				sums[1] += varied[i][side] ** 2
			sides.append(linear_to_db(sqrt(sums[1] / sums[0])))
		check("both sides get the level%s" % (", ahead of effects" if with_effects else ""),
				absf(sides[0] - sides[1]) < 0.1 and sides[0] < -0.5, str(sides))

# How much quieter each window of the varied render is than of the plain one.
func window(plain: PackedFloat32Array, varied: PackedFloat32Array, from: int, to: int) -> float:
	return linear_to_db(rms(varied, from, to) / maxf(rms(plain, from, to), 1.0e-9))

func mixed_down(mixer: SynthOfflineMixer, frames: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(frames):
		out.append(frame.x)
	return out

# A voice that is handed a note of velocity 0, and a choked drum whose voice is hit again.
func test_left_alone() -> void:
	var sound := make_va()
	var silent := func() -> PackedFloat32Array:
		var mixer := SynthOfflineMixer.new()
		mixer.init(RATE)
		var track := mixer.add_track(sound, 1)
		for k: int in 8:
			mixer.schedule_note(track, 60.0, 1.0, k * 11025, k * 11025 + 8820)
			mixer.schedule_note(track, 60.0, 0.0, k * 11025 + 4410, k * 11025 + 5000)
		return mixed_down(mixer, 8 * 11025)
	var plain: PackedFloat32Array = silent.call()
	sound.vary_volume = 12.0
	var varied: PackedFloat32Array = silent.call()
	var off := 0.0
	for k: int in 8:
		var at := k * 11025 + 4410
		off = maxf(off, absf(window(plain, varied, at + 60, at + 180) - window(plain, varied, at - 2000, at)))
	check("a silent note leaves the level of what it cuts off", off < 0.3, "%.2f dB" % off)

	var open := make_drum(SynthDrumEngine.MODEL_TOM)
	var kit := SynthDrumKitConfiguration.new()
	var pieces: Array[SynthDrumKitPiece] = []
	for key: int in [46, 42]:
		var piece := SynthDrumKitPiece.new()
		piece.configuration = open if key == 46 else make_drum(SynthDrumEngine.MODEL_TOM)
		piece.key = key
		piece.play_note = 45
		piece.choke_group = 1
		pieces.append(piece)
	kit.pieces = pieces
	var choked := func() -> PackedFloat32Array:
		var mixer := SynthOfflineMixer.new()
		mixer.init(RATE)
		var track := mixer.add_track(kit, 2, 1) # The oldest voice is taken
		for k: int in 8:
			var at := k * 22050
			mixer.schedule_note(track, 46.0, 1.0, at, at + 100)
			mixer.schedule_note(track, 42.0, 0.00001, at + 4410, at + 4500)
			mixer.schedule_note(track, 46.0, 0.00001, at + 4450, at + 4500)
		return mixed_down(mixer, 8 * 22050)
	plain = choked.call()
	open.vary_volume = 12.0
	varied = choked.call()
	off = 0.0
	for k: int in 8:
		var at := k * 22050 + 4450
		off = maxf(off, absf(window(plain, varied, at + 5, at + 100) - window(plain, varied, at - 2000, at - 100)))
	check("a choked drum fades at its own level on a voice hit again", off < 0.5, "%.2f dB" % off)

func test_resonator_seed() -> void:
	var sound := ResonatorSynthConfiguration.new()
	var plain := play(sound, 12)
	sound.vary_volume = 12.0
	var same := decibels(plain, play(sound, 12, 60.0, [{"seed": 5}]), 12)
	check("a resonator note takes a seed", highest(same) - lowest(same) < 0.001, summary(same))
	var two := decibels(plain, play(sound, 2, 60.0, [{"seed": 5}, {"seed": 6}]), 2)
	check("and another seed differs", absf(two[0] - two[1]) > 0.01, str(two))

# A paused player's playback, mixed by hand: settings changed while it plays.
func test_running_player() -> void:
	var sound := make_va()
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	root.add_child(player)
	player.play()
	for i: int in 4:
		await process_frame
	player.stream_paused = true
	var until := Time.get_ticks_msec() + 100
	while Time.get_ticks_msec() < until:
		await process_frame
	var source := KeyboardTrackingModSource.new()
	var moved := 0.0
	var followed := 0.0
	for turn: int in 2:
		sound.vary_pitch = 100.0 * turn
		var most := 0.0
		for i: int in 8:
			var note := player.get_context()
			player.play_note_on_context(note, 60.0, 1.0)
			player.get_stream_playback().mix_audio(1.0, 512)
			most = maxf(most, absf(note.get_sounding_note() - 60.0))
			var heard := SynthNoteContext.new()
			heard.note = note.get_sounding_note()
			followed = maxf(followed, absf(source.get_value(note) - source.get_value(heard)))
			player.play_note_off_context(note)
			player.get_stream_playback().mix_audio(1.0, 512)
		if turn == 0:
			check("a player without variation plays the note", most < 0.001, str(most))
		moved = most
	check("a setting changed on a running player reaches the next notes", moved > 0.2 and moved < 1.01, str(moved))
	check("keyboard tracking follows the varied pitch", followed < 0.00001, str(followed))
	player.free()
	finish()

# The single-note renderer, not the mixer, draws the same every time too.
func test_renderer() -> void:
	var sound := make_va()
	sound.vary_volume = 12.0
	var renderer := SynthOfflineRenderer.new()
	var first := renderer.render_note(sound, 60.0, 1.0, 0.2, 0.05, RATE)
	check("SynthOfflineRenderer repeats", first == renderer.render_note(sound, 60.0, 1.0, 0.2, 0.05, RATE) and first.size() > 0)
