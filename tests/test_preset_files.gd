extends SceneTree
# The preset files under addons/godot_synth/presets: every built-in preset class has
# one and sounds exactly like it, and every file is at the common level.
# A file without a class (a contributed sound) gets the same checks except the comparison.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_preset_files.gd

const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const Audition = preload("res://addons/godot_synth/audition/audition_player.gd")

const ROOT := "res://addons/godot_synth/presets"
const SR := 44100
# Sounds tagged "sustained" are matched by the loudness of a held note, all others
# by the sample peak of a tap. Both are the targets of the cue catalog.
const SUSTAINED_LUFS := -19.0
const SUSTAINED_TOLERANCE_DB := 0.5
const PERCUSSIVE_PEAK_DBFS := -10.0
# The noise oscillator is random: the median of this many taps moves by about 0.3 dB.
const PERCUSSIVE_TOLERANCE_DB := 1.0
const HITS := 41
# Below the target as their classes are: headroom_db can only turn a sound down.
const QUIET: Array[String] = ["laser_beam", "ui_error", "wind"]

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func preset_classes() -> Array[String]:
	var found: Array[String] = []
	for base: String in ["VASynthPreset", "ResonatorSynthPreset", "SynthDrumPreset", "SynthFormantPreset"]:
		for type: String in ClassDB.get_inheriters_from_class(base):
			# The plain default is what a new configuration holds, not a sound to pick.
			if type != "VADefaultPreset":
				found.append(type)
	found.sort()
	return found

func preset_files() -> Array[String]:
	var found: Array[String] = []
	for folder: String in DirAccess.get_directories_at(ROOT):
		for file: String in DirAccess.get_files_at(ROOT.path_join(folder)):
			if file.ends_with(".tres"):
				found.append(ROOT.path_join(folder).path_join(file))
	found.sort()
	return found

func from_class(type: String) -> SynthConfiguration:
	var config: SynthConfiguration
	if ClassDB.is_parent_class(type, "SynthDrumPreset"):
		config = SynthDrumConfiguration.new()
	elif ClassDB.is_parent_class(type, "SynthFormantPreset"):
		config = SynthFormantConfiguration.new()
	elif ClassDB.is_parent_class(type, "ResonatorSynthPreset"):
		config = ResonatorSynthConfiguration.new()
	else:
		config = VASynthConfiguration.new()
	config.set("preset", ClassDB.instantiate(type))
	return config

# A hash of two renders: a long note, and another note and velocity released early.
func fingerprint(config: SynthConfiguration, note: int) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(SynthOfflineRenderer.render_note_stereo(config, note, 1.0, 4.0, 2.5).to_byte_array())
	hashing.update(SynthOfflineRenderer.render_note_stereo(config, note + 7, 0.5, 0.6, 0.1).to_byte_array())
	return hashing.finish().hex_encode()

# The noise oscillator draws from one random sequence per process. Two fresh
# processes that render the same sounds in the same order get the same noise, so
# the classes are rendered here and the files in the test itself.
func render_classes(out_path: String) -> void:
	var prints := {}
	for entry: Array in comparisons():
		var config := from_class(entry[0])
		prints[entry[0]] = fingerprint(config, entry[2])
	var file := FileAccess.open(out_path, FileAccess.WRITE)
	file.store_var(prints)
	file.close()

# [class, file, note] of every class that has exactly one file.
func comparisons() -> Array[Array]:
	var found: Array[Array] = []
	var files := preset_files()
	for type: String in preset_classes():
		var wanted := type.trim_prefix("Synth").trim_suffix("Preset").to_snake_case() + ".tres"
		var matches := files.filter(func(path: String) -> bool: return path.get_file() == wanted)
		if matches.size() == 1:
			found.append([type, matches[0], int(load(matches[0]).get_meta("synth_note", 60))])
	return found

func check_identical() -> void:
	var list := comparisons()
	for type: String in preset_classes():
		check("one file for " + type, list.any(func(e: Array) -> bool: return e[0] == type),
				"add it to tools/write_preset_files.gd and run tools/write_preset_files.sh")

	var out_path := OS.get_temp_dir().path_join("godot_synth_presets_%d.bin" % OS.get_process_id())
	var project := ProjectSettings.globalize_path("res://")
	var output: Array = []
	var code := OS.execute(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy",
			"--path", project, "-s", project.path_join("../tests/test_preset_files.gd").simplify_path(),
			"--", "--classes", out_path], output, true)
	var file := FileAccess.open(out_path, FileAccess.READ)
	check("the classes rendered", code == 0 and file != null, "exit %d %s" % [code, output])
	if file == null:
		return
	var expected: Dictionary = file.get_var()
	file.close()
	DirAccess.remove_absolute(out_path)

	for entry: Array in list:
		var saved: SynthConfiguration = load(entry[1])
		var copy: SynthConfiguration = saved.duplicate(true)
		copy.headroom_db = 0.0
		var name: String = entry[1].get_file()
		check(name + " sounds like " + entry[0], fingerprint(copy, entry[2]) == expected.get(entry[0]),
				"the samples differ; run tools/write_preset_files.sh (noisy sounds listed "
				+ "after the first difference may only be out of step with it)")
		var made := from_class(entry[0])
		var differing: Array[String] = []
		for property: String in ["soft_clip", "output_bus", "mod_update_rate", "reset_phase_on_note"]:
			if saved.get(property) != made.get(property):
				differing.append(property)
		check(name + " has the class's settings", saved.get_class() == made.get_class() and differing.is_empty(),
				"%s %s" % [saved.get_class(), differing])

func median_tap_peak(config: SynthConfiguration, note: int) -> float:
	var peaks: Array[float] = []
	for k in HITS:
		var peak := 0.0
		for v in SynthOfflineRenderer.render_note_stereo(config, note, 1.0, 0.8, 0.25):
			peak = maxf(peak, maxf(absf(v.x), absf(v.y)))
		peaks.append(linear_to_db(maxf(peak, 1.0e-9)))
	peaks.sort()
	return peaks[HITS / 2]

# The editor writes a "parameters" block beside the *_modulation properties. It
# saves a file again with every scene that uses it, so a file without the block
# would change although nobody touched the sound.
func check_as_saved(name: String, text: String, config: SynthConfiguration) -> void:
	var pattern := RegEx.create_from_string("\\nparameters = \\{[^{}]*\\}")
	var layered := config as SynthLayeredConfiguration
	if layered != null:
		# Each layer's sound has the block, the layered one has no parameters.
		var sounds := layered.layers.map(func(layer: SynthLayer) -> int: return layer.configuration.get_instance_id())
		var distinct := {}
		for id: int in sounds:
			distinct[id] = true
		check(name + " is as the editor saves it", pattern.search_all(text).size() == distinct.size(), "save it from the editor")
		return
	var drum_kit := config as SynthDrumKitConfiguration
	if drum_kit != null:
		var drums := {}
		for piece: SynthDrumKitPiece in drum_kit.pieces:
			drums[piece.configuration.get_instance_id()] = true
		check(name + " is as the editor saves it", pattern.search_all(text).size() == drums.size(), "save it from the editor")
		return
	var block := pattern.search(text)
	var missing: Array[String] = []
	for parameter: String in config.get_parameters():
		if block == null or not block.get_string().contains("\"%s\": SubResource(" % parameter):
			missing.append(parameter)
	check(name + " is as the editor saves it", block != null and missing.is_empty(),
			"save it from the editor; missing from parameters: %s" % [missing])

func check_uids(files: Array[String]) -> void:
	var owners := {} # uid -> file
	var shared: Array[String] = []
	var regex := RegEx.create_from_string("uid=\"(uid://[a-z0-9]+)\"")
	for path: String in files:
		var found := regex.search(FileAccess.get_file_as_string(path).get_slice("\n", 0))
		if found == null:
			continue # reported by the file's own check
		var uid := found.get_string(1)
		if owners.has(uid):
			shared.append("%s and %s" % [owners[uid], path.get_file()])
		owners[uid] = path.get_file()
	check("every file has its own uid", shared.is_empty(), "the same uid in %s" % [shared])

func check_file(path: String) -> void:
	var name := path.get_file()
	var text := FileAccess.get_file_as_string(path)
	check(name + " has a uid", text.get_slice("\n", 0).contains("uid=\"uid://")
			and ResourceLoader.get_resource_uid(path) != ResourceUID.INVALID_ID, text.get_slice("\n", 0))
	check(name + " is self-contained", not text.contains("[ext_resource"), "it refers to another file")
	var config := load(path) as SynthConfiguration
	check(name + " loads", config != null and config.create_engine() != null)
	if config == null:
		return
	check_as_saved(name, text, config)
	var note: Variant = config.get_meta("synth_note", -1)
	var tags: Variant = config.get_meta("synth_tags", PackedStringArray())
	check(name + " has a note and tags", note is int and note >= 0 and note <= 127
			and tags is PackedStringArray and not tags.is_empty(), "%s %s" % [note, tags])
	if not (note is int and tags is PackedStringArray):
		return

	var sustained: bool = tags.has("sustained")
	var level: float
	var target := SUSTAINED_LUFS if sustained else PERCUSSIVE_PEAK_DBFS
	var tolerance := SUSTAINED_TOLERANCE_DB if sustained else PERCUSSIVE_TOLERANCE_DB
	if sustained:
		var frames := SynthOfflineRenderer.render_note_stereo(config, note, 1.0, 5.0, 3.0)
		level = Analysis.analyze(frames, SR, []).total.lufs
	else:
		level = median_tap_peak(config, note)
	var measured := "%.2f %s with headroom_db %.1f, target %.1f" % [level,
			"LUFS" if sustained else "dBFS peak", config.headroom_db, target]
	if QUIET.has(path.get_file().get_basename()):
		check(name + " is quiet and not turned down", config.headroom_db == 0.0 and level < target, measured)
	else:
		check(name + " is at the common level", absf(level - target) <= tolerance,
				measured + ", needs headroom_db %.1f" % maxf(config.headroom_db + level - target, 0.0))

# The catalog's instruments are the same sounds: one level for both.
func check_catalog_levels() -> void:
	var catalog = CatalogScript.load_default()
	for entry: Array in comparisons():
		for instrument: String in catalog.instrument_names():
			if catalog.preset_name(instrument) == entry[0]:
				var config: SynthConfiguration = load(entry[1])
				check(entry[1].get_file() + " matches the trim of " + instrument,
						is_equal_approx(config.headroom_db, -catalog.trim_db(instrument)),
						"%.1f and %.1f" % [config.headroom_db, catalog.trim_db(instrument)])

func check_use() -> void:
	var player := AudioSynthPlayer.new()
	var hint := ""
	for property: Dictionary in player.get_property_list():
		if property.name == "configuration":
			hint = property.hint_string
	player.free()
	# What the inspector accepts when a file is dropped on the slot.
	check("the player's slot takes a preset file", hint == "SynthConfiguration", hint)

	var audition := Audition.new()
	var bass: SynthConfiguration = load(ROOT.path_join("synth/bass.tres"))
	var plain := VASynthConfiguration.new()
	audition.activate(plain)
	audition.note_on("key", 67, 0.8)
	audition.note_off("key")
	audition.activate(bass)
	check("the audition strip starts at the file's note", audition.last_note == 36, str(audition.last_note))
	audition.activate(plain)
	check("a sound without a note gets the one played before", audition.last_note == 67, str(audition.last_note))
	# The inspector lets go of one sound before it shows the next.
	audition.activate(bass)
	audition.clear()
	audition.activate(VASynthConfiguration.new())
	check("also after the strip was closed", audition.last_note == 67, str(audition.last_note))
	audition.clear()
	audition.free()

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "--classes":
		render_classes(args[1])
		quit(0)
		return
	# First, while the random sequence is where the other process starts.
	check_identical()
	var files := preset_files()
	check("preset files found", files.size() >= preset_classes().size(), str(files.size()))
	for path: String in files:
		check_file(path)
	check_uids(files)
	check_catalog_levels()
	check_use()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
