extends SceneTree
# The Modulation section of a sound: its model and its controls.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_modulation_view.gd
# Exits with code 0 when every check passes, 1 otherwise.

const DIR := "res://addons/godot_synth/modulation_view/"
const Model := preload(DIR + "modulation_view_model.gd")
const View := preload(DIR + "modulation_view.gd")
const Row := preload(DIR + "modulation_view_row.gd")
const Undo := preload(DIR + "modulation_view_undo.gd")
const InspectorMath := preload("res://addons/godot_synth/inspectors/inspector_math.gd")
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
func dressed(kind: String) -> SynthConfiguration:
	var type := kind.get_slice(" ", 0)
	var config := ClassDB.instantiate(type) as SynthConfiguration
	if kind.ends_with(" modal"):
		config.set("mode", 1)
	if kind.ends_with(" granular"):
		config.set("granular", true)
	config.get_parameters()
	if config is VASynthConfiguration:
		# Three different waves, or the position between them is not heard.
		config.bottom_waveform = 3
		config.middle_waveform = 1
		config.top_waveform = 0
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

# Through the mixer: there a level follower hears the sound, as in a game.
func render(config: SynthConfiguration) -> PackedVector2Array:
	seed(1)
	var mixer := SynthOfflineMixer.new()
	mixer.init(44100)
	var track := mixer.add_track(config)
	mixer.schedule_note(track, 52.0, 0.6, 0, 22050)
	# Or an expression source on the note would have nothing to say.
	mixer.schedule_note_expression(track, mixer.get_last_note(), 1, 1.0, 0)
	return mixer.render(30870)

func energy(frames: PackedVector2Array) -> float:
	var sum := 0.0
	for frame: Vector2 in frames:
		sum += frame.x * frame.x + frame.y * frame.y
	return sqrt(sum / maxf(frames.size(), 1.0))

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

# Add, undo and redo every source class on every target of every engine, and listen to it.
func check_sources() -> void:
	var sources := Model.source_types()
	check("a name and a description for every source", Array(sources).all(func(type: String) -> bool:
			return Model.description(type) != ""), str(sources))
	for type: String in config_types() + ["ResonatorSynthConfiguration modal", "SynthSampleConfiguration granular"]:
		var probe := dressed(type)
		if probe.create_engine() == null:
			continue
		# The parameters have to be free; presets put envelopes on the amplitude.
		var keys := PackedStringArray()
		for entry: Dictionary in Model.parameters(probe):
			if not entry.options and not entry.name in Model.NOT_TARGETS and not entry.name in ["oversampling", "taps"]:
				keys.append(entry.key)
		var steps_wrong := PackedStringArray()
		var sound_wrong := PackedStringArray()
		var lost := PackedStringArray()
		var unchanged := PackedStringArray()
		var tried := 0
		for key: String in keys:
			var freed := func() -> SynthConfiguration:
				var config := dressed(type)
				var parameter: ModulatedParameter = entry_of(config, key).parameter
				if parameter.source != null:
					parameter.base_value = 1.0
					parameter.source = null
				return config
			var dry := render(freed.call())
			var was := measure(dry)
			for source_type: String in sources:
				var config: SynthConfiguration = freed.call()
				var entry := entry_of(config, key)
				if not Model.accepts(entry, source_type):
					continue
				tried += 1
				var parameter: ModulatedParameter = entry.parameter
				var values := func() -> Array:
					return [parameter.source, parameter.mod_amount, parameter.mod_type, parameter.invert_mod]
				var before: Array = values.call()
				var view := view_of(config)
				var count := view.rows.size()
				view.add(source_type, parameter)
				var after: Array = values.call()
				var ok: bool = parameter.source != null and parameter.source.get_class() == source_type \
						and view.rows.size() == count + 1 and parameter.mod_amount != 0.0
				history.undo()
				view.refresh()
				ok = ok and values.call() == before and view.rows.size() == count
				history.redo()
				view.refresh()
				ok = ok and values.call() == after and view.rows.size() == count + 1
				view.free()
				if not ok:
					steps_wrong.append("%s on %s" % [source_type, key])
				var wet := render(config)
				var now := measure(wet)
				var what := "%s/%s" % [source_type, key]
				if not now[0] or now[1] > was[1] or now[2] > maxf(was[2] * 2.0, 1.0):
					sound_wrong.append("%s: %s after %s" % [what, now, was])
				if energy(wet) < energy(dry) * 0.15 or now[2] < 0.02:
					lost.append("%s: rms %.4f of %.4f" % [what, energy(wet), energy(dry)])
				if difference(dry, wet) < 0.002:
					unchanged.append(what)
		check("%s: add, undo and redo of every source on every target" % type, tried > 30 and steps_wrong.is_empty(),
				"%d tried, %s" % [tried, steps_wrong])
		check("%s: finite and not clipped harder (%d)" % [type, tried], sound_wrong.is_empty(), str(sound_wrong))
		check("%s: none goes silent" % type, lost.is_empty(), str(lost))
		var unheard := Array(unchanged).filter(func(what: String) -> bool: return not unheard_here(type, what))
		check("%s: every new modulation is heard" % type, unheard.is_empty(), str(unheard))

# What cannot be heard with this probe: a half second note, its pitch and settings.
const UNHEARD: Dictionary = {
	# A note's articulation is 1 unless the game says otherwise.
	"": ["ArticulationModSource/amplitude"],
	# Read from the note's end on, when a source that runs once is over.
	"ResonatorSynthConfiguration": ["SynthCurveModSource/release",
			"KeyboardTrackingModSource/stiffness"],
	"ResonatorSynthConfiguration modal": ["LFO/release", "SynthCurveModSource/release",
			"SynthRandomModSource/release", "NoteDurationModSource/damping"],
	# The hiss is silent until "hiss" is up, so its colour is not heard alone; and
	# these three sources move it little on a note this short.
	"SynthFormantConfiguration": ["*/hiss_tone", "KeyboardTrackingModSource/hiss",
			"NoteDurationModSource/hiss", "SynthLevelModSource/hiss"],
	# The kick has no snap, and a hit is over before a slow ramp has moved.
	"SynthDrumConfiguration": ["*/snap", "KeyboardTrackingModSource/drive",
			"NoteDurationModSource/tone", "NoteDurationModSource/fx0.resonance"],
}

func unheard_here(type: String, what: String) -> bool:
	var listed: Array = UNHEARD[""] + UNHEARD.get(type, [])
	return what in listed or "*/" + what.get_slice("/", 1) in listed

# A source dropped on an amplitude that has an envelope must leave a sound, on every engine.
func check_landing() -> void:
	for type: String in config_types():
		var probe := dressed(type)
		if entry_of(probe, "amplitude").is_empty():
			continue
		var lost := PackedStringArray()
		var stuck := PackedStringArray()
		var tried := 0
		for source_type: String in Model.source_types():
			var config := dressed(type)
			# A macro as it is until the game sets it.
			config.macros[0].default_value = 0.0
			var amplitude: ModulatedParameter = entry_of(config, "amplitude").parameter
			amplitude.base_value = 1.0
			var envelope := ADSR.new()
			envelope.sustain_level = 0.8
			amplitude.source = envelope
			amplitude.mod_type = InspectorMath.ABSOLUTE
			amplitude.mod_amount = 1.0
			var cutoff := entry_of(config, "fx0.cutoff")
			cutoff.parameter.source = Model.create(source_type, cutoff, config)
			var values := func() -> Array:
				return [amplitude.source, amplitude.mod_amount, amplitude.mod_type, amplitude.invert_mod]
			var before: Array = values.call()
			var dry := render(config)
			var view := view_of(config)
			view.copy_source(cutoff.parameter, amplitude)
			view.free()
			if amplitude.source == envelope:
				continue
			tried += 1
			var wet := render(config)
			if energy(wet) < energy(dry) * 0.15 or measure(wet)[2] < 0.02:
				lost.append("%s: rms %.4f of %.4f" % [source_type, energy(wet), energy(dry)])
			history.undo()
			if values.call() != before:
				stuck.append(source_type)
		check("%s: no source dropped on the envelope's row silences it" % type,
				tried == Model.source_types().size() and lost.is_empty(), "%d tried, %s" % [tried, lost])
		check("%s: and undo restores the envelope" % type, stuck.is_empty(), str(stuck))

	var config := dressed("VASynthConfiguration")
	config.macros[0].default_value = 0.0
	var amplitude := entry_of(config, "amplitude")
	check("macro and level are refused where the base is 0", amplitude.parameter.base_value == 0.0
			and not Model.accepts(amplitude, "SynthMacroModSource") and not Model.accepts(amplitude, "SynthLevelModSource"))
	amplitude.parameter.source = null
	amplitude.parameter.mod_max = 0.12
	check("a new envelope keeps to a low limit",
			is_equal_approx(Model.defaults(amplitude, ADSR.new()).mod_amount, 0.12))
	amplitude.parameter.mod_max = 1.0
	amplitude.parameter.base_value = 1.0
	var macro := Model.defaults(amplitude, Model.create("SynthMacroModSource", amplitude, config))
	check("a macro takes from the amplitude", macro.mod_type == InspectorMath.ADDITIVE and macro.mod_amount < 0.0,
			str(macro))

	for filter: String in Model.NO_GAIN:
		var fx: SynthAudioEffect = ClassDB.instantiate(filter)
		if fx.get_parameter("gain") != null:
			check("no gain to modulate on " + filter,
					not Model.accepts({"name": "gain", "owner": fx, "master": false}, "LFO"))
	var bell := {"name": "release", "owner": ResonatorSynthConfiguration.new(), "master": false,
			"parameter": ModulatedParameter.new()}
	var drive := {"name": "drive", "owner": SynthDrumConfiguration.new(), "master": false,
			"parameter": ModulatedParameter.new()}
	check("no envelope on the resonator's release, no note time on a drum's drive", not Model.accepts(bell, "ADSR")
			and Model.accepts(bell, "LFO") and not Model.accepts(drive, "NoteDurationModSource")
			and Model.accepts(drive, "ADSR"))

# A source that goes both ways stays inside the limits wherever the base value sits.
func check_swing() -> void:
	var wrong := PackedStringArray()
	var tried := 0
	for type: String in config_types():
		var config := dressed(type)
		for entry: Dictionary in Model.parameters(config):
			var parameter: ModulatedParameter = entry.parameter
			parameter.source = null
			for source_type: String in Model.source_types():
				if entry.options or not Model.accepts(entry, source_type):
					continue
				for at: float in [0.0, 0.02, 0.25, 0.5, 0.75, 0.98, 1.0, -1.0]:
					var usual := parameter.base_value
					var low := parameter.mod_min
					var high := parameter.mod_max
					if at >= 0.0:
						# Evenly over the octaves of a wide range.
						parameter.base_value = low * pow(high / low, at) if low > 0.0 and high / low >= 100.0 \
								else lerpf(low, high, at)
					var source := Model.create(source_type, entry, config)
					var settings := Model.defaults(entry, source)
					var range := InspectorMath.source_range(source)
					var values := Vector2(1.0 - range.y, 1.0 - range.x) if settings.invert_mod else range
					var both_ways := range.x < 0.0 and range.y > 0.0
					if both_ways:
						tried += 1
						var slack := (high - low) * 0.0001
						for m: float in [values.x, values.y]:
							var value: float = parameter.base_value + m * settings.mod_amount
							if value < low - slack or value > high + slack or settings.mod_amount == 0.0:
								wrong.append("%s on %s at %f: %f" % [source_type, entry.key, parameter.base_value, value])
					parameter.base_value = usual
	check("a source that goes both ways is not cut off at any base", tried > 500 and wrong.is_empty(),
			"%d tried, %d wrong, %s" % [tried, wrong.size(), wrong.slice(0, 8)])
	var config := dressed("VASynthConfiguration")
	var cutoff := entry_of(config, "fx0.cutoff")
	for base: float in [300.0, 1000.0, 5000.0]:
		cutoff.parameter.base_value = base
		var lfo := Model.defaults(cutoff, Model.create("LFO", cutoff, config))
		check("a wobble around %d Hz" % base, lfo.mod_amount >= base * 0.5 and lfo.mod_amount <= base * 0.75
				and not lfo.invert_mod, str(lfo))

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
	var vibrato := Model.defaults(pitch, Model.create("LFO", pitch, config))
	check("a gentle vibrato", vibrato.mod_amount > 0.0 and vibrato.mod_amount <= 0.5, str(vibrato))
	var sweep := Model.defaults(cutoff, ADSR.new())
	check("a sweep of two octaves", is_equal_approx(sweep.mod_amount, 3000.0), str(sweep))
	cutoff.parameter.base_value = 20000.0
	check("downwards from the top", Model.defaults(cutoff, ADSR.new()).mod_amount < 0.0)
	var control := Model.amount_control(cutoff.parameter)
	var semitones := Model.amount_control(pitch.parameter, "pitch")
	check("a fine slider for semitones", semitones.log and absf(Model.from_position(0.55, semitones)) < 0.6,
			str(Model.from_position(0.55, semitones)))
	for key: String in ["output_gain", "feedback", "resonance"]:
		var kinds := {"output_gain": "FoldbackDistortion", "feedback": "DelayEffect", "resonance": "LowPassFilter"}
		var fx: SynthAudioEffect = ClassDB.instantiate(kinds[key])
		var parameter: ModulatedParameter = fx.get_parameter(key)
		parameter.base_value = lerpf(parameter.mod_min, parameter.mod_max, 0.5)
		var entry := {"name": key, "parameter": parameter, "owner": fx, "master": false}
		check("a new source takes from " + key, Model.defaults(entry, ADSR.new()).mod_amount < 0.0)
	var low := {"name": "gain", "parameter": LowPassFilter.new().get_parameter("gain"), "owner": LowPassFilter.new(),
			"master": false}
	var bell := {"name": "brightness", "parameter": ModulatedParameter.new(), "owner": ResonatorSynthConfiguration.new(),
			"master": false}
	check("nothing is offered that does nothing", not Model.accepts(low, "LFO") and not Model.accepts(bell, "ADSR")
			and Model.accepts(bell, "VelocityModSource"))
	var drum := dressed("SynthDrumConfiguration")
	var hit := entry_of(drum, "amplitude")
	var ramp := Model.create("NoteDurationModSource", hit, drum)
	check("note time is quick on a drum", ramp.get("max_time") < 0.5 and Model.defaults(hit, ramp).mod_amount < 0.0)
	hit.parameter.base_value = 0.0
	check("no level follower on a silent amplitude", not Model.accepts(hit, "SynthLevelModSource"))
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

func mouse(at: Vector2, pressed: bool, to: Viewport = root) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.pressed = pressed
	event.position = at
	event.global_position = at
	to.push_input(event, true)

func motion(at: Vector2, by: Vector2 = Vector2.ZERO, to: Viewport = root) -> void:
	var event := InputEventMouseMotion.new()
	event.relative = by
	event.screen_relative = by
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	event.position = at
	event.global_position = at
	to.push_input(event, true)

# The chip of a row dragged onto one of the names that appear, with the mouse. In a viewport
# of its own: a drop goes to what the pointer is over, and a headless window is 64 pixels.
func real_drop(commit: Callable, config: SynthConfiguration, from: ModulatedParameter, to: ModulatedParameter) -> void:
	actions.clear()
	var screen := SubViewport.new()
	screen.size = Vector2i(500, 1200)
	root.add_child(screen)
	var view := View.new(config)
	view.commit = commit
	screen.add_child(view)
	view.size = Vector2(500, 1200)
	screen.notification(Node.NOTIFICATION_VP_MOUSE_ENTER)
	for i in 3:
		await process_frame
	var chip: Button = view.rows.filter(func(r: Row) -> bool: return r.parameter == from)[0].chip
	var start := chip.get_global_rect().get_center()
	mouse(start, true, screen)
	motion(start + Vector2(30.0, 0.0), Vector2(30.0, 0.0), screen)
	for i in 4:
		await process_frame
	var spot: Button = null
	for button: Button in view.drop_targets.get_child(1).get_children():
		if button.text == "Pitch":
			spot = button
	var at := spot.get_global_rect().get_center()
	motion(at, at - start, screen)
	mouse(at, false, screen)
	await process_frame
	await process_frame
	check("a drop on a name copies there", actions == ["Copy LFO"] and to.source is LFO and to.source != from.source
			and not view.drop_targets.visible, "%s %s" % [actions, to.source])
	screen.free()
	if not actions.is_empty():
		history.undo()

func arrows(view: View, parameter: ModulatedParameter) -> void:
	actions.clear()
	await process_frame
	await process_frame
	var spin: SpinBox = view.rows.filter(func(r: Row) -> bool: return r.parameter == parameter)[0].spin
	var kept := parameter.mod_amount
	var arrow := spin.get_global_rect().position + Vector2(spin.size.x - 6.0, spin.size.y * 0.25)
	mouse(arrow, true)
	for i in 6:
		motion(arrow + Vector2(0.0, -10.0 * (i + 1)), Vector2(0.0, -10.0))
	mouse(arrow + Vector2(0.0, -60.0), false)
	check("one undo step per drag of the number's arrows", actions == ["Set amount"] and parameter.mod_amount != kept
			and not spin.get_line_edit().is_editing(), "%s %f" % [actions, parameter.mod_amount])
	history.undo()
	view.refresh()
	actions.clear()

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

	view.add("LFO", pitch)
	var vibrato: Row = view.rows.filter(func(r: Row) -> bool: return r.parameter == pitch)[0]
	check("the pitch row's slider is fine around 0", absf(vibrato.slider.value
			- Model.to_position(pitch.mod_amount, Model.amount_control(pitch, "pitch"))) <= 0.001
			and vibrato.slider.value > 0.52, str(vibrato.slider.value))
	history.undo()
	view.refresh()
	# New rows: let them be laid out before the mouse goes to one.
	await process_frame
	await process_frame
	row = view.rows[1]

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
	# A new source starts without the old one's invert switch, a copy takes its source's.
	var fresh := entry_of(config, "pulse_width")
	fresh.parameter.invert_mod = true
	view.add("ADSR", width)
	check("add clears an old invert", not width.invert_mod)
	history.undo()
	view.refresh()
	check("and undo brings it back", width.invert_mod)
	width.invert_mod = false
	cutoff.invert_mod = true
	view.copy_source(cutoff, width)
	check("a copy keeps invert", width.source != null and width.invert_mod)
	history.undo()
	cutoff.invert_mod = false
	view.refresh()

	# The audition strip listens for this.
	var told := [0]
	var listen := func() -> void: told[0] += 1
	pitch.changed.connect(listen)
	view.add("LFO", pitch)
	check("an edit is told", told[0] > 0)
	pitch.changed.disconnect(listen)
	history.undo()
	view.refresh()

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
	await real_drop(view.commit, config, cutoff, pitch)
	view.refresh()
	await arrows(view, cutoff)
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
	var manager := Manager.new(history)
	view.commit = Undo.record.bind(manager, shared)
	view.fill_add_menu()
	var names := PackedStringArray()
	var submenu := view.add_button.get_popup().get_item_submenu_node(1)
	for i in submenu.item_count:
		names.append(submenu.get_item_text(i))
	var named := "Resonance (Low Pass Filter 1) (in %s)" % OTHER.get_file()
	check("the menu names the file first", named in names, str(names))
	check("and its tooltip says what that means", OTHER in submenu.get_item_tooltip(names.find(named)),
			submenu.get_item_tooltip(names.find(named)))
	view.show_drop_targets(entry.parameter)
	var spots: Array = view.drop_targets.get_child(1).get_children()
	check("so does the name to drop on", spots.any(func(b: Button) -> bool:
			return b.text == named and OTHER in b.tooltip_text), str(spots.map(func(b: Button) -> String: return b.text)))
	view.copy_source(entry.parameter, entry_of(shared, "pitch").parameter)
	check("the step is in the sound's history", manager.context == shared)
	check("a copy from it is independent", entry_of(shared, "pitch").parameter.source != entry.parameter.source
			and entry_of(shared, "pitch").parameter.source.resource_path == "")
	view.free()

	# An effect that is part of another sound's file.
	var borrowed := LowPassFilter.new()
	borrowed.resource_path = "res://b.tres::LowPassFilter_x"
	shared.set("effect_chain", chain_of([borrowed]))
	check("a part of another file is named", Model.external_files(shared, entry_of(shared, "fx0.cutoff"))
			== PackedStringArray(["res://b.tres"]))
	shared.take_over_path("res://b.tres")
	check("a part of the sound's own file is not", Model.external_files(shared, entry_of(shared, "fx0.cutoff")).is_empty())

	var chain := chain_of([LowPassFilter.new()])
	ResourceSaver.save(chain, OTHER)
	chain.take_over_path(OTHER)
	var other := dressed("VASynthConfiguration")
	other.set("effect_chain", chain)
	check("a chain in a file is named", Model.external_files(other, entry_of(other, "fx0.cutoff"))
			== PackedStringArray([OTHER]))

	var lfo := LFO.new()
	ResourceSaver.save(lfo, OTHER)
	lfo.take_over_path(OTHER)
	other = dressed("VASynthConfiguration")
	entry_of(other, "pitch").parameter.source = lfo
	view = view_of(other)
	check("a source in a file is named", view.rows.any(func(r: Row) -> bool:
			return r.find_children("*", "Label", true, false).any(
					func(l: Label) -> bool: return "source from " + OTHER.get_file() in l.text)))
	view.free()

	var curve := Curve.new()
	curve.add_point(Vector2(0.0, 1.0))
	ResourceSaver.save(curve, OTHER)
	curve.take_over_path(OTHER)
	other = dressed("VASynthConfiguration")
	var drawn := SynthCurveModSource.new()
	drawn.curve = curve
	entry_of(other, "pitch").parameter.source = drawn
	view = view_of(other)
	view.copy_source(entry_of(other, "pitch").parameter, entry_of(other, "pulse_width").parameter)
	var twin: SynthCurveModSource = entry_of(other, "pulse_width").parameter.source
	check("a copy takes its own curve", twin.curve != curve and twin.curve.resource_path == ""
			and twin.curve.point_count == 1)
	view.free()
	DirAccess.remove_absolute(OTHER)
	check("imported files are read-only", Model.is_read_only(load("res://icon.svg"), ""))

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
	text = FileAccess.get_file_as_string(DIR + "modulation_view_inspector_plugin.gd")
	check("the section is read-only and follows undo in the editor", "view.read_only = Model.is_read_only(" in text
			and "Refresh.watch(view.refresh)" in text and "Refresh.unwatch(view.refresh)" in text)

func _initialize() -> void:
	check_plugin()
	check_presets()
	check_model()
	check_edges()
	check_layers()
	check_sources()
	check_swing()
	check_landing()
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
