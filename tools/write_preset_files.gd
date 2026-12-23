@tool
extends EditorPlugin
# Writes the preset files under addons/godot_synth/presets from the preset classes.
# Run through tools/write_preset_files.sh, which enables this as a plugin in a copy
# of the project: only a save inside the editor keeps the uid= of a resource.

const ROOT := "res://addons/godot_synth/presets"

# class: [folder, suggested note, headroom_db, tags]. A preset class that is new goes here.
# headroom_db turns a sound down to the common level (tests/test_preset_files.gd prints
# what it measures); a file that exists keeps its own.
const PRESETS := {
	"UIAcceptPreset": ["ui", 60, 2.0, ["ui", "accept"]],
	"UIConfirmPreset": ["ui", 60, 2.1, ["ui", "confirm"]],
	"UIDeclinePreset": ["ui", 60, 2.0, ["ui", "decline"]],
	"UIErrorPreset": ["ui", 60, 0.0, ["ui", "error"]],
	"UIHoverPreset": ["ui", 60, 1.1, ["ui", "hover"]],
	"UINotificationPreset": ["ui", 60, 1.8, ["ui", "notification"]],
	"ExplosionPreset": ["sfx", 60, 1.2, ["sfx", "explosion", "noisy"]],
	"FootstepPreset": ["sfx", 60, 2.3, ["sfx", "footstep", "short"]],
	"GunShotPreset": ["sfx", 60, 1.7, ["sfx", "gun", "noisy"]],
	"LaserBeamPreset": ["sfx", 60, 0.0, ["sfx", "laser"]],
	"WaterDropPreset": ["sfx", 60, 2.5, ["sfx", "water", "short"]],
	"WindPreset": ["sfx", 60, 0.0, ["sfx", "wind", "ambient", "sustained"]],
	"HiHatPreset": ["drums", 84, 2.7, ["drums", "hat", "noisy"]],
	"KickDrumPreset": ["drums", 36, 5.4, ["drums", "kick", "low"]],
	"SnareDrumPreset": ["drums", 48, 6.2, ["drums", "snare", "noisy"]],
	"ArpeggiatorPreset": ["synth", 72, 2.0, ["synth", "arp", "plucky"]],
	"BassPreset": ["synth", 36, 2.8, ["synth", "bass", "sustained"]],
	"LeadSynthPreset": ["synth", 72, 9.5, ["synth", "lead", "sustained"]],
	"PadSynthPreset": ["synth", 60, 0.5, ["synth", "pad", "sustained", "slow"]],
	"BellPreset": ["struck", 72, 8.5, ["struck", "bell", "ringing"]],
	"GlassPreset": ["struck", 72, 7.2, ["struck", "glass", "ringing"]],
	"HarpPreset": ["struck", 60, 4.8, ["struck", "harp", "plucked"]],
	"MarimbaPreset": ["struck", 60, 6.1, ["struck", "marimba", "mallet"]],
	"NylonStringPreset": ["struck", 52, 9.1, ["struck", "guitar", "plucked"]],
}


func _enter_tree() -> void:
	_run.call_deferred()


func _run() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	await get_tree().process_frame
	while fs.is_scanning():
		await get_tree().process_frame
	var failed := 0
	for type: String in PRESETS:
		failed += 0 if _write(type) else 1
	print("PRESETS WRITTEN" if failed == 0 else "PRESETS FAILED: %d" % failed)
	get_tree().quit(1 if failed > 0 else 0)


func _write(type: String) -> bool:
	var entry: Array = PRESETS[type]
	var path: String = "%s/%s/%s.tres" % [ROOT, entry[0], type.trim_suffix("Preset").to_snake_case()]
	var preset: Resource = ClassDB.instantiate(type)
	var config: SynthConfiguration
	if ClassDB.is_parent_class(type, "ResonatorSynthPreset"):
		config = ResonatorSynthConfiguration.new()
	else:
		config = VASynthConfiguration.new()
	config.set("preset", preset)
	if ResourceLoader.exists(path):
		# A file keeps its level and metadata: only the sound follows the class.
		var old: SynthConfiguration = load(path)
		config.headroom_db = old.headroom_db
		for key in old.get_meta_list():
			config.set_meta(key, old.get_meta(key))
		config.take_over_path(path)
	else:
		config.set_meta("synth_note", entry[1])
		config.set_meta("synth_tags", PackedStringArray(entry[3]))
		config.headroom_db = entry[2]
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var error := ResourceSaver.save(config, path)
	if error != OK:
		push_error("%s: %s" % [path, error_string(error)])
		return false
	_strip_parameters(path)
	return true


# "parameters" repeats the *_modulation properties and nothing reads it back.
func _strip_parameters(path: String) -> void:
	var regex := RegEx.create_from_string("\\nparameters = \\{[^{}]*\\}")
	var text := regex.sub(FileAccess.get_file_as_string(path), "")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
