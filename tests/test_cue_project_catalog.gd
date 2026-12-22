extends SceneTree
# A project's own cue catalog: saved patches as instruments ("config"), merged over the default one.
# Writes its patches and catalogs to res://_tmp_cue_project_catalog/ and removes them again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_project_catalog.gd

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")
const PromptScript = preload("res://addons/godot_synth/cue/cue_prompt.gd")

const DIR := "res://_tmp_cue_project_catalog"
const PATCH := DIR + "/patch.tres"
const CHAIN := DIR + "/chain.tres"
const BELL := DIR + "/bell.tres"
const CATALOG := DIR + "/catalog.json"
const RATE := 44100

var failures: Array[String] = []
var _setting_before: Variant = null
var _had_setting := false

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func codes(ds: Array) -> Array:
	var out: Array = []
	for d: Dictionary in ds:
		out.append(d["code"])
	return out

func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()

func write_catalog(instruments: Dictionary, path: String = CATALOG) -> void:
	write(path, JSON.stringify({"version": 1, "instruments": instruments}, "\t"))

func use_project_catalog(path: String) -> void:
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, path)

func remove_dir() -> void:
	if not DirAccess.dir_exists_absolute(DIR):
		return
	for name: String in DirAccess.get_files_at(DIR):
		DirAccess.remove_absolute(DIR.path_join(name))
	DirAccess.remove_absolute(DIR)

# A pad patch of one's own: other waveforms, its own envelope, headroom and both effect chains.
func make_patches() -> String:
	DirAccess.make_dir_recursive_absolute(DIR)
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(PadSynthPreset.new())
	cfg.bottom_waveform = 3
	cfg.middle_waveform = 3
	var envelope: ADSR = cfg.amplitude_modulation.source
	envelope.attack = 0.01
	cfg.headroom_db = 3.0
	var delay := DelayEffect.new()
	var master := EffectChain.new()
	master.add_effect(delay)
	cfg.master_effect_chain = master
	ResourceSaver.save(cfg.effect_chain, CHAIN)
	cfg.effect_chain = ResourceLoader.load(CHAIN)
	ResourceSaver.save(cfg, PATCH)
	var id := ResourceUID.create_id()
	ResourceSaver.set_uid(PATCH, id)
	ResourceUID.add_id(id, PATCH)

	var bell := ResonatorSynthConfiguration.new()
	ResourceSaver.save(bell, BELL)
	return ResourceUID.id_to_text(id)

func render(source: String, catalog: CueCatalog, cycles: float = 2.0) -> PackedVector2Array:
	var result: Dictionary = RendererScript.render(source, {"duration_cycles": cycles, "tail_sec": 0.5, "sample_rate": RATE}, catalog)
	if not bool(result["ok"]):
		print("FAIL render: ", result["diagnostics"])
		failures.append("render")
	return result["frames"]

func energy(frames: PackedVector2Array, from: int = 0, to: int = -1) -> float:
	var sum := 0.0
	for i in range(from, frames.size() if to < 0 else mini(to, frames.size())):
		sum += frames[i].x * frames[i].x + frames[i].y * frames[i].y
	return sum

# Energy of the difference of two renders, relative to the first.
func difference(a: PackedVector2Array, b: PackedVector2Array) -> float:
	var sum := 0.0
	for i in mini(a.size(), b.size()):
		sum += (a[i] - b[i]).length_squared()
	return sum / maxf(energy(a), 1e-12)

# The loudest pitch within 200 cents of hz in the first half second, in cents from hz.
func peak_cents(frames: PackedVector2Array, hz: float) -> int:
	var best := 0.0
	var at := 0
	for cents in range(-200, 201, 5):
		var w := TAU * hz * pow(2.0, cents / 1200.0) / RATE
		var c := 2.0 * cos(w)
		var s1 := 0.0
		var s2 := 0.0
		for i in mini(RATE / 2, frames.size()):
			var s0 := frames[i].x + c * s1 - s2
			s2 = s1
			s1 = s0
		var power := s1 * s1 + s2 * s2 - c * s1 * s2
		if power > best:
			best = power
			at = cents
	return at

# Everything a patch holds that the cue could reach.
func snapshot(cfg: SynthConfiguration) -> String:
	var values: Array = [cfg.headroom_db, cfg.output_bus]
	var parameters := cfg.get_parameters()
	for name: String in parameters:
		var p: ModulatedParameter = parameters[name]
		values.append([name, p.base_value, p.mod_amount])
	for chain: EffectChain in [cfg.get_effect_chain(), cfg.master_effect_chain]:
		for effect: SynthAudioEffect in chain.get_effects():
			for property: Dictionary in effect.get_property_list():
				var value: Variant = effect.get(property["name"])
				if value is ModulatedParameter:
					values.append([effect.get_class(), property["name"], (value as ModulatedParameter).base_value])
	return str(values)

func _initialize() -> void:
	_had_setting = ProjectSettings.has_setting(CatalogScript.PROJECT_SETTING)
	_setting_before = ProjectSettings.get_setting(CatalogScript.PROJECT_SETTING) if _had_setting else null
	remove_dir()
	_run()
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, _setting_before if _had_setting else null)
	remove_dir()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _run() -> void:
	var uid := make_patches()
	var plain := CatalogScript.load_default()

	# 1. Nothing changes with the setting empty.
	use_project_catalog("")
	var empty := CatalogScript.load_project()
	check("empty setting: the default catalog", empty.errors.is_empty() and empty.to_prompt_table() == plain.to_prompt_table(), empty.to_prompt_table())
	check("empty setting: a patch name is unknown", not CheckerScript.default_catalog().has("mine"))

	# 2. Merge and replace.
	write_catalog({
		"mine": {"config": PATCH, "role": "pad", "description": "Mine.",
				"controls": {"lpf": {"target": "fx0.cutoff", "lo": 20, "hi": 20000},
				"lpq": {"target": "fx0.resonance", "lo": 0, "hi": 1}}},
		"byuid": {"config": uid},
		"bell": {"config": BELL, "trim_db": -6, "controls": {
				"decay": {"target": "decay", "lo": 0.05, "hi": 10.0}}},
		"lead": {"config": PATCH},
	})
	use_project_catalog(CATALOG)
	var cat := CatalogScript.load_project()
	check("project catalog loads", cat.errors.is_empty() and cat.validate_presets().is_empty(), str(cat.errors) + str(cat.validate_presets()))
	check("new names are added", cat.has_instrument("mine") and cat.has_instrument("bell") and cat.has_instrument("bass"), str(cat.instrument_names()))
	check("a replaced name is replaced as a whole", cat.config_path("lead") == PATCH and cat.role("lead") == ""
			and cat.control_names("lead").is_empty() and cat.polyphony("lead") == 4 and cat.default_note("lead") == 60
			and cat.trim_db("lead") == 0.0, str(cat.control_names("lead")))
	check("an untouched default stays", cat.control_names("bass") == plain.control_names("bass") and cat.trim_db("bass") == plain.trim_db("bass"))
	check("load_default ignores the project", not CatalogScript.load_default().has_instrument("mine"))
	check("checker uses the project catalog", CheckerScript.default_catalog().has("mine"))
	var cue_file := DIR + "/uses.cue"
	write(cue_file, "state a:\n  s(\"mine\")\n")
	check("checker run uses it", CheckerScript.run(PackedStringArray([cue_file]))["exit_code"] == 0)
	var editor_lines: PackedStringArray = EditorCheckScript.new().check_paths(PackedStringArray([cue_file]))
	check("check on save uses it", editor_lines.is_empty(), str(editor_lines))
	var prompt: Dictionary = PromptScript.build("a tune")
	check("prompt table lists it", "\nmine | pad |" in String(prompt["system"]), String(prompt["error"]))
	var wav := DIR + "/out.wav"
	var cli: Dictionary = RendererScript.run(PackedStringArray([cue_file, "--out", wav, "--analysis", DIR + "/report.json"]))
	check("renderer command line uses it", cli["exit_code"] == 0, str(cli))

	# 3. The patch plays, and differs from the built-in pad.
	var note := "tempo 120\nstate a:\n  s(\"%s\")\n"
	var mine := render(note % "mine", cat)
	var pad := render(note % "pad", cat)
	check("own patch is audible", energy(mine) > 1.0, str(energy(mine)))
	check("own patch differs from the default pad", difference(mine, pad) > 0.1, str(difference(mine, pad)))
	check("uid path plays the same patch", difference(render(note % "byuid", cat), mine) < 0.0001)
	check("replaced lead plays the patch", difference(render(note % "lead", cat), mine) < 0.0001
			and difference(render(note % "lead", plain), mine) > 0.1)

	# 4. Headroom: trim_db adds to the patch's own, inside the property's range.
	var bell_own: float = (load(BELL) as SynthConfiguration).headroom_db
	check("trim adds to the patch's headroom", is_equal_approx(cat.create_configuration("bell").headroom_db, bell_own + 6.0),
			str(cat.create_configuration("bell").headroom_db))
	write_catalog({"a": {"config": PATCH, "trim_db": -2}, "b": {"config": PATCH, "trim_db": -23}}, DIR + "/trim.json")
	var trims := CatalogScript.load_file(DIR + "/trim.json")
	check("patch headroom is kept", is_equal_approx(trims.create_configuration("a").headroom_db, 5.0), str(trims.create_configuration("a").headroom_db))
	check("headroom stops at 24 dB", is_equal_approx(trims.create_configuration("b").headroom_db, 24.0), str(trims.create_configuration("b").headroom_db))

	# 5. Each configuration is a copy of its own, sharing nothing with the saved resource.
	var saved: SynthConfiguration = load(PATCH)
	var bytes := FileAccess.get_file_as_bytes(PATCH) + FileAccess.get_file_as_bytes(CHAIN)
	var before := snapshot(saved)
	var one := cat.create_configuration("mine")
	var two := cat.create_configuration("mine")
	var objects := func(c: SynthConfiguration) -> Array:
		var amplitude: ModulatedParameter = c.get_parameters()["amplitude"]
		var filter: SynthAudioEffect = c.get_effect_chain().get_effects()[0]
		return [c, amplitude, amplitude.source, c.get_effect_chain(), filter, filter.get("cutoff_parameter"),
				c.master_effect_chain, c.master_effect_chain.get_effects()[0]]
	var shared := 0
	var first: Array = objects.call(one)
	for other: SynthConfiguration in [two, saved]:
		var second: Array = objects.call(other)
		for i in first.size():
			if first[i] == null or first[i] == second[i]:
				shared += 1
	check("no object is shared, down to the modulation sources and master chain", shared == 0, str(shared))

	# 6. A cue with controls and binds leaves the saved patch and other players alone.
	var source := "param p 0..1 = 0\nstate a:\n  s(\"mine\").lpf(200)\nstate b:\n  s(\"mine\")\nbind mine.lpq <- p 0.1..0.9\n"
	var player = PlayerScript.new()
	var loaded: Array = player.load_source(source)
	check("CuePlayer loads the project's instrument", player.is_loaded(), str(loaded))
	if not player.is_loaded():
		player.free()
		return
	var a: AudioSynthPlayer = player.players["a/mine"]
	var b: AudioSynthPlayer = player.players["b/mine"]
	check("two players, two configurations", a.configuration != b.configuration and a.configuration != saved)
	var untouched := snapshot(b.configuration)
	a.set_parameter("fx0.cutoff", 321.0)
	a.configuration.get_parameters()["amplitude"].source.attack = 1.25
	check("changing one player leaves the other", snapshot(b.configuration) == untouched
			and b.configuration.get_parameters()["amplitude"].source.attack < 0.1)
	player.free()
	render(source, cat)
	check("saved resource unchanged after a cue with controls and binds", snapshot(saved) == before
			and FileAccess.get_file_as_bytes(PATCH) + FileAccess.get_file_as_bytes(CHAIN) == bytes)

	# 7. An explicit catalog wins and is used alone.
	var explicit = PlayerScript.new()
	explicit.catalog = plain
	var refused: Array = explicit.load_source("state a:\n  s(\"mine\")\n")
	check("CuePlayer.catalog is used alone", not explicit.is_loaded() and "E_UNKNOWN_INSTRUMENT" in codes(refused), str(codes(refused)))
	explicit.free()
	var explicit_cli: Dictionary = RendererScript.run(PackedStringArray([cue_file, "--out", wav, "--catalog", CatalogScript.DEFAULT_PATH]))
	check("--catalog is used alone", explicit_cli["exit_code"] == 1, str(explicit_cli))

	_errors(plain)
	_controls(cat, plain)
	_setting()

func _errors(plain: CueCatalog) -> void:
	write(DIR + "/corrupt.tres", "[gd_resource type=\"VASynthConfiguration\" format=3]\n\n[resource]\nwaveform = (((\n")
	ResourceSaver.save(LowPassFilter.new(), DIR + "/filter.tres")
	write_catalog({
		"both": {"preset": "BassPreset", "config": PATCH},
		"neither": {"role": "bass"},
		"elsewhere": {"config": "user://x.tres"},
		"number": {"config": 5},
		"my bass": {"preset": "BassPreset"},
		"2pad": {"preset": "BassPreset"},
		"good": {"preset": "BassPreset"},
		"types": {"preset": "BassPreset", "role": 3, "tags": [1], "polyphony": [], "default_note": "c", "controls": 7},
		"gone": {"config": DIR + "/gone.tres"},
		"nouid": {"config": "uid://nothinghere"},
		"wrong": {"config": DIR + "/filter.tres"},
		"corrupt": {"config": DIR + "/corrupt.tres"},
		"aimless": {"config": PATCH, "controls": {"decay": {"target": "decay", "lo": 0, "hi": 1}}},
	}, DIR + "/bad.json")
	var bad := CatalogScript.load_file(DIR + "/bad.json")
	var text := "\n".join(PackedStringArray(bad.errors))
	for expected: String in ["both: has both preset and config", "neither: needs a preset", "elsewhere: config must be a res:// or uid://",
			"number: config must be a non-empty string", "instrument name 'my bass' cannot be written in a cue",
			"instrument name '2pad' cannot be written in a cue", "types: polyphony must be a number",
			"types: default_note must be a number", "types: controls must be an object"]:
		check("reported: " + expected, expected in text, text)
	check("good entries of a faulty catalog stay", bad.has_instrument("good") and not bad.has_instrument("both") and not bad.has_instrument("my bass"), str(bad.instrument_names()))

	var problems := "\n".join(PackedStringArray(bad.validate_presets()))
	for expected: String in ["gone: patch '" + DIR + "/gone.tres' does not exist", "nouid: patch 'uid://nothinghere' does not exist",
			"wrong: '" + DIR + "/filter.tres' is a LowPassFilter, not a SynthConfiguration",
			"corrupt: patch '" + DIR + "/corrupt.tres' could not be loaded",
			"aimless.decay: the sound has no parameter 'decay'"]:
		check("validate_presets: " + expected, expected in problems, problems)
	for name: String in ["gone", "wrong", "corrupt"]:
		var player = PlayerScript.new()
		player.catalog = bad
		# The catalog's own mistakes would refuse the cue first.
		bad.errors.clear()
		var diagnostics: Array = player.load_source("state a:\n  s(\"%s\")\n" % name)
		check("loading a cue with a " + name + " patch says why", not player.is_loaded() and player.get_child_count() == 0
				and codes(diagnostics) == ["E_CATALOG"] and (name + ":") in String(diagnostics[0]["message"]), str(diagnostics))
		player.free()
	var rendered: Dictionary = RendererScript.render("state a:\n  s(\"gone\")\n", {}, bad)
	check("the renderer says why", not rendered["ok"] and "does not exist" in String(rendered["diagnostics"][0]["message"]), str(rendered["diagnostics"]))

	# A broken project catalog leaves the default instruments working.
	for broken: Array in [["not json", "{ nope"], ["not an object", "[1]"], ["wrong version", "{\"version\": []}"], ["missing file", ""]]:
		var path := DIR + "/broken.json"
		DirAccess.remove_absolute(path)
		if broken[1] != "":
			write(path, broken[1])
		use_project_catalog(path)
		var cat := CatalogScript.load_project()
		var player = PlayerScript.new()
		player.load_source("state a:\n  s(\"bass\")\n")
		check("broken project catalog (%s): defaults work" % broken[0], cat.errors.is_empty()
				and cat.instrument_names() == plain.instrument_names() and player.is_loaded(), str(cat.errors))
		player.free()
	check("the reason has the line", "line 1" in CatalogScript.load_file(_written("{ nope")).errors[0])

func _written(text: String) -> String:
	write(DIR + "/broken.json", text)
	return DIR + "/broken.json"

func _controls(cat: CueCatalog, plain: CueCatalog) -> void:
	# The message names what the instrument does have.
	var result: Dictionary = CheckerScript.check_source("param p = 0\nstate a:\n  s(\"bass\")\nbind bass.pan <- p\n", "x.cue", plain.validator_catalog())
	var message := String(result["diagnostics"][0]["message"])
	check("a missing control is explained", message == "instrument 'bass' has no 'pan' control; it has: gain, velocity, legato, lpf, lpq, detune", message)

	# detune is in cents on every pitched built-in, and moves the pitch both ways while notes play.
	for name: String in ["bass", "lead", "pad", "arp"]:
		var hz := 440.0 * pow(2.0, (plain.default_note(name) - 69) / 12.0)
		var source := "tempo 60\nstate a:\n  s(\"%s\").detune(%d)\n"
		var middle := peak_cents(render(source % [name, 0], plain, 1.0), hz)
		var up := peak_cents(render(source % [name, 100], plain, 1.0), hz)
		var down := peak_cents(render(source % [name, -100], plain, 1.0), hz)
		check(name + ".detune raises and lowers the pitch", absi(up - middle - 100) <= 25 and absi(down - middle + 100) <= 25,
				"%d %d %d" % [down, middle, up])
	var held := "tempo 60\nparam p 0..1 = 0\nstate a:\n  s(\"bass\").legato(2)\nbind bass.detune <- p 0..100\n"
	var still: Dictionary = RendererScript.render(held, {"duration_cycles": 1.0}, plain)
	var moved: Dictionary = RendererScript.render(held, {"duration_cycles": 1.0, "events": [{"at": 0.25, "set_param": "p", "value": 1.0}]}, plain)
	check("a bind moves detune under a held note", difference(still["frames"], moved["frames"]) > 0.1)

	# A patch's own parameters can be controls: a resonator has a decay.
	var short := render("state a:\n  s(\"bell\").decay(0.05)\n", cat, 1.0)
	var long := render("state a:\n  s(\"bell\").decay(10)\n", cat, 1.0)
	check("a mapped decay rings longer", energy(long, RATE / 2) > 4.0 * energy(short, RATE / 2),
			"%f %f" % [energy(short, RATE / 2), energy(long, RATE / 2)])

func _setting() -> void:
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, null)
	CatalogScript.register_project_setting()
	var info: Dictionary = {}
	for property: Dictionary in ProjectSettings.get_property_list():
		if property["name"] == CatalogScript.PROJECT_SETTING:
			info = property
	check("the setting has a file picker", info.get("hint") == PROPERTY_HINT_FILE and info.get("hint_string") == "*.json", str(info))
	check("registered empty", ProjectSettings.get_setting(CatalogScript.PROJECT_SETTING) == "")
