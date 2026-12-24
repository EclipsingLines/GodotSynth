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
	check_block_positions()
	check_noise_lfo()
	check_limits_of_values()
	check_recipe_sweep()
	check_generator()
	check_saving_and_baking()
	check_levels()
	await check_player()
	await check_player_limits()
	await check_live_playback()
	await check_overlapping_live()
	await check_paused_tree()
	check_inspector_strip()
	await check_freeing()
	await check_demo()
	check_old_presets()
	check("no errors were logged", log_of.errors.is_empty(), "; ".join(log_of.errors.slice(0, 3)))
	OS.remove_logger(log_of)
	quit(0 if failures.is_empty() else 1)

func recipe(name: String) -> SynthSfxRecipe:
	return load("res://addons/godot_synth/sfx/recipes/%s.tres" % name)

func peak_of(frames: PackedVector2Array, from: int = 0, to: int = -1) -> float:
	var peak := 0.0
	for i in range(maxi(from, 0), frames.size() if to < 0 else mini(to, frames.size())):
		peak = maxf(peak, maxf(absf(frames[i].x), absf(frames[i].y)))
	return peak

# A shot as live playback gives it: nothing trimmed, nothing faded.
func raw(sound: SynthSfxRecipe, shot_seed: int, rate: int) -> PackedVector2Array:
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
	for spread: int in [SynthSfxVariation.Spread.EVEN, SynthSfxVariation.Spread.MIDDLE]:
		var v := SynthSfxVariation.make("pitch", -2.0, 3.0, spread)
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
		check("variation %d spread" % spread, share > 0.4 if spread == SynthSfxVariation.Spread.MIDDLE else share < 0.3, "%.2f in the middle quarter" % share)
	check("an empty range gives that value", SynthSfxVariation.make("pitch", 1.5, 1.5).draw(rng) == 1.5)

func check_seeds() -> void:
	for name: String in SynthSfxPlayer.BUILTIN:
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
	var echoing: VASynthConfiguration = SynthSfxGenerator.copy(sound).configuration
	echoing.effect_chain = chain
	mixer.init(SR)
	track = mixer.add_track(echoing, 1)
	for i in 2:
		mixer.schedule_note(track, 60, 0.5, i * step, i * step + 4000, {"seed": 5})
	out = mixer.render(step * 2)
	check("a seeded note starts from silence in the effects", peak_of(out, 4000, step) > 0.01 and out.slice(0, step) == out.slice(step))
	var bare := SynthOfflineRenderer.render_note(config, 60, 1.0, 0.05)
	check("a note without a seed still has fresh noise", bare != SynthOfflineRenderer.render_note(config, 60, 1.0, 0.05))

# A shot whose note-on is at [param start] frames. Where it starts decides where
# the mixer's blocks cut it, which must not change a sample.
func at_frame(sound: SynthSfxRecipe, shot_seed: int, start: int) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var end := 0
	for part: Dictionary in sound.roll(shot_seed):
		var track := mixer.add_track(part.configuration, 1)
		var on: int = start + roundi(part.delay * SR)
		var off := on + roundi(part.length * SR)
		mixer.schedule_note(track, part.note, part.velocity, on, off, part.controls)
		end = maxi(end, off - start)
	return mixer.render(start + end + SR / 5).slice(start)

func check_block_positions() -> void:
	for name: String in SynthSfxPlayer.BUILTIN:
		var a := at_frame(recipe(name), 7, 0)
		check(name + ": the same wherever its blocks begin", peak_of(a) > 0.02 and a == at_frame(recipe(name), 7, 300))
	# An envelope that moves the pitch keeps its own state: reading it more often
	# in one cut than in another would move its stages.
	var bent := SynthSfxGenerator.copy(recipe("menu_move"))
	var envelope := ADSR.new()
	envelope.attack = 0.013
	envelope.decay = 0.031
	var pitch: ModulatedParameter = bent.configuration.pitch_modulation.duplicate()
	pitch.source = envelope
	pitch.mod_amount = 12.0
	bent.configuration.pitch_modulation = pitch
	check("an envelope on the pitch, too", at_frame(bent, 7, 0) == at_frame(bent, 7, 300))
	# A sweep moves in small steps: no two periods in a row at the same length
	# for as long as a block, which a pitch read once per block would give.
	var sweep := SynthSfxGenerator.copy(recipe("laser"))
	var frames := sweep.render(1, {"variation": 0.0})
	var rising: Array[float] = []
	for i in range(1, frames.size()):
		if frames[i - 1].x < 0.0 and frames[i].x >= 0.0:
			rising.append(i - 1 + frames[i - 1].x / (frames[i - 1].x - frames[i].x))
	var flat := 0
	var longest := 0
	var held := 0.0
	for i in range(2, mini(rising.size(), 60)):
		var period := rising[i] - rising[i - 1]
		held = held + period if absf(period - (rising[i - 1] - rising[i - 2])) < 0.15 else 0.0
		flat += int(held > 0.0)
		longest = maxi(longest, int(held))
	check("a fast sweep is smooth, not stepped", rising.size() > 40 and longest < 256, "%d periods, flat for %d frames at most" % [rising.size(), longest])

func check_noise_lfo() -> void:
	var sound := SynthSfxGenerator.copy(recipe("coin"))
	var lfo := LFO.new()
	lfo.wave_type = 7
	var pitch: ModulatedParameter = sound.configuration.pitch_modulation.duplicate()
	pitch.source = lfo
	sound.configuration.pitch_modulation = pitch
	check("a noise LFO is reported", "noise wave" in "\n".join(sound.get_problems()), str(sound.get_problems()))
	sound = SynthSfxGenerator.copy(recipe("coin"))
	var cutoff: ModulatedParameter = sound.configuration.effect_chain.get_effects()[0].get_parameter("cutoff")
	cutoff.source = lfo
	check("also on an effect", "noise wave" in "\n".join(sound.get_problems()), str(sound.get_problems()))
	lfo.wave_type = 0
	check("another LFO wave is not", sound.get_problems().is_empty(), str(sound.get_problems()))

func check_limits_of_values() -> void:
	var sound := SynthSfxGenerator.copy(recipe("coin"))
	sound.variations = [SynthSfxVariation.make("pulse_width", -9.0, -9.0), SynthSfxVariation.make("fx0.cutoff", 1.0e6, 1.0e6),
			SynthSfxVariation.make("length", -100.0, -100.0), SynthSfxVariation.make("volume_db", 90.0, 90.0),
			SynthSfxVariation.make("pitch", 400.0, 400.0)]
	var part: Dictionary = sound.roll(1)[0]
	check("parameters stay in the configuration's range", part.controls["pulse_width"] == 0.0 and part.controls["fx0.cutoff"] == 20000.0, str(part.controls))
	check("length, level and note stay in range", is_equal_approx(part.length, 0.005) and part.velocity == 1.0 and part.note == 127, str(part))
	sound.variations = [SynthSfxVariation.make("length", 100.0, 100.0)]
	check("length has a longest", sound.roll(1)[0].length == SynthSfxRecipe.MAX_LENGTH)
	sound.length = NAN
	sound.volume_db = INF
	part = sound.roll(1, NAN, INF, NAN)[0]
	check("non-finite settings do not get through", is_finite(part.length) and is_finite(part.velocity))
	sound = SynthSfxGenerator.copy(recipe("coin"))
	var half: Dictionary = sound.roll(3, 0.0, 0.5)[0]
	check("pitch in fractions of a semitone", half.note + half.controls["pitch"] == 83.5, str(half.note + half.controls["pitch"]))
	sound.variations = [SynthSfxVariation.make("wobble", -1.0, 1.0), SynthSfxVariation.make("fx7.cutoff", -1.0, 1.0)]
	var problems := "\n".join(sound.get_problems())
	check("unknown parameter names are reported", "'wobble'" in problems and "'fx7.cutoff'" in problems, problems)
	sound.variations = [SynthSfxVariation.make("amplitude", -0.5, 0.0), SynthSfxVariation.make("seed", 1.0, 2.0)]
	problems = "\n".join(sound.get_problems())
	check("variations that could do nothing are reported", "'amplitude'" in problems and "'seed'" in problems, problems)
	sound.variations = [SynthSfxVariation.make("wobble", -1.0, 1.0), SynthSfxVariation.make("fx7.cutoff", -1.0, 1.0)]
	check("unknown parameter names are not sent", not sound.roll(1)[0].controls.has("wobble") and not sound.render(1).is_empty())
	var plain := SynthSfxRecipe.new()
	plain.configuration = VASynthConfiguration.new()
	var copied := SynthSfxGenerator.copy(plain)
	check("copying an untouched configuration keeps its defaults", copied.render(1, {"variation": 0.0}).size() == plain.render(1, {"variation": 0.0}).size()
			and copied.configuration.waveform == plain.configuration.waveform, "%s %s" % [copied.configuration.waveform, plain.configuration.waveform])
	var warned := log_of.seen.size()
	check("bad options are left out of a render, with a warning", recipe("coin").render(1, {"pitch": "up", "volme": 2}) == recipe("coin").render(1)
			and log_of.seen.size() == warned + 2, str(log_of.seen.slice(warned)))
	check("a recipe without a configuration is silent", SynthSfxRecipe.new().render(1).is_empty() and SynthSfxRecipe.new().bake(1) == null)

func check_recipe_sweep() -> void:
	for name: String in SynthSfxPlayer.BUILTIN:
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
	for category: String in SynthSfxGenerator.get_categories():
		var bad := ""
		for s in SEEDS:
			var made := SynthSfxGenerator.make(category, s)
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
		var a := SynthSfxGenerator.make(category, 3)
		check("generated %s: the seed decides" % category, a.render(1) == SynthSfxGenerator.make(category, 3).render(1)
				and a.render(1) != SynthSfxGenerator.make(category, 4).render(1))
		var plain := a.render(1)
		var near := SynthSfxGenerator.mutate(a, 0.4, 1)
		check("mutated %s: a neighbour, the original unchanged" % category, near.render(1) != plain and a.render(1) == plain
				and near.render(1) == SynthSfxGenerator.mutate(a, 0.4, 1).render(1) and fault(raw(near, 1, SWEEP_RATE), SWEEP_RATE).is_empty(),
				fault(raw(near, 1, SWEEP_RATE), SWEEP_RATE))
	check("the generator never had to fall back", log_of.seen.size() == before, "; ".join(log_of.seen.slice(before, before + 3)))
	for name: String in SynthSfxPlayer.BUILTIN:
		var bad := ""
		for s in 6:
			var near := SynthSfxGenerator.mutate(recipe(name), 1.0, s)
			bad = fault(raw(near, s, SWEEP_RATE), SWEEP_RATE)
			if not bad.is_empty():
				break
		check("mutations of %s in bounds" % name, bad.is_empty(), bad)
	before = log_of.seen.size()
	check("an unknown category warns and gives nothing", SynthSfxGenerator.make("kazoo", 1) == null
			and log_of.seen.size() == before + 1 and "kazoo" in log_of.seen.back())
	check("mutating nothing warns", SynthSfxGenerator.mutate(null, 0.5, 1) == null and log_of.seen.size() == before + 2)

func check_saving_and_baking() -> void:
	var sounds: Array[SynthSfxRecipe] = [SynthSfxGenerator.make("explosion", 5), SynthSfxGenerator.mutate(recipe("switch"), 0.5, 2)]
	for name: String in SynthSfxPlayer.BUILTIN:
		sounds.append(SynthSfxGenerator.copy(recipe(name)))
	var path := "user://sfx_test_%d.tres" % OS.get_process_id()
	var bad := ""
	for sound: SynthSfxRecipe in sounds:
		var error := ResourceSaver.save(sound, path)
		var loaded: SynthSfxRecipe = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
		if error != OK or loaded == null or loaded.render(21) != sound.render(21) or loaded.max_shots != sound.max_shots:
			bad += sound.resource_name + " "
		DirAccess.remove_absolute(path)
	check("recipes sound the same after saving and loading", bad.is_empty(), bad)
	var changed := ""
	for name: String in SynthSfxPlayer.BUILTIN:
		if SynthSfxGenerator.copy(recipe(name)).render(9) != recipe(name).render(9):
			changed += name + " "
	check("a copy sounds like its recipe", changed.is_empty(), changed)
	var configured := SynthSfxRecipe.new()
	configured.configuration = ResonatorSynthConfiguration.new()
	configured.variations = [SynthSfxVariation.make("decay", -0.5, 0.5)]
	configured.length = 0.3
	check("any engine: a resonator recipe", configured.get_problems().is_empty() and configured.render(1) == configured.render(1)
			and configured.render(1) != configured.render(2), str(configured.get_problems()))
	configured.configuration.decay = 0.2
	var near := SynthSfxGenerator.mutate(configured, 0.5, 3)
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

# The loudest 50 ms of a sound in dB, weighted as loudness meters do (ITU-R
# BS.1770 K-weighting, whose coefficients are for 48 kHz).
func loudness(frames: PackedVector2Array) -> float:
	var x := PackedFloat32Array()
	for frame: Vector2 in frames:
		x.append(0.5 * (frame.x + frame.y))
	for c: Array in [[1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585],
			[1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621]]:
		var x1 := 0.0
		var x2 := 0.0
		var y1 := 0.0
		var y2 := 0.0
		for i in x.size():
			var v: float = x[i]
			var out: float = c[0] * v + c[1] * x1 + c[2] * x2 - c[3] * y1 - c[4] * y2
			x2 = x1
			x1 = v
			y2 = y1
			y1 = out
			x[i] = out
	var window := 2400
	var sum := 0.0
	var best := 1.0e-12
	for i in x.size() + window:
		if i < x.size():
			sum += x[i] * x[i]
		if i >= window and i - window < x.size():
			sum -= x[i - window] * x[i - window]
		best = maxf(best, sum / window)
	return -0.691 + 10.0 * log(best) / log(10.0)

# Sign changes per second: higher for a brighter sound.
func brightness(frames: PackedVector2Array, rate: int) -> float:
	var changes := 0
	for i in range(1, frames.size()):
		changes += int((frames[i].x >= 0.0) != (frames[i - 1].x >= 0.0))
	return float(changes) * rate / maxi(frames.size(), 1)

# The level of each ready-made sound without variation, and what tells the
# footsteps apart. A change of the sound design has to change these numbers.
func check_levels() -> void:
	var expected := {"coin": -14.8, "jump": -15.0, "laser": -15.1, "hit": -14.2, "explosion": -14.5,
			"footstep_grass": -17.1, "footstep_stone": -18.8, "footstep_wood": -17.5, "menu_move": -16.8,
			"menu_accept": -15.9, "menu_cancel": -15.2, "powerup": -14.5, "switch": -16.5}
	var bright: Dictionary = {}
	for name: String in SynthSfxPlayer.BUILTIN:
		var frames := recipe(name).render(0, {"variation": 0.0}, 48000)
		var level := loudness(frames)
		check(name + " keeps its loudness", absf(level - expected[name]) < 1.5, "%.1f dB, %.1f expected" % [level, expected[name]])
		bright[name] = brightness(frames, 48000)
		if name in ["jump", "powerup"]:
			var mean := 0.0
			for frame: Vector2 in frames:
				mean += frame.x
			mean /= frames.size()
			check(name + " has no DC offset", absf(mean) < 0.02 * peak_of(frames), "%.3f of the peak" % (absf(mean) / peak_of(frames)))
	var grass: float = bright["footstep_grass"]
	var stone: float = bright["footstep_stone"]
	var wood: float = bright["footstep_wood"]
	check("the footsteps sound apart", grass > 2.0 * stone and stone > 2.0 * wood, "%.0f, %.0f and %.0f sign changes a second" % [grass, stone, wood])

# Waits by the clock that min_interval uses. A timer counts frame times, and a
# frame after a long stall can end it at once.
func pause_for(seconds: float) -> void:
	var until := Time.get_ticks_usec() + int(seconds * 1.0e6)
	while Time.get_ticks_usec() < until:
		await process_frame

func new_player() -> SynthSfxPlayer:
	var player := SynthSfxPlayer.new()
	root.add_child(player)
	return player

func check_player() -> void:
	var player := new_player()
	await process_frame
	check("ready-made recipes make no players before their first shot", player.get_child_count(true) == 0, str(player.get_child_count(true)))
	var a := player.play("coin", {"seed": 8})
	check("play returns the seed", a == 8, str(a))
	# With the longest interval there is: a slow machine can take longer than the ready-made 0.03 s for one shot.
	var strict := new_player()
	var sparse := SynthSfxRecipe.new()
	sparse.configuration = VASynthConfiguration.new()
	sparse.min_interval = 1.0
	var first := strict.play(sparse)
	check("a shot too soon is not played", first >= 0 and strict.play(sparse) == -1 and strict.get_active_shot_count(sparse) == 1, str(first))
	strict.free()
	check("another recipe is not held back", player.play("jump") >= 0)
	var made := player.get_child_count(true)
	check("a first shot makes that recipe's players only", made == 2, str(made))
	await pause_for(0.15)
	check("another shot of it makes none", player.play("coin") >= 0 and player.get_child_count(true) == made, str(player.get_child_count(true)))
	var eager := SynthSfxPlayer.new()
	eager.prepare_builtins_on_ready = true
	root.add_child(eager)
	check("or all are made at once, if asked for", eager.get_child_count(true) >= SynthSfxPlayer.BUILTIN.size(), str(eager.get_child_count(true)))
	eager.free()
	var unlike := ""
	for name: String in SynthSfxPlayer.BUILTIN:
		var engines: Array = []
		for part: SynthSfxRecipe in recipe(name).parts():
			engines.append(part.configuration.create_engine())
		if recipe(name).roll(5, 1.0, 1.5, -2.0, engines) != recipe(name).roll(5, 1.0, 1.5, -2.0):
			unlike += name + " "
	check("a shot read from kept engines is the same shot", unlike.is_empty(), unlike)

	var sound := SynthSfxGenerator.copy(recipe("powerup"))
	sound.max_shots = 2
	sound.min_interval = 0.0
	# Long enough to be sounding still, however slow the machine.
	for part: SynthSfxRecipe in sound.parts():
		part.length = 5.0
		(part.configuration.amplitude_modulation.source as ADSR).decay = 5.0
	player.recipes["long"] = sound
	var seeds: Array[int] = []
	player.prepare(sound)
	# The mixer is held, so that neither shot can have started at the third.
	AudioServer.lock()
	seeds.append(player.play("long"))
	seeds.append(player.play("long"))
	check("two shots take two seeds", seeds[0] != seeds[1] and seeds[0] >= 0, str(seeds))
	var shots: Array = player._banks[sound.get_instance_id()].shots
	var oldest: Array = shots[0].contexts
	var second: Dictionary = shots[1]
	check("a shot that has not started does not give way", player.play("long") == -1 and player.get_dropped_shot_count() == 0)
	AudioServer.unlock()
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
	var swapped := SynthSfxGenerator.copy(recipe("menu_move"))
	swapped.min_interval = 0.0
	player.play(swapped)
	var before: Array = player._banks[swapped.get_instance_id()].outputs
	swapped.configuration = recipe("menu_accept").configuration
	check("another configuration makes new voices", player.play(swapped) >= 0
			and player._banks[swapped.get_instance_id()].outputs != before)
	var outside := SynthSfxPlayer.new()
	check("outside the tree nothing plays", outside.play("coin") == -1)
	outside.free()

	player.bus = &"Master"
	player.volume_db = -12.0
	var levels: Array = player._banks[sound.get_instance_id()].outputs.map(func(o: RefCounted) -> float: return o._player.volume_db)
	check("volume and bus reach the audio players", levels == [-12.0, -12.0], str(levels))
	var children := player.get_child_count(true)
	for i in 40:
		var once := SynthSfxGenerator.copy(recipe("menu_move"))
		player.play(once)
	await process_frame
	check("new recipes every time do not pile up players", player.get_child_count(true) <= children + SynthSfxPlayer.MAX_UNLISTED,
			"%d more" % (player.get_child_count(true) - children))
	# A fresh shot, so that there is one to release.
	await pause_for(0.15)
	player.play("long")
	var sounding: Array = player._banks[sound.get_instance_id()].shots.back().contexts
	output = player._banks[sound.get_instance_id()].outputs[0]
	started = player._banks[sound.get_instance_id()].shots.back().starts[1]
	while output.now() <= started:
		await process_frame
	player.stop_all()
	check("stop_all leaves no shot", player.get_active_shot_count("long") == 0)
	await create_timer(0.3).timeout
	check("and releases what sounded", sounding.all(func(c: SynthNoteContext) -> bool: return c.is_note_released() or c.is_note_finished()),
			str(sounding.map(func(c: SynthNoteContext) -> String: return c.get_note_state_name())))
	root.remove_child(player)
	root.add_child(player)
	await create_timer(0.1).timeout
	check("plays again after leaving the tree and coming back", player.play("menu_accept") >= 0)
	player.free()

func check_player_limits() -> void:
	var player := new_player()
	var sound := SynthSfxGenerator.copy(recipe("menu_move"))
	sound.min_interval = 0.0
	sound.max_shots = 1
	sound.length = 5.0
	(sound.configuration.amplitude_modulation.source as ADSR).decay = 5.0
	player.prepare(sound)
	var voices := func() -> int: return player._banks[sound.get_instance_id()].outputs[0]._player.polyphony
	var few: int = voices.call()
	sound.max_shots = 12
	for i in 12:
		player.play(sound)
	check("max_shots raised later adds voices", voices.call() >= 24 and voices.call() > few
			and player.get_active_shot_count(sound) == 12 and player.get_dropped_shot_count() == 0, "%d, then %d voices" % [few, voices.call()])
	player.stop_all()

	player.recipes["coin"] = null
	var warned := log_of.seen.size()
	check("an empty slot plays nothing", player.play("coin") == -1)
	check("and says that it is empty", log_of.seen.size() == warned + 1 and "empty" in log_of.seen[warned], str(log_of.seen.slice(warned)))
	warned = log_of.seen.size()
	player.play("coim")
	check("no name is listed twice", log_of.seen.size() == warned + 1 and log_of.seen[warned].count("coin") == 1, str(log_of.seen.slice(warned)))
	player.recipes.clear()

	# The node's own variation, and the options of one shot.
	player.variation = 0.0
	var plain := {}
	for shot_seed in [1, 2]:
		player.play("jump", {"seed": shot_seed})
		var bank: Dictionary = player._banks[player.get_recipe("jump").get_instance_id()]
		plain[shot_seed] = bank.shots.back().contexts[0]
		await pause_for(0.15)
	check("the node's variation is used", plain[1].get_note() == plain[2].get_note() and plain[1].get_velocity() == plain[2].get_velocity(),
			"velocity %f and %f" % [plain[1].get_velocity(), plain[2].get_velocity()])
	player.free()

	var coin := recipe("coin")
	var full: float = coin.roll(1, 0.0)[0].velocity
	var shot := coin.render(1, {"variation": 0.0, "volume_db": -12.0})
	check("the volume_db option is used", absf(linear_to_db(peak_of(shot) / peak_of(coin.render(1, {"variation": 0.0}))) + 12.0) < 0.5
			and is_equal_approx(coin.roll(1, 0.0, 0.0, -12.0)[0].velocity, full * db_to_linear(-12.0)))
	var layered := SynthSfxGenerator.copy(recipe("switch"))
	var late := layered.roll(1)
	layered.layer.delay += 0.2
	var later := layered.roll(1)
	check("a layer's delay is used", is_equal_approx(later[1].delay, late[1].delay + 0.2)
			and layered.render(1).size() > recipe("switch").render(1).size() + int(0.15 * SR))
	var other := coin.bake(4, false, {}, 22050)
	check("bake at another rate", other.mix_rate == 22050 and other.data.size() == coin.render(4, {}, 22050).size() * 2,
			"%d Hz, %d bytes" % [other.mix_rate, other.data.size()])
	var endless := SynthSfxRecipe.new()
	endless.configuration = VASynthConfiguration.new()
	endless.configuration.amplitude_modulation = SynthSfxGenerator._parameter(0.5)
	var chain := EffectChain.new()
	var echo := DelayEffect.new()
	echo.delay_time = 0.05
	echo.set_parameter("feedback", SynthSfxGenerator._parameter(1.0))
	echo.set_parameter("mix", SynthSfxGenerator._parameter(0.5))
	chain.add_effect(echo)
	endless.configuration.effect_chain = chain
	var cut := endless.render(1)
	check("a sound cut at the limit fades out", cut.size() > int(SynthSfxRecipe.MAX_SECONDS * SR) - SR / 10
			and peak_of(cut, cut.size() - SR / 2) > 0.05 and peak_of(cut, cut.size() - 4) < 0.02,
			"%d frames, %.3f before the end, %.3f at it" % [cut.size(), peak_of(cut, cut.size() - SR / 2), peak_of(cut, cut.size() - 4)])
	var wide := SynthSfxGenerator.copy(coin)
	var sides := EffectChain.new()
	sides.add_effect(PingPongDelay.new())
	wide.configuration.master_effect_chain = sides
	var frames := wide.render(1)
	var apart := 0
	while apart < frames.size() - 1 and absf(frames[apart].x - frames[apart].y) < 0.05:
		apart += 1
	var wav := wide.bake(1, true)
	check("a stereo bake keeps the two sides", absf(wav.data.decode_s16(apart * 4) / 32767.0 - frames[apart].x) < 1.0e-4
			and absf(wav.data.decode_s16(apart * 4 + 2) / 32767.0 - frames[apart].y) < 1.0e-4 and wav.data.decode_s16(apart * 4) != wav.data.decode_s16(apart * 4 + 2),
			"frame %d of %d" % [apart, frames.size()])
	var copied := ""
	for name: String in ["explosion", "footstep_grass"]:
		var same := SynthSfxGenerator.mutate(recipe(name), 0.0, 3)
		if same.volume_db != recipe(name).volume_db or same.render(2) != recipe(name).render(2):
			copied += name + " "
	check("mutate with amount 0 is an exact copy", copied.is_empty(), copied)

# Where the last take of capture_shot() was: for the message of a failed check.
var last_take := {}

# Frames of one recipe's shot, taken from the bus it plays on.
func capture_shot(player: SynthSfxPlayer, capture: AudioEffectCapture, name: Variant, shot_seed: int) -> PackedVector2Array:
	var discarded := capture.get_discarded_frames()
	capture.clear_buffer()
	var pushed := capture.get_pushed_frames()
	player.play(name, {"seed": shot_seed})
	var found: SynthSfxRecipe = name if name is SynthSfxRecipe else player.get_recipe(name)
	var bank: Dictionary = player._banks[found.get_instance_id()]
	var on: int = -1 if bank.shots.is_empty() else bank.shots.back().starts[0]
	var frames := PackedVector2Array()
	var deadline := Time.get_ticks_msec() + 10000
	while frames.size() < SR * 2 / 5 and Time.get_ticks_msec() < deadline:
		await process_frame
		var ready := capture.get_frames_available()
		if ready > 0:
			frames.append_array(capture.get_buffer(ready))
	# A shot alone on the bus is first heard at captured sample 72: the mixer's 64
	# frames of delay and the 8 silent ones a shot begins with.
	last_take = {"on_frame": on, "first_sound": first_sound(frames), "lead_peak": peak_of(frames, 0, 64), "captured": frames.size(),
			"pushed_at_clear": pushed, "discarded": capture.get_discarded_frames() - discarded}
	return from_first_sound(frames)

func first_sound(frames: PackedVector2Array) -> int:
	var start := 0
	while start < frames.size() and absf(frames[start].x) < 1.0e-6 and absf(frames[start].y) < 1.0e-6:
		start += 1
	return start

func from_first_sound(frames: PackedVector2Array) -> PackedVector2Array:
	var start := first_sound(frames)
	return frames.slice(start, start + SR / 4)

# How a take differs from the same shot rendered offline: from which sample, and at
# which shift the two agree again further on.
func against(take: PackedVector2Array, reference: PackedVector2Array) -> String:
	if take.is_empty():
		return "empty: nothing was heard"
	var length := mini(take.size(), reference.size())
	var from := 0
	while from < length and absf(take[from].x - reference[from].x) < 1.0e-6:
		from += 1
	if from == length:
		return "as rendered offline" if length == reference.size() else "as rendered offline, but only %d samples" % length
	for distance in 2049:
		for shift: int in [distance, -distance]:
			var i := 2100
			while i < 3100 and i < take.size() and i + shift < reference.size() and absf(take[i].x - reference[i + shift].x) < 1.0e-6:
				i += 1
			if i == 3100:
				return "differs from sample %d, from 2100 on it is the offline render from sample %d" % [from, 2100 + shift]
	return "differs from sample %d, at no shift" % from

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
	var made: Array = await capture_player()
	var player: SynthSfxPlayer = made[0]
	var capture: AudioEffectCapture = made[1]
	var index := AudioServer.get_bus_index(player.bus)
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
	# A drum's noise follows the shot's seed too, also on a voice used again, with
	# what its chorus kept of the shot before.
	var clap := SynthSfxRecipe.new()
	clap.configuration = load("res://addons/godot_synth/presets/drums/clap.tres").duplicate(true)
	var chain := EffectChain.new()
	chain.add_effect(Chorus.new())
	clap.configuration.effect_chain = chain
	clap.max_shots = 1 # Four voices: the fifth shot takes the first one again.
	var claps: Array[PackedVector2Array] = []
	for shot in 6:
		await create_timer(1.5).timeout # What sounded before is over.
		claps.append(await capture_shot(player, capture, clap, 7))
	var worst := 0.0
	var whole := claps.all(func(c: PackedVector2Array) -> bool: return c.size() > 4100)
	for shot in range(1, 6):
		worst = maxf(worst, difference(claps[0], claps[shot]) if whole else INF)
	check("live: a drum repeats its seed on used voices", whole and peak_of(claps[0]) > 0.02 and worst == 0.0, "%f apart" % worst)
	player.free()
	await process_frame
	AudioServer.remove_bus(index)

# A capture bus with a player on it. The bus is removed by drop_capture().
# Returns once the mixer has put a block into the capture: Godot fades a stopped
# playback out in its next mix step and finds the bus by name, so what a player
# of an earlier check played would else be in the first take of this one.
func capture_player() -> Array:
	AudioServer.add_bus()
	var index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(index, "SfxTest")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(index, capture)
	var player := SynthSfxPlayer.new()
	player.bus = &"SfxTest"
	root.add_child(player)
	var deadline := Time.get_ticks_msec() + 10000
	while capture.get_pushed_frames() == 0 and Time.get_ticks_msec() < deadline:
		await process_frame
	if capture.get_pushed_frames() == 0:
		check("the mixer feeds the capture bus", false, "no frames in 10 s")
	return [player, capture]

func drop_capture(player: SynthSfxPlayer) -> void:
	var index := AudioServer.get_bus_index(player.bus)
	player.free()
	await process_frame
	AudioServer.remove_bus(index)

# A shot's blocks also end at the events of the other shots of its recipe.
func check_overlapping_live() -> void:
	var made: Array = await capture_player()
	var player: SynthSfxPlayer = made[0]
	var capture: AudioEffectCapture = made[1]
	for name: String in ["laser", "powerup", "jump", "footstep_wood"]:
		player.prepare(player.get_recipe(name))
		await create_timer(0.1).timeout
		var alone := await capture_shot(player, capture, name, 7)
		var alone_at := last_take
		await create_timer(0.8).timeout
		# Two shots too quiet to be heard, still sounding under the next one.
		for k in 2:
			player.play(name, {"seed": 40 + k, "volume_db": -200.0})
			await pause_for(0.15)
		var among := await capture_shot(player, capture, name, 7)
		var worst := INF
		if alone.size() > 4000 and among.size() > 4000:
			worst = 0.0
			for i in mini(alone.size(), among.size()):
				worst = maxf(worst, absf(alone[i].x - among[i].x))
		var good := worst < 1.0e-6 and peak_of(alone) > 0.02
		var detail := str(worst)
		if not good:
			var rendered := from_first_sound(raw(player.get_recipe(name), 7, int(AudioServer.get_mix_rate())))
			detail += "; alone: %s %s; among: %s %s" % [against(alone, rendered), alone_at, against(among, rendered), last_take]
		check("live: %s is the same with other shots sounding" % name, good, detail)
		await create_timer(0.8).timeout
	await drop_capture(player)

func heard(capture: AudioEffectCapture, seconds: float) -> float:
	capture.clear_buffer()
	await create_timer(seconds).timeout
	return peak_of(capture.get_buffer(capture.get_frames_available()))

func check_paused_tree() -> void:
	var made: Array = await capture_player()
	var player: SynthSfxPlayer = made[0]
	var capture: AudioEffectCapture = made[1]
	var long := SynthSfxGenerator.copy(recipe("menu_move"))
	long.length = 5.0
	(long.configuration.amplitude_modulation.source as ADSR).decay = 5.0
	player.recipes["long"] = long
	await create_timer(0.2).timeout
	player.play("long")
	var before := await heard(capture, 0.3)
	paused = true
	await create_timer(0.2).timeout
	var during := await heard(capture, 0.3)
	check("paused: nothing is played, and no shot is made", player.play("menu_accept") == -1 and player.play("explosion") == -1
			and player.get_active_shot_count("menu_accept") == 0)
	paused = false
	var after := await heard(capture, 0.3)
	check("a shot sounding when the pause begins stops, then goes on", before > 0.02 and during < 1.0e-4 and after > 0.02,
			"%.3f, %.3f, %.3f" % [before, during, after])
	player.stop_all()
	await create_timer(0.4).timeout
	var left := await heard(capture, 0.4)
	check("nothing was kept for after the pause", left < 1.0e-4, str(left))
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	paused = true
	var menu := player.play("menu_accept")
	var sound := await heard(capture, 0.3)
	paused = false
	check("a player that always processes sounds during the pause", menu >= 0 and sound > 0.02, "%d, %.3f" % [menu, sound])
	await drop_capture(player)

func check_inspector_strip() -> void:
	var strip_script: GDScript = load("res://addons/godot_synth/sfx/synth_sfx_recipe_inspector.gd")
	var sound := SynthSfxRecipe.new()
	var strip: VBoxContainer = strip_script.make_strip(sound)
	root.add_child(strip)
	var warning: Label = strip.get_child(0)
	var first := warning.text
	sound.configuration = VASynthConfiguration.new()
	var fixed := warning.text
	sound.configuration = null
	check("the inspector's warning follows the recipe", "No configuration" in first and fixed.is_empty() and "No configuration" in warning.text,
			"'%s', '%s', '%s'" % [first, fixed, warning.text])
	root.remove_child(strip)
	check("and lets go of it when closed", sound.changed.get_connections().is_empty())
	strip.free()

func check_freeing() -> void:
	var counts: Array[int] = []
	for round_number in 3:
		var player := new_player()
		for name: String in SynthSfxPlayer.BUILTIN:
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
	for name: String in SynthSfxPlayer.BUILTIN:
		demo._play(name)
	for i in demo._category.item_count:
		demo._category.select(i)
		demo._generate()
		demo._mutate()
	await create_timer(0.1).timeout
	demo._save()
	var saved: SynthSfxRecipe = load(demo.saved_path) if not demo.saved_path.is_empty() else null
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
