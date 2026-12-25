extends SceneTree
# The inspector's Look view: SynthAnalyzer, the modulation curves against the
# rendered sound, and the view itself (without drawing to a screen).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_view.gd
# Exits with code 0 when every check passes, 1 otherwise.

const DIR := "res://addons/godot_synth/view/"
const View := preload(DIR + "sound_view.gd")
const Render := preload(DIR + "sound_render.gd")
const Traces := preload(DIR + "sound_traces.gd")
const Plot := preload(DIR + "sound_plot.gd")
const Audition := preload("res://addons/godot_synth/audition/audition_player.gd")
const Strip := preload("res://addons/godot_synth/audition/audition_strip.gd")
const PRESETS := "res://addons/godot_synth/presets/"
const RATE := 44100.0
const DEADLINE_MSEC := 20000

var failures: Array[String] = []
var audition: Audition

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func sine(count: int, hz: float, gain: float = 1.0) -> PackedFloat32Array:
	var samples := PackedFloat32Array()
	samples.resize(count)
	for i in count:
		samples[i] = gain * sin(TAU * hz * i / RATE)
	return samples

func loudest_bin(spectrum: PackedFloat32Array) -> int:
	var best := 0
	for k in spectrum.size():
		if spectrum[k] > spectrum[best]:
			best = k
	return best

# The same levels by the textbook sum, for one frame of the input's own length.
func plain_dft(samples: PackedFloat32Array) -> PackedFloat32Array:
	var n := samples.size()
	var window := PackedFloat64Array()
	var weight := 0.0
	for i in n:
		window.append(0.5 - 0.5 * cos(TAU * (i + 0.5) / n))
		weight += window[i]
	var levels := PackedFloat32Array()
	for k in n / 2 + 1:
		var re := 0.0
		var im := 0.0
		for i in n:
			re += samples[i] * window[i] * cos(TAU * k * i / n)
			im -= samples[i] * window[i] * sin(TAU * k * i / n)
		var scale := (1.0 if k == 0 or k == n / 2 else 2.0) / weight
		levels.append(10.0 * log((re * re + im * im) * scale * scale) / log(10.0))
	return levels

func check_spectrum() -> void:
	for size: int in [256, 1024, 4096, 16384]:
		var bin := size / 16 + 3
		var on := SynthAnalyzer.get_spectrum(sine(size * 3, bin * RATE / size), size)
		check("a full-scale sine on a bin reads 0 dB at %d" % size, on.size() == size / 2 + 1
				and loudest_bin(on) == bin and absf(on[bin]) < 0.01, "%d bins, %d: %f" % [on.size(), loudest_bin(on), on[loudest_bin(on)]])
		var between := SynthAnalyzer.get_spectrum(sine(size * 3, (bin + 0.5) * RATE / size), size)
		var level := between[loudest_bin(between)]
		# A Hann window loses at most 1.42 dB between two bins.
		check("between bins it reads at most 1.5 dB low at %d" % size, level < -1.3 and level > -1.5, str(level))
	for hz: float in [55.0, 440.0, 1234.5, 9876.0]:
		var found := SynthAnalyzer.get_peak_frequency(sine(32768, hz), RATE)
		check("the peak of %s Hz is within 0.2 Hz" % hz, absf(found - hz) < 0.2, str(found))
	check("silence has no peak", SynthAnalyzer.get_peak_frequency(sine(4096, 440.0, 0.0), RATE) == 0.0)

	var two := sine(8192, 100 * RATE / 4096)
	var soft := sine(8192, 700 * RATE / 4096, 0.1)
	for i in two.size():
		two[i] += soft[i]
	var levels := SynthAnalyzer.get_spectrum(two, 4096)
	check("two tones keep their levels", absf(levels[100]) < 0.01 and absf(levels[700] + 20.0) < 0.01
			and levels[400] < -80.0, "%f %f %f" % [levels[100], levels[700], levels[400]])

	var noise := PackedFloat32Array()
	var random := RandomNumberGenerator.new()
	random.seed = 7
	for i in 1 << 18:
		noise.append(random.randf_range(-1.0, 1.0))
	levels = SynthAnalyzer.get_spectrum(noise, 1024)
	var bands := PackedFloat32Array()
	for band: int in 4:
		var power := 0.0
		for k in range(1 + band * 128, 1 + (band + 1) * 128 - 2):
			power += pow(10.0, levels[k] / 10.0)
		bands.append(10.0 * log(power / 126.0) / log(10.0))
	var spread := Array(bands).max() - Array(bands).min() as float
	check("white noise is flat", spread < 0.3, str(bands))

	# 1000 samples in 4096: windowed over their own length, so the level holds.
	var padded := SynthAnalyzer.get_spectrum(sine(1000, 512 * RATE / 4096), 4096)
	check("a short input is padded and keeps its level", padded.size() == 2049 and absf(padded[512]) < 0.01, str(padded[512]))

	var random_samples := noise.slice(0, 256)
	var fast := SynthAnalyzer.get_spectrum(random_samples, 256)
	var slow := plain_dft(random_samples)
	var worst := 0.0
	for k in slow.size():
		worst = maxf(worst, absf(fast[k] - slow[k]))
	check("the FFT agrees with a plain DFT", fast.size() == slow.size() and worst < 0.001, str(worst))
	check("a size is rounded up to a power of two", SynthAnalyzer.get_spectrum(noise, 1000).size() == 513
			and SynthAnalyzer.get_spectrum(noise, 1).size() == 33 and SynthAnalyzer.get_spectrum(noise, 1 << 30).size() == 32769)

func check_spectrogram() -> void:
	# Half a second of 200 Hz, then half a second of 3 kHz.
	var samples := sine(22050, 200.0)
	samples.append_array(sine(22050, 3000.0, 0.5))
	var rows := 60
	var image := SynthAnalyzer.get_spectrogram(samples, RATE, 40, rows)
	var row_of := func(hz: float) -> int: return int(rows * log(hz / 30.0) / log(16000.0 / 30.0))
	var at := func(column: int, row: int) -> float: return image[row * 40 + column]
	var low: int = row_of.call(200.0)
	var high: int = row_of.call(3000.0)
	check("the spectrogram has columns * rows levels", image.size() == 40 * rows, str(image.size()))
	check("row 0 is the lowest and each tone shows in its own time", at.call(5, low) > -3.0
			and at.call(35, high) > -9.0 and at.call(35, high) < -5.0 and at.call(5, high) < -60.0
			and at.call(35, low) < -60.0, "%f %f %f %f" % [at.call(5, low), at.call(35, high), at.call(5, high), at.call(35, low)])
	var steady := SynthAnalyzer.get_spectrogram(sine(22050, 1000.0), RATE, 16, 32)
	var first_column := -200.0
	var last_column := -200.0
	for row in 32:
		first_column = maxf(first_column, steady[row * 16])
		last_column = maxf(last_column, steady[row * 16 + 15])
	check("the edges of the input read as loud as the middle", absf(first_column) < 1.5 and absf(last_column) < 1.5,
			"%f %f" % [first_column, last_column])
	# A sparse row between two bins takes a value between them, not the floor.
	var sparse := SynthAnalyzer.get_spectrogram(sine(4096, 40.0), RATE, 1, 200, 30.0, 60.0, 256)
	var holes := 0
	for level in sparse:
		holes += 1 if level < -60.0 else 0
	check("rows narrower than a bin are filled", holes == 0, str(holes))
	var above := SynthAnalyzer.get_spectrogram(sine(4096, 1000.0), 8000.0, 1, 4, 100.0, 16000.0)
	check("rows above half the sample rate are silent", above[3] == -140.0, str(above))

func check_bad_input() -> void:
	var nothing := SynthAnalyzer.get_spectrum(PackedFloat32Array(), 256)
	check("no samples give silence", nothing.size() == 129 and nothing[10] == -140.0
			and SynthAnalyzer.get_spectrogram(PackedFloat32Array(), RATE, 3, 2)[5] == -140.0
			and SynthAnalyzer.get_peak_frequency(PackedFloat32Array(), RATE) == 0.0)
	var broken := sine(512, 1000.0)
	var zeroed := broken.duplicate()
	for i: int in [3, 100, 200]:
		broken[i] = [NAN, INF, -INF][i % 3]
		zeroed[i] = 0.0
	check("NaN and infinity count as 0", SynthAnalyzer.get_spectrum(broken, 512) == SynthAnalyzer.get_spectrum(zeroed, 512)
			and SynthAnalyzer.get_spectrogram(broken, RATE, 4, 4) == SynthAnalyzer.get_spectrogram(zeroed, RATE, 4, 4))
	print("(the errors below are expected)")
	var s := sine(512, 1000.0)
	check("mistakes give an empty result", SynthAnalyzer.get_spectrum(s, 0).is_empty()
			and SynthAnalyzer.get_spectrum(s, -4).is_empty()
			and SynthAnalyzer.get_spectrogram(s, 0.0, 4, 4).is_empty()
			and SynthAnalyzer.get_spectrogram(s, NAN, 4, 4).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 0, 4).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4, -1).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 1 << 30, 1 << 30).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4096, 1024).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4096, 4, 30.0, 16000.0, 65536).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4, 4, 500.0, 100.0).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4, 4, 0.0, 100.0).is_empty()
			and SynthAnalyzer.get_spectrogram(s, RATE, 4, 4, 30.0, INF).is_empty()
			and SynthAnalyzer.get_peak_frequency(s, -1.0) == 0.0
			and SynthAnalyzer.create_trace_note(null) == null)

func make_config() -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.waveform_modulation = ModulatedParameter.new()
	var amplitude := ModulatedParameter.new()
	amplitude.mod_amount = 0.5
	var adsr := ADSR.new()
	adsr.attack = 0.1
	adsr.decay = 0.2
	adsr.sustain_level = 0.4
	adsr.release = 0.3
	amplitude.source = adsr
	config.amplitude_modulation = amplitude
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -24.0
	pitch.mod_max = 24.0
	config.pitch_modulation = pitch
	config.pulse_width_modulation = ModulatedParameter.new()
	config.pulse_width = 0.5
	return config

func traces_of(config: SynthConfiguration, hold: float, seconds: float, points: int) -> Array[Dictionary]:
	var copy := Render.copy_of(config)
	return Traces.sample(copy, SynthAnalyzer.create_trace_note(copy), 60.0, 0.8, hold, seconds,
			points, PackedStringArray())

# The furthest the amplitude curve is from the outline of the rendered sound, both
# scaled to a peak of 1.
func envelope_error(config: SynthConfiguration, hold: float, seconds: float) -> float:
	var points := int(seconds * 100.0) + 1
	var trace := Plot.find_trace({"traces": traces_of(config, hold, seconds, points)}, "amplitude")
	var audio := SynthOfflineRenderer.render_note(config, 84.0, 0.8, seconds, hold, RATE)
	var outline := PackedFloat32Array()
	var half := int(RATE * 0.003)
	for i in points:
		var centre := int(float(i) / (points - 1) * (audio.size() - 1))
		var peak := 0.0
		for k in range(maxi(centre - half, 0), mini(centre + half, audio.size())):
			peak = maxf(peak, absf(audio[k]))
		outline.append(peak)
	var top: float = Array(outline).max()
	var worst := 0.0
	for i in points:
		worst = maxf(worst, absf(outline[i] / top - trace.values[i] / trace.high))
	return worst

func check_traces() -> void:
	var config := make_config()
	var error := envelope_error(config, 0.6, 1.0)
	check("the amplitude curve is the envelope of the sound", error < 0.07, str(error))
	# A preset as it is shipped, heard without its effects.
	var bass := Render.copy_of(load(PRESETS + "synth/bass.tres"))
	bass.effect_chain = null
	error = envelope_error(bass, 0.6, 1.0)
	check("and that of a preset", error < 0.07, str(error))

	var amplitude := Plot.find_trace({"traces": traces_of(config, 0.6, 1.2, 121)}, "amplitude")
	var v: PackedFloat32Array = amplitude.values
	# Points 10 ms apart: the release starts at 0.6 s and takes 0.3 s.
	check("the release starts when the key is let go and ends on time", absf(v[59] - v[40]) < 0.001
			and v[75] < v[59] * 0.6 and v[75] > v[59] * 0.4 and v[92] == 0.0 and v[88] > 0.0,
			"%f %f %f %f %f" % [v[40], v[59], v[75], v[88], v[92]])

	var pitch: ModulatedParameter = config.pitch_modulation
	var lfo := LFO.new()
	lfo.rate = 6.0
	pitch.source = lfo
	pitch.mod_amount = 2.0
	var chain := EffectChain.new()
	var filter := LowPassFilter.new()
	chain.add_effect(filter)
	config.effect_chain = chain
	var cutoff: ModulatedParameter = filter.get_parameters()["cutoff"]
	var sweep := ADSR.new()
	sweep.attack = 0.5
	cutoff.source = sweep
	cutoff.mod_amount = 1000.0
	var all := traces_of(config, 1.0, 2.0, 400)
	var names := all.map(func(trace: Dictionary) -> String: return trace.name)
	check("effects have curves of their own", names.has("fx0.cutoff") and names.has("pitch")
			and names.has("amplitude"), str(names))
	var wave: PackedFloat32Array = Plot.find_trace({"traces": all}, "pitch").values
	var middle := (Array(wave).max() + Array(wave).min()) * 0.5 as float
	var rises := 0
	for i in range(1, wave.size()):
		rises += 1 if wave[i - 1] <= middle and wave[i] > middle else 0
	check("an LFO's curve has its rate", rises >= 11 and rises <= 13, "%d rises in 2 s" % rises)
	check("sampling leaves the sound alone", (pitch.source as LFO).rate == 6.0 and config.pitch_modulation == pitch)

	var macro := SynthMacro.new()
	macro.set_macro_name("bright")
	macro.default_value = 0.5
	config.macros = [macro]
	var held := SynthMacroModSource.new()
	held.macro = "bright"
	held.min_value = 100.0
	held.max_value = 900.0
	cutoff.source = held
	cutoff.mod_amount = 1.0
	cutoff.base_value = 0.0
	var bright := Plot.find_trace({"traces": traces_of(config, 0.5, 0.6, 10)}, "fx0.cutoff")
	check("a macro's curve is at its default", absf(bright.low - 500.0) < 0.1 and absf(bright.high - 500.0) < 0.1,
			"%f %f" % [bright.low, bright.high])

	cutoff.source = SynthLevelModSource.new()
	var copy := Render.copy_of(config)
	var skipped := PackedStringArray()
	var rest := Traces.sample(copy, SynthAnalyzer.create_trace_note(copy), 60.0, 1.0, 0.5, 0.6, 10, skipped)
	check("a level follower is named, not drawn", skipped.size() == 1 and skipped[0].begins_with("fx0.cutoff")
			and rest.size() == all.size() - 1, "%s %d" % [skipped, rest.size()])

	var layered := SynthLayeredConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = make_config()
	layer.transpose = 12
	var keyed: ModulatedParameter = layer.configuration.pitch_modulation
	keyed.source = KeyboardTrackingModSource.new()
	keyed.mod_amount = 1.0
	layered.layers = [layer]
	var unheard := EffectChain.new()
	unheard.add_effect(LowPassFilter.new())
	unheard.get_effects()[0].get_parameters()["cutoff"].source = LFO.new()
	layer.configuration.master_effect_chain = unheard
	check("a layer's master chain, which is not heard, has no curve",
			Plot.find_trace({"traces": traces_of(layered, 0.5, 0.6, 10)}, "layer0.master0.cutoff").is_empty()
			and Plot.find_trace({"traces": traces_of(layered, 0.5, 0.6, 10)}, "master0.cutoff").is_empty())
	var up := Plot.find_trace({"traces": traces_of(layered, 0.5, 0.6, 10)}, "layer0.pitch")
	keyed.source.reset()
	var note := SynthNoteContext.new()
	note.note_on(72.0, 0.8)
	check("a layer is read at its own note", not up.is_empty() and is_equal_approx(up.high, keyed.get_value(note)),
			"%s %f" % [up.get("high"), keyed.get_value(note)])

func wait_for(condition: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while not condition.call():
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return true

# Real time past the view's pause.
func settle(view: View) -> void:
	var until := Time.get_ticks_msec() + int(View.DELAY * 1000.0) + 200
	while Time.get_ticks_msec() < until:
		await process_frame
	await wait_for(func() -> bool: return not view.is_waiting())

func edit(change: Callable) -> void:
	change.call()
	audition.mark_dirty()

func check_view() -> void:
	audition = Audition.new()
	root.add_child(audition)
	var config := make_config()
	var strip := Strip.new(audition, config, 1.0)
	strip.size = Vector2(250.0, 600.0)
	root.add_child(strip)
	var view: View = strip.find_children("*", "VBoxContainer", false, false).filter(
			func(child: Node) -> bool: return child is View)[0]
	await process_frame
	edit(func() -> void: config.amplitude_modulation.source.attack = 0.05)
	await settle(view)
	check("closed, it renders nothing", view.requests == 0 and not view.is_open() and view.get_versions()[0].is_empty()
			and audition.get_node_or_null(View.RUNNER_NAME) == null, str(view.requests))

	view.set_open(true)
	await settle(view)
	var first := view.get_versions()[0]
	check("opening renders once", view.requests == 1 and first.get("done", false) and first.peak > 0.0
			and view.get_versions()[1].is_empty(), str(view.requests))
	for i in 5:
		edit(func() -> void: config.amplitude_modulation.source.sustain_level = 0.9 - i * 0.1)
		await process_frame
	check("nothing is rendered before the pause", view.requests == 1, str(view.requests))
	await settle(view)
	var second := view.get_versions()[0]
	check("edits in a row give one render", view.requests == 2, str(view.requests))
	check("the version before the edit is the ghost", is_same(view.get_versions()[1], first)
			and second.spectrogram != first.spectrogram, str(view.get_versions()[1].keys()))
	audition.mark_dirty()
	await settle(view)
	check("an edit that changes nothing renders nothing", view.requests == 2, str(view.requests))

	view.set_kept(true)
	edit(func() -> void: config.amplitude_modulation.source.release = 0.1)
	await settle(view)
	edit(func() -> void: config.amplitude_modulation.source.release = 0.2)
	await settle(view)
	check("the kept version stays behind later ones", is_same(view.get_versions()[1], second)
			and not view.hear_button.disabled, str(view.requests))
	audition.velocity = 0.3
	await settle(view)
	var quieter := view.get_versions()
	check("another velocity renders both versions with it", view.requests == 5
			and is_equal_approx(quieter[0].velocity, 0.3) and is_equal_approx(quieter[1].velocity, 0.3)
			and quieter[1].signature == second.signature and quieter[1].peak < second.peak, str(view.requests))

	view.hear_kept()
	var player := audition.get_player()
	var heard := player.configuration
	check("Hear kept plays a copy of the kept version", heard != null and heard != config
			and is_equal_approx((heard as VASynthConfiguration).amplitude_modulation.source.release,
					second.config.amplitude_modulation.source.release)
			and audition.get_configuration() == config, str(heard))
	audition.note_on("test", 60, 0.8)
	check("the next note is the sound as it is", player.configuration == config, str(player.configuration))
	audition.stop_all()
	view.set_kept(false)
	check("letting go of the kept version goes back to the last edit", view.hear_button.disabled
			and view.get_versions()[1].signature != view.get_versions()[0].signature)

	# A result that a newer edit has overtaken is thrown away.
	edit(func() -> void: config.amplitude_modulation.source.decay = 0.11)
	await wait_for(func() -> bool: return view.requests == 6)
	config.amplitude_modulation.source.decay = 0.12
	view.refresh()
	await settle(view)
	check("only the newest render is shown", view.requests == 7 and is_equal_approx(
			view.get_versions()[0].config.amplitude_modulation.source.decay, 0.12),
			str(view.get_versions()[0].config.amplitude_modulation.source.decay))

	var newest := view.get_versions()[0]
	var late := Render.new()
	late.generation = 1
	late.prepare(Render.make_version(config, 60, 0.3, 0.2, 0.3))
	late.run()
	view._on_rendered(late)
	check("a result that comes late is dropped", is_same(view.get_versions()[0], newest))
	var runner_alone := audition.get_node(View.RUNNER_NAME)
	var answered: Array[int] = []
	for i in 3:
		var job := Render.new()
		job.generation = i
		job.prepare(Render.make_version(config, 60, 0.3, 0.2, 0.3))
		runner_alone.submit(1, job, func(done: Render) -> void: answered.append(done.generation))
	await wait_for(func() -> bool: return not runner_alone.is_busy())
	check("an owner's newer job takes the place of the older ones", answered == ([2] as Array[int]), str(answered))

	check("an untouched hold time follows the envelope", absf(view.hold_box.value - 0.42) < 0.03,
			str(view.hold_box.value))
	audition.play_other(Render.copy_of(config), 60, 0.8, 0.2, 0.3)
	audition.stop_all()
	check("Stop silences the other version too", not player.is_playing() and audition._other_left == 0.0,
			str(audition._other_left))

	for tab in View.TAB_NAMES.size():
		view.set_tab(tab)
		await process_frame
		var versions := view.get_versions()
		var rect := view.plot.plot_rect()
		var text := Plot.readout(tab, rect.get_center(), rect, versions[0], versions[1], view.plot.shown)
		check("the %s tab says what is under the pointer" % View.TAB_NAMES[tab], not text.is_empty(), text)
	check("Movement lists the curves", view.legend.get_child_count() == 1
			and view.show_button.get_popup().item_count == 1, str(view.legend.get_child_count()))

	# The inspector builds the strip again: what was seen is still there.
	var shown := view.get_versions()[0]
	strip.free()
	strip = Strip.new(audition, config, 1.0)
	root.add_child(strip)
	view = strip.find_children("*", "VBoxContainer", false, false).filter(
			func(child: Node) -> bool: return child is View)[0]
	check("a rebuilt inspector stays open on its tab without rendering", view.is_open() and view.tabs.selected == 3
			and view.requests == 0 and is_same(view.get_versions()[0], shown), str(view.requests))

	edit(func() -> void: config.amplitude_modulation.source.decay = 0.3)
	await wait_for(func() -> bool: return view.requests == 1)
	strip.free()
	var runner := audition.get_node(View.RUNNER_NAME)
	check("freeing the view with a render running is safe",
			await wait_for(func() -> bool: return not runner.is_busy()))

	strip = Strip.new(audition, config, 1.0)
	root.add_child(strip)
	view = strip.find_children("*", "VBoxContainer", false, false).filter(
			func(child: Node) -> bool: return child is View)[0]
	view.hold_box.value = 5.0
	await wait_for(func() -> bool: return view.requests == 1 and runner.is_busy())
	strip.free()
	var from := Time.get_ticks_msec()
	audition.free()
	check("removing the plugin with a render running waits only briefly", Time.get_ticks_msec() - from < 5000,
			str(Time.get_ticks_msec() - from))

func check_copy() -> void:
	# A resource saved in a file of its own is copied too: the worker changes it.
	var adsr := ADSR.new()
	ResourceSaver.save(adsr, "user://view_adsr.tres")
	var config := make_config()
	config.amplitude_modulation.source = load("user://view_adsr.tres")
	var copy := Render.copy_of(config)
	var parameter: ModulatedParameter = copy.get_parameter("amplitude")
	check("the copy shares nothing with the sound", parameter != config.get_parameter("amplitude")
			and parameter.source != config.amplitude_modulation.source)
	DirAccess.remove_absolute("user://view_adsr.tres")

func check_map() -> void:
	var levels := PackedFloat32Array()
	levels.resize(Render.COLUMNS * Render.ROWS)
	levels.fill(-140.0)
	var now := {"seconds": 1.0, "spectrogram": levels}
	var loud := levels.duplicate()
	loud.fill(-10.0)
	# An earlier version twice as long: it shows alone over the whole width.
	var image := Plot.map_image(now, {"seconds": 2.0, "spectrogram": loud}, false)
	var ghost := Plot.ghost_color(false)
	var left := image.get_pixel(10, 10)
	var right := image.get_pixel(Render.COLUMNS - 10, 10)
	check("the spectrogram shows an earlier version of another length", left.a > 0.5 and right.a > 0.5
			and absf(left.r - ghost.r) < 0.02 and absf(right.r - ghost.r) < 0.02, "%s %s" % [left, right])
	image = Plot.map_image({"seconds": 2.0, "spectrogram": loud}, {}, false)
	var alone := Plot.map_image({"seconds": 1.0, "spectrogram": loud}, {"seconds": 2.0, "spectrogram": levels}, false)
	check("a shorter present version ends where it ends", image.get_pixel(Render.COLUMNS - 10, 10).a > 0.5
			and alone.get_pixel(10, 10).a > 0.5 and alone.get_pixel(Render.COLUMNS - 10, 10).a == 0.0)

func check_presets() -> void:
	var count := 0
	var bad := PackedStringArray()
	var slowest := 0.0
	var canvas := Plot.new()
	canvas.size = Vector2(250.0, 150.0)
	root.add_child(canvas)
	for folder: String in DirAccess.get_directories_at(PRESETS):
		for file: String in DirAccess.get_files_at(PRESETS + folder):
			if not file.ends_with(".tres"):
				continue
			var config := load(PRESETS + folder + "/" + file) as SynthConfiguration
			if config == null or config.create_engine() == null:
				continue
			var from := Time.get_ticks_msec()
			var job := Render.new()
			job.prepare(Render.make_version(config, 60, 0.8, 0.5, 1.0))
			job.run()
			slowest = maxf(slowest, (Time.get_ticks_msec() - from) / 1000.0)
			var version := job.versions[0]
			count += 1
			var finite := version.get("done", false) as bool
			for trace: Dictionary in version.get("traces", []):
				finite = finite and is_finite(trace.low) and is_finite(trace.high)
			if not finite or version.peak <= 0.0:
				bad.append(file)
				continue
			canvas.shown = PackedStringArray(version.traces.map(func(trace: Dictionary) -> String: return trace.name))
			canvas.set_data(version, version)
			for tab in View.TAB_NAMES.size():
				canvas.tab = tab
				canvas.redraw()
				await process_frame
	print("PERF sound view: slowest preset %.2f s" % slowest)
	check("every preset can be shown", count > 30 and bad.is_empty(), "%d, bad: %s" % [count, bad])
	canvas.free()
	for light: bool in [false, true]:
		check("the two versions differ in colour (%s theme)" % ("light" if light else "dark"),
				not Plot.present_color(light).is_equal_approx(Plot.ghost_color(light)))

func _initialize() -> void:
	check_spectrum()
	check_spectrogram()
	check_bad_input()
	check_traces()
	check_copy()
	check_map()
	await check_view()
	await check_presets()
	if failures.is_empty():
		print("All sound view tests passed.")
		quit(0)
	else:
		print("%d test(s) failed." % failures.size())
		quit(1)
