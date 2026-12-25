extends SceneTree
# The effect rack: SynthAudioEffect.enabled, the rack's logic and its controls.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_effect_rack.gd
# Exits with code 0 when every check passes, 1 otherwise.

const DIR := "res://addons/godot_synth/effect_rack/"
const Model := preload(DIR + "effect_rack_model.gd")
const View := preload(DIR + "effect_rack_view.gd")
const Card := preload(DIR + "effect_rack_card.gd")
const Undo := preload(DIR + "effect_rack_undo.gd")
const Walk := preload("res://addons/godot_synth/variations/variation_walk.gd")
const Changes := preload("res://addons/godot_synth/audition/audition_changes.gd")
const Traces := preload("res://addons/godot_synth/view/sound_traces.gd")
const SR := 44100
const PATH := "user://test_effect_rack.tres"

var failures: Array[String] = []

# Stands in for EditorUndoRedoManager, which only the editor can make.
class Manager extends RefCounted:
	var history := UndoRedo.new()
	var context: Object
	var named: Array[Object] = [] # What the actions were registered on
	func create_action(name: String, merge: int, custom_context: Object) -> void:
		context = custom_context
		history.create_action(name, merge)
	func add_do_method(object: Object, method: StringName, a: Object, b: String, c: Variant) -> void:
		named.append(object)
		history.add_do_method(Callable(object, method).bind(a, b, c))
	func add_undo_method(object: Object, method: StringName, a: Object, b: String, c: Variant) -> void:
		named.append(object)
		history.add_undo_method(Callable(object, method).bind(a, b, c))
	func commit_action() -> void:
		history.commit_action()

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func effect(type: String, on: bool = true) -> SynthAudioEffect:
	var out := Model.create(type)
	out.enabled = on
	return out

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	chain.effects = Model.copy(effects)
	return chain

func sound(voice: Array = [], master: Array = []) -> VASynthConfiguration:
	var out := VASynthConfiguration.new()
	out.set_preset(BassPreset.new())
	out.effect_chain = chain_of(voice) if not voice.is_empty() else null
	out.master_effect_chain = chain_of(master) if not master.is_empty() else null
	return out

func render(config: SynthConfiguration) -> PackedVector2Array:
	seed(1)
	return SynthOfflineRenderer.render_note_stereo(config, 45.0, 1.0, 0.6, 0.2)

func mix(config: SynthConfiguration) -> PackedVector2Array:
	seed(1)
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(config)
	mixer.schedule_note(track, 45.0, 1.0, 100, 9000)
	return mixer.render(30000)

func compare(name: String, a: PackedVector2Array, b: PackedVector2Array) -> void:
	var loud := 0.0
	for frame: Vector2 in a:
		loud = maxf(loud, absf(frame.x))
	check(name, a == b and loud > 0.001, "%d and %d frames, peak %f" % [a.size(), b.size(), loud])

# Off effects in front of, between and after the one that stays.
func check_bypass() -> void:
	var voice := func() -> Array: return [effect("DelayEffect", false), effect("LowPassFilter"),
			effect("FilteredDelay", false), effect("OverdriveDistortion", false)]
	var plain := func() -> Array: return [effect("LowPassFilter")]
	compare("a bypassed voice effect is not heard", render(sound(voice.call())), render(sound(plain.call())))
	compare("nor in the mixer", mix(sound(voice.call())), mix(sound(plain.call())))
	check("it changes the sound when on", render(sound([effect("LowPassFilter"), effect("FilteredDelay")]))
			!= render(sound(plain.call())))
	var master := func() -> Array: return [effect("PingPongDelay", false), effect("LowPassFilter"),
			effect("Reverb", false), effect("Chorus")]
	var master_plain := func() -> Array: return [effect("LowPassFilter"), effect("Chorus")]
	compare("a bypassed master effect is not heard", render(sound([], master.call())),
			render(sound([], master_plain.call())))
	compare("nor on the playback's stereo copies", mix(sound([], master.call())), mix(sound([], master_plain.call())))
	var off := func() -> Array: return [effect("DelayEffect", false), effect("Reverb", false)]
	compare("all disabled is an empty voice chain", render(sound(off.call())), render(sound()))
	compare("all disabled is an empty master chain", render(sound([], off.call())), render(sound()))
	compare("all disabled master in the mixer", mix(sound([], off.call())), mix(sound()))
	var tail := chain_of([effect("DelayEffect", false), effect("Reverb", false)])
	check("a disabled effect has no tail", tail.get_max_tail_length() == 0.0,
			str(tail.get_max_tail_length()))
	check("process_sample passes it over", tail.process_sample(0.5, SynthNoteContext.new()) == 0.5)

# A change while the effects are off, then on again through a new chain.
func check_indices() -> void:
	var config := sound([effect("MoogFilter", false), effect("LowPassFilter")],
			[effect("DelayEffect", false), effect("LowPassFilter")])
	var player := AudioSynthPlayer.new()
	player.configuration = config
	check("fx<i> counts a disabled effect", player.has_parameter("fx1.cutoff") and player.has_parameter("fx0.cutoff")
			and not player.has_parameter("fx2.cutoff"))
	check("master.fx<i> too", player.has_parameter("master.fx1.cutoff") and player.has_parameter("master.fx0.mix")
			and not player.has_parameter("master.fx1.mix"))
	player.free()

	var with_off := func(target: String, value: float, on_master: bool) -> PackedVector2Array:
		var effects := [effect("MoogFilter", false), effect("LowPassFilter")]
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(sound([], effects) if on_master else sound(effects))
		mixer.schedule_note(track, 45.0, 1.0, 100, 9000)
		if target != "":
			check(target + " is accepted", mixer.schedule_parameter(track, target, value, 0)
					and mixer.schedule_parameter_ramp(track, target, value, 2000, 2000))
		return mixer.render(12000)
	for on_master: bool in [false, true]:
		var prefix := "master." if on_master else ""
		var untouched: PackedVector2Array = with_off.call("", 0.0, on_master)
		compare("setting a disabled effect's parameter is harmless" + (" (master)" if on_master else ""),
				with_off.call(prefix + "fx0.cutoff", 50.0, on_master), untouched)
		check("fx1 still reaches the effect behind it" + (" (master)" if on_master else ""),
				with_off.call(prefix + "fx1.cutoff", 50.0, on_master) != untouched)

func check_files() -> void:
	var chain := chain_of([effect("LowPassFilter"), effect("Reverb", false)])
	check("save", ResourceSaver.save(chain, PATH) == OK)
	var text := FileAccess.get_file_as_string(PATH)
	check("only false is written", text.count("enabled = false") == 1 and not "enabled = true" in text, text)
	var loaded: EffectChain = ResourceLoader.load(PATH, "", ResourceLoader.CACHE_MODE_IGNORE)
	check("loads as saved", loaded.effects[0].enabled and not loaded.effects[1].enabled)
	DirAccess.remove_absolute(PATH)
	var copied := chain.duplicate(true) as EffectChain
	check("Resource.duplicate keeps it", not copied.effects[1].enabled)
	for type: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if not ClassDB.can_instantiate(type):
			continue
		var original := effect(type, false)
		var twin: SynthAudioEffect = Model.duplicated([original], 0)[1]
		var shared := ""
		for row: Dictionary in Model.rows(original):
			if twin.get_parameter(row.name) == row.parameter:
				shared += row.name + " "
		check("an independent duplicate of " + type, twin != original and not twin.enabled and shared == "", shared)
	var bake: Resource = load("res://addons/godot_synth/bake/synth_bake.gd").new()
	var source := sound([effect("LowPassFilter")])
	bake.source = source
	var before: String = bake.get_source_hash()
	var described := PackedStringArray()
	bake._describe(source, described, [])
	check("an enabled effect is described as before the flag", not "enabled" in described and "<LowPassFilter " in described)
	source.effect_chain.effects[0].enabled = false
	check("bypass makes a bake stale", bake.get_source_hash() != before)
	described.clear()
	bake._describe(source, described, [])
	check("a disabled one says so", "enabled" in described)

func check_tools() -> void:
	var config := sound([effect("LowPassFilter")])
	var before := Changes.take(config)
	config.effect_chain.effects[0].enabled = false
	check("the audition strip restarts the note", Changes.diff(before, Changes.take(config)).structural)
	var low := effect("LowPassFilter", false)
	var moving := effect("LowPassFilter")
	for fx: SynthAudioEffect in [low, moving]:
		fx.get_parameter("cutoff").source = LFO.new()
	config = sound([low, moving])
	var names: Array = Traces.collect(config, 60.0, 1.0, PackedStringArray()).map(
			func(t: Dictionary) -> String: return t.name)
	check("the look view draws no disabled effect", "fx1.cutoff" in names and not "fx0.cutoff" in names, str(names))

func check_variations() -> void:
	var config := sound([effect("MoogFilter", false), effect("LowPassFilter")], [effect("DelayEffect", false)])
	var paths := "\n".join(Walk.items(config).map(func(item: Dictionary) -> String: return item.key))
	check("variations leave disabled effects alone", "LowPassFilter/cutoff" in paths
			and not "MoogFilter" in paths and not "DelayEffect" in paths, paths)

# A new effect has no path: nothing but the chain may decide the history.
func check_undo() -> void:
	var chain := chain_of([effect("LowPassFilter")])
	var manager := Manager.new()
	var fx: SynthAudioEffect = chain.effects[0]
	Undo.record("Bypass effect", fx, "enabled", false, true, manager, chain)
	check("the step is the chain's", manager.context == chain and manager.named.size() == 2
			and manager.named.all(func(o: Object) -> bool: return not o is Resource and not o is Node))
	check("do", not fx.enabled)
	manager.history.undo()
	check("undo writes the old value", fx.enabled)
	manager.history.redo()
	check("redo", not fx.enabled)
	manager.history.free()

# Only the editor can run the plugin, so its source is read.
func check_plugin() -> void:
	var text := FileAccess.get_file_as_string("res://addons/godot_synth/synth_plugin.gd")
	check("the plugin adds the rack and takes it away", "effect_rack_inspector_plugin.gd" in text
			and "add_inspector_plugin(effect_rack_inspector)" in text
			and text.get_slice("func _exit_tree", 1).get_slice("\nfunc ", 0).contains("effect_rack_inspector]"))

func check_model() -> void:
	var a := effect("LowPassFilter")
	var b := effect("DelayEffect")
	var c := effect("Reverb")
	var list := Model.copy([a, b, c])
	check("move down", Model.moved(list, 0, 2) == Model.copy([b, c, a]))
	check("move up", Model.moved(list, 2, 0) == Model.copy([c, a, b]))
	check("remove", Model.removed(list, 1) == Model.copy([a, c]))
	check("add", Model.added(list, a).size() == 4 and Model.added(list, a)[3] == a)
	check("the old array is left alone", list == Model.copy([a, b, c]))
	a.get_parameter("cutoff").base_value = 123.0
	a.enabled = false
	var fresh := Model.reset_to_defaults(list, 0)
	check("reset", fresh[0] != a and fresh[0].get_parameter("cutoff").base_value == 1000.0
			and not fresh[0].enabled and a.get_parameter("cutoff").base_value == 123.0)
	check("empty entries", Model.duplicated([null, a], 0).size() == 2 and Model.reset_to_defaults([null], 0) == Model.copy([null]))

	var palette := Model.palette()
	var listed: Array = []
	for group: String in palette:
		listed.append_array(palette[group])
	var missing := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect")).filter(
			func(type: String) -> bool: return ClassDB.can_instantiate(type) and not type in listed)
	check("every effect can be added", missing.is_empty() and not "FilterEffect" in listed, str(missing))
	check("groups", "MoogFilter" in palette.Filter and "TapeDelay" in palette.Delay and "Phaser" in palette.Modulation
			and "FuzzDistortion" in palette.Distortion and palette.Space == ["Reverb"], str(palette))
	check("titles", Model.title("MS20Filter") == "MS20 Filter" and Model.title("LowPassFilter") == "Low Pass Filter",
			Model.title("MS20Filter"))
	check("an icon for every effect", listed.all(func(type: String) -> bool:
			return ResourceLoader.exists(Model.icon_path(type))))
	var cutoff: Dictionary = Model.rows(a)[0]
	check("a cutoff slider is logarithmic", cutoff.name == "cutoff" and cutoff.log and cutoff.bounds == Vector2(20, 20000),
			str(cutoff))
	var middle := Model.from_position(0.5, cutoff.bounds, true, cutoff.step)
	check("its middle is the geometric one", absf(middle - sqrt(20.0 * 20000.0)) <= 1.0, str(middle))
	check("and back", absf(Model.to_position(middle, cutoff.bounds, true) - 0.5) < 0.001)
	var delay_names := Model.rows(effect("MultiTapDelay")).map(func(r: Dictionary) -> String: return r.name)
	check("a row for every parameter", delay_names == effect("MultiTapDelay").get_parameters().keys(), str(delay_names))
	var settings := Model.settings(effect("ShelfFilter")).map(func(i: Dictionary) -> String: return i.name)
	check("settings that are not parameters", settings == ["shelf_type", "key_tracking"], str(settings))

func mouse(at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.pressed = pressed
	event.position = at
	event.global_position = at
	root.push_input(event, true)

func motion(at: Vector2, by: Vector2 = Vector2.ZERO) -> void:
	var event := InputEventMouseMotion.new()
	event.relative = by
	event.screen_relative = by
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	event.position = at
	event.global_position = at
	root.push_input(event, true)

func check_view() -> void:
	var low := effect("LowPassFilter")
	low.get_parameter("cutoff").source = ADSR.new()
	var chain := chain_of([low, effect("ShelfFilter"), null, low])
	var view := View.new(chain)
	var undo := UndoRedo.new()
	var actions: Array[String] = []
	view.commit = func(action: String, object: Object, property: String, value: Variant, previous: Variant) -> void:
		actions.append(action)
		undo.create_action(action)
		undo.add_do_property(object, property, value)
		undo.add_undo_property(object, property, previous)
		undo.commit_action()
	root.size = Vector2i(500, 1200)
	root.add_child(view)
	view.size = Vector2(500, 1200)
	await process_frame
	await process_frame
	check("a card for every entry", view.cards.size() == 4 and view.cards[2].controls.is_empty())
	var card: Card = view.cards[0]
	check("a row for every parameter", card.controls.keys().slice(0, 3) == ["cutoff", "resonance", "gain"],
			str(card.controls.keys()))

	# A drag of the slider with the mouse is one undo step.
	var slider: HSlider = card.controls.cutoff.slider
	var rect := slider.get_global_rect()
	var at := rect.position + Vector2(rect.size.x * 0.3, rect.size.y * 0.5)
	var changed := [0]
	low.get_parameter("cutoff").changed.connect(func() -> void: changed[0] += 1)
	mouse(at, true)
	for i in 5:
		motion(at + Vector2(20.0 * (i + 1), 0.0))
	mouse(at + Vector2(100.0, 0.0), false)
	var dragged: float = low.get_parameter("cutoff").base_value
	check("one undo step per drag", actions == ["Set cutoff"] and dragged != 1000.0, "%s %f" % [actions, dragged])
	check("heard while dragging", changed[0] > 0)
	undo.undo()
	view.refresh()
	check("undo brings the value back", low.get_parameter("cutoff").base_value == 1000.0
			and card.controls.cutoff.spin.value == 1000.0, str(low.get_parameter("cutoff").base_value))

	# So is a drag on a number's arrows, however many values it passes.
	actions.clear()
	var spin: SpinBox = card.controls.resonance.spin
	var arrow := spin.get_global_rect().position + Vector2(spin.size.x - 6.0, spin.size.y * 0.25)
	mouse(arrow, true)
	for i in 6:
		motion(arrow + Vector2(0.0, -10.0 * (i + 1)), Vector2(0.0, -10.0))
	mouse(arrow + Vector2(0.0, -60.0), false)
	var turned: float = low.get_parameter("resonance").base_value
	check("one undo step per number drag", actions == ["Set resonance"] and turned > 0.0005,
			"%s %f" % [actions, turned])
	check("the number is not left in editing", not spin.get_line_edit().is_editing())
	await process_frame
	check("and shows the value", is_equal_approx(spin.get_line_edit().text.to_float(), turned),
			"%s, %f" % [spin.get_line_edit().text, turned])
	check("the slider follows the number", absf(card.controls.resonance.slider.value - turned) <= 0.001)
	undo.undo()
	view.refresh()
	check("undo of a number drag", low.get_parameter("resonance").base_value == 0.0)
	await process_frame
	check("the box shows it", spin.get_line_edit().text.to_float() == 0.0 and spin.value == 0.0,
			spin.get_line_edit().text)

	# So after a single click.
	actions.clear()
	mouse(arrow, true)
	mouse(arrow, false)
	await process_frame
	check("a click on an arrow is one step, and ends the editing", actions == ["Set resonance"]
			and not spin.get_line_edit().is_editing(), "%s %s" % [actions, spin.get_line_edit().is_editing()])
	undo.undo()
	view.refresh()
	await process_frame
	check("and the box follows the undo", spin.get_line_edit().text.to_float() == 0.0, spin.get_line_edit().text)
	actions.clear()

	# A setting's number is heard while it is dragged: its setter tells nobody.
	var tracked: SpinBox = card.controls.key_tracking.spin
	var told := [0]
	low.changed.connect(func() -> void: told[0] += 1)
	var tracked_arrow := tracked.get_global_rect().position + Vector2(tracked.size.x - 6.0, tracked.size.y * 0.25)
	mouse(tracked_arrow, true)
	check("a held setting is heard", low.get("key_tracking") > 0.0 and told[0] > 0 and actions.is_empty(),
			"%s %d %s" % [low.get("key_tracking"), told[0], actions])
	mouse(tracked_arrow, false)
	check("and is one step", actions == ["Set key_tracking"], str(actions))
	undo.undo()
	view.refresh()

	# The inspector goes away while a slider is held: the step is still made.
	actions.clear()
	var leaving := View.new(chain)
	leaving.commit = view.commit
	root.add_child(leaving)
	var held: HSlider = leaving.cards[0].controls.gain.slider
	held.drag_started.emit()
	held.value = 0.9
	check("no step while it is held", actions.is_empty())
	leaving.free()
	await process_frame
	check("one when it is gone", actions == ["Set gain"] and low.get_parameter("gain").base_value != 0.0, str(actions))
	undo.undo()
	view.refresh()

	var first_menu: PopupMenu = card.menu.get_popup()
	var last_menu: PopupMenu = view.cards[-1].menu.get_popup()
	check("no move past the ends", first_menu.is_item_disabled(first_menu.get_item_index(Card.MOVE_UP))
			and not first_menu.is_item_disabled(first_menu.get_item_index(Card.MOVE_DOWN))
			and last_menu.is_item_disabled(last_menu.get_item_index(Card.MOVE_DOWN)))

	# A narrow card keeps the arrows in the menu.
	check("arrows on a wide card", card.up_button.visible)
	card.down_button.grab_focus()
	view.size.x = 250.0
	await process_frame
	await process_frame
	check("none on a narrow one", not card.up_button.visible and not card.down_button.visible
			and card.fold_button.size.x >= 170.0, str(card.fold_button.size.x))
	check("a focused arrow hands on to the menu", root.gui_get_focus_owner() == card.menu,
			str(root.gui_get_focus_owner()))
	var kept_order := chain.effects.duplicate()
	view.cards[0].menu.grab_focus()
	view.cards[0].menu_action(Card.MOVE_DOWN)
	check("the menu moves it, and keeps the focus", chain.effects[1] == kept_order[0]
			and root.gui_get_focus_owner() == view.cards[1].menu)
	view.cards[1].menu_action(Card.MOVE_UP)
	check("and back", chain.effects == kept_order)
	view.size.x = 500.0
	await process_frame
	await process_frame

	actions.clear()
	card = view.cards[0]
	card.controls.resonance.spin.value = 0.5
	check("a typed number", actions == ["Set resonance"] and low.get_parameter("resonance").base_value == 0.5)
	card.enabled_box.button_pressed = false
	check("bypass", not low.enabled and actions.back() == "Bypass effect")
	view.cards[1].controls.shelf_type.option.item_selected.emit(1)
	check("a setting", chain.effects[1].shelf_type == 1, str(chain.effects[1].shelf_type))
	var kept := chain.effects.duplicate()
	view.cards[1].up_button.pressed.emit()
	check("move up", chain.effects[0] == kept[1] and chain.effects[1] == low, str(chain.effects))
	undo.undo()
	view.refresh()
	check("undo of a move", chain.effects == kept and view.cards[0].effect == low)
	view.cards[0].menu_action(Card.DUPLICATE)
	check("duplicate", view.cards.size() == 5 and chain.effects[1] != low and chain.effects[1] is LowPassFilter)
	view.cards[1].menu_action(Card.RESET)
	check("reset", chain.effects[1].get_parameter("resonance").base_value == 0.0)
	view.cards[1].menu_action(Card.REMOVE)
	check("remove", view.cards.size() == 4 and chain.effects == kept)
	view.add_button.get_popup().id_pressed.emit(0)
	check("add", view.cards.size() == 5 and chain.effects[4] != null)
	var opened: Array = []
	view.open_requested.connect(func(r: Resource) -> void: opened.append(r))
	view.cards[0].menu_action(Card.OPEN)
	check("open in inspector", opened == [low])
	var data := {"type": Card.DRAG_TYPE, "rack": view.get_instance_id(), "from": 4}
	check("only its own cards can be dropped", view.cards[0]._can_drop(Vector2.ZERO, data)
			and not view.cards[0]._can_drop(Vector2.ZERO, {"type": Card.DRAG_TYPE, "rack": 0, "from": 0}))
	view.cards[1].up_button.grab_focus()
	view.cards[1].up_button.pressed.emit()
	check("the focus follows a moved card", root.gui_get_focus_owner() == view.cards[0].down_button)
	view.cards[0].down_button.pressed.emit()
	view.cards[0]._drop(Vector2.ZERO, data)
	await process_frame
	check("drop moves", chain.effects.size() == 5 and chain.effects[0] != low and chain.effects[1] == low)

	# Folded cards stay folded when the inspector builds the rack again.
	view.cards[1].fold_button.pressed.emit()
	var again := View.new(chain)
	root.add_child(again)
	check("fold is kept", not again.cards[1].body.visible and again.cards[2].body.visible)
	again.free()

	actions.clear()
	view.read_only = true
	view.move(0, 1)
	view.remove(0)
	check("read only", actions.is_empty() and view.add_button.disabled and view.cards[1].enabled_box.disabled
			and not view.cards[1].controls.cutoff.slider.editable)
	var empty := View.new(EffectChain.new())
	root.add_child(empty)
	check("an empty chain", empty.cards.is_empty())
	empty.free()
	view.free()
	undo.free()

func _initialize() -> void:
	check_bypass()
	check_indices()
	check_files()
	check_tools()
	check_variations()
	check_undo()
	check_plugin()
	check_model()
	await check_view()
	if failures.is_empty():
		print("All effect rack tests passed.")
		quit(0)
	else:
		print("%d test(s) failed." % failures.size())
		quit(1)
