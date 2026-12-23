extends SceneTree
# Sound effect recipes: seeds, limits, level and endings of every ready-made and generated sound,
# the player, saving, baking, the demo, and the old sound effect presets.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sfx.gd

const SR := 44100
# The sweeps render at a low rate to keep the run short.
const SWEEP_RATE := 16000
const SEEDS := 200
const OLD_PRESETS: Array[String] = ["UIAcceptPreset", "UIDeclinePreset", "UIHoverPreset", "UIConfirmPreset",
	"UIErrorPreset", "UINotificationPreset", "WindPreset", "FootstepPreset", "WaterDropPreset",
	"LaserBeamPreset", "ExplosionPreset", "GunShotPreset"]

var failures: Array[String] = []

class Warnings extends Logger:
	var seen: Array[String] = []
	var errors: Array[String] = []
	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		var text := rationale if not rationale.is_empty() else code
		if error_type == ERROR_TYPE_WARNING:
			seen.append(text)
		else:
			errors.append(text)

var log_of := Warnings.new()

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if detail.is_empty() else ": " + detail))
	if not ok:
		failures.append(name)

func _initialize() -> void:
	OS.add_logger(log_of)
	create_timer(200.0).timeout.connect(func() -> void:
		print("FAIL watchdog: the test did not finish")
		quit(1))
	_run.call_deferred()

func _run() -> void:
	check_variations()
	check_seeds()
	check_seeded_voice()
	check_limits_of_values()
	check_recipe_sweep()
	check_generator()
	check_saving_and_baking()
	await check_player()
	await check_live_playback()
	await check_freeing()
	await check_demo()
	check_old_presets()
	check("no errors were logged", log_of.errors.is_empty(), "; ".join(log_of.errors.slice(0, 3)))
	OS.remove_logger(log_of)
	quit(0 if failures.is_empty() else 1)

func recipe(name: String) -> SfxRecipe:
	return load("res://addons/godot_synth/sfx/recipes/%s.tres" % name)

func peak_of(frames: PackedVector2Array, from: int = 0, to: int = -1) -> float:
	var peak := 0.0
	for i in range(maxi(from, 0), frames.size() if to < 0 else mini(to, frames.size())):
		peak = maxf(peak, maxf(absf(frames[i].x), absf(frames[i].y)))
	return peak

# A shot as live playback gives it: nothing trimmed, nothing faded.
func raw(sound: SfxRecipe, shot_seed: int, rate: int) -> PackedVector2Array:
	var shot := sound.roll(shot_seed)
	var mixer := SynthOfflineMixer.new()
	mixer.init(rate)
	var end := 0
	for part: Dictionary in shot:
		var track := mixer.add_track(part.configuration, 1)
		var on := roundi(part.delay * rate)
		mixer.schedule_note(track, part.note, part.velocity, on, on + roundi(part.length * rate), part.controls)
		end = maxi(end, on + roundi(part.length * rate))
	return mixer.render(end + rate / 5)

# What is wrong with a shot, or "". A click at the end is a sound that stops while loud: the
# last 2 ms that can be heard must be far below the peak, and silence must follow.
func fault(frames: PackedVector2Array, rate: int) -> String:
	for frame: Vector2 in frames:
		if not frame.is_finite():
			return "not finite"
	var peak := peak_of(frames)
	var db := linear_to_db(maxf(peak, 1.0e-9))
	if db < -30.0:
		return "silent or nearly so (%.1f dB)" % db
	if db > -0.5:
		return "clips or nearly so (%.1f dB)" % db
	var last := frames.size() - 1
	while last > 0 and absf(frames[last].x) < 0.001 and absf(frames[last].y) < 0.001:
		last -= 1
	if frames.size() - last < rate / 10:
		return "still sounding at the end"
	var tail := peak_of(frames, last - rate / 500, last + 1)
	if tail > 0.12 * peak:
		return "ends with a step (%.3f against a peak of %.3f)" % [tail, peak]
	if last > 3 * rate:
		return "longer than 3 s"
	return ""

func check_variations() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for spread: int in [SfxVariation.Spread.EVEN, SfxVariation.Spread.MIDDLE]:
		var v := SfxVariation.make("pitch", -2.0, 3.0, spread)
		var lowest := INF
		var highest := -INF
		var middle := 0
		for i in 4000:
			var value := v.draw(rng)
			lowest = minf(lowest, value)
			highest = maxf(highest, value)
			middle += int(absf(value - 0.5) < 0.625)
		check("variation %d stays in its range" % spread, lowest >= -2.0 and highest <= 3.0, "%f..%f" % [lowest, highest])
		check("variation %d reaches its ends" % spread, lowest < -1.8 and highest > 2.8, "%f..%f" % [lowest, highest])
		var share := middle / 4000.0
		check("variation %d spread" % spread, share > 0.4 if spread == SfxVariation.Spread.MIDDLE else share < 0.3, "%.2f in the middle quarter" % share)
	check("an empty range gives that value", SfxVariation.make("pitch", 1.5, 1.5).draw(rng) == 1.5)

func check_seeds() -> void:
	for name: String in SfxPlayer.BUILTIN:
		var sound := recipe(name)
		var a := sound.render(11)
		check(name + " has no problems", sound.get_problems().is_empty(), str(sound.get_problems()))
		check(name + ": the same seed is the same, sample for sample", not a.is_empty() and a == sound.render(11))
		check(name + ": another seed differs", a != sound.render(12))
		check(name + ": no variation, no difference", sound.render(11, {"variation": 0.0}) == sound.render(12, {"variation": 0.0}))

# The VA voice's "seed" control, on one voice that has played before.
func check_seeded_voice() -> void:
	var sound := recipe("footstep_stone")
	var config := sound.configuration
	var cutoff: float = config.effect_chain.get_effects()[0].get_parameter("cutoff").base_value
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config, 1)
	var step := SR / 2
	var seeds := [5, 9, 5]
	for i in seeds.size():
		mixer.schedule_note(track, 60, 0.5, i * step, i * step + 4000, {"seed": seeds[i], "fx0.cutoff": cutoff})
	var out := mixer.render(step * seeds.size())
	var first := out.slice(0, 4000)
	check("seeded noise repeats on a reused voice", peak_of(first) > 0.01 and first == out.slice(2 * step, 2 * step + 4000))
	check("another seed is other noise", first != out.slice(step, step + 4000))
	# An echo remembers the earlier note, unless the seeded note starts from silence.
	var echo := DelayEffect.new()
	echo.delay_time = 0.2
	var chain := EffectChain.new()
	chain.add_effect(echo)
	var echoing: VASynthConfiguration = SfxGenerator.copy(sound).configuration
	echoing.effect_chain = chain
	mixer.init(SR)
	track = mixer.add_track(echoing, 1)
	for i in 2:
		mixer.schedule_note(track, 60, 0.5, i * step, i * step + 4000, {"seed": 5})
	out = mixer.render(step * 2)
	check("a seeded note starts from silence in the effects", peak_of(out, 4000, step) > 0.01 and out.slice(0, step) == out.slice(step))
	var bare := SynthOfflineRenderer.render_note(config, 60, 1.0, 0.05)
	check("a note without a seed still has fresh noise", bare != SynthOfflineRenderer.render_note(config, 60, 1.0, 0.05))

func check_limits_of_values() -> void:
	var sound := SfxGenerator.copy(recipe("coin"))
	sound.variations = [SfxVariation.make("pulse_width", -9.0, -9.0), SfxVariation.make("fx0.cutoff", 1.0e6, 1.0e6),
			SfxVariation.make("length", -100.0, -100.0), SfxVariation.make("volume_db", 90.0, 90.0),
			SfxVariation.make("pitch", 400.0, 400.0)]
	var part: Dictionary = sound.roll(1)[0]
	check("parameters stay in the configuration's range", part.controls["pulse_width"] == 0.0 and part.controls["fx0.cutoff"] == 20000.0, str(part.controls))
	check("length, level and note stay in range", is_equal_approx(part.length, 0.005) and part.velocity == 1.0 and part.note == 127, str(part))
	sound.variations = [SfxVariation.make("length", 100.0, 100.0)]
	check("length has a longest", sound.roll(1)[0].length == SfxRecipe.MAX_LENGTH)
	sound.length = NAN
	sound.volume_db = INF
	part = sound.roll(1, NAN, INF, NAN)[0]
	check("non-finite settings do not get through", is_finite(part.length) and is_finite(part.velocity))
	sound = SfxGenerator.copy(recipe("coin"))
	var half: Dictionary = sound.roll(3, 0.0, 0.5)[0]
	check("pitch in fractions of a semitone", half.note + half.controls["pitch"] == 83.5, str(half.note + half.controls["pitch"]))
	sound.variations = [SfxVariation.make("wobble", -1.0, 1.0), SfxVariation.make("fx7.cutoff", -1.0, 1.0)]
	var problems := "\n".join(sound.get_problems())
	check("unknown parameter names are reported", "'wobble'" in problems and "'fx7.cutoff'" in problems, problems)
	sound.variations = [SfxVariation.make("amplitude", -0.5, 0.0), SfxVariation.make("seed", 1.0, 2.0)]
	problems = "\n".join(sound.get_problems())
	check("variations that could do nothing are reported", "'amplitude'" in problems and "'seed'" in problems, problems)
	sound.variations = [SfxVariation.make("wobble", -1.0, 1.0), SfxVariation.make("fx7.cutoff", -1.0, 1.0)]
	check("unknown parameter names are not sent", not sound.roll(1)[0].controls.has("wobble") and not sound.render(1).is_empty())
	var plain := SfxRecipe.new()
	plain.configuration = VASynthConfiguration.new()
	var copied := SfxGenerator.copy(plain)
	check("copying an untouched configuration keeps its defaults", copied.render(1, {"variation": 0.0}).size() == plain.render(1, {"variation": 0.0}).size()
			and copied.configuration.waveform == plain.configuration.waveform, "%s %s" % [copied.configuration.waveform, plain.configuration.waveform])
	var warned := log_of.seen.size()
	check("bad options are left out of a render, with a warning", recipe("coin").render(1, {"pitch": "up", "volme": 2}) == recipe("coin").render(1)
			and log_of.seen.size() == warned + 2, str(log_of.seen.slice(warned)))
	check("a recipe without a configuration is silent", SfxRecipe.new().render(1).is_empty() and SfxRecipe.new().bake(1) == null)

func check_recipe_sweep() -> void:
	for name: String in SfxPlayer.BUILTIN:
		var sound := recipe(name)
		var bad := ""
		for s in SEEDS:
			var found := fault(raw(sound, s, SWEEP_RATE), SWEEP_RATE)
			if not found.is_empty():
				bad = "seed %d: %s" % [s, found]
				break
		check("%s: %d seeds in bounds" % [name, SEEDS], bad.is_empty(), bad)
		for s in 8:
			var rate := SR if s % 2 == 0 else 48000
			bad = fault(raw(sound, 1000 + s, rate), rate)
			if not bad.is_empty():
				break
		check(name + " in bounds at 44.1 and 48 kHz", bad.is_empty(), bad)

func check_generator() -> void:
	var before := log_of.seen.size()
	for category: String in SfxGenerator.get_categories():
		var bad := ""
		for s in SEEDS:
			var made := SfxGenerator.make(category, s)
			# make() checks the plain shot; a varied one must be in bounds as well.
			if s % 8 == 0:
				var found := fault(raw(made, s, SWEEP_RATE), SWEEP_RATE)
				if not found.is_empty():
					bad = "seed %d: %s" % [s, found]
					break
			if not made.get_problems().is_empty():
				bad = "seed %d: %s" % [s, made.get_problems()]
				break
		check("generated %s: %d seeds in bounds" % [category, SEEDS], bad.is_empty(), bad)
		var a := SfxGenerator.make(category, 3)
		check("generated %s: the seed decides" % category, a.render(1) == SfxGenerator.make(category, 3).render(1)
				and a.render(1) != SfxGenerator.make(category, 4).render(1))
		var plain := a.render(1)
		var near := SfxGenerator.mutate(a, 0.4, 1)
		check("mutated %s: a neighbour, the original unchanged" % category, near.render(1) != plain and a.render(1) == plain
				and near.render(1) == SfxGenerator.mutate(a, 0.4, 1).render(1) and fault(raw(near, 1, SWEEP_RATE), SWEEP_RATE).is_empty(),
				fault(raw(near, 1, SWEEP_RATE), SWEEP_RATE))
	check("the generator never had to fall back", log_of.seen.size() == before, "; ".join(log_of.seen.slice(before, before + 3)))
	for name: String in SfxPlayer.BUILTIN:
		var bad := ""
		for s in 6:
			var near := SfxGenerator.mutate(recipe(name), 1.0, s)
			bad = fault(raw(near, s, SWEEP_RATE), SWEEP_RATE)
			if not bad.is_empty():
				break
		check("mutations of %s in bounds" % name, bad.is_empty(), bad)
	before = log_of.seen.size()
	check("an unknown category warns and gives nothing", SfxGenerator.make("kazoo", 1) == null
			and log_of.seen.size() == before + 1 and "kazoo" in log_of.seen.back())
	check("mutating nothing warns", SfxGenerator.mutate(null, 0.5, 1) == null and log_of.seen.size() == before + 2)

func check_saving_and_baking() -> void:
	var sounds: Array[SfxRecipe] = [SfxGenerator.make("explosion", 5), SfxGenerator.mutate(recipe("switch"), 0.5, 2)]
	for name: String in SfxPlayer.BUILTIN:
		sounds.append(SfxGenerator.copy(recipe(name)))
	var path := "user://sfx_test_%d.tres" % OS.get_process_id()
	var bad := ""
	for sound: SfxRecipe in sounds:
		var error := ResourceSaver.save(sound, path)
		var loaded: SfxRecipe = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
		if error != OK or loaded == null or loaded.render(21) != sound.render(21) or loaded.max_shots != sound.max_shots:
			bad += sound.resource_name + " "
		DirAccess.remove_absolute(path)
	check("recipes sound the same after saving and loading", bad.is_empty(), bad)
	var changed := ""
	for name: String in SfxPlayer.BUILTIN:
		if SfxGenerator.copy(recipe(name)).render(9) != recipe(name).render(9):
			changed += name + " "
	check("a copy sounds like its recipe", changed.is_empty(), changed)
	var configured := SfxRecipe.new()
	configured.configuration = ResonatorSynthConfiguration.new()
	configured.variations = [SfxVariation.make("decay", -0.5, 0.5)]
	configured.length = 0.3
	check("any engine: a resonator recipe", configured.get_problems().is_empty() and configured.render(1) == configured.render(1)
			and configured.render(1) != configured.render(2), str(configured.get_problems()))
	configured.configuration.decay = 0.2
	var near := SfxGenerator.mutate(configured, 0.5, 3)
	check("mutate takes a resonator recipe", near.render(1) != configured.render(1) and is_equal_approx(configured.configuration.decay, 0.2)
			and fault(raw(near, 1, SR), SR).is_empty(), fault(raw(near, 1, SR), SR))
	var coin := recipe("coin")
	var mono := coin.bake(4)
	var stereo := coin.bake(4, true)
	var frames := coin.render(4)
	check("bake: mono and stereo", not mono.stereo and stereo.stereo and mono.data.size() == frames.size() * 2
			and stereo.data.size() == frames.size() * 4 and mono.mix_rate == SR)
	check("bake: the samples of the render", absf(mono.data.decode_s16(2000) / 32767.0 - frames[1000].x) < 1.0e-4)
	check("bake: the same seed, the same bytes", mono.data == coin.bake(4).data and mono.data != coin.bake(5).data)

func new_player() -> SfxPlayer:
	var player := SfxPlayer.new()
	root.add_child(player)
	return player

func check_player() -> void:
	var player := new_player()
	await process_frame
	var made := player.get_child_count(true)
	check("players are made at once", made >= SfxPlayer.BUILTIN.size(), str(made))
	var a := player.play("coin", {"seed": 8})
	check("play returns the seed", a == 8, str(a))
	check("a shot too soon is not played", player.play("coin") == -1 and player.get_active_shot_count("coin") == 1)
	check("another recipe is not held back", player.play("jump") >= 0)
	check("playing makes no players", player.get_child_count(true) == made)

	var sound := SfxGenerator.copy(recipe("powerup"))
	sound.max_shots = 2
	sound.min_interval = 0.0
	# Long enough to be sounding still, however slow the machine.
	for part: SfxRecipe in sound.parts():
		part.length = 5.0
		(part.configuration.amplitude_modulation.source as ADSR).decay = 5.0
	player.recipes["long"] = sound
	var seeds: Array[int] = []
	seeds.append(player.play("long"))
	seeds.append(player.play("long"))
	check("two shots take two seeds", seeds[0] != seeds[1] and seeds[0] >= 0, str(seeds))
	var shots: Array = player._banks[sound.get_instance_id()].shots
	var oldest: Array = shots[0].contexts
	var second: Dictionary = shots[1]
	check("a shot that has not started does not give way", player.play("long") == -1 and player.get_dropped_shot_count() == 0)
	var output: RefCounted = player._banks[sound.get_instance_id()].outputs[0]
	var started: int = player._banks[sound.get_instance_id()].shots[0].starts[0]
	while output.now() <= started:
		await process_frame
	player.play("long")
	check("no more shots than the limit", player.get_active_shot_count("long") == 2 and player.get_dropped_shot_count() == 1)
	for i in 20:
		await process_frame
	await create_timer(0.3).timeout
	check("the oldest gave way, with both its parts", oldest.size() == 2 and oldest.all(func(c: SynthNoteContext) -> bool: return c.is_note_released() or c.is_note_finished()),
			str(oldest.map(func(c: SynthNoteContext) -> String: return c.get_note_state_name())))
	check("the newer one did not", second in player._banks[sound.get_instance_id()].shots)
	# Many in one frame.
	var warnings := log_of.seen.size()
	# The mixer is held, as on a machine too busy to run it: nothing leaves its queue.
	AudioServer.lock()
	for i in 1000:
		player.play("long")
	AudioServer.unlock()
	check("hundreds of shots in a frame keep to the limit", player.get_active_shot_count("long") <= 2)
	await create_timer(0.3).timeout
	check("and flood nothing", log_of.seen.size() == warnings, "; ".join(log_of.seen.slice(warnings, warnings + 2)))

	var warned := log_of.seen.size()
	check("a wrong name is not played", player.play("coim") == -1 and player.get_active_shot_count("coim") == 0)
	check("and says which names there are", log_of.seen.size() >= warned + 1 and "coim" in log_of.seen[warned] and "footstep_wood" in log_of.seen[warned], str(log_of.seen.slice(warned)))
	warned = log_of.seen.size()
	check("a wrong kind of recipe is not played", player.play(42) == -1 and log_of.seen.size() == warned + 1)
	warned = log_of.seen.size()
	await create_timer(0.1).timeout
	check("wrong options are named and left out", player.play("menu_move", {"seed": 4, "volme": 1.0, "pitch": "up"}) == 4
			and log_of.seen.size() == warned + 2, str(log_of.seen.slice(warned)))
	await create_timer(0.1).timeout
	check("a negative seed is not mistaken for nothing played", player.play("menu_cancel", {"seed": -1}) == 0x7fffffff)
	var swapped := SfxGenerator.copy(recipe("menu_move"))
	swapped.min_interval = 0.0
	player.play(swapped)
	var before: Array = player._banks[swapped.get_instance_id()].outputs
	swapped.configuration = recipe("menu_accept").configuration
	check("another configuration makes new voices", player.play(swapped) >= 0
			and player._banks[swapped.get_instance_id()].outputs != before)
	var outside := SfxPlayer.new()
	check("outside the tree nothing plays", outside.play("coin") == -1)
	outside.free()

	player.bus = &"Master"
	player.volume_db = -12.0
	var levels: Array = player._banks[sound.get_instance_id()].outputs.map(func(o: RefCounted) -> float: return o._player.volume_db)
	check("volume and bus reach the audio players", levels == [-12.0, -12.0], str(levels))
	var children := player.get_child_count(true)
	for i in 40:
		var once := SfxGenerator.copy(recipe("menu_move"))
		player.play(once)
	await process_frame
	check("new recipes every time do not pile up players", player.get_child_count(true) <= children + SfxPlayer.MAX_UNLISTED,
			"%d more" % (player.get_child_count(true) - children))
	player.stop_all()
	check("stop_all leaves no shot", player.get_active_shot_count("long") == 0)
	root.remove_child(player)
	root.add_child(player)
	await create_timer(0.1).timeout
	check("plays again after leaving the tree and coming back", player.play("menu_accept") >= 0)
	player.free()

# Frames of one recipe's shot, taken from the bus it plays on.
func capture_shot(player: SfxPlayer, capture: AudioEffectCapture, name: String, shot_seed: int) -> PackedVector2Array:
	capture.clear_buffer()
	player.play(name, {"seed": shot_seed})
	var frames := PackedVector2Array()
	var deadline := Time.get_ticks_msec() + 10000
	while frames.size() < SR * 2 / 5 and Time.get_ticks_msec() < deadline:
		await process_frame
		var ready := capture.get_frames_available()
		if ready > 0:
			frames.append_array(capture.get_buffer(ready))
	var start := 0
	return from_first_sound(frames)

func from_first_sound(frames: PackedVector2Array) -> PackedVector2Array:
	var start := 0
	while start < frames.size() and frames[start] == Vector2.ZERO:
		start += 1
	return frames.slice(start, start + SR / 4)

# The largest difference between two takes, allowing for a few samples of offset.
func difference(a: PackedVector2Array, b: PackedVector2Array) -> float:
	var best := INF
	for offset in range(-4, 5):
		var worst := 0.0
		for i in range(8, 4000):
			worst = maxf(worst, absf(a[i].x - b[i + offset].x))
		best = minf(best, worst)
	return best

func check_live_playback() -> void:
	AudioServer.add_bus()
	var index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(index, "SfxTest")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(index, capture)
	var player := SfxPlayer.new()
	player.bus = &"SfxTest"
	root.add_child(player)
	await create_timer(0.3).timeout
	var first := await capture_shot(player, capture, "footstep_stone", 77)
	# Fill the pool, so that the next take of seed 77 is on a voice that has been used.
	var others: Array[PackedVector2Array] = []
	for k in 8:
		others.append(await capture_shot(player, capture, "footstep_stone", 100 + k))
	var again := await capture_shot(player, capture, "footstep_stone", 77)
	var enough := first.size() > 4100 and again.size() > 4100 and others[0].size() > 4100
	check("live playback reaches the bus", enough and peak_of(first) > 0.02, "%d frames" % first.size())
	if enough:
		check("live: the same seed, the same samples", difference(first, again) == 0.0, str(difference(first, again)))
		check("live: another seed, other samples", difference(first, others[0]) > 0.01)
		var baked := recipe("footstep_stone").render(77)
		baked.resize(SR / 2)
		baked = from_first_sound(baked)
		check("live playback is the baked sound", difference(first, baked) < 1.0e-6, str(difference(first, baked)))
	player.free()
	await process_frame
	AudioServer.remove_bus(index)

func check_freeing() -> void:
	var counts: Array[int] = []
	for round_number in 3:
		var player := new_player()
		for name: String in SfxPlayer.BUILTIN:
			player.play(name)
		await process_frame
		player.free()
		await create_timer(0.4).timeout
		counts.append(int(Performance.get_monitor(Performance.OBJECT_COUNT)))
	check("freeing a sounding player leaks nothing", counts[2] <= counts[1], str(counts))

func check_demo() -> void:
	var demo: Control = load("res://addons/godot_synth/sfx/demo/sfx_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	for name: String in SfxPlayer.BUILTIN:
		demo._play(name)
	for i in demo._category.item_count:
		demo._category.select(i)
		demo._generate()
		demo._mutate()
	await create_timer(0.1).timeout
	demo._save()
	var saved: SfxRecipe = load(demo.saved_path) if not demo.saved_path.is_empty() else null
	check("demo: generate, mutate and save", saved != null and saved.render(1) == demo.generated.render(1), demo.saved_path)
	if not demo.saved_path.is_empty():
		DirAccess.remove_absolute(demo.saved_path)
	demo.free()

func check_old_presets() -> void:
	for cls: String in OLD_PRESETS:
		var config := VASynthConfiguration.new()
		config.set_preset(ClassDB.instantiate(cls))
		var frames := SynthOfflineRenderer.render_note_stereo(config, 60.0, 1.0, 1.0, 0.3)
		var finite := true
		for frame: Vector2 in frames:
			finite = finite and frame.is_finite()
		var db := linear_to_db(maxf(peak_of(frames), 1.0e-9))
		check("old preset %s is heard and does not clip" % cls, finite and db > -30.0 and db < 0.0, "%.1f dB" % db)
