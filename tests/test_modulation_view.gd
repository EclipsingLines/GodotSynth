extends SceneTree
# The Modulation section of a sound: its model and its controls.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_modulation_view.gd
# Exits with code 0 when every check passes, 1 otherwise.

const DIR := "res://addons/godot_synth/modulation_view/"
const Model := preload(DIR + "modulation_view_model.gd")
const View := preload(DIR + "modulation_view.gd")
const Row := preload(DIR + "modulation_view_row.gd")
const Undo := preload(DIR + "modulation_view_undo.gd")
const PRESETS := "res://addons/godot_synth/presets"
const PATH := "user://test_modulation_view.tres"
const OTHER := "user://test_modulation_view_fx.tres"

var failures: Array[String] = []
var history := UndoRedo.new()
var actions: Array[String] = []

# Stands in for EditorUndoRedoManager, which only the editor can make.
class Manager extends RefCounted:
	var history: UndoRedo
	var context: Object
	var named: Array[Object] = []
	func _init(p_history: UndoRedo) -> void:
		history = p_history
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

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	var list: Array[SynthAudioEffect] = []
	list.assign(effects)
	chain.effects = list
	return chain

func config_types() -> Array:
	return Array(ClassDB.get_inheriters_from_class("SynthConfiguration")).filter(
			func(type: String) -> bool: return ClassDB.can_instantiate(type))

func preset_files(dir: String = PRESETS) -> PackedStringArray:
	var out := PackedStringArray()
	for sub: String in DirAccess.get_directories_at(dir):
		out.append_array(preset_files(dir.path_join(sub)))
	for file: String in DirAccess.get_files_at(dir):
		if file.ends_with(".tres"):
			out.append(dir.path_join(file))
	return out

# Every modulated parameter reachable from the sound by its stored properties, not
# looking into the sounds of layers and pieces: a walk that knows nothing of the model.
func walk(value: Variant, found: Dictionary, seen: Dictionary, top: Resource) -> void:
	if value is Array:
		for item: Variant in value:
			walk(item, found, seen, top)
	elif value is Dictionary:
		for item: Variant in value.values():
			walk(item, found, seen, top)
	elif value is Resource and not seen.has(value) and (value == top or not value is SynthConfiguration):
		seen[value] = true
		if value is ModulatedParameter:
			if value.source != null:
				found[value] = true
			return
		# Volume and pan of layers and pieces are read without their source.
		if value is SynthLayer or value is SynthDrumKitPiece:
			return
		for info: Dictionary in value.get_property_list():
			if info.usage & PROPERTY_USAGE_STORAGE and info.name != "script":
				walk(value.get(info.name), found, seen, top)

func matches_walk(config: SynthConfiguration) -> String:
	var found := {}
	walk(config, found, {}, config)
	var routed := Model.routings(config).map(func(e: Dictionary) -> ModulatedParameter: return e.parameter)
	for parameter: ModulatedParameter in found:
		if not parameter in routed:
			return "a routing is missing: %d of %d" % [routed.size(), found.size()]
	return "" if routed.size() == found.size() else "%d rows, %d routings" % [routed.size(), found.size()]

func text_of(resource: Resource) -> String:
	ResourceSaver.save(resource, PATH)
	var text := FileAccess.get_file_as_string(PATH)
	DirAccess.remove_absolute(PATH)
	# The ids of sub-resources are new with every save of a new object.
	var ids := RegEx.create_from_string("(_[a-z0-9]{5}\\b|uid=\"[^\"]*\")")
	return ids.sub(text, "", true)

func view_of(config: SynthConfiguration) -> View:
	var view := View.new(config)
	view.commit = Undo.record.bind(Manager.new(history), config)
	root.add_child(view)
	return view

func check_presets() -> void:
	var files := preset_files()
	var wrong := PackedStringArray()
	var changed := PackedStringArray()
	var rows := 0
	var sounds := 0
	for path: String in files:
		var config := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as SynthConfiguration
		if config == null:
			continue
		sounds += 1
		var before := text_of(config)
		var view := view_of(config)
		view.fill_add_menu()
		var problem := matches_walk(config)
		if problem != "" or view.rows.size() != Model.routings(config).size():
			wrong.append("%s %s (%d rows)" % [path.get_file(), problem, view.rows.size()])
		rows += view.rows.size()
		view.free()
		if text_of(config) != before:
			changed.append(path.get_file())
	check("every preset file gives the rows of a walk of it", sounds > 30 and rows > sounds and wrong.is_empty(),
			"%d sounds, %d rows, %s" % [sounds, rows, wrong])
	check("opening the section changes no preset", changed.is_empty(), str(changed))

# A sound of this class with a voice filter and a master delay.
func dressed(type: String) -> SynthConfiguration:
	var config := ClassDB.instantiate(type) as SynthConfiguration
	config.get_parameters()
	if config is VASynthConfiguration:
		config.bottom_waveform = 3
		config.middle_waveform = 3
		config.top_waveform = 3
	if config is SynthSampleConfiguration:
		var wav := AudioStreamWAV.new()
		var data := PackedByteArray()
		data.resize(88200)
		for i in 44100:
			data.encode_s16(i * 2, int(12000.0 * (fmod(i * 220.0 / 44100.0, 1.0) * 2.0 - 1.0)))
		wav.format = AudioStreamWAV.FORMAT_16_BITS
		wav.mix_rate = 44100
		wav.data = data
		config.set("sample", wav)
	# A layered sound and a kit need something inside to be heard.
	if config is SynthLayeredConfiguration:
		var layer := SynthLayer.new()
		layer.configuration = dressed_inside()
		var list: Array[SynthLayer] = [layer]
		config.layers = list
	if config is SynthDrumKitConfiguration:
		var piece := SynthDrumKitPiece.new()
		piece.configuration = dressed_inside()
		piece.key = 52
		var pieces: Array[SynthDrumKitPiece] = [piece]
		config.pieces = pieces
	var filter := LowPassFilter.new()
	filter.cutoff_base_value = 1200.0
	config.set("effect_chain", chain_of([filter]))
	var echo := DelayEffect.new()
	echo.get_parameter("delay_time").base_value = 0.05
	config.master_effect_chain = chain_of([echo])
	config.headroom_db = 6.0
	var macro := SynthMacro.new()
	macro.name = "danger"
	macro.default_value = 0.8
	var macros: Array[SynthMacro] = [macro]
	config.macros = macros
	return config

func dressed_inside() -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = 3
	config.middle_waveform = 3
	config.top_waveform = 3
	return config

func render(config: SynthConfiguration) -> PackedVector2Array:
	seed(1)
	return SynthOfflineRenderer.render_note_stereo(config, 52.0, 0.7, 0.5, 0.2)

# [finite, frames at full scale, peak]
func measure(frames: PackedVector2Array) -> Array:
	var finite := true
	var clipped := 0
	var peak := 0.0
	for frame: Vector2 in frames:
		if not is_finite(frame.x) or not is_finite(frame.y):
			finite = false
			continue
		var level := maxf(absf(frame.x), absf(frame.y))
		peak = maxf(peak, level)
		if level >= 0.999:
			clipped += 1
	return [finite, clipped, peak]

func difference(a: PackedVector2Array, b: PackedVector2Array) -> float:
	var most := 0.0
	for i in maxi(a.size(), b.size()):
		var x := a[i] if i < a.size() else Vector2.ZERO
		var y := b[i] if i < b.size() else Vector2.ZERO
		most = maxf(most, maxf(absf(x.x - y.x), absf(x.y - y.y)))
	return most

func entry_of(config: SynthConfiguration, key: String) -> Dictionary:
	for entry: Dictionary in Model.parameters(config):
		if entry.key == key:
			return entry
	return {}

# Add, undo and redo every source class on every engine, and listen to what it does.
func check_sources() -> void:
	var sources := Model.source_types()
	check("a name and a description for every source", Array(sources).all(func(type: String) -> bool:
			return Model.description(type) != ""), str(sources))
	for type: String in config_types():
		var probe := dressed(type)
		var own := probe.get_parameters()
		var keys := PackedStringArray(["fx0.cutoff"] if probe.create_engine() != null else [])
		for key: String in ["amplitude", "pitch"]:
			if own.has(key):
				keys.append(key)
		keys.append("master.fx0.mix")
		var steps_wrong := PackedStringArray()
		var sound_wrong := PackedStringArray()
		var silent := PackedStringArray()
		var tried := 0
		for source_type: String in sources:
			for key: String in keys:
				var config := dressed(type)
				# The parameter has to be free; presets put envelopes on the amplitude.
				var parameter: ModulatedParameter = entry_of(config, key).parameter
				if parameter.source != null:
					parameter.base_value = 1.0
					parameter.source = null
				var entry := entry_of(config, key)
				if not Model.accepts(entry, source_type):
					continue
				tried += 1
				var listens: bool = config.create_engine() != null
				var dry := render(config) if listens else PackedVector2Array()
				var before := [parameter.source, parameter.mod_amount, parameter.mod_type, parameter.invert_mod]
				var view := view_of(config)
				var count := view.rows.size()
				view.add(source_type, parameter)
				var after := [parameter.source, parameter.mod_amount, parameter.mod_type, parameter.invert_mod]
				var ok: bool = parameter.source != null and parameter.source.get_class() == source_type \
						and view.rows.size() == count + 1 and parameter.mod_amount != 0.0
				history.undo()
				view.refresh()
				ok = ok and [parameter.source, parameter.mod_amount, parameter.mod_type, parameter.invert_mod] == before \
						and view.rows.size() == count
				history.redo()
				view.refresh()
				ok = ok and [parameter.source, parameter.mod_amount, parameter.mod_type, parameter.invert_mod] == after \
						and view.rows.size() == count + 1
				view.free()
				if not ok:
					steps_wrong.append("%s on %s" % [source_type, key])
				if not listens:
					continue
				var wet := render(config)
				var was := measure(dry)
				var now := measure(wet)
				if not now[0] or now[1] > was[1] or now[2] > maxf(was[2] * 2.0, 1.0):
					sound_wrong.append("%s on %s: %s after %s" % [source_type, key, now, was])
				if difference(dry, wet) < 0.002:
					silent.append("%s/%s" % [source_type, key])
		check("%s: add, undo and redo of every source" % type, tried > 10 and steps_wrong.is_empty(),
				"%d tried, %s" % [tried, steps_wrong])
		if probe.create_engine() == null:
			continue
		check("%s: finite and not clipped harder" % type, sound_wrong.is_empty(), str(sound_wrong))
		# A note's articulation is 1 unless the game says otherwise: on the loudness that
		# is what was there before.
		var unheard := Array(silent).filter(func(s: String) -> bool: return s != "ArticulationModSource/amplitude")
		check("%s: every new modulation is heard" % type, unheard.is_empty(), str(unheard))

func check_model() -> void:
	var config := dressed("VASynthConfiguration")
	config.effect_chain = chain_of([null, LowPassFilter.new()])
	var cutoff := entry_of(config, "fx0.cutoff")
	check("empty slots are not counted in the name", cutoff.label == "Cutoff (Low Pass Filter 2)", str(cutoff.get("label")))
	var player := AudioSynthPlayer.new()
	player.configuration = config
	check("the key is the player's name", player.has_parameter("fx0.cutoff") and player.has_parameter("master.fx0.mix"))
	player.free()
	check("master labels say so", entry_of(config, "master.fx0.mix").label == "Master: Mix (Delay Effect 1)")
	var names := func(type: String) -> Array:
		return Model.targets(config, type).map(func(e: Dictionary) -> String: return e.key)
	check("note-based sources stay off the master chain", not "master.fx0.mix" in names.call("ADSR")
			and "master.fx0.mix" in names.call("LFO") and "fx0.cutoff" in names.call("ADSR"))
	check("a modulated parameter is no target", not "amplitude" in names.call("LFO"))
	var pitch := entry_of(config, "pitch")
	var vibrato := Model.defaults(pitch, "LFO")
	check("a gentle vibrato", vibrato.mod_amount > 0.0 and vibrato.mod_amount <= 0.5, str(vibrato))
	var sweep := Model.defaults(cutoff, "ADSR")
	check("a sweep of two octaves", is_equal_approx(sweep.mod_amount, 3000.0), str(sweep))
	cutoff.parameter.base_value = 20000.0
	check("downwards from the top", Model.defaults(cutoff, "ADSR").mod_amount < 0.0)
	var control := Model.amount_control(cutoff.parameter)
	check("a fine slider around 0", control.log and Model.from_position(0.5, control) == 0.0
			and absf(Model.from_position(0.75, control)) < 300.0 and absf(Model.from_position(1.0, control) - 19980.0) < 1.0
			and absf(Model.to_position(Model.from_position(0.2, control), control) - 0.2) < 0.001)

# A configuration without a chain, an empty chain, null effects, a sound without routings.
func check_edges() -> void:
	for type: String in config_types():
		var config := ClassDB.instantiate(type) as SynthConfiguration
		var view := view_of(config)
		view.fill_add_menu()
		var bare := matches_walk(config)
		config.set("effect_chain", chain_of([]))
		config.master_effect_chain = chain_of([null])
		view.refresh()
		check(type + " without and with empty chains", bare == "" and matches_walk(config) == ""
				and view.rows.size() == Model.routings(config).size(), bare)
		view.free()
	var silent := SynthDrumConfiguration.new()
	var view := view_of(silent)
	check("a sound without routings says so", view.rows.is_empty() and view._empty.visible and not view.add_button.disabled)
	view.free()

func check_layers() -> void:
	var inside := dressed("VASynthConfiguration")
	var layer := SynthLayer.new()
	layer.configuration = inside
	var layered := SynthLayeredConfiguration.new()
	var list: Array[SynthLayer] = [layer, null, SynthLayer.new()]
	layered.layers = list
	var piece := SynthDrumKitPiece.new()
	piece.configuration = inside
	var kit := SynthDrumKitConfiguration.new()
	var pieces: Array[SynthDrumKitPiece] = [piece]
	kit.pieces = pieces
	for pair: Array in [[layered, "Layer 1: 1 modulation"], [kit, "Piece 1: 1 modulation"]]:
		var view := view_of(pair[0])
		var opened: Array = []
		view.open_requested.connect(func(r: Resource) -> void: opened.append(r))
		check("a button for the sound inside: " + pair[1], view.child_buttons.size() == 1
				and view.child_buttons[0].text == pair[1] and view.rows.is_empty(),
				str(view.child_buttons.map(func(b: Button) -> String: return b.text)))
		view.child_buttons[0].pressed.emit()
		check("which opens it", opened == [inside])
		view.free()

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
	var config := dressed("VASynthConfiguration")
	var cutoff: ModulatedParameter = entry_of(config, "fx0.cutoff").parameter
	var pitch: ModulatedParameter = entry_of(config, "pitch").parameter
	var width: ModulatedParameter = entry_of(config, "pulse_width").parameter
	var mix: ModulatedParameter = entry_of(config, "master.fx0.mix").parameter
	root.size = Vector2i(500, 1200)
	var view := View.new(config)
	view.commit = func(action: String, changes: Array) -> void:
		actions.append(action)
		Undo.record(action, changes, Manager.new(history), config)
	root.add_child(view)
	view.size = Vector2(500, 1200)
	view.add("LFO", cutoff)
	await process_frame
	await process_frame
	check("one step for an added modulation", actions == ["Add LFO"] and view.rows.size() == 2, str(actions))
	var row: Row = view.rows[1]
	check("the row says what it is", row.chip.text == "LFO 5 Hz" and row.target.text == "Cutoff (Low Pass Filter 1)"
			and row.spin.value == cutoff.mod_amount, "%s | %s" % [row.chip.text, row.target.text])

	actions.clear()
	var kept := cutoff.mod_amount
	var rect := row.slider.get_global_rect()
	var at := rect.position + Vector2(rect.size.x * 0.6, rect.size.y * 0.5)
	mouse(at, true)
	for i in 4:
		motion(at + Vector2(12.0 * (i + 1), 0.0))
	mouse(at + Vector2(48.0, 0.0), false)
	check("one undo step per drag of the amount", actions == ["Set amount"] and cutoff.mod_amount != kept,
			"%s %f" % [actions, cutoff.mod_amount])
	history.undo()
	view.refresh()
	check("undo brings it back", cutoff.mod_amount == kept and view.rows[1].spin.value == kept)

	actions.clear()
	row = view.rows[1]
	row.spin.value = 500.0
	row.invert_box.button_pressed = true
	row.type_button.item_selected.emit(1)
	check("number, invert and type", actions == ["Set amount", "Invert", "Set type"] and cutoff.invert_mod
			and cutoff.mod_type == 1, str(actions))
	check("the amount's range follows the type", view.rows[1].spin.max_value == 4.0 or cutoff.mod_amount == 500.0
			and view.rows[1].spin.max_value == 500.0, str(view.rows[1].spin.max_value))
	for i in 3:
		history.undo()
	view.refresh()

	# A change made elsewhere shows without new rows.
	row = view.rows[1]
	cutoff.source.rate = 2.0
	cutoff.mod_amount = 700.0
	view.refresh()
	check("outside changes are shown in place", view.rows[1] == row and row.chip.text == "LFO 2 Hz"
			and row.spin.value == 700.0)

	# Copy by menu, then by drag and drop: independent sources.
	actions.clear()
	row.fill_copy_menu()
	var index := -1
	for i in row.copy_menu.item_count:
		if row.copy_menu.get_item_text(i) == "Pitch":
			index = row.copy_menu.get_item_id(i)
	check("copy offers the free parameters", index >= 0)
	row.copy_to(index)
	check("copy to", pitch.source is LFO and pitch.source != cutoff.source and pitch.source.rate == 2.0
			and actions == ["Copy LFO"], str(actions))
	pitch.source.rate = 9.0
	check("the copy is its own", cutoff.source.rate == 2.0)
	history.undo()
	view.refresh()
	check("undo of a copy", pitch.source == null)

	view.show_drop_targets(cutoff)
	var spots: Array = view.drop_targets.get_child(1).get_children().map(func(b: Button) -> String: return b.text)
	check("drop targets are offered", view.drop_targets.visible and "Pitch" in spots and not "Amplitude" in spots, str(spots))
	view.drop_targets.hide()
	var amplitude: ModulatedParameter = entry_of(config, "amplitude").parameter
	var data := {"type": View.DRAG_TYPE, "view": view.get_instance_id(), "from": cutoff}
	check("drop on a row of another source", view.rows[0]._can_drop(Vector2.ZERO, data)
			and not view.rows[1]._can_drop(Vector2.ZERO, data))
	var envelope := {"type": View.DRAG_TYPE, "view": view.get_instance_id(), "from": amplitude}
	check("no envelope onto the master chain", not view.can_drop(envelope, entry_of(config, "master.fx0.mix")))
	check("nothing from another view", not view.can_drop({"type": View.DRAG_TYPE, "view": 0, "from": cutoff},
			entry_of(config, "pitch")))
	var depth := amplitude.mod_amount
	view.rows[0]._drop(Vector2.ZERO, data)
	await process_frame
	check("a drop on a row exchanges the source only", amplitude.source is LFO and amplitude.source != cutoff.source
			and amplitude.mod_amount == depth)
	history.undo()
	view.refresh()
	check("undo of a drop", amplitude.source is ADSR)

	# Shared source.
	mix.source = cutoff.source
	view.refresh()
	var shared := view.rows.filter(func(r: Row) -> bool:
			return r.has_node("%s" % "Note") or r.find_children("*", "Label", true, false).any(
					func(l: Label) -> bool: return l.text.begins_with("shared")))
	check("a shared source says so", shared.size() == 2, str(shared.size()))
	view.remove(mix)
	check("removing one use keeps the other", mix.source == null and cutoff.source is LFO)

	# Keyboard: the focus stays with its parameter when rows are built again.
	view.rows[1].menu.grab_focus()
	view.add("LFO", width)
	check("the focus stays with its row", root.gui_get_focus_owner() != null
			and view.rows.any(func(r: Row) -> bool: return r.menu == root.gui_get_focus_owner() and r.parameter == cutoff))
	for r: Row in view.rows:
		if r.parameter == cutoff:
			r.menu.grab_focus()
			r.menu_action(Row.REMOVE)
			break
	check("a removed row hands it to the button", cutoff.source == null and root.gui_get_focus_owner() == view.add_button,
			str(root.gui_get_focus_owner()))

	# The add menu: a submenu of parameters for each source.
	view.fill_add_menu()
	var popup := view.add_button.get_popup()
	var titles: Array = []
	for i in popup.item_count:
		titles.append(popup.get_item_text(i))
	check("every source is offered, with a tooltip", popup.item_count == Model.source_types().size()
			and titles[0] == "Envelope" and popup.get_item_tooltip(0) != "", str(titles))
	var menu := popup.get_item_submenu_node(1)
	for i in menu.item_count:
		if menu.get_item_text(i) == "Cutoff (Low Pass Filter 1)":
			menu.id_pressed.emit(menu.get_item_id(i))
	await process_frame
	check("picking a parameter adds it", cutoff.source is LFO)
	config.macros = [] as Array[SynthMacro]
	view.fill_add_menu()
	check("no macro without a macro", popup.is_item_disabled(popup.item_count - 1))

	view.header.pressed.emit()
	var again := View.new(config)
	root.add_child(again)
	check("folded is kept", not again._body.visible and again.header.text.begins_with("▸"), again.header.text)
	again.header.pressed.emit()
	again.free()
	view.header.pressed.emit()
	view.header.pressed.emit()

	# The inspector goes away while a slider is held: the step is still made.
	actions.clear()
	var leaving := View.new(config)
	leaving.commit = view.commit
	root.add_child(leaving)
	leaving.rows[0].slider.drag_started.emit()
	leaving.rows[0].slider.value = 0.9
	check("no step while held", actions.is_empty())
	leaving.free()
	await process_frame
	check("one when it is gone", actions == ["Set amount"], str(actions))

	# 300 pixels, as a narrow inspector.
	view.size.x = 300.0
	await process_frame
	await process_frame
	check("rows fit 300 pixels", view.get_combined_minimum_size().x <= 300.0, str(view.get_combined_minimum_size().x))

	actions.clear()
	view.read_only = true
	view.add("LFO", mix)
	view.remove(cutoff)
	view.copy_source(cutoff, mix)
	row = view.rows[0]
	row.fill_copy_menu()
	check("read only shows and does not edit", actions.is_empty() and view.add_button.disabled and row.type_button.disabled
			and row.invert_box.disabled and not row.slider.editable and not row.spin.editable
			and row._drag_data(Vector2.ZERO) == null and view.rows.size() == Model.routings(config).size())
	view.free()

func check_files() -> void:
	var config := dressed("VASynthConfiguration")
	var view := view_of(config)
	view.add("LFO", entry_of(config, "fx0.cutoff").parameter)
	view.add("SynthCurveModSource", entry_of(config, "pitch").parameter)
	view.add("SynthStepModSource", entry_of(config, "master.fx0.mix").parameter)
	view.copy_source(entry_of(config, "pitch").parameter, entry_of(config, "pulse_width").parameter)
	view.free()
	var edited := render(config)
	check("save", ResourceSaver.save(config, PATH) == OK)
	var loaded := ResourceLoader.load(PATH, "", ResourceLoader.CACHE_MODE_IGNORE) as SynthConfiguration
	check("saved, loaded and rendered is the edited sound", render(loaded) == edited and measure(edited)[2] > 0.01
			and Model.routings(loaded).size() == 5, str(Model.routings(loaded).size()))
	DirAccess.remove_absolute(PATH)

	# An effect in a file of its own, and a source in one.
	var filter := LowPassFilter.new()
	filter.get_parameter("cutoff").source = LFO.new()
	ResourceSaver.save(filter, OTHER)
	filter.take_over_path(OTHER)
	var shared := dressed("VASynthConfiguration")
	shared.set("effect_chain", chain_of([filter]))
	var entry := entry_of(shared, "fx0.cutoff")
	check("a file of its own is named", Model.external_files(shared, entry) == PackedStringArray([OTHER]),
			str(Model.external_files(shared, entry)))
	view = view_of(shared)
	check("and the row says so", view.rows.any(func(r: Row) -> bool:
			return r.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return OTHER.get_file() in l.text)))
	view.copy_source(entry.parameter, entry_of(shared, "pitch").parameter)
	check("a copy from it is independent", entry_of(shared, "pitch").parameter.source != entry.parameter.source
			and entry_of(shared, "pitch").parameter.source.resource_path == "")
	view.free()
	DirAccess.remove_absolute(OTHER)

	check("read-only as the inspector has it", not Model.is_read_only(Resource.new(), "")
			and not Model.is_read_only(load(PRESETS + "/synth/bass.tres"), ""))
	var part := Resource.new()
	part.resource_path = "res://other.tscn::Resource_a"
	check("a part of another scene is read-only", Model.is_read_only(part, "res://main.tscn")
			and not Model.is_read_only(part, "res://other.tscn"))

# The example of docs/modulation.md.
func check_doc() -> void:
	var text := FileAccess.get_file_as_string("res://../docs/modulation.md")
	var section := text.get_slice("## The Modulation Section", 1)
	var code := section.get_slice("```gdscript\n", 1).get_slice("```", 0)
	var script := GDScript.new()
	script.source_code = code
	check("the documented example parses", code != "" and script.reload() == OK)
	var node: Node = script.new()
	root.add_child(node)
	await create_timer(0.1).timeout
	var player := node.find_children("*", "AudioSynthPlayer", true, false)[0] as AudioSynthPlayer
	check("and gives the routing it says", Model.routings(player.configuration).any(
			func(e: Dictionary) -> bool: return e.key == "fx0.cutoff" and e.parameter.source is ADSR))
	player.stop()
	await create_timer(0.1).timeout
	player.configuration = null
	node.free()
	await create_timer(0.1).timeout

# Only the editor can run the plugin, so its source is read.
func check_plugin() -> void:
	var text := FileAccess.get_file_as_string("res://addons/godot_synth/synth_plugin.gd")
	check("the plugin adds the section and takes it away", "modulation_view_inspector_plugin.gd" in text
			and "add_inspector_plugin(modulation_view_inspector)" in text
			and text.get_slice("func _exit_tree", 1).get_slice("\nfunc ", 0).contains("modulation_view_inspector]"))

func _initialize() -> void:
	check_plugin()
	check_presets()
	check_model()
	check_edges()
	check_layers()
	check_sources()
	await check_view()
	check_files()
	await check_doc()
	history.free()
	if failures.is_empty():
		print("All modulation view tests passed.")
		quit(0)
	else:
		print("%d test(s) failed." % failures.size())
		quit(1)
