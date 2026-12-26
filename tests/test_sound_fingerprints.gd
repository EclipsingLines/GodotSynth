extends SceneTree
# Every shipped sound against its committed fingerprint (tests/fixtures/sound_fingerprints.json):
# preset files, sound effect recipes, catalog instruments, effects and the demo cue. A failure says
# what changed. Where the change is intended, renew the fingerprints with tools/sound_fingerprints.gd.
# The fingerprints are taken on Linux x86_64. Elsewhere differences are reported, not failed, until
# it is known how much the other platforms differ.
# Run: godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_fingerprints.gd

const Prints = preload("res://../tests/fixtures/sound_fingerprint.gd")

const RENEW := "godot --headless --audio-driver Dummy --path project -s ../tools/sound_fingerprints.gd"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func check_shipped() -> void:
	var strict := OS.get_name() == "Linux"
	if not strict:
		print("The fingerprints are from Linux: on %s differences are reported, not failed." % OS.get_name())
	var stored: Dictionary = Prints.read()
	var sounds: Dictionary = Prints.sounds()
	check("there are fingerprints", not stored.is_empty(), "no readable file; run " + RENEW)
	check("there are sounds", sounds.size() > 50, str(sounds.size()))
	for name: String in sounds:
		if not stored.has(name):
			check(name, false, "has no fingerprint; run " + RENEW + " -- " + name)
			continue
		var frames: PackedVector2Array = Prints.render(sounds[name])
		if frames.is_empty():
			check(name, false, "nothing was rendered")
			continue
		var differences: PackedStringArray = Prints.compare(stored[name], Prints.rounded(Prints.measure(frames)))
		var said := "; ".join(differences)
		if strict or differences.is_empty():
			check(name, differences.is_empty(), said + ". If this is meant, listen, run " + RENEW
					+ " -- " + name + " and name the change in CHANGELOG.md")
		else:
			print("REPORT %s: %s" % [name, said])
	for name: String in stored:
		if not sounds.has(name):
			check(name, false, "has a fingerprint but is not shipped; run " + RENEW)

# A copy of a preset with one thing changed must not pass for the preset.
func check_catches(what: String, file: String, change: Callable) -> void:
	var path: String = Prints.PRESETS + "/" + file
	var prints: Array[Dictionary] = []
	for changed: bool in [false, true]:
		var config := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthConfiguration
		if changed:
			change.call(config)
		var note := int(config.get_meta("synth_note", 60))
		prints.append(Prints.rounded(Prints.measure(Prints.render_note(config, note))))
	var said := "; ".join(Prints.compare(prints[0], prints[1]))
	print("  %s: %s" % [what, said])
	check("caught: " + what, not said.is_empty(), "no difference found")

# The same for a default of an effect.
func check_catches_effect() -> void:
	var prints: Array[Dictionary] = []
	for changed: bool in [false, true]:
		var config: VASynthConfiguration = Prints.effect_sound("DelayEffect")
		if changed:
			var delay: SynthAudioEffect = config.effect_chain.get_effects()[0]
			delay.get_parameter("feedback").base_value *= 0.7
		prints.append(Prints.rounded(Prints.measure(Prints.render_note(config, 48, 0.5, 3.0, 3.0))))
	var said := "; ".join(Prints.compare(prints[0], prints[1]))
	print("  delay feedback 30 % lower: " + said)
	check("caught: delay feedback 30 % lower", not said.is_empty(), "no difference found")

func _initialize() -> void:
	check_shipped()
	check_catches("cutoff 20 % lower", "synth/bass.tres", func(config: SynthConfiguration) -> void:
		var filter: SynthAudioEffect = config.effect_chain.get_effects()[0]
		filter.get_parameter("cutoff").base_value *= 0.8)
	check_catches("1.5 dB softer", "synth/bass.tres", func(config: SynthConfiguration) -> void:
		config.headroom_db += 1.5)
	check_catches("decay 30 % shorter", "drums/kick_deep.tres", func(config: SynthConfiguration) -> void:
		config.get_parameter("decay").base_value *= 0.7)
	check_catches_effect()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
