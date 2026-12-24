extends SceneTree
# The Instruments dock: the catalog model, what it offers for a sound, the measured trim and the
# panel itself. Writes to res://_tmp_instrument_rack/ and removes it again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_instrument_rack.gd

const Model = preload("res://addons/godot_synth/cue/rack/rack_model.gd")
const Sound = preload("res://addons/godot_synth/cue/rack/rack_sound.gd")
const Panel_ = preload("res://addons/godot_synth/cue/rack/rack_panel.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")

const DIR := "res://_tmp_instrument_rack"
const PATCH := DIR + "/warm choir.tres"
const RESONATOR := DIR + "/bell.tres"
const HAND := DIR + "/hand.json"
const RATE := 44100

# Written by hand: its own spacing, an unknown key at both levels, ints and floats.
const HAND_TEXT := """{
    "version": 1,
    "comment": "kept",
    "instruments": {
        "zed": {
            "preset": "BassPreset",
            "author": {"name": "me",   "year": 2026},
            "trim_db": -3.50,
            "polyphony": 2,
            "controls": {
                "lpf": {"target": "fx0.cutoff", "lo": 20, "hi": 2e4},
                "detune": {"target": "pitch", "lo": -100, "hi": 100, "out_lo": -1.0, "out_hi": 1}
            }
        },
        "abe": { "silent": true, "tags": [ "b","a" ] }
    }
}
"""

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()

func read(path: String) -> String:
	return FileAccess.get_file_as_string(path)

func remove_dir() -> void:
	if not DirAccess.dir_exists_absolute(DIR):
		return
	for name: String in DirAccess.get_files_at(DIR):
		DirAccess.remove_absolute(DIR.path_join(name))
	DirAccess.remove_absolute(DIR)

# The lines of b that a does not have, position by position.
func changed_lines(a: String, b: String) -> PackedStringArray:
	var out := PackedStringArray()
	var old := a.split("\n")
	var new := b.split("\n")
	if old.size() != new.size():
		out.append("%d lines became %d" % [old.size(), new.size()])
	for i in mini(old.size(), new.size()):
		if old[i] != new[i]:
			out.append(new[i].strip_edges())
	return out

func save_patch(cfg: SynthConfiguration, path: String) -> String:
	ResourceSaver.save(cfg, path)
	var id := ResourceUID.create_id()
	ResourceSaver.set_uid(path, id)
	ResourceUID.add_id(id, path)
	return ResourceUID.id_to_text(id)

func _initialize() -> void:
	create_timer(90.0, true, false, true).timeout.connect(func() -> void:
			print("FAIL finished: stopped by the watchdog, see the errors above")
			quit(1))
	var had := ProjectSettings.has_setting(CatalogScript.PROJECT_SETTING)
	var before: Variant = ProjectSettings.get_setting(CatalogScript.PROJECT_SETTING) if had else null
	var made_default := not FileAccess.file_exists(Model.DEFAULT_PROJECT_PATH)
	remove_dir()
	DirAccess.make_dir_recursive_absolute(DIR)
	await process_frame
	test_round_trip()
	test_edits()
	test_broken_and_outside()
	test_encodings()
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(BassPreset.new())
	var master := EffectChain.new()
	var delay := DelayEffect.new()
	delay.get_parameter("mix").base_value = 0.0
	master.add_effect(delay)
	cfg.master_effect_chain = master
	var uid := save_patch(cfg, PATCH)
	save_patch(ResonatorSynthConfiguration.new(), RESONATOR)
	test_targets()
	test_detune()
	test_measure()
	test_cue_files()
	if made_default:
		await test_panel(uid)
		DirAccess.remove_absolute(Model.DEFAULT_PROJECT_PATH)
	else:
		check("panel: no res://cue_instruments.json in the test project", false, "remove it to run this test")
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, before if had else null)
	remove_dir()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func test_round_trip() -> void:
	for newline: String in ["\n", "\r\n"]:
		var text := HAND_TEXT.replace("\n", newline)
		write(HAND, text)
		var model := Model.new()
		model.open(HAND)
		var label := "LF" if newline == "\n" else "CRLF"
		check(label + ": opens", model.is_editable() and not model.is_dirty(), model.problem)
		check(label + ": unedited text is the file's", model.text() == text, model.text())
		check(label + ": unedited save changes no byte", model.save() == "" and read(HAND) == text, read(HAND))
		model.set_field("zed", "polyphony", 6.0)
		var out := model.text()
		check(label + ": one field changes one line", changed_lines(text, out) == PackedStringArray(["\"polyphony\": 6,"]), str(changed_lines(text, out)))
		check(label + ": line ends kept", ("\r\n" in out) == (newline == "\r\n") and out.replace("\r\n", "").count("\r") == 0)
		model.undo()
		check(label + ": undo is byte identical", model.text() == text and not model.is_dirty(), model.text())
		model.redo()
		check(label + ": redo", model.entry("zed")["polyphony"] == 6 and model.is_dirty())

func test_edits() -> void:
	write(HAND, HAND_TEXT)
	var model := Model.new()
	model.open(HAND)
	model.set_field("zed", "role", "")
	model.set_field("zed", "default_note", 60)
	model.set_field("zed", "trim_db", -3.5)
	check("a default or the same value is no edit", not model.is_dirty() and not model.can_undo())
	model.set_field("zed", "role", "b")
	model.set_field("zed", "role", "bass")
	model.undo()
	check("edits of one field are one undo step", not model.is_dirty(), model.text())
	model.set_control("zed", "lpf", {"out_lo": 20, "curve": "linear"})
	check("an implied out value or curve is not added", not model.is_dirty(), model.text())
	model.set_control("zed", "lpf", {"lo": 30})
	check("an edited control stays on its line", changed_lines(HAND_TEXT, model.text()) == PackedStringArray(["\"lpf\": {\"target\": \"fx0.cutoff\", \"lo\": 30, \"hi\": 2e4, \"out_lo\": 20},"]), str(changed_lines(HAND_TEXT, model.text())))
	model.undo()
	check("rename keeps the order and the entry's text", model.rename("zed", "low") and model.names() == PackedStringArray(["low", "abe"])
			and changed_lines(HAND_TEXT, model.text()) == PackedStringArray(["\"low\": {"]), str(changed_lines(HAND_TEXT, model.text())))
	check("rename refuses bad and taken names", not model.rename("low", "abe") and not model.rename("low", "1x") and not model.rename("low", "a b"))
	check("unique names", model.unique_name("abe") == "abe2" and model.unique_name("  9 warm choir!") == "warm_choir" and model.unique_name("!!") == "instrument",
			model.unique_name("  9 warm choir!"))
	var copy := model.duplicate("low")
	check("duplicate keeps unknown keys", copy == "low2" and model.entry(copy)["author"]["year"] == 2026, str(model.entry(copy)))
	model.remove("abe")
	check("remove", model.names() == PackedStringArray(["low", "low2"]))
	model.save()
	var saved: Dictionary = JSON.parse_string(read(HAND))
	check("saved: unknown top key kept, catalog loads", saved["comment"] == "kept" and CatalogScript.load_file(HAND).errors.is_empty(), read(HAND))
	check("a new entry is written in the file's indentation", "\n        \"low2\": {\n            \"preset\"" in read(HAND), read(HAND))
	check("number text of copied values kept", "2e4" in read(HAND) and "-3.50" in read(HAND), read(HAND))

func test_broken_and_outside() -> void:
	var model := Model.new()
	for broken: String in ["{\"version\": 1, \"instruments\": {", "{\"version\": 2, \"instruments\": {}}",
			"{\"version\": 1, \"instruments\": {\"a\": {\"silent\": true}, \"a\": {\"silent\": true}}}", "[1]"]:
		write(HAND, broken)
		model.open(HAND)
		check("broken is not editable: " + broken, not model.problem.is_empty() and not model.is_editable() and model.add("x", {"silent": true}) == "")
		check("broken is never written: " + broken, model.save() != "" and read(HAND) == broken)
		check("create never overwrites: " + broken, model.create(HAND) == "" and read(HAND) == broken)

	write(HAND, HAND_TEXT)
	model.open(HAND)
	var other := HAND_TEXT.replace("\"polyphony\": 2", "\"polyphony\": 3")
	write(HAND, other)
	check("changed outside, no edits: reloaded", model.check_disk() == "reloaded" and model.entry("zed")["polyphony"] == 3)
	model.set_field("zed", "role", "bass")
	write(HAND, HAND_TEXT)
	check("changed outside with edits: save refuses", model.save() != "" and model.conflict and read(HAND) == HAND_TEXT)
	model.keep_mine()
	check("keep mine: save writes the edits", model.save() == "" and "bass\"" in read(HAND) and model.check_disk() == "same")
	model.set_field("zed", "role", "lead")
	var kept := model.pending()
	write(HAND, HAND_TEXT.replace("\"polyphony\": 2", "\"polyphony\": 9"))
	var later := Model.new()
	later.open(HAND)
	check("pending edits of a file that changed since are a conflict", later.restore_pending(kept) and later.conflict
			and later.save() != "" and "\"polyphony\": 9" in read(HAND), read(HAND))
	model.open(HAND)
	model.set_field("zed", "role", "bass")
	model.save()
	var stored := model.pending()
	check("nothing pending after a save", stored.is_empty())
	model.set_field("zed", "role", "pad")
	stored = model.pending()
	var next := Model.new()
	next.open(HAND)
	check("pending edits come back", next.restore_pending(stored) and next.entry("zed")["role"] == "pad" and next.is_dirty() and not next.conflict)

func write_bytes(path: String, bytes: PackedByteArray) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(bytes)
	file.close()

func test_encodings() -> void:
	var text := "{\"version\": 1, \"instruments\": {\"a\": {\"silent\": true, \"description\": \"café crème\"}, \"b\": {\"silent\": true}}}\n"
	# The same as Latin-1: one byte for each accented letter.
	var latin := PackedByteArray()
	for i in text.length():
		latin.append(text.unicode_at(i))
	var model := Model.new()
	write_bytes(HAND, latin)
	model.open(HAND)
	model.set_field("b", "role", "pad")
	check("a Latin-1 file is refused", model.problem == "not UTF-8 text" and not model.is_editable() and model.add("x", {"silent": true}) == "", model.problem)
	check("and keeps its bytes", model.save() != "" and model.create(HAND) == "" and FileAccess.get_file_as_bytes(HAND) == latin)

	for bom: bool in [false, true]:
		var mark := PackedByteArray([0xEF, 0xBB, 0xBF]) if bom else PackedByteArray()
		var label := "with a BOM" if bom else "with accents"
		write_bytes(HAND, mark + text.to_utf8_buffer())
		model.open(HAND)
		check(label + ": opens", model.is_editable() and model.entry("a").get("description") == "café crème" and model.check_disk() == "same", model.problem)
		model.set_field("b", "role", "pad")
		var error := model.save()
		check(label + ": saves right", error == "" and FileAccess.get_file_as_bytes(HAND) == mark + model.text().to_utf8_buffer()
				and "café crème" in model.text() and model.check_disk() == "same", error)

	# Read again after an outside change, without and with edits.
	write_bytes(HAND, text.to_utf8_buffer())
	model.open(HAND)
	write_bytes(HAND, latin)
	check("read again: refused", model.check_disk() == "reloaded" and model.problem == "not UTF-8 text" and model.save() != "" and FileAccess.get_file_as_bytes(HAND) == latin, model.problem)
	write_bytes(HAND, text.to_utf8_buffer())
	model.open(HAND)
	model.set_field("b", "role", "pad")
	var stored := model.pending()
	write_bytes(HAND, latin)
	check("changed to Latin-1 with edits: not written", model.save() != "" and model.conflict and FileAccess.get_file_as_bytes(HAND) == latin)
	model.keep_mine()
	check("also not after keeping the edits", "not UTF-8" in model.save() and FileAccess.get_file_as_bytes(HAND) == latin)
	var next := Model.new()
	next.open(HAND)
	check("restored edits: not written", not next.restore_pending(stored) and next.save() != "" and FileAccess.get_file_as_bytes(HAND) == latin)

func test_targets() -> void:
	for path: String in [PATCH, RESONATOR]:
		var cfg := Sound.configuration({"config": path})
		var found := Sound.targets(cfg)
		var names: Array = found.map(func(info: Dictionary) -> String: return info["target"])
		var player := AudioSynthPlayer.new()
		player.configuration = cfg
		var dead := names.filter(func(target: String) -> bool: return not player.has_parameter(target))
		player.free()
		check(path.get_file() + ": every target resolves", dead.is_empty() and "pitch" in names, str(names))
		if path == PATCH:
			check("VA: engine, voice and master effects", "waveform" in names and "fx0.cutoff" in names and "master.fx0.feedback" in names, str(names))
			var cutoff: Dictionary = found[names.find("fx0.cutoff")]
			check("a target reads as words", cutoff["label"] == "Low Pass cutoff (fx0.cutoff)", cutoff["label"])
			check("cutoff range from the inspector", cutoff["min"] == 20.0 and cutoff["max"] == 20000.0, str(cutoff))
			var lpf := Sound.default_control("lpf", cutoff)
			check("cutoff is written in Hz", lpf["out_lo"] == 20 and Sound.catalog_of("a", {"preset": "PadSynthPreset", "controls": {"lpf": lpf}}).map_control_value("a", "lpf", 800.0) == 800.0, str(lpf))
		else:
			check("resonator: its parameters", "decay" in names and "brightness" in names, str(names))

	# The suggestions are the built-in instruments' own mappings.
	var builtin := CatalogScript.load_default()
	for instrument: String in ["pad", "hat"]:
		var cfg := Sound.configuration({"preset": builtin.preset_name(instrument)})
		var usual := Sound.suggest(cfg)
		var made := Sound.catalog_of("x", {"preset": builtin.preset_name(instrument), "controls": usual})
		for control: String in ["lpf", "lpq", "hpf"]:
			if control in builtin.control_names(instrument):
				check("%s: suggested %s is the built-in's" % [instrument, control], made.control_target("x", control) == builtin.control_target(instrument, control)
						and made.control_range("x", control) == builtin.control_range(instrument, control), str(usual.get(control)))
			else:
				check("%s: no %s suggested" % [instrument, control], not usual.has(control), str(usual))

	check("a broken entry says why", "does not exist" in "\n".join(Sound.problems("x", {"config": DIR + "/none.tres"})))
	check("a dead control is reported", "no parameter 'fx9.cutoff'" in "\n".join(Sound.problems("x", {"config": PATCH,
			"controls": {"lpf": {"target": "fx9.cutoff", "lo": 20, "hi": 200}}})))

# What the next preview note sounds like.
func hear(panel: Panel_, seconds: float) -> PackedVector2Array:
	panel.stop()
	AudioServer.lock()
	panel.play_note()
	var playback: SynthAudioStreamPlayback = panel.get_audition().get_player().get_stream_playback()
	var out := playback.render_offline(int(seconds * AudioServer.get_mix_rate()))
	AudioServer.unlock()
	return out

# The energy of one channel from `from` seconds on.
func energy(frames: PackedVector2Array, from: float = 0.0, right: bool = false) -> float:
	var sum := 0.0
	for i in range(int(from * AudioServer.get_mix_rate()), frames.size()):
		sum += pow(frames[i].y if right else frames[i].x, 2.0)
	return sum

func slide(panel: Panel_, control: String, part: float) -> void:
	var slider: HSlider = panel.fields["try/" + control]
	slider.value = lerpf(slider.min_value, slider.max_value, part)

# Every kind of target: listed as part of the sound, and its slider is heard.
func test_control_targets(panel: Panel_) -> void:
	var cfg: VASynthConfiguration = (load(PATCH) as VASynthConfiguration).duplicate(true)
	cfg.master_effect_chain = null
	var danger := SynthMacro.new()
	danger.name = "danger"
	danger.default_value = 0.1
	cfg.macros = [danger] as Array[SynthMacro]
	var source := SynthMacroModSource.new()
	source.macro = "danger"
	source.min_value = 100.0
	source.max_value = 8000.0
	var cutoff: ModulatedParameter = Sound.parameter_of(cfg, "fx0.cutoff")
	cutoff.base_value = 0.0
	cutoff.source = source
	cutoff.mod_amount = 1.0
	save_patch(cfg, DIR + "/tense.tres")
	var tense := panel.add_sound(DIR + "/tense.tres")
	panel.model.set_control(tense, "lpf", {"target": "macro.danger", "lo": 0, "hi": 1, "out_lo": 0, "out_hi": 1})
	panel.model.set_control(tense, "depth", {"target": "fx0.cutoff.amount", "lo": 0, "hi": 1})
	panel.model.set_control(tense, "gone", {"target": "macro.none", "lo": 0, "hi": 1})
	panel.refresh()
	await process_frame
	var shown := func(control: String) -> String:
		var target: OptionButton = panel.fields["control/%s/target" % control]
		return target.get_item_text(target.selected)
	var offered: OptionButton = panel.fields["control/depth/target"]
	var texts: Array = range(offered.item_count).map(func(i: int) -> String: return offered.get_item_text(i))
	check("a macro is offered as a target", "Macro danger (macro.danger)" in texts, str(texts))
	check("macro and amount targets belong to the sound", shown.call("lpf") == "Macro danger (macro.danger)" and shown.call("depth") == "fx0.cutoff.amount",
			"%s, %s" % [shown.call("lpf"), shown.call("depth")])
	check("a macro the sound does not have is still told apart", "not in this sound" in shown.call("gone"), shown.call("gone"))
	check("a macro's slider starts at its default", is_equal_approx((panel.fields["try/lpf"] as HSlider).value, 0.1), str((panel.fields["try/lpf"] as HSlider).value))

	slide(panel, "lpf", 0.0)
	var dark := energy(hear(panel, 0.5))
	slide(panel, "lpf", 1.0)
	var bright := energy(hear(panel, 0.5))
	check("a macro's slider is heard", bright > dark * 1.5, "%f, %f" % [dark, bright])
	slide(panel, "depth", 0.0)
	var shallow := energy(hear(panel, 0.5))
	check("an amount's slider is heard", bright > shallow * 1.5, "%f, %f" % [shallow, bright])
	slide(panel, "depth", 1.0)

	# While a note sounds: the macro glides there, the note is not started again.
	slide(panel, "lpf", 0.0)
	await process_frame
	AudioServer.lock()
	panel.stop()
	panel.play_note()
	var held: SynthAudioStreamPlayback = panel.get_audition().get_player().get_stream_playback()
	var before := held.render_offline(8192)
	slide(panel, "lpf", 1.0)
	var after := held.render_offline(8192)
	AudioServer.unlock()
	await process_frame
	check("a macro moves a sounding note", energy(after) > energy(before) * 1.5, "%f, %f" % [energy(before), energy(after)])
	check("and does not start it again", not panel.get_audition().is_restart_pending())

	AudioServer.lock()
	panel.stop()
	panel.play_note()
	var playback: SynthAudioStreamPlayback = panel.get_audition().get_player().get_stream_playback()
	playback.render_offline(8192)
	slide(panel, "pan", 1.0)
	var moved := playback.render_offline(8192)
	AudioServer.unlock()
	check("pan moves a sounding note", energy(moved, 0.05, true) > energy(moved, 0.05) * 4.0, "%f, %f" % [energy(moved, 0.05), energy(moved, 0.05, true)])
	var right := hear(panel, 0.3)
	check("the next note is panned too", energy(right, 0.0, true) > energy(right) * 4.0, "%f, %f" % [energy(right), energy(right, 0.0, true)])
	panel.refresh()
	check("a rebuilt slider stays where it was put", is_equal_approx((panel.fields["try/pan"] as HSlider).value, 1.0), str((panel.fields["try/pan"] as HSlider).value))

	var harp := panel.add_sound("res://addons/godot_synth/presets/struck/harp.tres")
	var hat := panel.add_sound("res://addons/godot_synth/presets/drums/hi_hat.tres")
	check("add: the note of a preset file", panel.model.entry(harp)["default_note"] == 60 and panel.model.entry(hat)["default_note"] == 84,
			"%s, %s" % [panel.model.entry(harp)["default_note"], panel.model.entry(hat)["default_note"]])
	for case: Array in [[hat, "decay", 0.25], [harp, "decay", 0.5], [harp, "release", 0.9]]:
		panel.select(case[0])
		await process_frame
		var control: String = case[1]
		slide(panel, control, 0.0)
		var short := energy(hear(panel, 1.5), case[2])
		slide(panel, control, 1.0)
		var long := energy(hear(panel, 1.5), case[2])
		check("%s: the %s slider reaches the next note" % [case[0], control], long > short * 3.0 and long > 1.0e-6, "%s, %s" % [short, long])
	panel.stop()
	for added: String in [tense, harp, hat]:
		panel.select(added)
		panel.remove_selected()
	panel.select("choir")

# The power of one frequency in the first half second.
func power(frames: PackedVector2Array, hz: float) -> float:
	var c := 2.0 * cos(TAU * hz / RATE)
	var s1 := 0.0
	var s2 := 0.0
	for i in mini(RATE / 2, frames.size()):
		var s0 := frames[i].x + c * s1 - s2
		s2 = s1
		s1 = s0
	return s1 * s1 + s2 * s2 - c * s1 * s2

# A patch tuned an octave down: the suggested detune must leave it there.
func test_detune() -> void:
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(PadSynthPreset.new())
	cfg.effect_chain = EffectChain.new()
	cfg.get_parameter("pitch").base_value = -12.0
	var spec: Dictionary = Sound.suggest(cfg).get("detune", {})
	var catalog := Sound.catalog_of("x", {"preset": "PadSynthPreset", "controls": {"detune": spec}})
	check("detune lies a semitone around the patch's pitch", spec.get("out_lo") == -13 and spec.get("out_hi") == -11, str(spec))
	cfg.get_parameter("pitch").base_value = catalog.map_control_value("x", "detune", 0.0)
	var frames := SynthOfflineRenderer.render_note_stereo(cfg, 60, 1.0, 1.0)
	var low := power(frames, 130.813)
	var high := power(frames, 261.626)
	check("detune(0) sounds at the patch's pitch", low > high * 4.0, "130.8 Hz %f, 261.6 Hz %f" % [low, high])

func test_measure() -> void:
	for preset: String in ["PadSynthPreset", "KickDrumPreset"]:
		var entry := {"preset": preset}
		var note := 36 if preset == "KickDrumPreset" else 60
		var result := Sound.measure(Sound.configuration(entry), note)
		var kind := "hit" if preset == "KickDrumPreset" else "held"
		check(preset + ": measured as " + kind, result.get("kind") == kind and result.get("trim", 0.0) < 0.0, str(result))
		if result.get("kind") != kind:
			continue
		var cfg := Sound.configuration(entry)
		cfg.headroom_db -= float(result["trim"])
		var level := -120.0
		if kind == "held":
			level = Analysis.analyze(SynthOfflineRenderer.render_note_stereo(cfg, note, 1.0, 5.0, 3.0), RATE, []).total.lufs
		else:
			var peaks: Array[float] = []
			for i in 41:
				var peak := 0.0
				for frame: Vector2 in SynthOfflineRenderer.render_note_stereo(cfg, note, 1.0, 0.4, 0.125):
					peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
				peaks.append(linear_to_db(peak))
			peaks.sort()
			level = peaks[20]
		var target := -19.0 if kind == "held" else -10.0
		check(preset + ": within 1 dB of the common level", absf(level - target) <= 1.0, "%.2f, target %.0f" % [level, target])
	var quiet := Sound.configuration({"preset": "PadSynthPreset"})
	quiet.headroom_db = 24.0
	var low := Sound.measure(quiet, 60)
	check("a quiet sound is not turned up", low.get("trim") == 0.0 and "raise" in low.get("note", ""), str(low))

func test_cue_files() -> void:
	write(DIR + "/uses.cue", "state a:\n  s(\"zed abe\").slow(2)\n")
	write(DIR + "/binds.cue", "param p = 0\nstate a:\n  s(\"bass\")\nbind zed.lpf <- p 200..400\n")
	write(DIR + "/other.cue", "// zed\nstate a:\n  s(\"bass\")\n")
	var found := Sound.cue_files_using("zed", DIR)
	check("the cues that name an instrument", found == PackedStringArray([DIR + "/binds.cue", DIR + "/uses.cue"]), str(found))

func commit(panel: Panel_, key: String, text: String) -> void:
	var edit: LineEdit = panel.fields[key]
	edit.text = text
	edit.text_submitted.emit(text)

# Types into a field of the form without pressing Enter.
func type_in(panel: Panel_, key: String, text: String) -> void:
	var edit: LineEdit = panel.fields[key]
	edit.grab_focus()
	edit.text = text

func test_typing(panel: Panel_) -> void:
	panel.select("choir")
	type_in(panel, "description", "typed, not entered")
	check("save takes what is typed", panel.save() == "" and "typed, not entered" in read(Model.DEFAULT_PROJECT_PATH), panel.message.text)

	# The sound that plays has the trim of the form.
	panel.model.set_field("choir", "trim_db", 0.0)
	panel.play_note()
	var headroom := panel.get_audition().get_configuration().headroom_db
	panel.model.set_field("choir", "trim_db", -6.0)
	panel.play_note()
	check("a trim of -6 dB plays 6 dB quieter", is_equal_approx(panel.get_audition().get_configuration().headroom_db, headroom + 6.0),
			"%f after %f" % [panel.get_audition().get_configuration().headroom_db, headroom])
	panel.stop()
	panel.save()

	# A hand-written control without out_lo and out_hi.
	panel.model.remove_control("choir", "lpf")
	panel.model.set_control("choir", "lpf", {"target": "fx0.cutoff", "lo": 20, "hi": 20000})
	panel.refresh()
	(panel.fields["control/lpf/lo"] as SpinBox).value = 200
	(panel.fields["control/lpf/hi"] as SpinBox).value = 2000
	var catalog := Sound.catalog_of("choir", panel.model.entry("choir"))
	var shown := Vector2((panel.fields["control/lpf/out_lo"] as SpinBox).value, (panel.fields["control/lpf/out_hi"] as SpinBox).value)
	var real := Vector2(catalog.map_control_value("choir", "lpf", 200.0), catalog.map_control_value("choir", "lpf", 2000.0))
	check("editing lo and hi leaves the output range, and the form shows it", shown == Vector2(20, 20000) and real == shown, "%s shown, %s real" % [shown, real])
	panel.save()

	# Suggestions come from the sound as saved, not from the one a slider has moved.
	panel.try_control("detune", 100.0)
	panel.model.remove_control("choir", "detune")
	panel.suggest_controls()
	var suggested: Dictionary = panel.model.entry("choir")["controls"].get("detune", {})
	check("suggestions ignore what a slider moved", suggested.get("out_lo") == -1 and suggested.get("out_hi") == 1, str(suggested))
	await process_frame
	panel.save()

	# The file changes while something is typed.
	type_in(panel, "description", "typed during a change")
	write(Model.DEFAULT_PROJECT_PATH, read(Model.DEFAULT_PROJECT_PATH).replace("\"polyphony\": 6", "\"polyphony\": 7"))
	panel.check_disk()
	check("typed text survives an outside change", panel.model.conflict and panel.model.entry("choir").get("description") == "typed during a change"
			and panel.reload_button.visible, str(panel.model.entry("choir").get("description")))
	panel.reload()

	# Values no number field can hold do not break the form.
	write(Model.DEFAULT_PROJECT_PATH, "{\"version\": 1, \"instruments\": {\"odd\": {\"preset\": \"BassPreset\", \"trim_db\": null, \"default_note\": [1], \"controls\": {\"lpf\": {\"target\": \"fx0.cutoff\", \"lo\": null, \"hi\": 5}}}}}")
	panel.check_disk()
	panel.select("odd")
	check("a form for odd values is whole", panel.fields.has("control/lpf/out_hi") and panel.fields.has("play"), str(panel.fields.keys()))
	write(HAND, "{\"version\": 1, \"instruments\": {\"a\": {\"silent\": true, \"silent\": true}}}")
	var model := Model.new()
	model.open(HAND)
	check("a key that is there twice is named", "'silent' is there twice" in model.problem, model.problem)
	await process_frame

func test_panel(uid: String) -> void:
	ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, "")
	var panel := Panel_.new(1.0)
	var stored: Array[String] = []
	panel.store_setting = func(path: String) -> void:
		stored.append(path)
		ProjectSettings.set_setting(CatalogScript.PROJECT_SETTING, path)
	root.add_child(panel)
	panel.size = Vector2(900, 500)
	panel.load_project()
	check("no catalog: nothing unsaved", not panel.model.is_dirty() and panel.unsaved_message() == "" and panel.save() == "")
	check("no catalog: offers to create one", panel.create_button.visible and panel.add_sound(PATCH) == "")
	panel.create_button.pressed.emit()
	check("create writes the file and the setting", stored == [Model.DEFAULT_PROJECT_PATH] and FileAccess.file_exists(Model.DEFAULT_PROJECT_PATH) and panel.model.is_editable(), str(stored))

	var name := panel.add_sound(PATCH)
	var entry := panel.model.entry(name)
	check("add: name from the file, uid path, controls", name == "warm_choir" and entry.get("config") == uid
			and entry["controls"].has("lpf") and panel.selected == name, "%s %s" % [name, entry])
	check("the path is shown readable", PATCH in (panel.fields["source"] as Label).text, (panel.fields["source"] as Label).text)
	check("add: a patch that is no sound is refused", panel.add_sound(DIR + "/none.tres") == "" and panel.model.names().size() == 1)

	commit(panel, "name", "choir")
	await process_frame
	check("rename in the form", panel.model.names() == PackedStringArray(["choir"]) and panel.selected == "choir")
	commit(panel, "role", "pad")
	commit(panel, "tags", "soft, , wide")
	(panel.fields["polyphony"] as SpinBox).value = 6
	(panel.fields["default_note"] as SpinBox).value = 36
	entry = panel.model.entry("choir")
	check("fields are written", entry["role"] == "pad" and entry["tags"] == ["soft", "wide"] and entry["polyphony"] == 6 and entry["default_note"] == 36, str(entry))
	check("note name", (panel.fields["note_name"] as Label).text == "C2")
	var measured := panel.measure_selected()
	check("measure sets the trim", measured.has("trim") and is_equal_approx(float(panel.model.entry("choir")["trim_db"]), measured["trim"]) and measured["trim"] < 0.0, str(measured))

	panel.add_control("release_time")
	panel.choose_target("release_time", "pitch")
	await process_frame
	check("own control and target", panel.model.entry("choir")["controls"]["release_time"]["target"] == "pitch", str(panel.model.entry("choir")["controls"]))
	var preview: Object = panel.fields["control/lpf/preview"]
	check("curve preview", preview.values().size() == 33 and preview.values()[0] == 20.0 and preview.values()[32] == 20000.0)
	(panel.fields["control/lpf/hi"] as SpinBox).value = 8000
	check("a control's number is written", panel.model.entry("choir")["controls"]["lpf"]["hi"] == 8000)

	var patch_before := read(PATCH)
	check("plays", panel.play_note() and panel.get_audition().get_configuration() != null)
	var cutoff: float = Sound.parameter_of(panel.get_audition().get_configuration(), "fx0.cutoff").base_value
	var shown := (panel.fields["try/lpf"] as HSlider).value
	check("a slider follows an edited range", (panel.fields["try/lpf"] as HSlider).max_value == 8000.0)
	check("a slider starts where the sound is", absf(Sound.catalog_of("choir", panel.model.entry("choir")).map_control_value("choir", "lpf", shown) - cutoff) < 1.0,
			"%f for %f" % [shown, cutoff])
	(panel.fields["try/lpf"] as HSlider).value = 500.0
	var playing := panel.get_audition().get_configuration()
	var mapped := Sound.catalog_of("choir", panel.model.entry("choir")).map_control_value("choir", "lpf", 500.0)
	check("a slider moves the playing copy", absf(Sound.parameter_of(playing, "fx0.cutoff").base_value - mapped) < 0.01 and mapped > 500.0,
			"%f, %f" % [Sound.parameter_of(playing, "fx0.cutoff").base_value, mapped])
	check("the saved patch is not changed", read(PATCH) == patch_before and not is_equal_approx(Sound.parameter_of(load(PATCH), "fx0.cutoff").base_value, mapped))
	panel.stop()

	panel.undo()
	await process_frame
	check("undo", panel.model.entry("choir")["controls"]["lpf"]["hi"] == 20000 and (panel.fields["control/lpf/hi"] as SpinBox).value == 20000.0)
	panel.redo()
	check("redo", panel.model.entry("choir")["controls"]["lpf"]["hi"] == 8000)

	check("unsaved edits are reported", "cue_instruments.json" in panel.unsaved_message())
	var written: Array[String] = []
	panel.saved.connect(func(path: String) -> void: written.append(path))
	check("save", panel.save() == "" and written == [Model.DEFAULT_PROJECT_PATH] and panel.unsaved_message() == "")
	var catalog := CatalogScript.load_project()
	var source := "state a:\n  s(\"choir\").lpf(800)\n"
	var result: Dictionary = CheckerScript.check_source(source, "x.cue", catalog.validator_catalog())
	check("a cue with the new instrument passes the check", result["diagnostics"].is_empty(), str(result))
	var made := catalog.create_configuration("choir")
	check("and gets its sound, with every control alive", made != null and catalog.load_warnings(PackedStringArray(["choir"])).is_empty()
			and catalog.control_names("choir").has("release_time"), catalog.last_error)

	var builtin := panel.copy_builtin("bass", "bass")
	check("copy a built-in under its own name", builtin == "bass" and panel.model.entry("bass")["preset"] == "BassPreset", builtin)
	check("and says that cues play it now", "existing cues" in panel.message.text, panel.message.text)
	check("the copy has integers", typeof(panel.model.entry("bass")["polyphony"]) == TYPE_INT)
	panel.remove_selected()
	ResourceSaver.save(load(PATCH).duplicate(), DIR + "/bass.tres")
	check("a patch named like a built-in gets a name of its own", panel.add_sound(DIR + "/bass.tres") == "my_bass", panel.selected)
	check("renaming onto a built-in says that cues play it", panel.rename_selected("kick") and "existing cues" in panel.message.text, panel.message.text)
	await process_frame
	panel.remove_selected()
	panel.copy_builtin("bass", "bass")
	panel.search.text = "wide"
	panel.search.text_changed.emit("wide")
	check("search", panel.list.item_count == 2 and panel.list.get_item_text(1) == "choir", str(panel.list.item_count))
	panel.search.text = ""
	panel.select("lead", true)
	check("built-ins are read-only", not panel.fields.has("name") and panel.fields.has("copy") and panel.play_note())
	panel.stop()
	check("a silent marker does not replace the built-in one", panel.add_silent() == "my_marker" and not panel.fields.has("play"))
	check("preset", panel.add_preset("UIHoverPreset") == "ui_hover")
	panel.remove_selected()
	check("remove", not panel.model.has("ui_hover"))
	check("drag and drop is accepted", panel._can_drop(Vector2.ZERO, {"type": "files", "files": [PATCH]})
			and not panel._can_drop(Vector2.ZERO, {"type": "files", "files": ["res://a.png"]}))
	await test_typing(panel)
	await test_control_targets(panel)
	panel.visible = false
	check("hidden: nothing runs every frame", not panel.get_audition().is_processing())
	panel.shutdown()
	panel.queue_free()
	await process_frame
