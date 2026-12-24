extends SceneTree
# The drawn envelope (SynthCurveModSource), the step sequence (SynthStepModSource)
# and the random value (SynthRandomModSource): their values, their shape in rendered
# audio, note endings, repeatable renders, fields, bad values, save and load.
# Run: bash tests/verify.sh --no-build tests/test_mod_sources.gd

const SR := 44100
const SINE := 0

var failures: Array[String] = []

func check(name: String, ok: bool, detail := "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

# --- Sources and sounds ---------------------------------------------------------

# 0 -> 1 at a quarter -> 0.25 at half -> 0.75 at the end, straight lines.
func shape(end := 0.75) -> Curve:
	var curve := Curve.new()
	var points: Array[Vector2] = [Vector2(0.0, 0.0), Vector2(0.25, 1.0), Vector2(0.5, 0.25), Vector2(1.0, end)]
	for i in points.size():
		var left := 0.0 if i == 0 else (points[i].y - points[i - 1].y) / (points[i].x - points[i - 1].x)
		var right := 0.0 if i == points.size() - 1 else (points[i + 1].y - points[i].y) / (points[i + 1].x - points[i].x)
		curve.add_point(points[i], left, right, Curve.TANGENT_LINEAR, Curve.TANGENT_LINEAR)
	return curve

func shape_at(x: float, end := 0.75) -> float:
	if x >= 1.0:
		return end
	if x < 0.25:
		return x * 4.0
	if x < 0.5:
		return 1.0 - (x - 0.25) * 3.0
	return 0.25 + (end - 0.25) * (x - 0.5) * 2.0

func curve_source(curve: Curve, duration: float, loop := false) -> SynthCurveModSource:
	var source := SynthCurveModSource.new()
	source.curve = curve
	source.duration = duration
	source.loop = loop
	return source

func step_source(steps: Array, rate: float, glide := 0.0, loop := true) -> SynthStepModSource:
	var source := SynthStepModSource.new()
	source.steps = PackedFloat32Array(steps)
	source.rate = rate
	source.glide = glide
	source.loop = loop
	return source

func random_source(rate := 0.0, seed_value := 0, smooth := false, low := 0.0, high := 1.0) -> SynthRandomModSource:
	var source := SynthRandomModSource.new()
	source.rate = rate
	source.seed = seed_value
	source.smooth = smooth
	source.min_value = low
	source.max_value = high
	return source

func param(base: float, source: ModulationSource = null, amount := 1.0, low := -100.0, high := 100.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = base
	p.mod_amount = amount
	p.source = source
	return p

func patch(amplitude: ModulatedParameter = null) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	sound.amplitude_modulation = amplitude if amplitude != null else param(0.5)
	sound.pitch_modulation = param(0.0)
	sound.pulse_width_modulation = param(0.5)
	sound.top_waveform = SINE
	sound.middle_waveform = SINE
	sound.bottom_waveform = SINE
	return sound

# An output gain that follows `source`, on a clip that does not clip.
func gain_effect(source: ModulationSource) -> ClipDistortion:
	var d := ClipDistortion.new()
	d.get_parameter("drive").base_value = 0.0
	d.get_parameter("mix").base_value = 1.0
	d.get_parameter("output_gain").base_value = 0.0 if source != null else 1.0
	d.get_parameter("output_gain").mod_max = 1.0
	if source != null:
		d.get_parameter("output_gain").mod_amount = 1.0
		d.get_parameter("output_gain").source = source
	return d

func gained(source: ModulationSource, master := false) -> VASynthConfiguration:
	var sound := patch()
	var chain := EffectChain.new()
	chain.add_effect(gain_effect(source))
	if master:
		sound.master_effect_chain = chain
	else:
		sound.effect_chain = chain
	return sound

func render(sound: SynthConfiguration, seconds: float, release := -1.0, sr := SR, block := 512) -> PackedFloat32Array:
	return SynthOfflineRenderer.render_note(sound, 57.0, 1.0, seconds, release, sr, block)

# Largest difference between out / reference and expect(time), where the reference is loud.
func ratio_error(out: PackedFloat32Array, reference: PackedFloat32Array, sr: int, expect: Callable) -> float:
	var worst := 0.0
	var seen := 0
	for i in out.size():
		var want: float = expect.call(float(i) / sr)
		if absf(reference[i]) < 0.1 or is_nan(want):
			continue
		seen += 1
		worst = maxf(worst, absf(out[i] / reference[i] - want))
	return worst if seen > out.size() / 4 else INF

func values(source: ModulationSource, times: Array, voice := 1) -> PackedFloat32Array:
	source.reset()
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	var out := PackedFloat32Array()
	for t: float in times:
		context.update_time(t)
		out.append(source.get_value(context))
	return out

func near(a: PackedFloat32Array, b: Array, tolerance := 0.002) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not absf(a[i] - float(b[i])) <= tolerance:
			return false
	return true

func playback() -> SynthAudioStreamPlayback:
	var p := SynthAudioStreamPlayback.new()
	p.sample_rate = SR
	return p

func pull(p: SynthAudioStreamPlayback, seconds: float, block := 512) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var left := int(round(seconds * SR))
	while left > 0:
		for frame: Vector2 in p.render_offline(mini(block, left)):
			out.append(frame.x)
		left -= block
	return out

func peak(out: PackedFloat32Array, from: float, to: float, sr := SR) -> float:
	var p := 0.0
	for i in range(int(from * sr), mini(int(to * sr), out.size())):
		p = maxf(p, absf(out[i]))
	return p

func last_sound(out: PackedFloat32Array) -> float:
	for i in range(out.size() - 1, -1, -1):
		if out[i] != 0.0:
			return float(i) / SR
	return -1.0

# Frequency from the upward zero crossings in [from, to).
func pitch_of(out: PackedFloat32Array, from: float, to: float) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i in range(int(from * SR) + 1, int(to * SR)):
		if out[i - 1] < 0.0 and out[i] >= 0.0:
			var at := i - out[i] / (out[i] - out[i - 1])
			if first < 0.0:
				first = at
			else:
				count += 1
			last = at
	return count * SR / (last - first) if count > 0 else 0.0

# --- Curve ----------------------------------------------------------------------

func test_curve_shape() -> void:
	for sr: int in [22050, 44100, 96000]:
		for block: int in [64, 500]:
			var reference := render(gained(null), 1.2, -1.0, sr, block)
			var once := render(gained(curve_source(shape(), 0.4)), 1.2, -1.0, sr, block)
			var error := ratio_error(once, reference, sr, func(t: float) -> float: return shape_at(t / 0.4))
			check("curve once on a voice effect @%d/%d" % [sr, block], error < 0.004, "error %f" % error)
			var looped := render(gained(curve_source(shape(), 0.4, true)), 1.2, -1.0, sr, block)
			error = ratio_error(looped, reference, sr, func(t: float) -> float:
				# The wrap itself is a jump: leave out the samples right next to it.
				var x := fposmod(t / 0.4, 1.0)
				return shape_at(x) if x > 0.002 and x < 0.998 else 0.0 if x <= 0.002 else 0.75)
			check("curve looped @%d/%d" % [sr, block], error < 0.01, "error %f" % error)
		var carrier := render(patch(param(0.5)), 1.2, -1.0, sr)
		var as_amplitude := render(patch(param(0.0, curve_source(shape(), 0.8), 0.5)), 1.2, -1.0, sr)
		# The engine reads the amplitude every control step.
		var amplitude_error := ratio_error(as_amplitude, carrier, sr, func(t: float) -> float: return shape_at(t / 0.8))
		check("curve as amplitude @%d" % sr, amplitude_error < 0.02, "error %f" % amplitude_error)

func test_curve_domain_and_edits() -> void:
	var wide := Curve.new()
	wide.min_domain = -2.0
	wide.max_domain = 6.0
	wide.min_value = -3.0
	wide.max_value = 5.0
	wide.add_point(Vector2(-2.0, -3.0), 0.0, 1.0, Curve.TANGENT_LINEAR, Curve.TANGENT_LINEAR)
	wide.add_point(Vector2(6.0, 5.0), 1.0, 0.0, Curve.TANGENT_LINEAR, Curve.TANGENT_LINEAR)
	var got := values(curve_source(wide, 2.0), [0.0, 0.5, 1.0, 2.0, 3.0])
	check("curve: own domain and range", near(got, [-3.0, -1.0, 1.0, 5.0, 5.0]), str(got))

	var curve := shape()
	var source := curve_source(curve, 1.0)
	curve.set_point_value(3, 0.4)
	check("curve: an edit reaches the source", near(values(source, [1.0]), [0.4]), str(values(source, [1.0])))
	source.curve = null
	check("curve: without a curve it falls from 1 to 0", near(values(source, [0.0, 0.5, 2.0]), [1.0, 0.5, 0.0]), str(values(source, [0.0, 0.5, 2.0])))
	check("curve: a replaced curve is let go", curve.get_signal_connection_list("changed").is_empty())
	check("curve: a new source is the falling line", near(values(SynthCurveModSource.new(), [0.0, 0.5, 2.0]), [1.0, 0.5, 0.0]))
	check("curve: empty curve gives 0", near(values(curve_source(Curve.new(), 1.0), [0.0, 0.5, 2.0]), [0.0, 0.0, 0.0]))

	# While a voice plays.
	curve = shape()
	var sound := gained(curve_source(curve, 0.1))
	var p := playback()
	p.queue_note_at(sound, 57.0, 1.0, 0)
	var first := pull(p, 0.5)
	curve.set_point_value(3, 0.0)
	var second := pull(p, 0.2)
	check("curve: an edit is heard on a playing voice", peak(first, 0.3, 0.5) > 0.3 and peak(second, 0.0, 0.2) < 0.001,
			"%f then %f" % [peak(first, 0.3, 0.5), peak(second, 0.0, 0.2)])

# --- Steps ------------------------------------------------------------------------

func test_steps() -> void:
	var source := step_source([0.1, 0.9, 0.4], 10.0)
	var got := values(source, [0.0, 0.099, 0.101, 0.199, 0.201, 0.299, 0.301, 0.45, 9.05])
	check("steps: at their times, looped", near(got, [0.1, 0.1, 0.9, 0.9, 0.4, 0.4, 0.1, 0.9, 0.1]), str(got))
	got = values(step_source([0.1, 0.9, 0.4], 10.0, 0.0, false), [0.05, 0.25, 0.35, 8.0])
	check("steps: once, holds the last", near(got, [0.1, 0.4, 0.4, 0.4]), str(got))
	got = values(step_source([0.0, 1.0], 10.0, 0.5), [0.04, 0.05, 0.075, 0.0999, 0.1001, 0.175, 0.1999])
	check("steps: glide slides to the next value", near(got, [0.0, 0.0, 0.5, 1.0, 1.0, 0.5, 0.0], 0.01), str(got))
	got = values(step_source([0.0, 1.0], 10.0, 1.0, false), [0.05, 0.15, 0.5])
	check("steps: once, the last does not slide", near(got, [0.5, 1.0, 1.0]), str(got))

	for sr: int in [22050, 48000]:
		for block: int in [64, 500]:
			var reference := render(gained(null), 0.6, -1.0, sr, block)
			var out := render(gained(step_source([0.2, 1.0, 0.0, 0.6], 16.0)), 0.6, -1.0, sr, block)
			var steps := [0.2, 1.0, 0.0, 0.6]
			var error := ratio_error(out, reference, sr, func(t: float) -> float:
				var at := t * 16.0
				# The sample on a boundary may round either way.
				if absf(at - roundf(at)) < 0.002:
					return NAN
				return steps[int(at) % 4])
			check("steps on a voice effect @%d/%d" % [sr, block], error < 0.001, "error %f" % error)

	var carrier := render(patch(param(0.5)), 0.5)
	var gated := render(patch(param(0.0, step_source([1.0, 0.0], 10.0), 0.5)), 0.5)
	check("steps as amplitude: a gate", peak(gated, 0.01, 0.09) > 0.45 and peak(gated, 0.11, 0.19) == 0.0 and peak(gated, 0.21, 0.29) > 0.45,
			"%f %f %f" % [peak(gated, 0.01, 0.09), peak(gated, 0.11, 0.19), peak(gated, 0.21, 0.29)])
	check("steps as amplitude: the carrier is untouched", peak(carrier, 0.11, 0.19) > 0.45)

	var arpeggio := patch()
	arpeggio.pitch_modulation = param(0.0, step_source([0.0, 12.0], 4.0), 1.0)
	var out := render(arpeggio, 0.75, -1.0, SR, 64)
	var low := pitch_of(out, 0.02, 0.23)
	var high := pitch_of(out, 0.27, 0.48)
	check("steps as pitch: an octave up and back", absf(high / low - 2.0) < 0.02 and absf(pitch_of(out, 0.52, 0.73) / low - 1.0) < 0.02,
			"%f %f %f" % [low, high, pitch_of(out, 0.52, 0.73)])

# --- Random -----------------------------------------------------------------------

func test_random_values() -> void:
	var source := random_source(0.0, 0, false, -0.5, 1.5)
	var seen: Array[float] = []
	var low := INF
	var high := -INF
	var mean := 0.0
	var p := playback()
	var sound := patch()
	for i in 200:
		var context := p.queue_note(sound, 60.0, 1.0)
		source.reset()
		var value := source.get_value(context)
		low = minf(low, value)
		high = maxf(high, value)
		mean += value / 200.0
		if not seen.has(value):
			seen.append(value)
	check("random: a new value per note, spread within its limits", seen.size() > 190 and low >= -0.5 and low < -0.35 and high <= 1.5 and high > 1.35 and absf(mean - 0.5) < 0.15,
			"%d values, %f to %f, mean %f" % [seen.size(), low, high, mean])
	var held := values(random_source(0.0), [0.0, 0.3, 7.0])
	check("random: rate 0 holds one value for the note", held[0] == held[1] and held[1] == held[2], str(held))

	var times: Array = []
	for i in 2000:
		times.append(i * 0.001)
	var stepped := values(random_source(10.0, 3), times)
	var changes: Array[int] = []
	for i in range(1, stepped.size()):
		if stepped[i] != stepped[i - 1]:
			changes.append(i)
	check("random: 10 values a second", changes.size() == 19 and absi(changes[0] - 100) <= 1 and absi(changes[18] - 1900) <= 1, str(changes))
	check("random: equal seeds, equal values", values(random_source(10.0, 3), times) == stepped)
	check("random: another seed, other values", values(random_source(10.0, 4), times) != stepped)
	var smooth := values(random_source(10.0, 3, true), times)
	var jump := 0.0
	for i in range(1, smooth.size()):
		jump = maxf(jump, absf(smooth[i] - smooth[i - 1]))
	check("random: smooth has no jumps", jump < 0.02 and jump > 0.0, "largest step %f" % jump)
	check("random: smooth goes through the stepped values", absf(smooth[500] - stepped[500]) < 0.001 and absf(smooth[1500] - stepped[1500]) < 0.001)

func test_random_renders() -> void:
	var sound := gained(random_source(20.0))
	var first := render(sound, 0.5)
	check("random: an offline render repeats", render(sound, 0.5) == first)
	check("random: and does not depend on the block size", render(sound, 0.5, -1.0, SR, 64) == first)
	var p := playback()
	p.queue_note_at(sound, 57.0, 1.0, 0)
	var live := pull(p, 0.5)
	var same := live.size() == first.size()
	for i in mini(live.size(), first.size()):
		same = same and absf(live[i] - first[i]) < 1.0e-6
	check("random: the live mix plays what the offline renderer does", same)
	check("random: it is heard", first != render(gained(null), 0.5))

	# Two notes of one playback differ; the same seeded note twice does not.
	var plain := _two_notes(gained(random_source()), {})
	check("random: two notes differ", absf(plain[0] - plain[1]) > 0.001, str(plain))
	var fixed := _two_notes(gained(random_source(0.0, 5)), {})
	check("random: a source seed is the same on every note", absf(fixed[0] - fixed[1]) < 1.0e-5, str(fixed))
	var seeded := _two_notes(gained(random_source()), {"seed": 77})
	check("random: a note's seed control repeats it", absf(seeded[0] - seeded[1]) < 1.0e-5, str(seeded))

# The peaks of two notes, one after the other, on a mixer.
func _two_notes(sound: VASynthConfiguration, controls: Dictionary) -> Array[float]:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(sound)
	mixer.schedule_note(track, 57.0, 1.0, 0, SR / 5, controls)
	mixer.schedule_note(track, 57.0, 1.0, SR / 2, SR / 2 + SR / 5, controls)
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(SR):
		out.append(frame.x)
	return [peak(out, 0.05, 0.15), peak(out, 0.55, 0.65)]

# --- Copies, notes of their own, ids ------------------------------------------------

func test_script_copies() -> void:
	var curve := shape()
	var original := param(0.0, curve_source(curve, 1.0))
	var copy := original.duplicate()
	(original.source as SynthCurveModSource).curve = shape(0.1)
	check("duplicate(): another curve on the original leaves the copy", near(values(copy.source, [1.0]), [0.75]), str(values(copy.source, [1.0])))
	(copy.source as SynthCurveModSource).curve = shape(0.3)
	check("duplicate(): another curve on the copy leaves the original", near(values(original.source, [1.0]), [0.1]), str(values(original.source, [1.0])))
	original = param(0.0, curve_source(curve, 1.0))
	copy = original.duplicate()
	original = null
	curve.set_point_value(3, 0.3)
	check("duplicate(): the copy follows its curve by itself", near(values(copy.source, [1.0]), [0.3]), str(values(copy.source, [1.0])))

	original = param(0.0, step_source([1.0, 2.0, 3.0], 10.0))
	copy = original.duplicate()
	(original.source as SynthStepModSource).steps = PackedFloat32Array([9.0])
	check("duplicate(): steps of the original leave the copy", (copy.source as SynthStepModSource).steps == PackedFloat32Array([1.0, 2.0, 3.0]))
	(copy.source as SynthStepModSource).steps = PackedFloat32Array([4.0])
	check("duplicate(): steps of the copy leave the original", (original.source as SynthStepModSource).steps == PackedFloat32Array([9.0]))

# A note with a control, then one without, on the same voice: the second is as if
# the first had none.
func test_own_values_end() -> void:
	var cases := [["glide", step_source([0.2, 1.0], 10.0), 1.0], ["rate", step_source([0.2, 1.0], 10.0), 25.0],
			["max_value", random_source(0.0, 5), 0.05], ["rate", random_source(10.0, 5), 33.0],
			["duration", curve_source(shape(), 0.1), 0.4]]
	for case: Array in cases:
		var sound := gained(case[1])
		var name := "fx0.output_gain.source." + str(case[0])
		var with := _two_on_one_voice(sound, {name: case[2]})
		var without := _two_on_one_voice(sound, {})
		check("a note's own %s of %s ends with it" % [case[0], case[1].get_class()],
				with.slice(0, SR / 5) != without.slice(0, SR / 5) and with.slice(SR / 2) == without.slice(SR / 2))

func _two_on_one_voice(sound: VASynthConfiguration, controls: Dictionary) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(sound, 1)
	mixer.schedule_note(track, 57.0, 1.0, 0, SR / 5, controls)
	mixer.schedule_note(track, 57.0, 1.0, SR / 2, SR / 2 + SR / 5)
	return mixer.render(SR * 3 / 4)

# The levels of four notes of one track, alone or with another track's notes around them.
func _levels(other: int) -> Array[float]:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(patch(param(0.0, random_source(), 0.5)))
	var silent := mixer.add_track(patch())
	for i in 4:
		var on := i * SR / 4
		if other < 0:
			mixer.schedule_note(silent, 57.0, 0.0, on, on + 100)
		mixer.schedule_note(track, 57.0, 1.0, on, on + SR / 8)
		if other > 0:
			mixer.schedule_note(silent, 57.0, 0.0, on, on + 100)
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(SR):
		out.append(frame.x)
	var levels: Array[float] = []
	for i in 4:
		levels.append(peak(out, i * 0.25 + 0.03, i * 0.25 + 0.1))
	return levels

func test_ids_and_limits() -> void:
	var alone := _levels(0)
	check("random: another instrument changes nothing", _levels(-1) == alone and _levels(1) == alone and alone[0] != alone[1],
			"%s %s %s" % [alone, _levels(-1), _levels(1)])

	var first := playback().queue_note(patch(), 60.0, 1.0)
	var by_id := random_source().get_value(first)
	check("random: seed 1 is not the values of note 1", absf(random_source(0.0, 1).get_value(first) - by_id) > 0.001)

	var times: Array = []
	for i in range(1, 20):
		times.append(i * 0.1 - 0.001)
		times.append(i * 0.1 + 0.001)
	var smooth := values(random_source(10.0, 3, true), times)
	var corner := 0.0
	for i in range(0, smooth.size(), 2):
		corner = maxf(corner, absf(smooth[i + 1] - smooth[i]))
	check("random: smooth has no corners at its values", corner < 0.002, "largest %f" % corner)

	var tiny := values(step_source([0.0, 1.0], 10.0, 0.0000001), [0.099999999])
	check("steps: a tiny glide does not overshoot", tiny[0] <= 1.0, str(tiny))
	var huge := values(random_source(10.0, 3, true, -3.0e38, 3.0e38), [0.0, 0.05, 0.55])
	huge.append_array(values(step_source([-3.0e38, 3.0e38], 10.0, 1.0), [0.05, 0.15]))
	var finite := true
	for value: float in huge:
		finite = finite and is_finite(value)
	check("numbers near the float limit stay finite", finite, str(huge))

	var sound := gained(step_source([0.2, 1.0], 10.0))
	check("glide set by name is held to 1", _mixed(sound, "fx0.output_gain.source.glide", 10.0) == _mixed(sound, "fx0.output_gain.source.glide", 1.0))

# The levels of one note and of the one that takes over from it, with a random
# value on the volume.
func _overlap(mode: int) -> Array[float]:
	var sound := patch(param(0.0, random_source(), 0.5))
	sound.voice_mode = mode
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(sound)
	mixer.schedule_note(track, 57.0, 1.0, 0, SR / 2)
	mixer.schedule_note(track, 57.0, 1.0, SR / 4, SR)
	var out := PackedFloat32Array()
	for frame: Vector2 in mixer.render(SR):
		out.append(frame.x)
	return [peak(out, 0.05, 0.2), peak(out, 0.35, 0.45)]

func test_take_over() -> void:
	var legato := _overlap(SynthConfiguration.VOICE_LEGATO)
	check("random: a legato note keeps the value", absf(legato[0] - legato[1]) < 0.001, str(legato))
	var mono := _overlap(SynthConfiguration.VOICE_MONO)
	check("random: a mono note with a new attack has its own", absf(mono[0] - mono[1]) > 0.01, str(mono))

func test_sfx_recipes() -> void:
	for resonator: bool in [false, true]:
		for seed_value: int in [0, 4]:
			var sound: SynthConfiguration = patch()
			if resonator:
				sound = ResonatorSynthConfiguration.new()
				sound.pitch_modulation = param(0.0, random_source(0.0, seed_value, false, -12.0, 12.0))
			else:
				sound.pitch_modulation = param(0.0, random_source(0.0, seed_value, false, -12.0, 12.0))
			var recipe := SynthSfxRecipe.new()
			recipe.configuration = sound
			recipe.length = 0.1
			var told := "takes no seed" in "\n".join(recipe.get_problems())
			var varies := recipe.render(5) != recipe.render(6)
			var repeats := recipe.render(5) == recipe.render(5)
			var label := "%s, source seed %d" % ["resonator" if resonator else "virtual analog", seed_value]
			check("sfx %s: a shot repeats" % label, repeats)
			check("sfx %s: shots vary only where the text says" % label, varies == (not resonator and seed_value == 0))
			check("sfx %s: get_problems" % label, told == (resonator and seed_value == 0), str(recipe.get_problems()))

# --- Shared use, master effects, endings, fields, bad values, files ---------------

func test_shared_and_master() -> void:
	var curve := curve_source(shape(), 0.4)
	var sound := gained(curve)
	sound.amplitude_modulation = param(0.0, curve, 0.5)
	var reference := render(gained(null), 0.6)
	var both := render(sound, 0.6)
	var error := ratio_error(both, reference, SR, func(t: float) -> float: return shape_at(t / 0.4) * shape_at(t / 0.4))
	check("one source on two parameters", error < 0.02, "error %f" % error)

	var p := playback()
	var voices := gained(curve_source(shape(0.0), 0.4))
	p.queue_note_at(voices, 57.0, 1.0, 0)
	p.queue_note_at(voices, 57.0, 1.0, SR / 2)
	var out := pull(p, 1.0)
	check("two voices keep their own place", peak(out, 0.45, 0.5) == 0.0 and absf(peak(out, 0.55, 0.65) - peak(out, 0.05, 0.15)) < 0.01,
			"%f, %f and %f" % [peak(out, 0.45, 0.5), peak(out, 0.05, 0.15), peak(out, 0.55, 0.65)])

	for case: Array in [["curve", curve_source(shape(0.0), 0.2)], ["steps", step_source([1.0, 1.0, 0.0], 10.0, 0.0, false)],
			["random", random_source(10.0, 2)]]:
		var master := SynthOfflineRenderer.render_note_stereo(gained(case[1], true), 57.0, 1.0, 0.5, -1.0, SR)
		var dry := SynthOfflineRenderer.render_note_stereo(gained(null, true), 57.0, 1.0, 0.5, -1.0, SR)
		var source: ModulationSource = case[1]
		var worst := 0.0
		var context := SynthNoteContext.new()
		context.note_on(57.0, 1.0)
		source.reset()
		for i in master.size():
			context.update_time(float(i) / SR)
			var want := clampf(source.get_value(context), 0.0, 1.0)
			if i % 4410 > 2 and i % 4410 < 4408:
				worst = maxf(worst, absf(master[i].x - dry[i].x * want))
		check("%s on a master effect" % case[0], worst < 0.01 and master != dry, "error %f" % worst)

func test_endings() -> void:
	# [name, source, held: end time or -1 for never, released at 0.05: end time]
	var cases := [
		["curve that ends at 0", curve_source(shape(0.0), 0.4), 0.4, 0.4],
		["curve that ends above 0", curve_source(shape(0.75), 0.4), -1.0, 0.058],
		["looped curve", curve_source(shape(0.0), 0.4, true), -1.0, 0.058],
		["steps that end at 0", step_source([1.0, 0.5, 1.0, 0.0], 10.0, 0.0, false), 0.4, 0.4],
		["steps that end above 0", step_source([1.0, 0.0, 1.0], 10.0, 0.0, false), -1.0, 0.058],
		["looped steps", step_source([1.0, 0.0], 10.0), -1.0, 0.058],
	]
	for case: Array in cases:
		for release: float in [-1.0, 0.05]:
			var p := playback()
			var sound := patch(param(0.0, case[1], 0.5))
			var context := p.queue_note_at(sound, 57.0, 1.0, 0, -1 if release < 0.0 else int(release * SR))
			var out := pull(p, 0.8)
			var want: float = case[2] if release < 0.0 else case[3]
			var label := "%s, %s" % [case[0], "held" if release < 0.0 else "released"]
			if want < 0.0:
				check(label + ": stays", not context.is_note_finished() and p.get_active_voice_count() == 1, context.get_note_state_name())
			else:
				var last := last_sound(out)
				check(label + ": ends at %s s" % want, context.is_note_finished() and p.get_active_voice_count() == 0 and last <= want + 0.01 and last > want - 0.12,
						"%s, last sound %f" % [context.get_note_state_name(), last])
	# A one-shot keeps its hit although the key is let go at once.
	var p := playback()
	p.queue_note_at(patch(param(0.0, curve_source(shape(0.0), 0.4), 0.5)), 57.0, 1.0, 0, 100)
	var out := pull(p, 0.8)
	check("a one-shot curve is played to its end after note-off", peak(out, 0.09, 0.11) > 0.45 and peak(out, 0.3, 0.35) > 0.05,
			"%f %f" % [peak(out, 0.09, 0.11), peak(out, 0.3, 0.35)])

# A second of one note, with `name` set to `value` half way through.
func _mixed(sound: VASynthConfiguration, name: String, value: float) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(sound)
	mixer.schedule_note(track, 57.0, 1.0, 0, -1)
	if name != "" and not mixer.schedule_parameter(track, name, value, SR / 2):
		return PackedVector2Array()
	return mixer.render(SR)

func test_fields_and_changes() -> void:
	var cases := [["duration", curve_source(shape(), 1.0), 0.5], ["rate", step_source([0.2, 1.0], 1.0), 8.0],
			["glide", step_source([0.2, 1.0], 8.0), 1.0], ["rate", random_source(1.0, 1), 30.0],
			["min_value", random_source(0.0, 1), 0.9], ["max_value", random_source(0.0, 1), 0.1]]
	for case: Array in cases:
		var sound := gained(case[1])
		var name := "fx0.output_gain.source." + str(case[0])
		var changed := _mixed(sound, name, case[2])
		var plain := _mixed(sound, "", 0.0)
		check("field %s of %s changes a playing note" % [case[0], case[1].get_class()], not changed.is_empty() and changed != plain
				and changed.slice(0, SR / 2) == plain.slice(0, SR / 2), case[1].get_class())

	# A new rate keeps the place.
	var source := step_source([0.0, 1.0, 2.0, 3.0], 10.0)
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	context.update_time(0.15)
	var before := source.get_value(context)
	source.rate = 2.0
	var kept := source.get_value(context)
	context.update_time(0.5)
	check("steps: a new rate keeps the place", before == 1.0 and kept == 1.0 and source.get_value(context) == 2.0,
			"%f %f %f" % [before, kept, source.get_value(context)])
	var drawn := curve_source(shape(), 1.0)
	context.note_on(60.0, 1.0)
	context.update_time(0.25)
	before = drawn.get_value(context)
	drawn.duration = 4.0
	check("curve: a new duration keeps the place", absf(drawn.get_value(context) - before) < 0.001 and absf(before - 1.0) < 0.002,
			"%f %f" % [before, drawn.get_value(context)])

func test_bad_values() -> void:
	for bad: float in [NAN, INF, -INF, 0.0, -3.0]:
		var curve := curve_source(shape(), bad)
		var steps := step_source([0.5, 1.0], bad, bad)
		var random := random_source(bad, 1, true, bad, bad)
		var ok := is_finite(curve.duration) and curve.duration > 0.0 and is_finite(steps.rate) and steps.rate > 0.0 and is_finite(steps.glide)
		for source: ModulationSource in [curve, steps, random]:
			for value: float in values(source, [0.0, 0.1, 1000.0]):
				ok = ok and is_finite(value)
		check("bad numbers: %s" % bad, ok)
	var got := values(step_source([NAN, INF, 1.0], 10.0), [0.0, 0.15, 0.25])
	check("steps: a step that is no number is 0", near(got, [0.0, 0.0, 1.0]), str(got))
	var many: Array = []
	for i in 100:
		many.append(i)
	var long := step_source(many, 1.0)
	check("steps: 100 steps are cut to 32", long.steps.size() == 32 and near(values(long, [31.5, 32.5]), [31.0, 0.0]), str(long.steps.size()))
	var empty := step_source([], 10.0)
	check("steps: empty gives 0", near(values(empty, [0.0, 1.0]), [0.0, 0.0]) and empty.steps.is_empty())
	var p := playback()
	var context := p.queue_note_at(patch(param(0.0, step_source([], 8.0), 0.5)), 57.0, 1.0, 0)
	pull(p, 0.1)
	check("steps: an empty amplitude frees its voice", context.is_note_finished())

func test_save_and_load() -> void:
	var folder := OS.get_temp_dir().path_join("synth_mod_sources_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(folder)
	var path := folder.path_join("sound.tres")
	var sound := patch(param(0.0, curve_source(shape(), 0.7, true), 0.5))
	sound.pitch_modulation = param(0.0, step_source([0.0, 7.0, 12.0], 12.0, 0.25, false), 1.0)
	sound.pulse_width_modulation = param(0.5, random_source(6.0, 42, true, -0.2, 0.2))
	check("save", ResourceSaver.save(sound, path) == OK)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var curve: SynthCurveModSource = loaded.amplitude_modulation.source
	var steps: SynthStepModSource = loaded.pitch_modulation.source
	var random: SynthRandomModSource = loaded.pulse_width_modulation.source
	check("load: the settings", curve.loop and is_equal_approx(curve.duration, 0.7) and steps.steps == PackedFloat32Array([0.0, 7.0, 12.0])
			and steps.rate == 12.0 and steps.glide == 0.25 and not steps.loop and random.seed == 42 and random.smooth and random.rate == 6.0)
	check("load: the same sound", render(loaded, 0.5) == render(sound, 0.5))
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(folder)

func _initialize() -> void:
	test_curve_shape()
	test_curve_domain_and_edits()
	test_script_copies()
	test_own_values_end()
	test_ids_and_limits()
	test_take_over()
	test_sfx_recipes()
	test_steps()
	test_random_values()
	test_random_renders()
	test_shared_and_master()
	test_endings()
	test_fields_and_changes()
	test_bad_values()
	test_save_and_load()
	print("%d failures" % failures.size())
	quit(1 if failures.size() > 0 else 0)
