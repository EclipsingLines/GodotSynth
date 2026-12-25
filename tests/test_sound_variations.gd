extends SceneTree
## Variations of a sound: the mutator, the grid panel and what "Use" does.
##
##   godot --headless --path project -s res://../tests/test_sound_variations.gd

const ADDON := "res://addons/godot_synth/"
const Walk := preload("res://addons/godot_synth/variations/variation_walk.gd")
const Apply := preload("res://addons/godot_synth/variations/variation_apply.gd")
const Panel_ := preload("res://addons/godot_synth/variations/variations_panel.gd")

var failures := 0


func _initialize() -> void:
	_run()


func _run() -> void:
	_test_all_presets()
	_test_basics()
	_test_locks()
	_test_tuning()
	_test_drum_model()
	_test_cross()
	_test_layers_and_macros()
	_test_use()
	await _test_panel()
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
		var reference := SynthSoundMutator.measure(sound)
		for i in 3:
			var out := SynthSoundMutator.mutate(sound, [0.2, 0.5, 1.0][i], 11 + i)
			total += 1
			if not out.has_meta("synth_variation"):
				copies += 1
				continue
			if Apply.describe(out) == before:
				same += 1
			var levels := SynthSoundMutator.measure(out)
			if levels.is_empty() or absf(levels.level - reference.level) > 2.0 \
					or levels.peak > maxf(reference.peak, 0.0) + 0.1:
				bad.append("%s %d %s / %s" % [name, i, levels, reference])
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
					if item.group == lock:
						moved += int(differs)
					else:
						others += int(differs)
			_check("lock_%s_%s" % [lock, name.get_file()], moved == 0 and others > 0, "%d %d" % [moved, others])
	# Each group has something in it, so that the locks above are tried.
	var groups := {}
	for name: String in ["synth/unison_lead", "sfx/wind"]:
		for item: Dictionary in Walk.items(_sound(name)):
			groups[item.group] = true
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
