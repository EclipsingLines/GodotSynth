extends SceneTree
# Baking sounds to WAV files: that they hold what is rendered, that nothing of the user's
# is overwritten, that a change is noticed, and bake_all.gd.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_bake.gd

const Run := preload("res://addons/godot_synth/bake/bake_run.gd")
const Strip := preload("res://addons/godot_synth/bake/bake_strip.gd")
const Plugin := preload("res://addons/godot_synth/bake/bake_inspector_plugin.gd")
const DIR := "user://test_bake"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if detail.is_empty() else ": " + detail))
	if not ok:
		failures.append(name)

func _initialize() -> void:
	create_timer(200.0).timeout.connect(func() -> void:
		print("FAIL watchdog: the test did not finish")
		quit(1))
	_run.call_deferred()

func _run() -> void:
	clear(DIR)
	DirAccess.make_dir_recursive_absolute(DIR)
	check_plain()
	check_recipe()
	check_takes_and_notes()
	check_stereo_and_normalize()
	check_tails()
	check_stale()
	check_sliders()
	check_hash_parts()
	check_safety()
	check_copies()
	check_bad_input()
	check_bake_all()
	await check_strip()
	clear(DIR)
	quit(0 if failures.is_empty() else 1)

func clear(folder: String) -> void:
	var dir := DirAccess.open(folder)
	if dir == null:
		return
	for name: String in dir.get_directories():
		clear(folder.path_join(name))
	for name: String in dir.get_files():
		DirAccess.remove_absolute(folder.path_join(name))
	DirAccess.remove_absolute(folder)

# A short tone without noise.
func tone() -> VASynthConfiguration:
	var out := VASynthConfiguration.new()
	var envelope := ADSR.new()
	envelope.attack = 0.01
	envelope.decay = 0.05
	envelope.sustain_level = 0.8
	envelope.release = 0.1
	out.get_parameters()["amplitude"].source = envelope
	out.get_parameters()["amplitude"].mod_type = 2
	return out

func bake_of(source: Resource, name: String) -> SynthBake:
	var out := SynthBake.new()
	out.source = source
	out.output_path = DIR.path_join(name)
	out.length = 0.2
	return out

func samples(path: String) -> PackedFloat32Array:
	var wav := AudioStreamWAV.load_from_file(path, {"compress/mode": 0})
	var out := PackedFloat32Array()
	if wav != null:
		var data := wav.data
		for i in data.size() / 2:
			out.append(data.decode_s16(i * 2) / 32767.0)
	return out

func channels(path: String) -> int:
	var wav := AudioStreamWAV.load_from_file(path, {"compress/mode": 0})
	return 0 if wav == null else (2 if wav.stereo else 1)

func peak(data: PackedFloat32Array) -> float:
	var out := 0.0
	for value: float in data:
		out = maxf(out, absf(value))
	return out

func check_plain() -> void:
	var bake := bake_of(tone(), "plain")
	var error := bake.bake()
	var data := samples(DIR.path_join("plain.wav"))
	check("a plain bake writes one mono WAV", error == OK and bake.last_files == PackedStringArray([DIR.path_join("plain.wav")])
			and channels(bake.last_files[0]) == 1, bake.last_message)
	# Against the offline renderer, which is another path through the same voice.
	var direct := SynthOfflineRenderer.render_note_stereo(bake.source, 60, 0.8, data.size() / 44100.0 + 0.1, 0.2)
	var worst := 0.0
	for i in data.size() - 16:
		worst = maxf(worst, absf(data[i] - direct[i].x))
	var after := 0.0
	for i in range(data.size(), direct.size()):
		after = maxf(after, absf(direct[i].x))
	check("its samples are the render's, to 16 bit", data.size() > 8000 and worst < 0.0001, "%d, %.6f" % [data.size(), worst])
	check("and nothing that can be heard is cut off", after < 0.001, str(after))
	check("the end has no step", data.size() > 0 and data[-1] == 0.0 and absf(data[-2]) < 0.001)
	bake.sample_rate = 22050
	bake.bake()
	var wav := AudioStreamWAV.load_from_file(DIR.path_join("plain.wav"))
	check("the sample rate is the one asked for", wav != null and wav.mix_rate == 22050 and absf(wav.get_length() * 22050.0 - data.size() / 2.0) < 700,
			"" if wav == null else "%d, %.3f s" % [wav.mix_rate, wav.get_length()])

func check_recipe() -> void:
	var recipe: SynthSfxRecipe = load("res://addons/godot_synth/sfx/recipes/footstep_stone.tres")
	var bake := bake_of(recipe, "step")
	bake.takes = 3
	bake.seed = 40
	bake.stereo = SynthBake.Stereo.OFF
	bake.bake()
	var same := 0
	for take in 3:
		var wav := recipe.bake(40 + take)
		var file := AudioStreamWAV.load_from_file(DIR.path_join("step_%d.wav" % (take + 1)), {"compress/mode": 0})
		same += int(file != null and file.data == wav.data)
	check("a recipe's takes are recipe.bake() with seed, seed + 1, ...", same == 3, "%d, %s" % [same, bake.last_message])
	var randomizer := text_of(DIR.path_join("step.tres"))
	check("a randomizer holds the takes", bake.last_files.size() == 4 and "streams_count = 3" in randomizer
			and "step_3.wav" in randomizer and 'type="AudioStreamRandomizer"' in randomizer, str(bake.last_files))
	for rate: int in [22050, 48000]:
		bake.sample_rate = rate
		bake.seed = -3
		bake.bake()
		var at_rate := 0
		for take in 3:
			var wav := recipe.bake(-3 + take, false, {}, rate)
			var file := AudioStreamWAV.load_from_file(DIR.path_join("step_%d.wav" % (take + 1)), {"compress/mode": 0})
			at_rate += int(file != null and file.data == wav.data and file.mix_rate == rate)
		check("and at %d Hz, from a negative seed too" % rate, at_rate == 3, str(at_rate))
	var hidden := bake.get_property_list().filter(func(p: Dictionary) -> bool:
		return p.name in ["notes", "velocity", "length", "variations"] and p.usage & PROPERTY_USAGE_EDITOR)
	check("the inspector hides what a recipe decides itself", hidden.is_empty())

func check_takes_and_notes() -> void:
	var bake := bake_of(tone(), "pair")
	bake.notes = PackedInt32Array([69, 57, 69])
	bake.takes = 2
	bake.variations = [SynthSfxVariation.make("pitch", -1.0, 1.0)]
	bake.bake()
	var names := Array(bake.last_files).map(func(f: String) -> String: return f.get_file())
	names.sort()
	check("files are named by note and take", names == ["pair_a3.tres", "pair_a3_1.wav", "pair_a3_2.wav",
			"pair_a4.tres", "pair_a4_1.wav", "pair_a4_2.wav"], str(names))
	var first := samples(DIR.path_join("pair_a4_1.wav"))
	var second := samples(DIR.path_join("pair_a4_2.wav"))
	check("takes differ", not first.is_empty() and first != second)
	bake.bake()
	check("and are the same again from the same seed", samples(DIR.path_join("pair_a4_1.wav")) == first
			and samples(DIR.path_join("pair_a4_2.wav")) == second)
	bake.seed = 1
	bake.bake()
	check("take 2 of seed 0 is take 1 of seed 1", samples(DIR.path_join("pair_a4_1.wav")) == second)
	var sine := tone()
	for waveform: String in ["bottom_waveform", "middle_waveform", "top_waveform"]:
		sine.set(waveform, 0)
	var pitched := bake_of(sine, "pitch")
	pitched.notes = PackedInt32Array([69, 57])
	pitched.length = 0.5
	pitched.bake()
	var found: Array[float] = []
	for name: String in ["a4", "a3"]:
		found.append(frequency(samples(DIR.path_join("pitch_%s.wav" % name)).slice(4410, 17640)))
	check("the notes have their pitches", absf(found[0] - 440.0) < 3.0 and absf(found[1] - 220.0) < 2.0, str(found))
	var tagged := tone()
	tagged.set_meta("synth_note", 72)
	check("without notes, the sound's synth_note is used", bake_of(tagged, "x").get_bake_notes() == PackedInt32Array([72]))
	check("note names", SynthBake.note_name(60) == "c4" and SynthBake.note_name(0) == "c-1" and SynthBake.note_name(61) == "cs4")

# From the upward zero crossings.
func frequency(data: PackedFloat32Array) -> float:
	var crossings: Array[int] = []
	for i in range(1, data.size()):
		if data[i - 1] < 0.0 and data[i] >= 0.0:
			crossings.append(i)
	return 0.0 if crossings.size() < 2 else (crossings.size() - 1) * 44100.0 / (crossings[-1] - crossings[0])

func check_stereo_and_normalize() -> void:
	var wide := tone()
	var chain := EffectChain.new()
	chain.add_effect(PingPongDelay.new())
	wide.master_effect_chain = chain
	var bake := bake_of(wide, "wide")
	bake.bake()
	check("auto: stereo when the sides differ", channels(DIR.path_join("wide.wav")) == 2)
	bake.stereo = SynthBake.Stereo.OFF
	bake.bake()
	check("off: mono", channels(DIR.path_join("wide.wav")) == 1)
	var on := bake_of(tone(), "on")
	on.stereo = SynthBake.Stereo.ON
	on.bake()
	check("on: stereo also for equal sides", channels(DIR.path_join("on.wav")) == 2)

	var loud := bake_of(tone(), "norm")
	loud.notes = PackedInt32Array([60, 72])
	loud.bake()
	var before := [peak(samples(DIR.path_join("norm_c4.wav"))), peak(samples(DIR.path_join("norm_c5.wav")))]
	loud.normalize = true
	loud.peak_db = -3.0
	loud.bake()
	var after := [peak(samples(DIR.path_join("norm_c4.wav"))), peak(samples(DIR.path_join("norm_c5.wav")))]
	check("normalize: the loudest file peaks at peak_db", absf(linear_to_db(maxf(after[0], after[1])) + 3.0) < 0.05,
			str(linear_to_db(maxf(after[0], after[1]))))
	check("and the notes keep their balance", absf(before[0] / before[1] - after[0] / after[1]) < 0.002, "%s %s" % [before, after])

	var takes := bake_of(tone(), "levels")
	takes.takes = 4
	takes.variations = [SynthSfxVariation.make("volume_db", -18.0, 0.0)]
	var levels: Array = []
	for normalized: bool in [false, true]:
		takes.normalize = normalized
		takes.peak_db = -6.0
		takes.bake()
		var found: Array[float] = []
		for take in 4:
			found.append(peak(samples(DIR.path_join("levels_%d.wav" % (take + 1)))))
		levels.append(found)
	var apart: float = levels[0].max() / levels[0].min()
	var drift := 0.0
	for take in 4:
		drift = maxf(drift, absf(levels[1][take] / levels[1].max() - levels[0][take] / levels[0].max()))
	check("quiet takes stay quiet when normalized", apart > 1.5 and drift < 0.002
			and absf(linear_to_db(levels[1].max()) + 6.0) < 0.05, "%s %s" % [levels, drift])

	var long := bake_of(tone(), "vary")
	long.length = 10.0
	long.variations = [SynthSfxVariation.make("length", -5.0, -5.0)]
	long.bake()
	var seconds := samples(DIR.path_join("vary.wav")).size() / 44100.0
	check("a length variation is not limited to a recipe's lengths", absf(seconds - 5.1) < 0.1, "%.2f s" % seconds)

func check_tails() -> void:
	var pad := tone()
	pad.get_parameters()["amplitude"].source.release = 3.0
	var bake := bake_of(pad, "pad")
	bake.length = 6.0
	bake.bake()
	var data := samples(DIR.path_join("pad.wav"))
	check("a long note with a long release is longer than a recipe may be", data.size() > 8.0 * 44100 and data[-1] == 0.0,
			"%.2f s" % (data.size() / 44100.0))

	var hall := tone()
	var reverb := Reverb.new()
	var chain := EffectChain.new()
	chain.add_effect(reverb)
	hall.master_effect_chain = chain
	var dry := bake_of(tone(), "dry")
	dry.bake()
	var wet := bake_of(hall, "hall")
	wet.bake()
	var length := samples(DIR.path_join("hall.wav")).size() / channels(DIR.path_join("hall.wav"))
	var direct := SynthOfflineRenderer.render_note_stereo(hall, 60, 0.8, 30.0, 0.2)
	var last := direct.size() - 1
	while last > 0 and absf(direct[last].x) < 0.001 and absf(direct[last].y) < 0.001:
		last -= 1
	check("the master reverb is heard with its tail", length > samples(DIR.path_join("dry.wav")).size() + 8000 and length >= last,
			"%d frames, dry %d, heard until %d" % [length, samples(DIR.path_join("dry.wav")).size(), last])

	var echo := tone()
	var delay := DelayEffect.new()
	delay.get_parameter("delay_time").base_value = 900.0
	var echoes := EffectChain.new()
	echoes.add_effect(delay)
	echo.effect_chain = echoes
	var spaced := bake_of(echo, "echo")
	spaced.bake()
	check("echoes further apart than a quarter second are kept", samples(DIR.path_join("echo.wav")).size() > 1.8 * 44100,
			"%.2f s" % (samples(DIR.path_join("echo.wav")).size() / 44100.0))

func check_stale() -> void:
	var sound := tone()
	var chain := EffectChain.new()
	chain.add_effect(LowPassFilter.new())
	sound.effect_chain = chain
	var path := DIR.path_join("keep_bake.tres")
	var sound_path := DIR.path_join("keep.tres")
	ResourceSaver.save(sound, sound_path)
	var bake := SynthBake.new()
	bake.source = load(sound_path)
	ResourceSaver.save(bake, path)
	bake.take_over_path(path)
	check("never baked", bake.get_bake_state() == "never" and bake.is_stale())
	bake.bake()
	check("default names: beside the bake, without _bake", bake.last_files == PackedStringArray([DIR.path_join("keep_baked.wav")]),
			str(bake.last_files) + bake.last_message)
	check("up to date after a bake", not bake.is_stale(), bake.get_bake_state())
	ResourceSaver.save(bake.source, sound_path)
	ResourceSaver.save(bake, path)
	var again: SynthBake = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
	check("still up to date after a re-save and a reload", not again.is_stale(), again.get_bake_state())

	var source: VASynthConfiguration = bake.source
	var changes: Dictionary = {
		"a nested parameter": func() -> void: source.get_parameters()["pulse_width"].base_value = 0.3,
		"a modulation source": func() -> void: source.get_parameters()["amplitude"].source.release = 0.2,
		"an effect's setting": func() -> void: source.effect_chain.get_effects()[0].get_parameter("cutoff").base_value = 900.0,
		"an added effect": func() -> void: source.effect_chain.add_effect(DelayEffect.new()),
		"the headroom": func() -> void: source.headroom_db += 4.0,
		"the note": func() -> void: bake.notes = PackedInt32Array([62]),
		"the velocity": func() -> void: bake.velocity = 0.5,
		"the length": func() -> void: bake.length = 0.3,
		"the takes": func() -> void: bake.takes = 2,
		"the seed": func() -> void: bake.seed = 5,
		"a variation": func() -> void: bake.variations = [SynthSfxVariation.make("pitch", -1.0, 1.0)],
		"the variation's range": func() -> void: bake.variations[0].high = 2.0,
		"the sample rate": func() -> void: bake.sample_rate = 22050,
		"stereo": func() -> void: bake.stereo = SynthBake.Stereo.ON,
		"normalize": func() -> void: bake.normalize = true,
	}
	for what: String in changes:
		bake.bake()
		var clean := not bake.is_stale()
		changes[what].call()
		check("stale after a change of " + what, clean and bake.is_stale(), bake.get_bake_state() + " " + bake.last_message)
	bake.bake()
	source.set_meta("tags", ["x"])
	source.output_bus = &"Sfx"
	check("not stale for what does not change the files", not bake.is_stale())
	DirAccess.remove_absolute(bake.get_baked_files()[0])
	check("a removed file is noticed", bake.get_bake_state() == "missing", bake.get_bake_state())
	var recipe: SynthSfxRecipe = load("res://addons/godot_synth/sfx/recipes/coin.tres").duplicate(true)
	var of_recipe := bake_of(recipe, "coin")
	of_recipe.bake()
	recipe.max_shots = 9
	var player_only := not of_recipe.is_stale()
	recipe.volume_db -= 1.0
	check("a recipe's level makes it stale, its player limits do not", player_only and of_recipe.is_stale())

# What the inspector's slider would set: a Range with the property's own limits and step.
func slider(object: Object, property: String) -> Range:
	var out := HSlider.new()
	out.min_value = -100000.0
	out.max_value = 100000.0
	out.step = 0.001
	for found: Dictionary in object.get_property_list():
		if found.name == property and found.hint == PROPERTY_HINT_RANGE:
			var parts: PackedStringArray = found.hint_string.split(",")
			out.step = parts[2].to_float()
			out.min_value = parts[0].to_float()
			out.max_value = parts[1].to_float()
	return out

# Slider positions of every number on the script side, saved and read back: the hash has to
# be the same after, and different from one position to the next.
func check_sliders() -> void:
	var kinds: Array = [
		["bake", "velocity", 0, 99, 1], ["bake", "length", 0, 600, 1], ["bake", "length", 600, 600, 31],
		["bake", "peak_db", 0, 601, 1], ["recipe", "note", 0, 600, 1], ["recipe", "note", 600, 300, 40],
		["recipe", "length", 0, 600, 1], ["recipe", "volume_db", 0, 601, 1], ["recipe", "delay", 0, 600, 1],
		["variation", "low", -300, 600, 1], ["variation", "high", 9000000, 300, 1]]
	var bakes: Array[SynthBake] = []
	var series: Array[int] = [] # which kind each belongs to
	var plain := tone()
	for k in kinds.size():
		var kind: Array = kinds[k]
		var bake := SynthBake.new()
		var target: Object = bake
		if kind[0] == "recipe":
			bake.source = SynthSfxRecipe.new()
			target = bake.source
		elif kind[0] == "variation":
			target = SynthSfxVariation.new()
		var range_of := slider(target, kind[1])
		for i in kind[3]:
			var one := SynthBake.new()
			one.normalize = true
			one.source = plain
			var set_on: Object = one
			if kind[0] == "recipe":
				one.source = SynthSfxRecipe.new()
				set_on = one.source
			elif kind[0] == "variation":
				set_on = SynthSfxVariation.new()
				one.variations = [set_on]
			var at: int = kind[2] + i * kind[4]
			range_of.value = at * range_of.step if kind[0] == "variation" else range_of.min_value + at * range_of.step
			set_on.set(kind[1], range_of.value)
			bakes.append(one)
			series.append(k)
		range_of.free()
	# The native 32-bit numbers, a curve's points and a packed array.
	for i in 60:
		var sound := tone()
		sound.get_parameters()["pulse_width"].base_value = 0.001 * (i * 13 + 1)
		sound.headroom_db = 0.1 * i
		var curve := SynthCurveModSource.new()
		curve.curve = Curve.new()
		curve.curve.add_point(Vector2(0.001 * i, 0.017), 0.1 * i, 0.3)
		curve.curve.add_point(Vector2(1.0, 0.001 * i))
		sound.get_parameters()["pulse_width"].source = curve
		var steps := SynthStepModSource.new()
		steps.steps = PackedFloat32Array([0.001 * i, 0.7])
		sound.get_parameters()["pitch"].source = steps
		var one := SynthBake.new()
		one.source = sound
		bakes.append(one)
		series.append(kinds.size())
	var holder := Resource.new()
	holder.set_meta("bakes", bakes)
	var path := DIR.path_join("sliders.tres")
	ResourceSaver.save(holder, path)
	var back: Array = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP).get_meta("bakes")
	var changed: Array = []
	var unseen: Array = []
	var before := ""
	for i in bakes.size():
		var hash := bakes[i].get_source_hash()
		if back[i].get_source_hash() != hash:
			changed.append(i)
		if i > 0 and series[i] == series[i - 1] and hash == before:
			unseen.append(i)
		before = hash
	var names := func(found: Array) -> String:
		return "%d of %d, in %s" % [found.size(), bakes.size(), str(found.slice(0, 5).map(func(i: int) -> String:
			return str(kinds[series[i]].slice(0, 2)) if series[i] < kinds.size() else "native"))]
	check("slider values are the same to the hash after save and load", changed.is_empty(), names.call(changed))
	check("and every slider step changes the hash", unseen.is_empty(), names.call(unseen))

func check_hash_parts() -> void:
	var bake := bake_of(tone(), "parts")
	bake.normalize = true
	bake.bake()
	bake.peak_db = -2.0
	check("stale after a change of peak_db", bake.is_stale())
	bake.bake()
	var version := DIR.path_join("version.cfg")
	write_text(version, "[plugin]\nversion=\"99\"\n")
	var own: String = SynthBake._version_file
	SynthBake._version_file = version
	check("stale after a change of the addon's version", bake.is_stale())
	SynthBake._version_file = own
	var recipe := SynthSfxRecipe.new()
	recipe.configuration = tone()
	recipe.layer = SynthSfxRecipe.new()
	recipe.layer.configuration = tone()
	var layered := bake_of(recipe, "layered")
	layered.bake()
	recipe.layer.note = 72.0
	check("stale after a change in a recipe's layer", layered.is_stale())

	var moving := bake_of(tone(), "moving")
	moving.takes = 2
	moving.begin_bake()
	moving.bake_step()
	moving.sample_rate = 22050
	moving.bake_step()
	check("a setting changed during a bake: nothing is written", moving.finish_bake() != OK
			and not FileAccess.file_exists(DIR.path_join("moving_1.wav")) and "changed" in moving.last_message, moving.last_message)

	var cut := bake_of(tone(), "cut")
	cut.bake()
	check("no time limit message for a sound that ends", "time limit" not in cut.last_message)
	var endless := SynthSfxRecipe.new()
	endless.configuration = tone()
	endless.configuration.get_parameters()["amplitude"].source.release = 10.0
	endless.length = 5.0
	var of_recipe := bake_of(endless, "endless")
	of_recipe.sample_rate = 22050
	of_recipe.bake()
	check("a recipe cut at its limit says so", "time limit" in of_recipe.last_message, of_recipe.last_message)
	var echo := DelayEffect.new()
	echo.get_parameter("delay_time").base_value = 900.0
	echo.get_parameter("feedback").base_value = 0.99
	var echoes := EffectChain.new()
	echoes.add_effect(echo)
	cut.source = tone()
	cut.source.effect_chain = echoes
	cut.length = 1.0
	cut.sample_rate = 22050
	cut.bake()
	check("and a configuration cut at 30 s", "time limit" in cut.last_message, cut.last_message)

# A bake saved with a uid, and copies of it: as a file manager makes them (same uid) and as
# the editor does (a resource of its own).
func check_copies() -> void:
	# Inside the project: uids are only read there.
	var folder := "res://.test_bake_copies"
	clear(folder)
	DirAccess.make_dir_recursive_absolute(folder)
	var path := folder.path_join("one_bake.tres")
	var first := SynthBake.new()
	first.source = tone()
	first.output_path = "zap"
	first.takes = 2
	ResourceSaver.save(first, path)
	# Outside the editor a uid is only known once it is registered.
	var id := ResourceUID.create_id()
	ResourceUID.add_id(id, path)
	ResourceSaver.set_uid(path, id)
	first = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	first.bake()
	var file := folder.path_join("zap_1.wav")
	var sound := FileAccess.get_file_as_bytes(file)
	var copy := folder.path_join("two_bake.tres")
	DirAccess.copy_absolute(path, copy)
	var second: SynthBake = load(copy)
	second.length = 0.5
	# As the editor may see them: the one uid leads to the copy.
	ResourceUID.set_id(id, copy)
	var same := ResourceLoader.get_resource_uid(copy) == id and ("uid=\"%s\"" % ResourceUID.id_to_text(id)) in text_of(copy)
	check("a copied file with the same uid is refused", same and second.bake() == ERR_ALREADY_EXISTS and "one_bake" in second.last_message
			and FileAccess.get_file_as_bytes(file) == sound, second.last_message)
	var duplicate := folder.path_join("three_bake.tres")
	ResourceSaver.save(first.duplicate(), duplicate)
	var third: SynthBake = load(duplicate)
	check("so is a duplicate", third.bake() == ERR_ALREADY_EXISTS and third.get_bake_state() == "never", third.last_message)
	check("and the first one stays up to date", not first.is_stale() and first.bake() == OK, first.last_message)
	# Moved: the recorded owner is gone.
	DirAccess.remove_absolute(copy)
	DirAccess.remove_absolute(duplicate)
	var moved := folder.path_join("renamed_bake.tres")
	DirAccess.rename_absolute(path, moved)
	var after: SynthBake = load(moved)
	check("a moved bake carries on", after.bake() == OK and not after.is_stale(), after.last_message)

	# The randomizer's uid and the settings a user gave it.
	var randomizer := folder.path_join("zap.tres")
	var text := RegEx.create_from_string(" uid=\"uid://[a-z0-9]+\"").sub(text_of(randomizer), "")
	text = text.replace("format=3", "format=3 uid=\"uid://cafe1234\"").replace("[resource]\n", "[resource]\nrandom_volume_offset_db = 2.5\n")
	write_text(randomizer, text)
	after.length = 0.3
	after.bake()
	check("a randomizer keeps its uid and volume offset", "uid=\"uid://cafe1234\"" in text_of(randomizer)
			and "random_volume_offset_db = 2.5\n" in text_of(randomizer), text_of(randomizer).left(200))

	# Everything in the way is named at once.
	for name: String in ["zap_1.wav.baking", "zap_2.wav.replaced"]:
		write_text(folder.path_join(name), "x")
	after.bake()
	check("all leftovers of a stopped bake are named", "zap_1.wav.baking" in after.last_message
			and "zap_2.wav.replaced" in after.last_message, after.last_message)
	ResourceUID.remove_id(id)
	clear(folder)

func text_of(path: String) -> String:
	return FileAccess.get_file_as_string(path)

func write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)

func leftovers(folder: String) -> Array:
	return Array(DirAccess.get_files_at(folder)).filter(func(f: String) -> bool: return f.ends_with(".baking") or f.ends_with(".replaced"))

func check_safety() -> void:
	var foreign := DIR.path_join("mine.wav")
	write_text(foreign, "my own")
	var bake := bake_of(tone(), "mine")
	var error := bake.bake()
	check("a file the bake did not write is not overwritten, and named", error == ERR_ALREADY_EXISTS
			and text_of(foreign) == "my own" and "mine.wav" in bake.last_message, bake.last_message)

	write_text(DIR.path_join("rnd.tres"), "my own")
	var randomized := bake_of(tone(), "rnd")
	randomized.takes = 2
	check("nor a .tres, and nothing else is written then", randomized.bake() != OK and text_of(DIR.path_join("rnd.tres")) == "my own"
			and not FileAccess.file_exists(DIR.path_join("rnd_1.wav")))

	var three := bake_of(tone(), "three")
	three.takes = 3
	three.bake()
	var randomizer := DIR.path_join("three.tres")
	write_text(randomizer, text_of(randomizer).replace("[resource]\n", "[resource]\nrandom_pitch = 1.1\nplayback_mode = 2\n"))
	var old_third := samples(DIR.path_join("three_3.wav"))
	three.takes = 2
	three.length = 0.4
	error = three.bake()
	# user:// is not imported, so the file is read as text. The editor run loads it.
	var written := text_of(randomizer)
	check("fewer takes: the randomizer has two", error == OK and "streams_count = 2" in written and "three_3" not in written, three.last_message)
	check("and keeps the user's settings", "random_pitch = 1.1\n" in written and "playback_mode = 2\n" in written)
	check("the third file is named and left alone", "three_3.wav" in three.last_message and samples(DIR.path_join("three_3.wav")) == old_third,
			three.last_message)
	three.takes = 3
	check("and is the bake's again when there are three takes", three.bake() == OK, three.last_message)

	# A failure half way: the second temporary file cannot be made.
	var first := FileAccess.get_file_as_bytes(DIR.path_join("three_1.wav"))
	var listing := text_of(DIR.path_join("three.baked.cfg"))
	three.length = 0.1
	DirAccess.make_dir_absolute(DIR.path_join("three_2.wav.baking"))
	error = three.bake()
	check("a failed bake leaves the old files", error != OK and FileAccess.get_file_as_bytes(DIR.path_join("three_1.wav")) == first
			and text_of(DIR.path_join("three.baked.cfg")) == listing and three.last_message.contains("three_2.wav"), three.last_message)
	DirAccess.remove_absolute(DIR.path_join("three_2.wav.baking"))
	check("and no temporary files", three.bake() == OK and leftovers(DIR).is_empty(), str(leftovers(DIR)))

	# A failure after files have been put in place: a folder where the last one goes.
	var kept := DIR.path_join("kept")
	write_text(kept, "before")
	DirAccess.make_dir_absolute(DIR.path_join("folder"))
	var problem: String = SynthBake.Files._replace({kept: "after".to_utf8_buffer(), DIR.path_join("new"): "x".to_utf8_buffer(),
			DIR.path_join("folder"): "x".to_utf8_buffer()})
	check("a failure while the files are moved puts the old ones back", not problem.is_empty() and text_of(kept) == "before"
			and not FileAccess.file_exists(DIR.path_join("new")) and leftovers(DIR).is_empty(), "%s %s" % [problem, leftovers(DIR)])

	var other := bake_of(tone(), "three")
	var owner := DIR.path_join("owner_bake.tres")
	ResourceSaver.save(bake_of(tone(), "shared"), owner)
	var mine: SynthBake = load(owner)
	mine.bake()
	other.output_path = DIR.path_join("shared")
	check("two bakes do not share an output", other.bake() == ERR_ALREADY_EXISTS and "owner_bake" in other.last_message, other.last_message)

func check_bad_input() -> void:
	var blocked := DIR.path_join("a_file")
	write_text(blocked, "x")
	var nan := bake_of(tone(), "bad")
	nan.velocity = NAN
	var note := bake_of(tone(), "bad")
	note.notes = PackedInt32Array([200])
	var silent := bake_of(tone(), "bad")
	silent.source.get_parameters()["amplitude"].source = null
	silent.source.get_parameters()["amplitude"].base_value = 0.0
	var empty := bake_of(SynthSfxRecipe.new(), "bad")
	var wrong := bake_of(Gradient.new(), "bad")
	var addon := bake_of(tone(), "bad")
	addon.output_path = "res://addons/godot_synth/presets/bad"
	var folder := bake_of(tone(), "bad")
	folder.output_path = blocked.path_join("sound")
	var nameless := bake_of(tone(), "bad")
	nameless.output_path = DIR + "/"
	var unsaved := bake_of(tone(), "bad")
	unsaved.output_path = ""
	var cases: Dictionary = {"no source": bake_of(null, "bad"), "NaN velocity": nan, "a note out of range": note,
			"a silent sound": silent, "an empty recipe": empty, "another kind of source": wrong, "the addon's folder": addon,
			"an unwritable folder": folder, "no file name": nameless, "no place": unsaved}
	for what: String in cases:
		var bake: SynthBake = cases[what]
		var error := bake.bake()
		check("error text for " + what, error != OK and bake.last_message.length() > 10, "%d %s" % [error, bake.last_message])
	check("and nothing was written", not FileAccess.file_exists(DIR.path_join("bad.wav")))

func bake_all(arguments: Array) -> Array:
	var output: Array = []
	var args := ["--headless", "--audio-driver", "Dummy", "--path", ProjectSettings.globalize_path("res://"),
			"-s", "res://addons/godot_synth/bake/bake_all.gd", "--"] + arguments
	var code := OS.execute(OS.get_executable_path(), PackedStringArray(args), output, true)
	return [code, "".join(output)]

func check_bake_all() -> void:
	var folder := DIR.path_join("all")
	DirAccess.make_dir_recursive_absolute(folder.path_join("deeper"))
	var path := folder.path_join("deeper/beep_bake.tres")
	var bake := SynthBake.new()
	bake.source = tone()
	ResourceSaver.save(bake, path)
	ResourceSaver.save(tone(), folder.path_join("not_a_bake.tres"))
	var before := text_of(path)
	check("bake files are found, others are not", SynthBake.find_all(folder) == PackedStringArray([path]), str(SynthBake.find_all(folder)))
	var checked := bake_all(["--check", folder])
	check("--check: exit 1 for a stale bake, and writes nothing", checked[0] == 1 and "never baked" in checked[1]
			and DirAccess.get_files_at(folder.path_join("deeper")).size() == 1, str(checked))
	var baked := bake_all([folder])
	check("bake_all bakes it: exit 0", baked[0] == 0 and FileAccess.file_exists(folder.path_join("deeper/beep_baked.wav")), str(baked))
	check("the bake resource is not touched", text_of(path) == before)
	checked = bake_all(["--check", folder])
	check("--check: exit 0 when up to date", checked[0] == 0 and "1 up to date" in checked[1], str(checked))
	check("up to date ones are skipped", "0 baked" in bake_all([folder])[1])
	check("--force bakes them", "1 baked" in bake_all(["--force", folder])[1])
	var broken := SynthBake.new()
	ResourceSaver.save(broken, folder.path_join("broken_bake.tres"))
	baked = bake_all([folder])
	check("a bake that fails: exit 1 and the reason", baked[0] == 1 and "No source" in baked[1], str(baked))
	check("an unknown option: exit 2", bake_all(["--chek"])[0] == 2)

func check_strip() -> void:
	var bake := bake_of(tone(), "strip")
	bake.takes = 2
	var strip: VBoxContainer = Strip.new(bake)
	root.add_child(strip)
	check("the strip: never baked, nothing to play", strip.state_line.text == "Never baked." and strip.play_button.disabled)
	strip.start_bake()
	check("busy while it bakes", strip.bake_button.disabled)
	while strip.baking:
		await process_frame
	check("then up to date, with size and length", "Up to date." in strip.state_line.text and "2 WAV" in strip.state_line.text
			and not strip.play_button.disabled, strip.state_line.text)
	strip.play()
	check("Play plays a take", strip.player.stream is AudioStreamWAV)
	bake.length = 0.5
	strip.refresh()
	check("a change is shown", "changed" in strip.state_line.text, strip.state_line.text)
	var wav := FileAccess.get_file_as_bytes(DIR.path_join("strip_1.wav"))
	strip.start_bake()
	root.remove_child(strip)
	await process_frame
	await process_frame
	check("closing the strip cancels, and writes nothing", FileAccess.get_file_as_bytes(DIR.path_join("strip_1.wav")) == wav and not strip.baking)
	strip.free()

	var sound_path := DIR.path_join("button.tres")
	ResourceSaver.save(tone(), sound_path)
	var sound: Resource = load(sound_path)
	var target: String = Plugin.bake_path_of(sound)
	var made: Variant = Plugin.bake_for(sound, target)
	check("Bake to WAV makes <sound>_bake.tres", target == DIR.path_join("button_bake.tres") and made is SynthBake
			and FileAccess.file_exists(target), str(made))
	check("and opens it the next time", Plugin.bake_for(sound, target) is SynthBake)
	check("but not as the bake of another sound", Plugin.bake_for(tone(), target) is String)
	check("a built-in or addon sound has no place of its own", Plugin.bake_path_of(tone()).is_empty()
			and Plugin.bake_path_of(load("res://addons/godot_synth/presets/synth/bass.tres")).is_empty())
