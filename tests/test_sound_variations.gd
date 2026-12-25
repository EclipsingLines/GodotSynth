extends SceneTree
## Variations of a sound: the mutator, the grid panel and what "Use" does.
##
##   godot --headless --path project -s res://../tests/test_sound_variations.gd

const ADDON := "res://addons/godot_synth/"
const Walk := preload("res://addons/godot_synth/variations/variation_walk.gd")
const Apply := preload("res://addons/godot_synth/variations/variation_apply.gd")
const Job := preload("res://addons/godot_synth/variations/variation_job.gd")
const Panel_ := preload("res://addons/godot_synth/variations/variations_panel.gd")

var failures := 0


func _initialize() -> void:
	_run()


func _run() -> void:
	_test_all_presets()
	_test_basics()
	_test_locks()
	_test_tuning()
	_test_tuned_effects()
	_test_pitch_envelopes()
	_test_modulation_lock()
	_test_high_rates()
	_test_cross_modulation()
	_test_recipe_levels()
	_test_guards()
	_test_links()
	_test_drum_model()
	_test_cross()
	_test_layers_and_macros()
	_test_use()
	await _test_panel()
	await _test_panel_settings()
	print("%d failure(s)" % failures)
	quit(1 if failures > 0 else 0)


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		failures += 1
		print("FAIL %s: %s" % [name, detail])


func _sound(path: String) -> SynthConfiguration:
	return load(ADDON + "presets/" + path + ".tres") as SynthConfiguration


func _presets() -> PackedStringArray:
	var out := PackedStringArray()
	for folder: String in DirAccess.get_directories_at(ADDON + "presets"):
		for file: String in DirAccess.get_files_at(ADDON + "presets/" + folder):
			if file.ends_with(".tres"):
				out.append(folder + "/" + file.get_basename())
	return out


func _test_all_presets() -> void:
	var bad := PackedStringArray()
	var changed := PackedStringArray()
	var copies := 0
	var same := 0
	var total := 0
	var names := _presets()
	for name: String in names:
		var sound := _sound(name)
		var before := Apply.describe(sound)
		for i in 3:
			var out := SynthSoundMutator.mutate(sound, [0.2, 0.5, 1.0][i], 11 + i)
			total += 1
			if not out.has_meta("synth_variation"):
				copies += 1
				continue
			if Apply.describe(out) == before:
				same += 1
			for rate: int in [44100, 48000]:
				var was := SynthSoundMutator.measure(sound, rate)
				var levels := SynthSoundMutator.measure(out, rate)
				if levels.is_empty() or absf(levels.level - was.level) > 2.0 or levels.peak >= 0.0:
					bad.append("%s %d %d %s / %s" % [name, i, rate, levels, was])
		if Apply.describe(sound) != before:
			changed.append(name)
	_check("presets_found", names.size() >= 30, str(names.size()))
	_check("presets_loudness_and_usable", bad.is_empty(), "\n".join(bad))
	_check("presets_original_unchanged", changed.is_empty(), str(changed))
	_check("presets_few_give_up", copies <= total / 20, "%d of %d" % [copies, total])
	_check("presets_results_differ", same == 0, str(same))


# The numbers of a sound, to say how far two are apart.
func _distance(a: SynthConfiguration, b: SynthConfiguration) -> float:
	var theirs := {}
	for item: Dictionary in Walk.items(b):
		theirs[item.key] = item.object.get(item.property)
	var sum := 0.0
	for item: Dictionary in Walk.items(a):
		var value: Variant = item.object.get(item.property)
		if value is float and theirs.has(item.key):
			sum += absf(value - theirs[item.key]) / maxf(absf(value), 1.0)
	return sum


func _test_basics() -> void:
	var sound := _sound("synth/lead_synth")
	var zero := SynthSoundMutator.mutate(sound, 0.0, 3)
	_check("amount_zero_is_equal", Apply.describe(zero) == Apply.describe(sound))
	_check("amount_zero_is_a_copy", zero != sound and zero.get_parameter("pitch") != sound.get_parameter("pitch")
			and zero.effect_chain != sound.effect_chain)
	var one := SynthSoundMutator.mutate(sound, 0.3, 5)
	var two := SynthSoundMutator.mutate(sound, 0.3, 5)
	_check("repeatable", Apply.describe(one) == Apply.describe(two))
	_check("seeds_differ", Apply.describe(one) != Apply.describe(SynthSoundMutator.mutate(sound, 0.3, 6)))
	for name: String in ["drums/snare_drum", "sfx/wind"]:
		var noisy := _sound(name)
		_check("repeatable_with_noise_" + name.get_file(), Apply.describe(SynthSoundMutator.mutate(noisy, 0.4, 2))
				== Apply.describe(SynthSoundMutator.mutate(noisy, 0.4, 2)))
	var near := 0.0
	var far := 0.0
	for i in 5:
		near += _distance(sound, SynthSoundMutator.mutate(sound, 0.1, i))
		far += _distance(sound, SynthSoundMutator.mutate(sound, 0.8, i))
	_check("distance_grows_with_amount", near > 0.0 and far > near * 2.0, "%f %f" % [near, far])
	_check("metadata_survives", one.get_meta("synth_note") == sound.get_meta("synth_note")
			and one.get_meta("synth_tags") == sound.get_meta("synth_tags") and one.has_meta("synth_variation"))
	var unison := _sound("synth/unison_lead")
	var wider := SynthSoundMutator.mutate(unison, 0.4, 1)
	_check("unison_voices_and_mode_survive", wider.unison == unison.unison and wider.voice_mode == unison.voice_mode)
	var path := "user://variation_test.tres"
	_check("saves", ResourceSaver.save(one, path) == OK)
	var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as SynthConfiguration
	var a := SynthSoundMutator.measure(one)
	var b := SynthSoundMutator.measure(loaded)
	_check("loads_as_the_same_sound", loaded != null and _distance(one, loaded) < 0.001
			and absf(a.level - b.level) < 0.1 and loaded.headroom_db == one.headroom_db, "%s %s" % [a, b])
	DirAccess.remove_absolute(path)
	_check("no_sound_gives_null", SynthSoundMutator.mutate(null, 0.5, 1) == null)


func _test_locks() -> void:
	for name: String in ["synth/unison_lead", "struck/bell_string", "sfx/wind"]:
		var sound := _sound(name)
		for lock: String in SynthSoundMutator.LOCKS:
			var moved := 0
			var others := 0
			for i in 3:
				var out := SynthSoundMutator.mutate(sound, 1.0, i, PackedStringArray([lock]))
				var now := {}
				for item: Dictionary in Walk.items(out):
					now[item.key] = item.object.get(item.property)
				for item: Dictionary in Walk.items(sound):
					var differs: bool = now.get(item.key) != item.object.get(item.property)
					if item.rule == "parameter":
						continue
					if lock in item.groups:
						moved += int(differs)
					else:
						others += int(differs)
			_check("lock_%s_%s" % [lock, name.get_file()], moved == 0 and others > 0, "%d %d" % [moved, others])
	# Each group has something in it, so that the locks above are tried.
	var groups := {}
	for name: String in ["synth/unison_lead", "sfx/wind"]:
		for item: Dictionary in Walk.items(_sound(name)):
			for group: String in item.groups:
				groups[group] = true
	_check("all_groups_present", groups.size() == SynthSoundMutator.LOCKS.size(), str(groups.keys()))


# The pitch of a held sine-like note by its upward zero crossings.
func _frequency(sound: SynthConfiguration) -> float:
	var samples := SynthOfflineRenderer.render_note(sound, 69, 1.0, 0.5, -1.0, 44100)
	var first := -1
	var last := -1
	var count := 0
	for i in range(4410, samples.size()):
		if samples[i - 1] < 0.0 and samples[i] >= 0.0:
			if first < 0:
				first = i
			else:
				count += 1
			last = i
	return count * 44100.0 / (last - first) if count > 0 else 0.0


func _test_tuning() -> void:
	var sound := VASynthConfiguration.new()
	sound.set_meta("synth_note", 69)
	var envelope := ADSR.new()
	envelope.attack = 0.01
	envelope.sustain_level = 0.8
	sound.amplitude_modulation.source = envelope
	sound.amplitude_modulation.mod_type = 2
	sound.amplitude_modulation.mod_amount = 0.5
	var out_of_tune := PackedStringArray()
	for i in 8:
		var out := SynthSoundMutator.mutate(sound, 0.5, i, PackedStringArray(["tone"]))
		var hz := _frequency(out)
		if absf(hz - 440.0) > 2.0:
			out_of_tune.append("%d: %.1f" % [i, hz])
	_check("tuned_sound_stays_in_tune", out_of_tune.is_empty(), str(out_of_tune))
	var moved := 0
	for i in 30:
		var shift: float = SynthSoundMutator.mutate(_sound("synth/bass"), 1.0, i).get_parameter("pitch").base_value \
				- _sound("synth/bass").get_parameter("pitch").base_value
		if shift != 0.0:
			moved += 1
			if not absf(shift) in [7.0, 12.0]:
				_check("far_moves_are_fifths_or_octaves", false, str(shift))
				return
	_check("far_moves_are_fifths_or_octaves", moved > 0 and moved < 30, str(moved))


func _test_drum_model() -> void:
	var drum := _sound("drums/tom") as SynthDrumConfiguration
	var near := 0
	var far := 0
	for i in 40:
		near += int((SynthSoundMutator.mutate(drum, 0.5, i) as SynthDrumConfiguration).model != drum.model)
		far += int((SynthSoundMutator.mutate(drum, 1.0, i) as SynthDrumConfiguration).model != drum.model)
	_check("drum_model_changes_only_far", near == 0 and far > 0 and far < 20, "%d %d" % [near, far])


func _test_cross() -> void:
	var a := _sound("synth/bass")
	var b := _sound("synth/lead_synth")
	var before := Apply.describe(a) + Apply.describe(b)
	var from_a := 0
	var from_b := 0
	for i in 4:
		var child := SynthSoundMutator.cross(a, b, i)
		var theirs := {}
		for item: Dictionary in Walk.items(b):
			theirs[item.key] = item.object.get(item.property)
		var mine := {}
		for item: Dictionary in Walk.items(a):
			mine[item.key] = item.object.get(item.property)
		for item: Dictionary in Walk.items(child):
			var value: Variant = item.object.get(item.property)
			if theirs.has(item.key) and theirs[item.key] != mine.get(item.key):
				from_a += int(value == mine.get(item.key))
				from_b += int(value == theirs[item.key])
	_check("cross_takes_from_both", from_a > 0 and from_b > 0, "%d %d" % [from_a, from_b])
	_check("cross_leaves_parents", Apply.describe(a) + Apply.describe(b) == before)
	_check("cross_repeatable", Apply.describe(SynthSoundMutator.cross(a, b, 1))
			== Apply.describe(SynthSoundMutator.cross(a, b, 1)))
	_check("cross_of_classes_is_null", SynthSoundMutator.cross(a, _sound("drums/tom"), 1) == null)


func _test_layers_and_macros() -> void:
	var layered := _sound("struck/bell_string")
	var out := SynthSoundMutator.mutate(layered, 0.6, 2) as SynthLayeredConfiguration
	_check("layers_keep_their_number", out.layers.size() == layered.layers.size())
	_check("layers_are_copies", out.layers[0].configuration != layered.layers[0].configuration)
	_check("layers_sharing_a_sound_still_do", out.layers[1].configuration == out.layers[2].configuration)
	var sound := _sound("synth/bass").duplicate(true) as SynthConfiguration
	var macro := SynthMacro.new()
	macro.name = "bright"
	macro.default_value = 0.7
	sound.macros = [macro]
	var source := SynthMacroModSource.new()
	source.macro = "bright"
	var pulse := sound.get_parameter("pulse_width")
	pulse.source = source
	pulse.mod_amount = 0.2
	var varied := SynthSoundMutator.mutate(sound, 0.4, 4)
	_check("macros_survive", varied.macros.size() == 1 and varied.macros[0] != macro
			and varied.macros[0].name == "bright" and varied.macros[0].default_value == macro.default_value
			and varied.get_parameter("pulse_width").source is SynthMacroModSource)


func _test_use() -> void:
	for name: String in ["synth/unison_lead", "struck/bell_string", "drums/tom", "synth/arpeggiator"]:
		var target := Walk.copy(_sound(name)) as SynthConfiguration
		var before := Apply.describe(target)
		var variant := SynthSoundMutator.mutate(target, 0.7, 9)
		var wanted := Apply.describe(variant)
		var undo := UndoRedo.new()
		undo.create_action("use")
		for step: Dictionary in Apply.steps(target, variant):
			undo.add_do_method(Callable(target, step.method).bindv(step.do))
			undo.add_undo_method(Callable(target, step.method).bindv(step.undo))
		undo.commit_action()
		_check("use_changes_in_place_" + name.get_file(), Apply.describe(target) == wanted and wanted != before)
		undo.undo()
		_check("undo_restores_" + name.get_file(), Apply.describe(target) == before)
		undo.redo()
		_check("redo_" + name.get_file(), Apply.describe(target) == wanted)
		_check("use_leaves_the_variant_" + name.get_file(), Apply.describe(variant) == wanted)
		undo.free()
	_check("addon_presets_are_refused", not Apply.refusal(_sound("synth/bass")).is_empty())
	_check("own_sounds_are_not_refused", Apply.refusal(VASynthConfiguration.new()).is_empty())


func _wait(panel: Panel_) -> void:
	var limit := Time.get_ticks_msec() + 30000
	while panel.is_busy() and Time.get_ticks_msec() < limit:
		await process_frame


func _filled(panel: Panel_) -> int:
	var count := 0
	for i in 9:
		if panel.get_sound(i) != null and panel.get_image(i) != null:
			count += 1
	return count


func _test_panel() -> void:
	var panel := Panel_.new()
	root.add_child(panel)
	var sound := _sound("synth/bass")
	var before := Apply.describe(sound)
	var sent: Array[Resource] = []
	panel.use_requested.connect(func(chosen: Resource) -> void: sent.append(chosen))
	panel.open(sound)
	_check("panel_does_not_render_at_once", _filled(panel) == 0 and panel.is_busy())
	await _wait(panel)
	_check("panel_fills_all_cells", _filled(panel) == 9, str(_filled(panel)))
	_check("panel_middle_is_the_sound", Apply.describe(panel.get_sound(4)) == before and panel.get_sound(4) != sound)
	var first := panel.get_sound(0)
	panel.hear(0)
	panel.hear(1)
	_check("panel_can_mix_two_heard", panel.can_mix() and panel.get_selected() == 1)
	# A new request while one runs.
	panel.new_eight()
	panel.new_eight()
	await _wait(panel)
	_check("panel_new_eight_replaces", _filled(panel) == 9 and panel.get_sound(0) != first
			and panel.get_history_size() == 2)
	panel.back()
	panel.back()
	await _wait(panel)
	_check("panel_back_restores", panel.get_sound(0) == first and _filled(panel) == 9 and panel.get_history_size() == 0)
	panel.make_middle(2)
	var chosen := panel.get_image(4)
	await _wait(panel)
	_check("panel_make_middle", _filled(panel) == 9 and panel.get_image(4) != null
			and chosen != null and panel.get_history_size() == 1)
	panel.hear(3)
	panel.hear(5)
	var parent := Apply.describe(panel.get_sound(3))
	panel.mix()
	await _wait(panel)
	_check("panel_mix", _filled(panel) == 9 and Apply.describe(panel.get_sound(4)) != parent
			and panel.get_sound(4).get_meta("synth_variation").has("cross"))
	panel.hear(6)
	panel.use_button.pressed.emit()
	_check("panel_use_sends_the_chosen", sent.size() == 1 and sent[0] == panel.get_sound(6))
	panel.open(sound, "not this one")
	await _wait(panel)
	_check("panel_refusal_disables_use", panel.use_button.disabled and not panel.save_button.disabled
			and panel.status.text == "not this one")
	panel.open(VASynthConfiguration.new())
	await _wait(panel)
	_check("panel_takes_an_unsaved_sound", _filled(panel) == 9)
	panel.open(SynthSfxRecipe.new())
	_check("panel_without_an_engine", _filled(panel) == 0 and not panel.is_busy() and panel.new_button.disabled)
	var recipe := SynthSfxGenerator.make("hit", 3)
	var recipe_before := Apply.describe(recipe)
	panel.open(recipe)
	await _wait(panel)
	_check("panel_recipe", _filled(panel) == 9 and Apply.describe(panel.get_sound(0)) != recipe_before
			and panel.lock_boxes["tone"].disabled, str(_filled(panel)))
	_check("panel_recipe_original_unchanged", Apply.describe(recipe) == recipe_before)
	var target := Walk.copy(recipe) as SynthSfxRecipe
	for step: Dictionary in Apply.steps(target, panel.get_sound(0)):
		Callable(target, step.method).bindv(step.do).call()
	_check("recipe_use_keeps_the_name", target.resource_name == recipe.resource_name)
	var wanted := panel.get_sound(0) as SynthSfxRecipe
	target.resource_name = wanted.resource_name
	_check("recipe_use", Apply.describe(target) == Apply.describe(wanted))
	# Freed in the middle of work. The sounds heard above fade out first.
	panel.stop()
	await create_timer(0.5).timeout
	panel.open(sound)
	panel.free()
	_check("panel_freed_while_busy", true)


func _test_tuned_effects() -> void:
	for name: String in ["synth/plucked_string", "struck/mallet"]:
		var sound := _sound(name)
		var moved := PackedStringArray()
		var varied := 0
		for amount: float in [0.25, 0.5, 1.0]:
			for i in 8:
				var locks := PackedStringArray(["pitch"] if i % 2 == 0 else [])
				var out := SynthSoundMutator.mutate(sound, amount, i, locks)
				varied += int(out.get_meta("synth_variation", {}).get("seed") == i)
				for tuned: String in ["transpose", "fine"]:
					if _string_value(out, tuned) != _string_value(sound, tuned):
						moved.append("%s %s %d" % [tuned, amount, i])
				var shift: float = out.get_parameter("pitch").base_value - sound.get_parameter("pitch").base_value
				if shift != 0.0 and (amount < 0.7 or not locks.is_empty() or not absf(shift) in [7.0, 12.0]):
					moved.append("pitch %s %d: %f" % [amount, i, shift])
		_check("tuned_effects_keep_the_note_" + name.get_file(), moved.is_empty(), str(moved))
		_check("tuned_effects_still_vary_" + name.get_file(), varied >= 18, "%d of 24" % varied)


func _string_value(sound: SynthConfiguration, parameter: String) -> float:
	for effect: SynthAudioEffect in sound.effect_chain.get_effects():
		if effect is SynthStringResonator:
			return effect.get_parameter(parameter).base_value
	return NAN


# The pitch a held note has settled on, from 1.6 s on.
func _settled(sound: SynthConfiguration) -> float:
	var samples := SynthOfflineRenderer.render_note(sound, 69, 1.0, 2.6, -1.0, 44100)
	var first := 0.0
	var last := 0.0
	var count := -1
	for i in range(70560, samples.size()):
		if samples[i - 1] < 0.0 and samples[i] >= 0.0:
			var at := i - 1 + samples[i - 1] / (samples[i - 1] - samples[i])
			if count < 0:
				first = at
			count += 1
			last = at
	return count * 44100.0 / (last - first) if count > 0 else 0.0


func _test_pitch_envelopes() -> void:
	for scoop: float in [1.5, 2.0]:
		var sound := VASynthConfiguration.new()
		sound.set_meta("synth_note", 69)
		var amplitude := ADSR.new()
		amplitude.sustain_level = 0.8
		sound.amplitude_modulation.source = amplitude
		sound.amplitude_modulation.mod_type = 2
		sound.amplitude_modulation.mod_amount = 0.5
		var pitch := sound.get_parameter("pitch")
		pitch.base_value = -scoop
		pitch.source = ADSR.new()
		pitch.source.sustain_level = 1.0
		pitch.mod_amount = scoop
		var worst := 0.0
		for amount: float in [0.25, 0.5, 1.0]:
			for i in 8:
				var out := SynthSoundMutator.mutate(sound, amount, 20 + i, PackedStringArray(["tone"]))
				var shift: float = out.get_parameter("pitch").base_value - pitch.base_value
				worst = maxf(worst, absf(1200.0 * log(_settled(out) / 440.0) / log(2.0) - 100.0 * shift))
		_check("pitch_envelope_settles_in_tune_%s" % scoop, worst < 3.0, "%.1f cents" % worst)


func _test_modulation_lock() -> void:
	var moved := PackedStringArray()
	var envelopes := PackedStringArray()
	var seen := 0
	for name: String in _presets():
		var sound := _sound(name)
		for i in 3:
			for lock: String in ["modulation", "envelope"]:
				var out := Walk.copy(sound) as SynthConfiguration
				Walk.mutate(out, 1.0, [i], PackedStringArray([lock]))
				var theirs := {}
				for item: Dictionary in Walk.items(out):
					theirs[item.key] = item.object
				for item: Dictionary in Walk.items(sound):
					var source: ModulationSource = item.object.source if item.rule == "parameter" else null
					if source == null:
						continue
					var other: ModulatedParameter = theirs[item.key]
					if lock == "modulation" and not (source is ADSR):
						seen += 1
						if other.mod_amount != item.object.mod_amount or Apply.describe(other.source) != Apply.describe(source):
							moved.append(name + " " + item.key)
					elif lock == "envelope" and source is ADSR and Apply.describe(other.source) != Apply.describe(source):
						envelopes.append(name + " " + item.key)
	_check("modulation_lock_keeps_what_moves", moved.is_empty() and seen > 20, "%d %s" % [seen, moved])
	_check("envelope_lock_keeps_every_envelope", envelopes.is_empty(), str(envelopes))


func _test_high_rates() -> void:
	var sound := _sound("drums/hi_hat")
	var out := SynthSoundMutator.mutate(sound, 1.0, 4)
	for rate: int in [44100, 48000]:
		var a := SynthSoundMutator.measure(sound, rate)
		var b := SynthSoundMutator.measure(out, rate)
		_check("loud_resonance_is_caught_%d" % rate, absf(a.level - b.level) <= 2.0 and b.peak < 0.0, "%s %s" % [a, b])


func _test_cross_modulation() -> void:
	for pair: Array in [["synth/lead_synth", "drums/kick_drum"], ["synth/bowed_string", "sfx/water_drop"]]:
		var a := _sound(pair[0])
		var b := _sound(pair[1])
		var wrong := PackedStringArray()
		for i in 16:
			var child := Walk.copy(a) as SynthConfiguration
			Walk.cross(child, Walk.copy(b), [i], PackedStringArray())
			var mine := child.get_parameter("pitch")
			if mine.base_value != a.get_parameter("pitch").base_value:
				wrong.append("base %d" % i)
			if _modulation(mine) != _modulation(a.get_parameter("pitch")) \
					and _modulation(mine) != _modulation(b.get_parameter("pitch")):
				wrong.append("%d: %s" % [i, _modulation(mine)])
		_check("cross_keeps_a_depth_with_its_source_" + pair[1].get_file(), wrong.is_empty(), str(wrong))


func _modulation(parameter: ModulatedParameter) -> String:
	return "%s %f %d %s" % [Apply.describe(parameter.source), parameter.mod_amount, parameter.mod_type, parameter.invert_mod]


func _test_recipe_levels() -> void:
	var off := PackedStringArray()
	var copies := 0
	for name: String in ["coin", "laser", "switch", "explosion"]:
		var recipe := Walk.copy(load(ADDON + "sfx/recipes/%s.tres" % name)) as SynthSfxRecipe
		for part: SynthSfxRecipe in recipe.parts():
			part.volume_db -= 12.0
		for i in 3:
			var out: SynthSfxRecipe = Job.relative_recipe(recipe, 0.3, i)
			copies += int(not out.has_meta("synth_variation"))
			for rate: int in [44100, 48000]:
				var a: Dictionary = Job._recipe_levels(recipe, rate)
				var b: Dictionary = Job._recipe_levels(out, rate)
				if absf(a.level - b.level) > 2.0 or b.peak >= 0.0:
					off.append("%s %d %d: %.1f" % [name, i, rate, b.level - a.level])
	_check("recipe_relatives_keep_its_loudness", off.is_empty() and copies <= 2, "%d copies %s" % [copies, off])


func _test_guards() -> void:
	# A delay's feedback stays clear of the limit.
	var sound := _sound("synth/bass").duplicate(true) as SynthConfiguration
	var delay := DelayEffect.new()
	delay.feedback_parameter.base_value = 0.6
	var chain := EffectChain.new()
	chain.add_effect(delay)
	sound.effect_chain = chain
	var most := 0.0
	for i in 60:
		var out := Walk.copy(sound) as SynthConfiguration
		Walk.mutate(out, 1.0, [i], PackedStringArray())
		most = maxf(most, out.effect_chain.get_effects()[0].get_parameter("feedback").base_value)
	var limit := delay.feedback_parameter.mod_max
	_check("feedback_stays_under_its_limit", most <= 0.85 * limit + 0.001 and most > 0.6, "%f of %f" % [most, limit])
	# A relative that rings on where the original ends is not accepted.
	var short := _sound("ui/ui_hover")
	var reference: Dictionary = SynthSoundMutator._reference(short)
	var endless := Walk.copy(short) as SynthConfiguration
	var envelope := endless.get_parameter("amplitude").source as ADSR
	envelope.sustain_level = 1.0
	envelope.release = 8.0
	_check("an_endless_relative_is_refused", not SynthSoundMutator._level(endless, reference))


func _test_links() -> void:
	var path := "user://variation_chain.tres"
	ResourceSaver.save(Walk.copy(_sound("synth/bass").effect_chain), path)
	var target := Walk.copy(_sound("synth/bass")) as SynthConfiguration
	target.effect_chain = load(path)
	for step: Dictionary in Apply.steps(target, Walk.copy(target)):
		Callable(target, step.method).bindv(step.do).call()
	_check("use_keeps_a_link_to_an_unchanged_file", target.effect_chain.resource_path == path)
	var plain := Walk.copy(_sound("synth/bass")) as SynthConfiguration
	plain.effect_chain = null
	for step: Dictionary in Apply.steps(target, plain):
		Callable(target, step.method).bindv(step.do).call()
	_check("use_takes_away_what_was_added", target.effect_chain == null)
	DirAccess.remove_absolute(path)


func _test_panel_settings() -> void:
	var panel := Panel_.new()
	root.add_child(panel)
	var sound := _sound("synth/bass")
	panel.open(sound)
	await _wait(panel)
	panel.lock_boxes["envelope"].button_pressed = true
	panel.lock_boxes["tone"].button_pressed = true
	panel.amount_slider.value = 0.8
	panel.new_eight()
	await _wait(panel)
	var broken := 0
	var amounts := {}
	var theirs := {}
	for item: Dictionary in Walk.items(sound):
		theirs[item.key] = item.object.get(item.property)
	for i: int in [0, 1, 2, 3, 5, 6, 7, 8]:
		var cell := panel.get_sound(i) as SynthConfiguration
		amounts[cell.get_meta("synth_variation", {}).get("amount")] = true
		for item: Dictionary in Walk.items(cell):
			if item.rule != "parameter" and ("envelope" in item.groups or "tone" in item.groups):
				broken += int(item.object.get(item.property) != theirs[item.key])
	_check("panel_keep_boxes_reach_the_cells", broken == 0, str(broken))
	_check("panel_slider_reaches_the_cells", amounts.keys() == [0.8], str(amounts.keys()))
	# New eight after Back are new ones.
	var second := Apply.describe(panel.get_sound(0))
	panel.back()
	await _wait(panel)
	panel.new_eight()
	await _wait(panel)
	_check("panel_new_eight_after_back_is_new", Apply.describe(panel.get_sound(0)) != second)
	# A grid left while it was being made is finished by Back.
	panel.new_eight()
	panel.new_eight()
	panel.back()
	await _wait(panel)
	_check("panel_back_finishes_an_unfinished_grid", _filled(panel) == 9, str(_filled(panel)))
	panel.new_eight()
	var job: RefCounted = panel._job
	OS.delay_msec(20) # The task is in its first cell.
	panel.free()
	_check("panel_freed_waits_for_its_task", job.returned)
