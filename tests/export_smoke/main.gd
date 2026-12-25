extends Node
## The exported game of tests/export_smoke.sh. Prints one PASS or FAIL line per check, then
## "SMOKE DONE", and quits with 1 if anything failed.
##
## A plain run does all checks, stops every sound and must then exit without a warning. With
## "--quit-playing" the game only starts its music and quits in the middle of it.
##
## The native classes are only named through ClassDB until they are known to exist: without
## the library a script that names them would not even parse.

const RATE := 44100.0
const BY_PATH := "res://smoke/by_path.cue"
const WATCHDOG_SEC := 60.0
const CLASSES: Array[String] = ["AudioSynthPlayer", "SynthNoteContext", "SynthOfflineRenderer",
		"VASynthConfiguration", "ResonatorSynthConfiguration", "SynthDrumConfiguration", "SynthSampleConfiguration", "ModulatedParameter", "ADSR", "LFO",
		"EffectChain", "LowPassFilter", "DelayEffect", "Chorus", "ClipDistortion", "Reverb"]
## Fewer ready presets than this means the class list is wrong, not that all of them work.
const MIN_PRESETS := 20

var _failures: int = 0
var _checks: int = 0


func _ready() -> void:
	get_tree().create_timer(WATCHDOG_SEC).timeout.connect(_on_watchdog)
	if "--quit-playing" in OS.get_cmdline_user_args():
		_quit_playing()
	else:
		_run()


func _run() -> void:
	_check_library()
	var missing: Array[String] = []
	for name: String in CLASSES:
		if not ClassDB.class_exists(name):
			missing.append(name)
	_check("native classes exist", missing.is_empty(), "missing: %s" % ", ".join(missing))
	if not missing.is_empty():
		_finish()
		return

	_check_presets()
	_check_catalogs()
	_check_offline_render()
	await _check_player()

	var music: Node = $Music
	_check("assigned cue resource is in the export", music.get("cue") != null, "Music.cue is null")
	await _check_cue(music, "assigned cue", func() -> Array: return music.load_assigned())

	var by_path: Node = (load("res://addons/godot_synth/cue/cue_player.gd") as GDScript).new()
	by_path.set("lookahead", 0.5)
	add_child(by_path)
	_check("cue loaded by path is in the export", FileAccess.file_exists(BY_PATH), BY_PATH + " does not exist")
	await _check_cue(by_path, "cue by path", func() -> Array: return by_path.load_cue(BY_PATH))

	$Synth.stop()
	# A moment for the audio server to drop what has stopped, or it counts as leaked at exit.
	await _listen(0.3)
	_finish()


## Music and a held note sound when the game quits. Nothing is stopped or freed first.
func _quit_playing() -> void:
	var music: Node = $Music
	var ok: bool = music.load_assigned().is_empty() and music.play()
	var context: Object = $Synth.get_context()
	if context != null:
		context.note_on_deferred(60.0, 0.8)
	var peak: float = await _listen(0.6)
	_check("music and a note sound at quit", ok and context != null and peak > 0.001, "peak %.5f" % peak)
	_finish()


func _check(name: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	if ok:
		print("PASS " + name)
	else:
		_failures += 1
		print("FAIL %s: %s" % [name, detail])


func _finish() -> void:
	print("SMOKE DONE %d checks, %d failed" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _on_watchdog() -> void:
	_check("finished in time", false, "still running after %d s" % int(WATCHDOG_SEC))
	_finish()


## The library mapped into this process, compared with the template that runs it.
func _check_library() -> void:
	var expected := ""
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--expect="):
			expected = argument.trim_prefix("--expect=")
	var template := "debug" if OS.is_debug_build() else "release"
	_check("export template is " + expected, template == expected, "running the %s template" % template)
	var loaded: Array[String] = []
	var maps := FileAccess.open("/proc/self/maps", FileAccess.READ)
	while maps != null and not maps.eof_reached():
		var line := maps.get_line()
		var at := line.find("/")
		if at >= 0 and line.get_file().begins_with("libgodot_synth") and not line.get_file() in loaded:
			loaded.append(line.get_file())
	var wanted := "libgodot_synth.linux.%s.x86_64.so" % expected
	_check("the %s library is loaded" % expected, loaded == [wanted], "loaded: %s, wanted %s" % [loaded, wanted])


func _check_presets() -> void:
	var made := 0
	var broken: Array[String] = []
	for name: String in ClassDB.get_class_list():
		if not ClassDB.is_parent_class(name, "SynthPreset") or not ClassDB.can_instantiate(name):
			continue
		var preset: Object = ClassDB.instantiate(name)
		var kind := "VASynthConfiguration"
		if ClassDB.is_parent_class(name, "ResonatorSynthPreset"):
			kind = "ResonatorSynthConfiguration"
		elif ClassDB.is_parent_class(name, "SynthDrumPreset"):
			kind = "SynthDrumConfiguration"
		var config: Object = ClassDB.instantiate(kind)
		if preset == null or config == null:
			broken.append(name)
			continue
		config.call("set_preset", preset)
		var samples: PackedFloat32Array = ClassDB.class_call_static("SynthOfflineRenderer", "render_note", config, 60.0, 0.8, 0.25)
		if samples.is_empty():
			broken.append(name)
		else:
			made += 1
	_check("every ready preset can be made", broken.is_empty() and made >= MIN_PRESETS,
			"%d made, broken: %s" % [made, ", ".join(broken)])


func _check_catalogs() -> void:
	var script: GDScript = load("res://addons/godot_synth/cue/cue_catalog.gd")
	var builtin: Object = script.load_default()
	var problems: Array = builtin.errors.duplicate()
	if problems.is_empty():
		problems = builtin.validate_presets()
	_check("instrument catalog loads", problems.is_empty() and builtin.has_instrument("lead"), str(problems))

	var path: String = script.project_catalog_path()
	_check("project catalog is in the export", path != "" and FileAccess.file_exists(path), "'%s' does not exist" % path)
	var project: Object = script.load_project()
	var has_own: bool = project.has_instrument("choir")
	var config: Object = project.create_configuration("choir") if has_own else null
	# headroom_db: the patch's own 7 plus the entry's trim_db of -3.
	_check("own saved patch of the project catalog loads",
			config != null and is_equal_approx(config.get("headroom_db"), 10.0),
			"instrument listed: %s, %s" % [has_own, project.last_error])


func _check_offline_render() -> void:
	var config: Resource = load("res://smoke/sine.tres")
	if config == null:
		_check("offline render", false, "res://smoke/sine.tres did not load")
		return
	var samples: PackedFloat32Array = ClassDB.class_call_static("SynthOfflineRenderer", "render_note", config, 69.0, 1.0, 0.5)
	var square_sum := 0.0
	var first := -1.0
	var last := -1.0
	var cycles := -1
	for i in range(4410, samples.size()):
		square_sum += samples[i] * samples[i]
		if samples[i - 1] <= 0.0 and samples[i] > 0.0:
			last = float(i - 1) - samples[i - 1] / (samples[i] - samples[i - 1])
			if first < 0.0:
				first = last
			cycles += 1
	var rms := sqrt(square_sum / maxf(1.0, float(samples.size() - 4410)))
	var hz := float(cycles) * RATE / (last - first) if cycles > 0 else 0.0
	_check("offline render pitch and level", samples.size() == 22050 and absf(hz - 440.0) < 0.5 and absf(rms - 0.7071) < 0.02,
			"%d samples, %.2f Hz, rms %.4f" % [samples.size(), hz, rms])


func _check_player() -> void:
	var synth: Object = $Synth
	_check("saved configuration is assigned", synth.get("configuration") != null, "Synth.configuration is null")
	var before: int = synth.get_mixed_frames()
	await _listen(0.3)
	var context: Object = synth.get_context()
	if context != null:
		context.note_on_deferred(69.0, 0.8)
	var peak: float = await _listen(0.5)
	_check("AudioSynthPlayer makes sound", peak > 0.05, "peak %.5f" % peak)
	_check("audio clock advances", synth.get_mixed_frames() > before, "%d frames, then %d" % [before, synth.get_mixed_frames()])
	synth.stop_all_notes()
	await _listen(0.3)


func _check_cue(player: Node, label: String, load_it: Callable) -> void:
	var errors: Array[String] = []
	for d: Dictionary in load_it.call():
		if d["severity"] == "error":
			errors.append("%s %s" % [d["code"], d["message"]])
	_check(label + " loads", errors.is_empty() and player.is_loaded(), "; ".join(errors))
	if not player.is_loaded():
		return
	var switched: Array[String] = []
	player.state_changed.connect(func(_from: String, to: String) -> void: switched.append(to))
	var started: bool = player.play()
	var peak: float = await _listen(0.8)
	_check(label + " plays", started and player.get_state() == "calm" and peak > 0.001,
			"started %s, state '%s', peak %.5f" % [started, player.get_state(), peak])
	var cycle: float = player.get_current_cycle()
	player.set_state("fight")
	var deadline := Time.get_ticks_msec() + 5000
	while switched.is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	peak = await _listen(0.5)
	_check(label + " changes state", switched == ["fight"] and player.get_current_cycle() > cycle and peak > 0.001,
			"switches %s, cycle %.2f then %.2f, peak %.5f" % [switched, cycle, player.get_current_cycle(), peak])
	_check(label + " has no late events", player.get_late_event_count() == 0, "%d late" % player.get_late_event_count())
	player.stop()


## Lets the game run and returns the loudest sample on the master bus in that time.
func _listen(seconds: float) -> float:
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 2.0
	AudioServer.add_bus_effect(0, capture)
	var peak := 0.0
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		for frame: Vector2 in capture.get_buffer(capture.get_frames_available()):
			peak = maxf(peak, absf(frame.x))
	AudioServer.remove_bus_effect(0, AudioServer.get_bus_effect_count(0) - 1)
	return peak
