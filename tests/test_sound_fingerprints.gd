extends SceneTree
# Every shipped sound against its committed fingerprint (tests/fixtures/sound_fingerprints.json):
# preset files, sound effect recipes, catalog instruments, effects and the demo cue. A failure says
# what changed. Where the change is intended, renew the fingerprints with tools/sound_fingerprints.gd.
# The fingerprints are taken on Linux x86_64. Elsewhere differences are reported, not failed, until
# it is known how much the other platforms differ.
# Run: godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_fingerprints.gd

const Prints = preload("res://../tests/fixtures/sound_fingerprint.gd")

## Presets on which the note changes nothing that is heard: filtered noise. In the hi-hat any tone
## under the noise is far down behind its high-pass.
const UNPITCHED: Array[String] = ["drums/clap", "drums/hi_hat", "sfx/wind"]

const RENEW := "godot --headless --audio-driver Dummy --path project -s ../tools/sound_fingerprints.gd"

var failures: Array[String] = []
## name -> what was measured of it now.
var measured := {}

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func check_shipped() -> void:
	var strict := OS.get_name() == "Linux" and OS.has_feature("x86_64")
	if not strict:
		print("The fingerprints are from Linux x86_64: here (%s) differences are reported, not failed." % OS.get_name())
	var stored: Dictionary = Prints.read()
	var sounds: Dictionary = Prints.sounds()
	check("there are fingerprints", not stored.is_empty(), "no readable file; run " + RENEW)
	# Renewing by name writes back the lines it read.
	check("the file is as the tool writes it",
			Prints.text(stored) == FileAccess.get_file_as_string(Prints.FILE).replace("\r", ""),
			"edited by hand, or read and written differently; run " + RENEW)
	check("there are sounds", sounds.size() > 50, str(sounds.size()))
	for name: String in sounds:
		if not stored.has(name):
			check(name, false, "has no fingerprint; run " + RENEW + " -- " + name)
			continue
		var info := {}
		var frames: PackedVector2Array = Prints.render(sounds[name], info)
		if frames.is_empty():
			check(name, false, "nothing was rendered")
			continue
		var now: Dictionary = Prints.rounded(Prints.measure(frames))
		now.merge(info)
		measured[name] = now
		var differences: PackedStringArray = Prints.compare(stored[name], now)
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

# Every preset a semitone up and down is another pitch.
func check_catches_semitones() -> void:
	var sounds: Dictionary = Prints.sounds()
	var missed := PackedStringArray()
	var count := 0
	for name: String in sounds:
		if sounds[name].kind != "preset" or UNPITCHED.has(name.trim_prefix("preset/")):
			continue
		var config := load(sounds[name].path) as SynthConfiguration
		var note := int(config.get_meta("synth_note", 60))
		if not measured.has(name):
			missed.append(name + " not rendered")
			continue
		var at_note: Dictionary = measured[name]
		for step: int in [-1, 1]:
			var moved: Dictionary = Prints.rounded(Prints.measure(Prints.render_note(config, note + step)))
			var said := "; ".join(Prints.compare(at_note, moved))
			if not said.contains("other pitch"):
				missed.append("%s %+d" % [name, step])
		count += 1
	check("caught: every pitched preset a semitone up and down (%d)" % count, missed.is_empty() and count > 50,
			", ".join(missed))

func cue_print(source: String) -> Dictionary:
	var info := {}
	var frames: PackedVector2Array = Prints.render({"kind": "cue", "state": "combat", "source": source}, info)
	var out: Dictionary = Prints.rounded(Prints.measure(frames))
	out.merge(info)
	return out

# The demo cue with one line changed must be told apart by what it plays.
func check_catches_cue() -> void:
	var source := FileAccess.get_file_as_string(Prints.CUE)
	var before := cue_print(source)
	# what, the text in the cue, its replacement, what the report must say
	var changes: Array[PackedStringArray] = [
		["hats removed", ", s(\"hat*8\").degradeBy(0.3)", "", "combat/hat no longer plays"],
		["lead reversed", "n(\"0 3 5 7\")", "n(\"7 5 3 0\")", "combat/lead plays other notes"],
		["lead a tone up", "n(\"0 3 5 7\")", "n(\"1 4 6 8\")", "combat/lead plays other notes"],
		["tempo 100", "tempo 96", "tempo 100", "tempo 100.0, was 96.0"],
	]
	for change: PackedStringArray in changes:
		var said := "; ".join(Prints.compare(before, cue_print(source.replace(change[1], change[2]))))
		print("  %s: %s" % [change[0], said])
		check("caught: cue, " + change[0], source.contains(change[1]) and said.contains(change[3]), said)

func _initialize() -> void:
	check_shipped()
	check_catches_semitones()
	check_catches_cue()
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
