extends SceneTree
# Small defects the class reference used to list as known issues.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_known_issues.gd

const PATH := "user://test_known_issues"

# Parameters whose property is narrower than the parameter's mod range, because
# the property's setter is.
const NARROWER := {"NotchFilter.bandwidth": Vector2(0.1, 1.0)}
const CHOICES := {
	"FuzzDistortion.fuzz_type": "Classic,Modern,Octave,Gated",
	"RectifierDistortion.mode": "Half Wave,Full Wave,Asymmetric",
	"CombFilterDelay.polarity": "Positive,Negative",
}

var failures: Array[String] = []
var events: Array = []

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func property_info(object: Object, name: String) -> Dictionary:
	for info in object.get_property_list():
		if info.name == name:
			return info
	return {}

func save_and_load(resource: Resource, extension := "tres") -> Resource:
	var path := PATH + "." + extension
	if ResourceSaver.save(resource, path) != OK:
		return null
	var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	DirAccess.remove_absolute(path)
	return loaded

# Every float setting of an effect that has a parameter behind it offers that
# parameter's range, whatever effect it is.
func test_inspector_ranges() -> void:
	var seen := 0
	for cls: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if not ClassDB.can_instantiate(cls):
			continue
		var effect: Object = ClassDB.instantiate(cls)
		for info: Dictionary in effect.get_property_list():
			var setting: String = info.name
			var parameter: ModulatedParameter = effect.get_parameter(setting.trim_suffix("_base_value"))
			if parameter == null or info.type not in [TYPE_FLOAT, TYPE_INT]:
				continue
			var key := cls + "." + setting
			seen += 1
			if CHOICES.has(key):
				check(key + " is a choice", info.type == TYPE_INT and info.hint == PROPERTY_HINT_ENUM and info.hint_string == CHOICES[key],
						"%d %d '%s'" % [info.type, info.hint, info.hint_string])
				continue
			var parts: PackedStringArray = info.hint_string.split(",")
			var want: Vector2 = NARROWER.get(key, Vector2(parameter.mod_min, parameter.mod_max))
			check(key + " range", info.hint == PROPERTY_HINT_RANGE and parts.size() >= 3
					and is_equal_approx(float(parts[0]), want.x) and is_equal_approx(float(parts[1]), want.y) and float(parts[2]) > 0.0,
					"'%s', parameter %s" % [info.hint_string, want])
	check("the range checks found the settings", seen > 60, str(seen))

	var rectifier := RectifierDistortion.new()
	rectifier.mode = 2.0
	var loaded: RectifierDistortion = save_and_load(rectifier)
	check("a choice keeps its value through save and load", loaded.mode == 2.0 and typeof(loaded.mode) == TYPE_FLOAT, str(loaded.mode))
	var clip := ClipDistortion.new()
	clip.output_gain = 1.4
	check("a level above 1 loads", is_equal_approx((save_and_load(clip) as ClipDistortion).output_gain, 1.4))

	for row: Array in [[ADSR.new(), "attack", "suffix:s"], [LFO.new(), "rate", "suffix:Hz"], [KeyboardTrackingModSource.new(), "note_range", "suffix:semitones"]]:
		var hint: String = property_info(row[0], row[1]).hint_string
		check("%s has its unit" % row[1], hint.ends_with(row[2]), hint)

	var config := VASynthConfiguration.new()
	var rates: String = property_info(config, "mod_update_rate").hint_string
	check("mod_update_rate offers numbers, not positions", rates == "1:1,2:2,4:4,8:8,16:16", rates)

func test_new_configuration() -> void:
	var config := VASynthConfiguration.new()
	check("new() has the default parameters", config.waveform_modulation != null and config.amplitude_modulation != null
			and config.pitch_modulation != null and config.pulse_width_modulation != null and config.amplitude_modulation.source is ADSR)
	check("new() remembers no preset", config.preset == null)
	var peak := 0.0
	for sample in SynthOfflineRenderer.new().render_note(config, 69, 1.0, 0.3, 0.2, 44100.0, 512):
		peak = maxf(peak, absf(sample))
	check("new() makes a sound", peak > 0.1, str(peak))

	var preset := LaserBeamPreset.new()
	config.preset = preset
	check("the assigned preset reads back", config.preset == preset)
	for extension: String in ["tres", "res"]:
		var loaded: VASynthConfiguration = save_and_load(config, extension)
		check("the preset is not saved (%s)" % extension, loaded.preset == null)

# The base values the .tres file of a configuration has a line for.
func saved_numbers(config: VASynthConfiguration) -> Array[String]:
	var path := PATH + "_numbers.tres"
	ResourceSaver.save(config, path)
	var numbers: Array[String] = []
	for line in FileAccess.get_file_as_string(path).get_slice("[resource]", 1).split("\n"):
		var name := line.get_slice(" = ", 0)
		if name in ["waveform", "amplitude", "pitch", "pulse_width"]:
			numbers.append(name)
	DirAccess.remove_absolute(path)
	return numbers

# What a file leaves out stays out, as it did when new() had no parameters.
func test_partial_configuration() -> void:
	var early := VASynthConfiguration.new()
	early.pitch = -5.0
	early.pulse_width = 0.25
	early.bottom_waveform = 3
	check("base values set first are kept", early.pitch == -5.0 and early.pulse_width == 0.25 and early.bottom_waveform == 3
			and early.amplitude_modulation != null, "%f %f" % [early.pitch, early.pulse_width])

	var partial := VASynthConfiguration.new()
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -24.0
	pitch.mod_max = 24.0
	pitch.base_value = -5.0
	partial.pitch_modulation = pitch
	check("an assigned modulation leaves the others out", partial.get_parameters().keys() == ["pitch"], str(partial.get_parameters().keys()))
	check("duplicate() leaves them out", (partial.duplicate() as VASynthConfiguration).amplitude_modulation == null)
	for extension: String in ["tres", "res"]:
		var loaded: VASynthConfiguration = save_and_load(partial, extension)
		check("load leaves them out (%s)" % extension, loaded.amplitude_modulation == null and loaded.waveform_modulation == null
				and loaded.pitch == -5.0, str(loaded.get_parameters().keys()))

	# The editor fills in what a file leaves out, so a number saved for a missing
	# parameter would change the sound there.
	var bass := VASynthConfiguration.new()
	bass.preset = BassPreset.new()
	check("BassPreset without a pulse width saves none", bass.pulse_width_modulation == null and not "pulse_width" in saved_numbers(bass),
			str(saved_numbers(bass)))
	check("a pitch-only configuration saves no other number", saved_numbers(partial) == ["pitch"], str(saved_numbers(partial)))

	# A file as an earlier version wrote it from a script: no line at all for a
	# parameter it did not have.
	var path := PATH + "_old.tres"
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("""[gd_resource type="VASynthConfiguration" format=3]

[sub_resource type="ModulatedParameter" id="p"]
base_value = 2.0
mod_min = -24.0
mod_max = 24.0

[resource]
pitch_modulation = SubResource("p")
""")
	file.close()
	for mode: int in [ResourceLoader.CACHE_MODE_IGNORE, ResourceLoader.CACHE_MODE_REUSE]:
		var old: VASynthConfiguration = ResourceLoader.load(path, "", mode)
		check("an old file gets no extra parameters (cache mode %d)" % mode, old.get_parameters().keys() == ["pitch"] and old.pitch == 2.0,
				str(old.get_parameters().keys()))
	DirAccess.remove_absolute(path)

func test_bpm() -> void:
	var manager := BPMManager.new()
	manager.bpm_event_trigger.connect(func(event: BPMEvent) -> void:
		events.append([event.subdivision, event.beat_count, event.event_time, event.delta_time, manager.bpm]))
	root.add_child(manager)
	manager.start(1200.0)
	await create_timer(0.3).timeout
	var before := events.size()
	manager.bpm = 900.0
	await create_timer(0.3).timeout
	var slower := events.size()
	manager.bpm = 2400.0
	await create_timer(0.3).timeout
	manager.stop()
	check("events at every tempo", before > 0 and slower > before and events.size() > slower, "%d %d %d" % [before, slower, events.size()])

	var last := {}
	var counts_ok := true
	var times_ok := true
	var detail := ""
	for event: Array in events:
		var subdivision: int = event[0]
		var previous: Array = last.get(subdivision, [0, 0, 0.0, 0.0, 0.0])
		if event[1] != previous[1] + 1:
			counts_ok = false
			detail = "subdivision %d: %d after %d" % [subdivision, event[1], previous[1]]
		# Between two events: a whole interval, or between the old and the new one.
		var gap: float = event[2] - previous[2]
		var low: float = event[3] if previous[1] == 0 else minf(previous[3], event[3])
		var high: float = event[3] if previous[1] == 0 else maxf(previous[3], event[3])
		if gap < low - 1.0e-6 or gap > high + 1.0e-6:
			times_ok = false
			detail = "subdivision %d beat %d: gap %f, intervals %f..%f" % [subdivision, event[1], gap, low, high]
		last[subdivision] = event
	check("a tempo change repeats and loses no beat", counts_ok, detail)
	check("a tempo change takes effect from that moment", times_ok, detail)

	# From the signal's receiver, too.
	events.clear()
	manager.bpm_event_trigger.connect(func(event: BPMEvent) -> void:
		if event.subdivision == BPMEvent.QUARTER and event.beat_count == 3:
			manager.bpm = 600.0)
	manager.start(1200.0)
	await create_timer(0.5).timeout
	var counts := {}
	var ordered := true
	for event: Array in events:
		ordered = ordered and event[1] == counts.get(event[0], 0) + 1
		counts[event[0]] = event[1]
	check("a change from the signal keeps the count", ordered and counts.get(BPMEvent.QUARTER, 0) > 3 and manager.bpm == 600.0, str(counts))
	manager.queue_free()

func test_filter_types() -> void:
	var shelf := ShelfFilter.new()
	shelf.set_high_shelf()
	var loaded: ShelfFilter = save_and_load(shelf)
	check("a high shelf is saved", not loaded.is_low_shelf() and loaded.shelf_type == 1)
	check("a low shelf stays the default", (save_and_load(ShelfFilter.new()) as ShelfFilter).is_low_shelf())
	check("duplicate() keeps a high shelf", not (shelf.duplicate() as ShelfFilter).is_low_shelf())

	var steiner := SteinerParkerFilter.new()
	steiner.filter_type = 1
	check("the Steiner-Parker type is saved", (save_and_load(steiner) as SteinerParkerFilter).filter_type == 1)
	check("duplicate() keeps the Steiner-Parker type", (steiner.duplicate() as SteinerParkerFilter).filter_type == 1)

	# The copy a voice would run passes a constant only as a low pass.
	var context := SynthNoteContext.new()
	var out := [0.0, 0.0]
	for type in 2:
		steiner.filter_type = type
		var chain := EffectChain.new()
		chain.add_effect(steiner.duplicate())
		for i in 4410:
			out[type] = chain.process_sample(0.5, context)
	check("the type is heard", absf(out[0] - 0.5) < 0.01 and absf(out[1]) < 0.01, str(out))

func test_wave_cache() -> void:
	var cache := WaveHelperCache.new()
	cache.initialize(16, 0.01)
	cache.get_sample(0.9, 0, 0.5)
	cache.initialize(4096, 0.01)
	var value := cache.get_sample(0.9, 0, 0.5)
	check("a new resolution rebuilds the tables", absf(value - sin(TAU * 0.9)) < 0.01, str(value))
	cache.initialize(0, 0.01)
	cache.initialize(4096, 0.0)
	value = cache.get_sample(0.9, 0, 0.5)
	check("a resolution or step of 0 is refused", absf(value - sin(TAU * 0.9)) < 0.01, str(value))

func test_note_states() -> void:
	var names := ["NOTE_STATE_READY", "NOTE_STATE_ACTIVE", "NOTE_STATE_RELEASING", "NOTE_STATE_RELEASED", "NOTE_STATE_FINISHED"]
	var ok := true
	for i in names.size():
		ok = ok and ClassDB.class_has_integer_constant("SynthNoteContext", names[i]) \
				and ClassDB.class_get_integer_constant("SynthNoteContext", names[i]) == i
	check("note states have named constants", ok)

func test_extra_parameters() -> void:
	var effect := DelayEffect.new()
	var parameter := ModulatedParameter.new()
	parameter.base_value = 0.25
	effect.set_parameter("mine", parameter)
	for extension: String in ["tres", "res"]:
		var loaded: DelayEffect = save_and_load(effect, extension)
		var back := loaded.get_parameter("mine")
		check("a parameter of one's own name is saved (%s)" % extension, back != null and back.base_value == 0.25, str(back))
	check("only that one is stored separately", effect.extra_parameters.keys() == ["mine"], str(effect.extra_parameters.keys()))
	for cls: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if ClassDB.can_instantiate(cls):
			var fresh: Object = ClassDB.instantiate(cls)
			if not fresh.extra_parameters.is_empty():
				check(cls + " has no extra parameters", false, str(fresh.extra_parameters.keys()))
	var path := PATH + "_plain.tres"
	ResourceSaver.save(DelayEffect.new(), path)
	check("a plain effect saves as before", not FileAccess.get_file_as_string(path).contains("extra_parameters"))
	DirAccess.remove_absolute(path)

# Held notes into a full pool take the voices in turn, not the first one again
# and again.
func test_offline_stealing() -> void:
	var config := VASynthConfiguration.new()
	config.preset = VADefaultPreset.new()
	var adsr: ADSR = config.amplitude_modulation.source
	adsr.sustain_level = 1.0
	var mixer := SynthOfflineMixer.new()
	mixer.init(44100)
	var track := mixer.add_track(config, 2)
	for i in 4:
		mixer.schedule_note(track, 40.0 + 12.0 * i, 1.0, i * 4410, -1)
	var audio := mixer.render(6 * 4410)
	var left := PackedFloat32Array()
	for frame in audio:
		left.append(frame.x)
	# Voices taken in turn leave the last two notes (64 and 76) sounding.
	var from := 5 * 4410
	for row: Array in [[40.0, false], [52.0, false], [64.0, true], [76.0, true]]:
		var level := tone_level(left, from, 4410, 440.0 * pow(2.0, (row[0] - 69.0) / 12.0))
		check("held note %d %s" % [row[0], "sounds on" if row[1] else "was taken"], (level > 0.05) == row[1], str(level))

func tone_level(samples: PackedFloat32Array, from: int, length: int, frequency: float) -> float:
	var re := 0.0
	var im := 0.0
	for i in length:
		var window := 0.5 - 0.5 * cos(TAU * i / length)
		var angle := TAU * frequency * i / 44100.0
		re += samples[from + i] * window * cos(angle)
		im += samples[from + i] * window * sin(angle)
	return 4.0 * sqrt(re * re + im * im) / length

func _initialize() -> void:
	run()

func run() -> void:
	test_inspector_ranges()
	test_new_configuration()
	test_partial_configuration()
	test_filter_types()
	test_wave_cache()
	test_note_states()
	test_extra_parameters()
	test_offline_stealing()
	await test_bpm()
	quit(1 if failures.size() > 0 else 0)
