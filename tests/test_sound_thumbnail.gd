extends SceneTree
# The waveform thumbnails of saved sounds: the drawing, and what is rendered for it.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_thumbnail.gd

const Thumbnail = preload("res://addons/godot_synth/thumbnails/sound_thumbnail.gd")
const Changes = preload("res://addons/godot_synth/audition/audition_changes.gd")
const PRESETS := "res://addons/godot_synth/presets/"
const SIZE := Vector2i(64, 64)

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

# How many pixels of a column are the wave's colour. A colour is stored in 8 bits.
func height_at(image: Image, x: int) -> int:
	var count := 0
	for y in image.get_height():
		var c := image.get_pixel(x, y)
		if absf(c.r - Thumbnail.WAVE.r) + absf(c.g - Thumbnail.WAVE.g) + absf(c.b - Thumbnail.WAVE.b) < 0.02:
			count += 1
	return count

func tallest(image: Image, from: int = 0, to: int = -1) -> int:
	var found := 0
	for x in range(from, image.get_width() if to < 0 else to):
		found = maxi(found, height_at(image, x))
	return found

func sine(count: int, gain: Callable) -> PackedFloat32Array:
	var samples := PackedFloat32Array()
	samples.resize(count)
	for i in count:
		samples[i] = sin(i * 0.3) * gain.call(float(i) / count)
	return samples

func check_drawing() -> void:
	var flat := func(_at: float) -> float: return 0.0
	var silent := Thumbnail.draw(sine(4000, flat), SIZE)
	check("the image has the size asked for", silent.get_size() == SIZE
			and Thumbnail.draw(PackedFloat32Array(), Vector2i(100, 30)).get_size() == Vector2i(100, 30), str(silent.get_size()))
	check("silence is a flat line", tallest(silent) == 0
			and silent.get_data() == Thumbnail.draw(PackedFloat32Array(), SIZE).get_data(), str(tallest(silent)))
	check("silence still shows a line", silent.get_pixel(10, 31) != silent.get_pixel(10, 5))

	var decaying := sine(8000, func(at: float) -> float: return 0.8 * (1.0 - at))
	var image := Thumbnail.draw(decaying, SIZE)
	check("a decaying sound is taller on the left", height_at(image, 2) > 40 and height_at(image, 61) < 20,
			"%d and %d" % [height_at(image, 2), height_at(image, 61)])
	check("the same samples give the same image", image.get_data() == Thumbnail.draw(decaying, SIZE).get_data())
	var quiet := sine(8000, func(at: float) -> float: return 0.02 * (1.0 - at))
	check("a quiet sound has the same shape", height_at(Thumbnail.draw(quiet, SIZE), 2) == height_at(image, 2),
			str(height_at(Thumbnail.draw(quiet, SIZE), 2)))
	check("fewer samples than pixels", tallest(Thumbnail.draw(PackedFloat32Array([0.0, 1.0, -1.0]), SIZE)) > 40)
	var broken := PackedFloat32Array([0.0, NAN, 0.5, INF, -0.5, -INF])
	check("samples that are not numbers are left out", Thumbnail.draw(broken, SIZE).get_data()
			== Thumbnail.draw(PackedFloat32Array([0.0, 0.0, 0.5, 0.0, -0.5, 0.0]), SIZE).get_data())

func check_render() -> void:
	var hover: SynthConfiguration = load(PRESETS + "ui/ui_hover.tres")
	var pad: SynthConfiguration = load(PRESETS + "synth/pad_synth.tres")
	var rate := float(Thumbnail.SAMPLE_RATE)
	var click_seconds := Thumbnail.render(hover).size() / rate
	var pad_samples := Thumbnail.render(pad)
	check("a click is shown short", click_seconds > 0.03 and click_seconds < 0.4, str(click_seconds))
	check("a slow pad is shown past its attack", pad_samples.size() / rate > 2.0
			and pad_samples.size() / rate <= Thumbnail.MAX_SECONDS, str(pad_samples.size() / rate))

	# A note that is over long before the render is: the silence is cut off.
	var pluck := VASynthConfiguration.new()
	pluck.preset = UIHoverPreset.new()
	var envelope: ADSR = pluck.amplitude_modulation.source
	envelope.attack = 0.001
	envelope.decay = 1.0
	envelope.sustain_level = 0.0
	var span := Thumbnail.times(pluck).x
	envelope.decay = 0.05
	check("the render follows the envelope", span > 1.0 and Thumbnail.times(pluck).x < 0.3,
			"%s %s" % [span, Thumbnail.times(pluck).x])
	pluck.amplitude_modulation.source = null
	pluck.amplitude = 0.0
	var silent_samples := Thumbnail.render(pluck)
	check("a silent sound is a flat line", not silent_samples.is_empty() and tallest(Thumbnail.make(pluck, SIZE)) == 0)
	var click: SynthConfiguration = load(PRESETS + "struck/marimba.tres")
	var click_samples := Thumbnail.render(click)
	var peak := 0.0
	var tail := 0.0
	for i in click_samples.size():
		peak = maxf(peak, absf(click_samples[i]))
		if i >= click_samples.size() - 64:
			tail = maxf(tail, absf(click_samples[i]))
	check("the image ends with the sound", tail >= peak * Thumbnail.END_LEVEL, "%f of %f" % [tail, peak])

	var bell: SynthConfiguration = load(PRESETS + "struck/bell.tres")
	var chain := EffectChain.new()
	for i in 6:
		chain.add_effect(LowPassFilter.new())
	var heavy := VASynthConfiguration.new()
	heavy.preset = PadSynthPreset.new()
	heavy.effect_chain = chain
	check("a heavy patch is shown shorter", Thumbnail.times(heavy).x < Thumbnail.times(pad).x * 0.6,
			"%s and %s" % [Thumbnail.times(heavy).x, Thumbnail.times(pad).x])

	check("the note of a file is used", Thumbnail.note_of(bell) == 72 and Thumbnail.note_of(heavy) == 60,
			"%d %d" % [Thumbnail.note_of(bell), Thumbnail.note_of(heavy)])
	heavy.set_meta("synth_note", "C4")
	check("a note that is no number is ignored", Thumbnail.note_of(heavy) == 60)

	var before := Changes.take(hover)
	var first := Thumbnail.make(hover, SIZE)
	check("a preset has a waveform", first != null and tallest(first) > 40)
	check("the same sound gives the same image", first.get_data() == Thumbnail.make(hover, SIZE).get_data())
	var change := Changes.diff(before, Changes.take(hover))
	check("the sound is not changed", not change.structural and change.live.is_empty(), str(change))
	# The editor renders on a thread of its own.
	var thread := Thread.new()
	thread.start(func() -> Image: return Thumbnail.make(hover.duplicate(true), SIZE))
	var threaded: Image = thread.wait_to_finish()
	check("a render on a thread is the same", threaded != null and threaded.get_data() == first.get_data())
	check("no sound, no image", Thumbnail.make(null, SIZE) == null)

	check_generator_steps(hover)

	var slowest := 0
	for path: String in ["synth/pad_synth.tres", "sfx/wind.tres", "sfx/explosion.tres", "struck/bell.tres"]:
		var config: SynthConfiguration = load(PRESETS + path)
		var began := Time.get_ticks_msec()
		Thumbnail.make(config, Vector2i(256, 256))
		slowest = maxi(slowest, Time.get_ticks_msec() - began)
	# About 40 ms here; the limit is wide so that a slow CI machine passes.
	print("slowest thumbnail: %d ms" % slowest)
	check("a thumbnail takes bounded time", slowest < 2000, "%d ms" % slowest)

# What the editor's generator does before it draws. The generator itself can only
# be made inside the editor.
func check_generator_steps(hover: SynthConfiguration) -> void:
	check("every kind of sound gets a thumbnail", Thumbnail.handles("VASynthConfiguration")
			and Thumbnail.handles("ResonatorSynthConfiguration") and Thumbnail.handles("SynthConfiguration"))
	check("other resources do not", not Thumbnail.handles("Resource") and not Thumbnail.handles("ADSR")
			and not Thumbnail.handles("VASynthPreset") and not Thumbnail.handles("NoSuchClass"))
	var copy := Thumbnail.copy_of(hover)
	var envelope: Resource = hover.amplitude_modulation.source
	check("the copy has parts of its own", copy != null and copy != hover
			and copy.amplitude_modulation != hover.amplitude_modulation
			and copy.amplitude_modulation.source != envelope)
	check("only sounds are copied", Thumbnail.copy_of(Resource.new()) == null and Thumbnail.copy_of(null) == null)

	# An edit that is not saved is not in the file.
	var decay: float = envelope.decay
	envelope.decay = 0.9
	var loaded := Thumbnail.fresh(PRESETS + "ui/ui_hover.tres")
	check("a file is loaded apart from the edited one", loaded != null and loaded != hover
			and is_equal_approx(loaded.amplitude_modulation.source.decay, decay))
	envelope.decay = decay

func _initialize() -> void:
	check_drawing()
	check_render()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
