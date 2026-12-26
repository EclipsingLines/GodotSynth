extends SceneTree
# Every preset file and every built-in sound effect recipe, one shot each:
# finite, audible, under full scale, no DC offset, and silent after it ends.
# Levels are checked closer in test_preset_files.gd and test_sfx.gd.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_health.gd

const ROOT := "res://addons/godot_synth/presets"
const SR := 44100
const HELD := 0.5 # Seconds until note-off
const LENGTH := 8.0 # The latest a preset may still be heard
const AUDIBLE := 0.01 # -40 dB
const SILENT := 0.0001 # -80 dB
# The largest mean of a shot, as a share of full scale. The most today is 0.0011.
const DC := 0.005

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

# What is wrong with a shot, or "".
func fault(frames: PackedVector2Array) -> String:
	if frames.is_empty():
		return "nothing rendered"
	var peak := 0.0
	var sum := Vector2()
	for frame: Vector2 in frames:
		if not frame.is_finite():
			return "not finite"
		peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
		sum += frame
	if peak < AUDIBLE:
		return "silent or nearly so (peak %.4f)" % peak
	if peak >= 1.0:
		return "reaches full scale (%.3f)" % peak
	var mean := maxf(absf(sum.x), absf(sum.y)) / frames.size()
	if mean > DC:
		return "DC offset of %.4f" % mean
	for i in range(frames.size() - SR / 10, frames.size()):
		if absf(frames[i].x) > SILENT or absf(frames[i].y) > SILENT:
			return "does not end in silence"
	return ""

func shot(config: SynthConfiguration, note: float) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(config, 1)
	# A seed, where the engine has one: the same noise in every run.
	var controls := {}
	if not config is ResonatorSynthConfiguration:
		controls["seed"] = 1
	mixer.schedule_note(0, note, 1.0, 0, int(HELD * SR), controls)
	return mixer.render(int(LENGTH * SR))

func _initialize() -> void:
	var files: Array[String] = []
	for folder: String in DirAccess.get_directories_at(ROOT):
		for file: String in DirAccess.get_files_at(ROOT.path_join(folder)):
			if file.ends_with(".tres"):
				files.append(folder.path_join(file))
	files.sort()
	check("preset files found", files.size() > 40, str(files.size()))
	for file in files:
		var config: SynthConfiguration = load(ROOT.path_join(file))
		var found := "does not load" if config == null else fault(shot(config, config.get_meta("synth_note", 60)))
		check(file, found == "", found)
	check("recipes found", not SynthSfxPlayer.BUILTIN.is_empty())
	for name: String in SynthSfxPlayer.BUILTIN:
		var sound: SynthSfxRecipe = load("res://addons/godot_synth/sfx/recipes/%s.tres" % name)
		var frames := sound.render(1, {"variation": 0.0}, SR)
		# A recipe's render ends with its sound.
		frames.resize(frames.size() + SR / 10)
		var found := fault(frames)
		check("sfx " + name, found == "", found)
	print("%d failed" % failures.size())
	quit(1 if failures.size() > 0 else 0)
