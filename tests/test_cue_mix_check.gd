extends SceneTree
# CueMixCheck (cue/cue_mix_check.gd), its command line, and "Check mix" in the Cue dock.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_mix_check.gd

const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const AnalysisScript = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const MixScript = preload("res://addons/godot_synth/cue/editor/cue_mix_panel.gd")

const SR := 22050
const FOREST := "res://addons/godot_synth/cue/demo/forest_demo.cue"

var failures := 0
var checks := 0


func check(name: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if ok:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, ": ", detail)


# The built-in catalog, with "trim_db" (and other keys) of some instruments replaced.
func catalog_with(changes: Dictionary) -> CueCatalog:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(CatalogScript.DEFAULT_PATH))
	for name: String in changes:
		(data["instruments"][name] as Dictionary).merge(changes[name], true)
	return CatalogScript.from_dict(data)


func run_cue(lines: Array, catalog: CueCatalog = null, options: Dictionary = {}) -> Dictionary:
	var all := {"sample_rate": SR, "bars": 2, "max_bars": 8}
	all.merge(options, true)
	return MixCheckScript.run("\n".join(PackedStringArray(lines)) + "\n",
			catalog if catalog != null else CatalogScript.load_default(), all)


func found(result: Dictionary, code: String) -> Array:
	return (result["findings"] as Array).filter(func(f: Dictionary) -> bool: return f["code"] == code)


func describe(result: Dictionary) -> String:
	return str(result["findings"]) + str(result["diagnostics"])


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	test_clipping()
	test_layer_clipping()
	test_single_instrument()
	test_stinger()
	test_long_stingers()
	test_long_patterns()
	test_stinger_memory()
	test_layer_lines()
	test_not_checked()
	test_noise_doubt()
	test_noise_that_matters()
	test_small_stinger()
	test_advice_holds()
	test_compare_renderer()
	test_soft_clip_and_markers()
	test_progress_and_cancel()
	test_silent()
	test_voices()
	test_rules_and_errors()
	test_options()
	test_demo_and_command()
	await test_dock()
	print("%d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)


# Kick, snare, bass and lead on the same beat.
const LOUD := [
	"tempo 120",
	"state calm:",
	"  s(\"hat*4\")",
	"state loud:",
	"  s(\"kick*4\")",
	"  s(\"snare*4\")",
	"  n(\"0\").scale(\"D2:minor\").s(\"bass\")",
	"  note(\"[60,64,67,72]\").s(\"lead\")",
]


func test_clipping() -> void:
	var hot := {"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "bass": {"trim_db": -2.8}, "lead": {"trim_db": -9.5}}
	var result := run_cue(LOUD, catalog_with(hot))
	var clipping := found(result, "clipping")
	check("a loud state clips, the quiet one does not",
			result["ok"] and clipping.size() == 1 and clipping[0]["state"] == "loud" and clipping[0]["severity"] == "warning",
			describe(result))
	if clipping.is_empty():
		return
	var message: String = clipping[0]["message"]
	var rx := RegEx.create_from_string('Turn (.+?) down by ([0-9.]+) dB( each)? \\("trim_db"')
	var m := rx.search(message)
	check("the finding says what to turn down and by how much", m != null and "dB over full scale" in message, message)
	if m == null:
		return
	var names: Array = []
	for quoted: RegExMatch in RegEx.create_from_string('"([a-z]+)"').search_all(m.get_string(1)):
		names.append(quoted.get_string(1))
	check("it names the instrument it starts with", clipping[0]["instrument"] in names, message)
	check("its line is that instrument's line", clipping[0]["line"] == {"kick": 5, "snare": 6, "bass": 7, "lead": 8}.get(names[0]),
			str(clipping[0]))
	for name: String in names:
		hot[name]["trim_db"] = float(hot[name]["trim_db"]) - float(m.get_string(2))
	var after := run_cue(LOUD, catalog_with(hot))
	check("turned down as said, it no longer clips", found(after, "clipping").is_empty(), describe(after))
	# Far too hot for one or two instruments: everything has to come down.
	var all_hot := {"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "bass": {"trim_db": 0}, "lead": {"trim_db": 0}}
	var very := found(run_cue(LOUD, catalog_with(all_hot)), "clipping")
	var every := RegEx.create_from_string("every instrument, down by ([0-9.]+) dB")
	check("far over, it says to turn everything down", very.size() == 1
			and every.search(very[0]["message"]) != null, str(very))
	if very.size() == 1 and every.search(very[0]["message"]) != null:
		var cut := float(every.search(very[0]["message"]).get_string(1))
		for name: String in all_hot:
			all_hot[name]["trim_db"] = -cut
		var quiet := run_cue(LOUD, catalog_with(all_hot))
		check("and then it fits", found(quiet, "clipping").is_empty(), describe(quiet))


func test_layer_clipping() -> void:
	var cue := [
		"tempo 120",
		"param danger 0..1 = 0",
		"state a:",
		"  s(\"kick*4\")",
		"  layer more when danger > 0.5 fade 1:",
		"    s(\"snare*4\")",
		"    note(\"[60,64,67,72]\").s(\"lead\")",
	]
	var hot := catalog_with({"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "lead": {"trim_db": -2}})
	var result := run_cue(cue, hot)
	var clipping := found(result, "clipping")
	check("a layer that clips is found, and only with it on",
			clipping.size() == 1 and "with its layers on" in String(clipping[0]["message"]), describe(result))
	check("a state with layers has both loudness values",
			result["states"].size() == 1 and result["states"][0].has("lufs_layers")
			and result["states"][0]["lufs_layers"] > result["states"][0]["lufs"], str(result["states"]))


func test_single_instrument() -> void:
	var cue := ["tempo 120", "state a:", "  note(\"[48,52,55,60]\").s(\"kick\")"]
	var result := run_cue(cue, catalog_with({"kick": {"trim_db": 0, "polyphony": 8}}))
	var over := found(result, "instrument_clip")
	check("one instrument over full scale by itself is found",
			over.size() == 1 and over[0]["instrument"] == "kick" and over[0]["line"] == 3, describe(result))
	var said := RegEx.create_from_string("down by ([0-9.]+) dB").search(over[0]["message"] if over.size() == 1 else "")
	var quieter := run_cue(cue, catalog_with({"kick": {"trim_db": -float(said.get_string(1)) if said else 0.0, "polyphony": 8}}))
	check("turned down, it is not", found(quieter, "instrument_clip").is_empty(), describe(quieter))


func test_stinger() -> void:
	var cue := [
		"tempo 120",
		"state a:",
		"  s(\"kick*4\")",
		"stinger boom on beat: stack(s(\"kick\"), s(\"snare\"), note(\"[60,64,67]\").s(\"lead\"))",
		"stinger nothing on beat: s(\"hat\").gain(0)",
	]
	var result := run_cue(cue, catalog_with({"kick": {"trim_db": 0}, "snare": {"trim_db": 0}, "lead": {"trim_db": -3}}))
	var clipping := found(result, "clipping")
	check("a stinger that clips over the first state is found",
			clipping.size() == 1 and "Stinger \"boom\" over state \"a\"" in String(clipping[0]["message"]), describe(result))


func test_long_stingers() -> void:
	var boom := "stack(s(\"kick\"), s(\"kick\"), s(\"snare\"), s(\"snare\"), note(\"[60,64,67,72]\").s(\"lead\"))"
	var result := run_cue(["tempo 120", "state a:", "  s(\"kick*4\")", "stinger boom on 4 bars: " + boom])
	check("a stinger that waits four bars is rendered",
			found(result, "clipping").size() == 1 and "Stinger \"boom\"" in String(found(result, "clipping")[0]["message"]),
			describe(result))
	var mute := run_cue(["state a:", "  s(\"kick*4\")", "stinger hush on 4 bars: s(\"kick\").gain(0)"])
	check("and found silent when it is", found(mute, "silent_stinger").size() == 1, describe(mute))
	var far := run_cue(["state a:", "  s(\"kick*4\")", "stinger far on 16 bars: s(\"kick\")"])
	check("one that starts too late is a warning that names the limit", found(far, "stinger_not_checked").size() == 1
			and found(far, "stinger_not_checked")[0]["severity"] == "warning"
			and "up to bar 9" in String(found(far, "stinger_not_checked")[0]["message"])
			and MixCheckScript.summary(far) == "1 warning; 1 stinger not checked", describe(far) + MixCheckScript.summary(far))
	# Bar 2 of the state is loud, bar 3 is not: where the stinger is put shows.
	var where := run_cue(["tempo 120", "state a:", "  note(\"[36,40,43,48]\").s(\"kick\").mask(\"<0 1 0 0 0 0 0 0>\")",
			"stinger on_top on bar: note(\"[36,40]\").s(\"kick\")"], catalog_with({"kick": {"trim_db": -2.0, "polyphony": 16}}))
	check("a stinger starts at the second bar", found(where, "clipping").any(
			func(f: Dictionary) -> bool: return "Stinger" in String(f["message"])), describe(where))


func test_stinger_memory() -> void:
	var result := run_cue(["tempo 20", "state a:", "  s(\"kick\")", "stinger far on 32 bars: s(\"kick\")"], null,
			{"sample_rate": 44100, "bars": 1, "max_bars": 32})
	var left := found(result, "stinger_not_checked")
	check("a stinger that does not fit in memory says so", left.size() == 1
			and "memory" in String(left[0]["message"]) and not "too late" in String(left[0]["message"]), describe(result))


func test_long_patterns() -> void:
	var rep := run_cue(["tempo 120", "state rep:", "  s(\"kick*4\").mask(\"<0!15 1>\")"], null, {"bars": 8, "max_bars": 32})
	check("repeats inside <...> are counted", not MixCheckScript.has_warnings(rep) and rep["states"][0]["bars"] == 16
			and not rep["states"][0]["silent"], describe(rep) + str(rep["states"]))
	var lets := run_cue(["let tail = s(\"<~!11 kick>\")", "state a:", "  tail"], null, {"bars": 8, "max_bars": 32})
	check("so are those of a let", lets["states"][0]["bars"] == 12, str(lets["states"]))
	var later := run_cue(["state a:", "  s(\"<~!40 kick>\")"])
	check("a note after the rendered bars is no silent warning", not MixCheckScript.has_warnings(later)
			and found(later, "silent_start").size() == 1 and "first 40 bars" in String(found(later, "silent_start")[0]["message"]),
			describe(later))
	var loud := run_cue(["tempo 120", "state a:",
			"  stack(s(\"kick*4\"), s(\"kick*4\"), s(\"snare*4\"), s(\"snare*4\")).mask(\"<0!12 1>\")",
			"  s(\"kick\").gain(0.2)"], null, {"bars": 8, "max_bars": 32})
	check("clipping in a late bar is found", not found(loud, "clipping").is_empty(), describe(loud))
	var slow := run_cue(["tempo 20", "state a:", "  s(\"kick*4\")"], null, {"bars": 40, "sample_rate": 44100})
	check("a state too long for memory is cut short and said so", found(slow, "state_partly_checked").size() == 1
			and found(slow, "state_partly_checked")[0]["severity"] == "info" and slow["states"][0]["bars"] < 40, describe(slow))
	check("and the summary says that not all was checked",
			MixCheckScript.summary(slow) == "no warnings in what was checked; 1 state only partly checked", MixCheckScript.summary(slow))
	# Two players that only meet in bar 16, where fewer notes start than in bar 1.
	var meet := run_cue(["state a:", "  s(\"kick\").mask(\"<1 0 0 0 0>\")", "  s(\"snare\").mask(\"<0 1 0 0 0 0 0>\")",
			"  note(\"[60,64,67]\").s(\"lead\").mask(\"<1 0>\")"], null, {"bars": 2, "max_bars": 32})
	check("players that meet late are rendered", meet["states"][0]["bars"] == 16, str(meet["states"]))


func test_not_checked() -> void:
	var cue := ["tempo 20", "state long:", "  intro 32:", "    s(\"kick\")", "  s(\"kick*4\")",
			"state fine:", "  s(\"kick*4\")"]
	var result := run_cue(cue)
	check("a state not checked at all is a warning", found(result, "state_not_checked").size() == 1
			and found(result, "state_not_checked")[0]["severity"] == "warning" and result["states"].size() == 1,
			describe(result))
	var path := "user://mix_check_long.cue"
	write(path, "\n".join(PackedStringArray(cue)) + "\n")
	var command := MixCheckScript.command(PackedStringArray([path, "--sample-rate", str(SR), "--bars", "1"]))
	check("command: exit 1 and said in the first line", command["exit_code"] == 1
			and String(command["lines"][0]).ends_with("1 warning; 1 state not checked"), str(command["lines"].slice(0, 2)))
	DirAccess.remove_absolute(path)


# LOUD turned down until it is about 1.3 dB over: the peaks of its renders are 0.3 dB apart, so
# every one is over, and it is within the room for noise, so they are rendered again.
const BARELY_LOUD := {"kick": {"trim_db": -2.0}, "snare": {"trim_db": -2.0}, "bass": {"trim_db": -4.8},
		"lead": {"trim_db": -11.5}}


# As if every further render were under full scale.
class UnderAgain:
	extends MixCheckScript._Check

	var asked: int = 0
	var under: int = 1   # the number of calls that come out under

	func _peaks_again(_tracks: Array[MixCheckScript._Track], _frames: int) -> PackedFloat64Array:
		asked += 1
		return PackedFloat64Array([0.9 if asked <= under else 1.2])


# Keeps the peaks of the further renders.
class Listening:
	extends MixCheckScript._Check

	var peaks := PackedFloat64Array()

	func _peaks_again(tracks: Array[MixCheckScript._Track], frames: int) -> PackedFloat64Array:
		peaks = super._peaks_again(tracks, frames)
		return peaks


func run_stubbed(check_of: MixCheckScript._Check, lines: Array, catalog: CueCatalog) -> Dictionary:
	check_of.options = MixCheckScript.DEFAULTS.duplicate()
	check_of.options.merge({"sample_rate": SR, "bars": 2, "max_bars": 8}, true)
	check_of.catalog = catalog
	return check_of.run("\n".join(PackedStringArray(lines)) + "\n")


func test_noise_that_matters() -> void:
	var result := run_cue(LOUD, catalog_with(BARELY_LOUD))
	var clipping := found(result, "clipping")
	check("noise: over in every render stays a warning", clipping.size() == 1 and clipping[0]["severity"] == "warning"
			and not "now and then" in String(clipping[0]["message"]), describe(result))
	var listening := Listening.new()
	run_stubbed(listening, LOUD, catalog_with(BARELY_LOUD))
	var peaks: Array = Array(listening.peaks).map(func(peak: float) -> float: return linear_to_db(peak))
	check("noise: a further render is as loud as the first", peaks.size() == 3
			and peaks.all(func(db: float) -> bool: return db > 0.5 and db < 2.0), str(peaks))
	var doubted := UnderAgain.new()
	result = run_stubbed(doubted, LOUD, catalog_with(BARELY_LOUD))
	clipping = found(result, "clipping")
	check("noise: under in another render is information", doubted.asked == 1 and clipping.size() == 1
			and clipping[0]["severity"] == "info" and "now and then (1 of 2" in String(clipping[0]["message"]),
			describe(result))
	# The defaults are the louder setting and come out as information, the other one as a warning.
	var cue: Array = ["param d 0..1 = 0"] + LOUD + ["bind bass.gain <- d 1..0.7"]
	var both := UnderAgain.new()
	result = run_stubbed(both, cue, catalog_with(BARELY_LOUD))
	clipping = found(result, "clipping")
	check("noise: a warning ranks over louder information", both.asked == 2 and clipping.size() == 1
			and clipping[0]["severity"] == "warning", describe(result))


# A lead chord over a bass, no noise, a little over full scale: the bass is the louder part, and the
# stinger is what to name.
func test_small_stinger() -> void:
	var cue := ["tempo 120", "state a:", "  note(\"[36,43,48]\").s(\"bass\")",
			"stinger chord on beat: note(\"[60,64,67]\").s(\"lead\")"]
	var changes := {"bass": {"trim_db": 0.0}, "lead": {"trim_db": 0.0}}
	var probe := run_cue(cue, catalog_with(changes))
	var said := RegEx.create_from_string("add up to ([0-9.]+) dB")
	var m: RegExMatch = null
	if found(probe, "clipping").size() == 1:
		m = said.search(found(probe, "clipping")[0]["message"])
	check("small stinger: the probe clips", m != null, describe(probe))
	if m == null:
		return
	for name: String in changes:
		changes[name]["trim_db"] += 0.3 - float(m.get_string(1))
	var result := run_cue(cue, catalog_with(changes))
	var clipping := found(result, "clipping")
	check("small stinger: under 0.5 dB over is still told", clipping.size() == 1
			and "Stinger" in String(clipping[0]["message"]), describe(result))
	check("small stinger: the stinger is named, not the state under it", clipping.size() == 1
			and clipping[0]["instrument"] == "lead" and not "\"bass\"" in String(clipping[0]["message"]), describe(result))


# A small overshoot is only put down to noise when other renders show it.
func test_noise_doubt() -> void:
	var cue := ["tempo 120", "state a:", "  note(\"[36,43]\").s(\"bass\")", "  note(\"[60,64,67]\").s(\"lead\")",
			"  note(\"[48,55]\").s(\"pad\")"]
	var changes := {"bass": {"trim_db": 0.0}, "lead": {"trim_db": 0.0}, "pad": {"trim_db": 0.0}}
	var probe := run_cue(cue, catalog_with(changes), {"bars": 2})
	# Turned so that the sum is 0.3 dB over, without noise and then with a very quiet hat.
	var off: float = 0.3 - probe["states"][0]["peak_dbfs"]
	for name: String in changes:
		changes[name]["trim_db"] = off
	var clean := run_cue(cue, catalog_with(changes), {"bars": 2})
	var hat := run_cue(cue + ["  s(\"hat*4\").gain(0.02)"], catalog_with(changes), {"bars": 2})
	var clipping := found(hat, "clipping")
	check("noise that does not matter leaves the warning", found(clean, "clipping").size() == 1
			and found(clean, "clipping")[0]["severity"] == "warning" and clipping.size() == 1
			and clipping[0]["severity"] == "warning" and not "now and then" in String(clipping[0]["message"]),
			describe(clean) + describe(hat))
	check("and no room for noise in the cut", clipping.size() == 1 and not "for noise" in String(clipping[0]["message"]),
			describe(hat))


func test_layer_lines() -> void:
	var result := run_cue(["param d 0..1 = 0", "state a:", "  s(\"kick\").gain(0.1)", "  layer up when d > 0.5:",
			"    note(\"[36,40,43,48]\").s(\"kick\")", "  layer down when d < 0.5:", "    note(\"[36,40,43,48]\").s(\"snare\")"],
			catalog_with({"kick": {"trim_db": 0, "polyphony": 8}, "snare": {"trim_db": 0, "polyphony": 8}}))
	var at: Array = found(result, "instrument_clip").map(func(f: Dictionary) -> int: return f["line"])
	at.sort()
	check("a finding of a layer points at the layer's line", at == [5, 7], describe(result))
	var both := run_cue(["param d 0..1 = 0.5", "state a:", "  s(\"hat\")", "  layer up when d > 0.7:",
			"    note(\"[36,40,43,48]\").s(\"kick\")", "    note(\"[36,40,43,48]\").s(\"snare\")", "  layer down when d < 0.3:",
			"    note(\"[36,40,43,48]\").s(\"kick\")", "    note(\"[36,40,43,48]\").s(\"snare\")"],
			catalog_with({"kick": {"trim_db": 0, "polyphony": 8}, "snare": {"trim_db": 0, "polyphony": 8}}))
	var said: Array = found(both, "clipping").map(func(f: Dictionary) -> String: return f["message"])
	check("two layer settings that clip are told apart", said.size() == 2
			and said.any(func(m: String) -> bool: return "(d = 1)" in m)
			and said.any(func(m: String) -> bool: return "(d = 0)" in m), describe(both))


# Following the advice has to hold for renders to come: noise differs in each.
func test_advice_holds() -> void:
	var drums := ["tempo 120", "state a:", "  s(\"kick*4\")", "  s(\"snare*4\")", "  s(\"hat*8\")"]
	var cues := {
		"the loud cue": [LOUD, {"kick": {"trim_db": 0}, "snare": {"trim_db": 0}}],
		"drums": [drums, {"snare": {"trim_db": 0}, "kick": {"trim_db": 0}, "hat": {"trim_db": 0}}],
	}
	for name: String in cues:
		var changes: Dictionary = (cues[name][1] as Dictionary).duplicate(true)
		var result := run_cue(cues[name][0], catalog_with(changes), {"bars": 1})
		var rx := RegEx.create_from_string("Turn (.+?) down by ([0-9.]+) dB")
		var m: RegExMatch = null
		if found(result, "clipping").size() == 1:
			m = rx.search(found(result, "clipping")[0]["message"])
		check("advice: " + name + " clips and says what to do", m != null, describe(result))
		if m == null:
			continue
		var cut := float(m.get_string(2))
		var which: Array = []
		for quoted: RegExMatch in RegEx.create_from_string('"([a-z]+)"').search_all(m.get_string(1)):
			which.append(quoted.get_string(1))
		if which.is_empty():
			which = result["instruments"].map(func(e: Dictionary) -> String: return e["instrument"])
		for instrument: String in which:
			var entry: Dictionary = changes.get_or_add(instrument, {})
			var was: float = entry.get("trim_db", CatalogScript.load_default().trim_db(instrument))
			entry["trim_db"] = was - cut
		var left := 0
		var last := ""
		for i: int in 20:
			randi()
			var again := run_cue(cues[name][0], catalog_with(changes), {"bars": 1})
			if not found(again, "clipping").is_empty():
				left += 1
				last = describe(again)
		check("advice: " + name + " does not clip in 20 more renders", left == 0, "%d of 20: %s" % [left, last])


func test_silent() -> void:
	var result := run_cue([
		"state muted:",
		"  s(\"kick*4\").gain(0)",
		"state masked:",
		"  s(\"hat*4\").mask(\"0\")",
		"state quiet:",
		"  silence",
		"state heard:",
		"  s(\"kick*4\")",
	])
	var silent := found(result, "silent_state")
	var names: Array = silent.map(func(f: Dictionary) -> String: return f["state"])
	names.sort()
	check("a gain of 0 and a mask make a state silent, silence does not", names == ["masked", "muted"], describe(result))
	check("its line is the state's line",
			silent.any(func(f: Dictionary) -> bool: return f["state"] == "muted" and f["line"] == 1), str(silent))
	var by_game := run_cue(["param danger 0..1 = 0", "state a:", "  s(\"hat*4\").gain(game(\"danger\"))"])
	check("a state a param turns up is not silent", found(by_game, "silent_state").is_empty(), describe(by_game))


func test_voices() -> void:
	var cue := ["tempo 120", "state a:", "  s(\"kick*4\")", "  note(\"[60,64,67,72]\").s(\"lead\")"]
	var result := run_cue(cue, catalog_with({"lead": {"polyphony": 2}}))
	var cut := found(result, "voices")
	check("too few voices are found, for the right instrument",
			cut.size() == 1 and cut[0]["instrument"] == "lead" and cut[0]["line"] == 4
			and "2 voices" in String(cut[0]["message"]), describe(result))
	var lead: Array = result["instruments"].filter(func(e: Dictionary) -> bool: return e["instrument"] == "lead")
	check("the instrument says its voices and its cost",
			lead.size() == 1 and lead[0]["polyphony"] == 2 and lead[0]["cut"] > 0 and lead[0]["held"] == 4
			and lead[0]["cost_percent"] > 0.0, str(lead))
	check("enough voices, no finding", found(run_cue(cue, catalog_with({"lead": {"polyphony": 32}})), "voices").is_empty())


func test_rules_and_errors() -> void:
	var result := run_cue([
		"param danger 0..1 = 1",
		"state a:",
		"  s(\"kick*4\")",
		"state b:",
		"  s(\"hat*4\")",
		"when danger > 0.5: a -> b",
	])
	check("a rule does not take the check out of a state", result["ok"]
			and result["states"][0]["peak_dbfs"] > result["states"][1]["peak_dbfs"] - 30.0
			and result["instruments"].size() == 2 and found(result, "silent_state").is_empty(), describe(result))
	var bad := run_cue(["state a:", "  s(\"nothing_of_the_kind\")"])
	check("a wrong cue gives diagnostics", not bad["ok"] and not bad["diagnostics"].is_empty()
			and bad["diagnostics"][0]["line"] == 2 and bad["findings"].is_empty(), describe(bad))
	var stopped := MixCheckScript.run("state a:\n  s(\"kick*4\")\n", CatalogScript.load_default(), {},
			func() -> bool: return true)
	check("a cancelled check says so", stopped["cancelled"] and not stopped["ok"], describe(stopped))


func test_options() -> void:
	var cue := ["state soft:", "  s(\"hat*4\").gain(0.2)", "state hard:", "  s(\"kick*4\")"]
	var plain := run_cue(cue)
	var spread := found(plain, "spread")
	check("the spread is information by default", spread.size() == 1 and spread[0]["severity"] == "info"
			and not MixCheckScript.has_warnings(plain), describe(plain))
	var strict := run_cue(cue, null, {"max_spread_lu": 1.0, "cost": false})
	check("max_spread_lu makes it a warning", found(strict, "spread")[0]["severity"] == "warning", describe(strict))
	check("cost can be left out", not strict["instruments"][0].has("cost_percent"), str(strict["instruments"]))
	var target := run_cue(cue, null, {"target_lufs": -5.0})
	check("target_lufs warns about states away from it", found(target, "target").size() == 2, describe(target))
# What the check reports, against CueRenderer playing the same state with the same params.
const BUSY := [
	"tempo 100",
	"seed 3",
	"param d 0..1 = 0.5",
	"param level 0..1 = 0.4",
	"param h 0..1 = 0.5",
	"state a tempo 140:",
	"  intro 1:",
	"    note(\"[36,48,55,60,64]*2\").s(\"bass\")",
	"  note(\"36*4\").s(\"bass\")",
	"  note(\"[60,67]*2\").s(\"pad\")",
	"  s(\"marker*4\")",
	"  layer up when d > 0.7:",
	"    n(\"0 2 4 7\").scale(\"D4:minor\").s(\"lead\")",
	"  layer down when d < 0.3:",
	"    note(\"[72,76,79]*4\").s(\"lead\")",
	"  layer calm when h < 0.3:",
	"    note(\"[43,50]*8\").s(\"bass\")",
	"duck pad by bass to 0.2 over 0.2",
	"bind bass.gain <- level 0.1..1",
]


func test_compare_renderer() -> void:
	var source := "\n".join(PackedStringArray(BUSY)) + "\n"
	var catalog := catalog_with({"bass": {"trim_db": -6}, "lead": {"polyphony": 2}})
	var result := MixCheckScript.run(source, catalog, {"sample_rate": SR, "bars": 2, "max_bars": 4})
	if not result["ok"]:
		check("compare: the busy cue is checked", false, describe(result))
		return
	var state: Dictionary = result["states"][0]
	# The defaults, the params up, and those a layer needs low, set low.
	var variants := [{}, {"d": 1.0, "level": 1.0, "h": 0.0}, {"d": 0.0, "level": 1.0, "h": 0.0}]
	var loudest := 0.0
	var lufs := []
	var cut := 0
	for params: Dictionary in variants:
		var events: Array = []
		for name: String in params:
			events.append({"at": 0.0, "set_param": name, "value": params[name]})
		var render := RendererScript.render(source, {"duration_cycles": 1 + state["bars"], "sample_rate": SR,
				"tail_sec": 0.0, "events": events}, catalog)
		var frames: PackedVector2Array = render["frames"]
		for v: Vector2 in frames:
			loudest = maxf(loudest, maxf(absf(v.x), absf(v.y)))
		var body: int = render["sections"][0]["start_frame"]
		for section: Dictionary in render["sections"]:
			if section.get("part", "") == "body":
				body = section["start_frame"]
		lufs.append(AnalysisScript.analyze(frames.slice(body), SR, [])["total"]["lufs"])
		if params.is_empty():
			var notes: int = render["events"].filter(func(e: Dictionary) -> bool:
				return e["type"] == "note" and e["velocity"] > 0.0).size()
			check("compare: the same notes", state["notes"] == notes, "%d, renderer %d" % [state["notes"], notes])
	check("compare: the same peak", absf(state["peak_dbfs"] - linear_to_db(loudest)) < 0.05,
			"%f, renderer %f" % [state["peak_dbfs"], linear_to_db(loudest)])
	check("compare: the same loudness", absf(state["lufs"] - lufs[0]) < 0.05, "%f, renderer %f" % [state["lufs"], lufs[0]])
	check("compare: the same loudness with the layers on", absf(state.get("lufs_layers", 0.0) - lufs[1]) < 0.05,
			"%f, renderer %f" % [state.get("lufs_layers", 0.0), lufs[1]])
	check("compare: lead runs out of voices", not found(result, "voices").is_empty(), describe(result))


class SoftCatalog:
	extends CueCatalog

	func create_configuration(name: String) -> SynthConfiguration:
		var config := super.create_configuration(name)
		if config != null:
			config.soft_clip = true
		return config


func test_soft_clip_and_markers() -> void:
	var plain := catalog_with({"kick": {"trim_db": 0, "polyphony": 8}})
	var soft := SoftCatalog.new()
	soft._inst = plain._inst
	var source := "state a:\n  note(\"[48,52,55,60]\").s(\"kick\")\n"
	var result := MixCheckScript.run(source, soft, {"sample_rate": SR, "bars": 2})
	var render := RendererScript.render(source, {"duration_cycles": 2, "sample_rate": SR, "tail_sec": 0.0}, soft)
	var loudest := 0.0
	for v: Vector2 in render["frames"]:
		loudest = maxf(loudest, maxf(absf(v.x), absf(v.y)))
	check("a soft-clipping instrument is not said to be cut off, and is limited as it plays",
			found(result, "instrument_clip").is_empty() and found(result, "clipping").is_empty()
			and result["states"][0]["peak_dbfs"] <= 0.0 and absf(result["states"][0]["peak_dbfs"] - linear_to_db(loudest)) < 1.5,
			describe(result) + str(result["states"]) + str(linear_to_db(loudest)))
	var markers := run_cue(["state a:", "  s(\"marker*4\")", "state b:", "  s(\"kick*4\")"])
	check("a state of markers only is not silent by mistake", not MixCheckScript.has_warnings(markers), describe(markers))


func test_progress_and_cancel() -> void:
	var seen: Array[float] = []
	run_cue(["state a:", "  s(\"kick*4\")", "  s(\"hat*8\")"], null,
			{"bars": 8, "progress": func(f: float) -> void: seen.append(f)})
	var sorted := seen.duplicate()
	sorted.sort()
	check("progress moves within one state", seen.size() > 5 and sorted == seen and seen[0] < 0.5 and seen.back() <= 1.0,
			str(seen.slice(0, 8)))
	# Cancel at different moments of a longer check: it has to return soon after.
	var cue := "tempo 60\nstate a:\n  s(\"kick*4\")\n  s(\"hat*8\")\n  note(\"[60,64]\").s(\"pad\")\n"
	var slowest := 0
	for after: int in [50, 400, 1200, 2500]:
		var began := Time.get_ticks_msec()
		var asked: Array[int] = [0]
		var result := MixCheckScript.run(cue, CatalogScript.load_default(), {}, func() -> bool:
			if Time.get_ticks_msec() - began < after:
				return false
			if asked[0] == 0:
				asked[0] = Time.get_ticks_msec()
			return true)
		if asked[0] > 0:
			slowest = maxi(slowest, Time.get_ticks_msec() - asked[0])
	check("a check is cancelled within a moment", slowest < 500, "%d ms" % slowest)


func test_demo_and_command() -> void:
	var forest := MixCheckScript.run(FileAccess.get_file_as_string(FOREST), CatalogScript.load_default(), {"sample_rate": SR})
	check("the forest demo has no warnings", forest["ok"] and not MixCheckScript.has_warnings(forest), describe(forest))

	var dir := "user://mix_check_test"
	DirAccess.make_dir_recursive_absolute(dir)
	write(dir + "/fine.cue", "state a:\n  s(\"kick*4\")\n")
	write(dir + "/silent.cue", "state a:\n  s(\"kick*4\").gain(0)\n")
	write(dir + "/wrong.cue", "state a:\n  s(\"nothing_of_the_kind\")\n")
	var rate := ["--sample-rate", str(SR), "--bars", "1"]
	var fine := MixCheckScript.command(PackedStringArray([dir + "/fine.cue"] + rate))
	check("command: exit 0 without warnings", fine["exit_code"] == 0 and "no warnings" in String(fine["lines"][0]), str(fine))
	var silent := MixCheckScript.command(PackedStringArray([dir + "/silent.cue", "--json"] + rate))
	var line: Variant = JSON.parse_string(silent["lines"][0])
	check("command: exit 1 with warnings, one JSON line", silent["exit_code"] == 1 and silent["lines"].size() == 1
			and line is Dictionary and line["ok"] and line["findings"][0]["code"] == "silent_state", str(silent))
	var all := MixCheckScript.command(PackedStringArray([dir] + rate))
	check("command: exit 2 for a cue with errors in a folder", all["exit_code"] == 2, str(all))
	check("command: exit 2 for wrong usage", MixCheckScript.command(PackedStringArray())["exit_code"] == 2
			and MixCheckScript.command(PackedStringArray(["x.cue", "--bars"]))["exit_code"] == 2
			and MixCheckScript.command(PackedStringArray(["x.cue", "--nope"]))["exit_code"] == 2)
	for name: String in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir + "/" + name)
	DirAccess.remove_absolute(dir)


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func wait_for(mix: Node) -> bool:
	var until := Time.get_ticks_msec() + 120000
	while mix.is_checking() and Time.get_ticks_msec() < until:
		await process_frame
	return not mix.is_checking()


# The dock itself (an EditorDock) only exists in the editor, so this puts "Check mix" on a panel
# as cue_editor_dock.gd does.
func test_dock() -> void:
	var path := "user://mix_check_dock.cue"
	write(path, "state a:\n  s(\"kick*4\")\n")
	var panel := PanelScript.new()
	panel.recovery_dir = "user://mix_check_recovery"
	root.add_child(panel)
	var mix := MixScript.new(panel)
	var jumps: Array[int] = [0]
	mix.line_requested.connect(func() -> void: jumps[0] += 1)
	check("dock: the button waits for a tab", mix.button.disabled and not mix.visible)
	panel.open_file(path)
	var entry = panel.current_entry()
	# Not saved: what is checked is what is typed.
	entry.editor.replace_text("state a:\n  s(\"kick*4\").gain(0)\n")
	mix.button.pressed.emit()
	check("dock: the check runs beside the editor", mix.is_checking() and mix.visible and mix.cancel_button.visible)
	var done: bool = await wait_for(mix)
	check("dock: the result is listed", done and mix.list.item_count > 0 and "silent" in mix.list.get_item_text(0)
			and "1 warning." in mix.status.text, mix.status.text)
	entry.editor.code.set_caret_line(1)
	mix.list.item_selected.emit(0)
	check("dock: a click goes to the line", entry.editor.code.get_caret_line() == 0 and jumps[0] == 1,
			str(entry.editor.code.get_caret_line()))
	entry.editor.code.set_caret_line(1)
	entry.editor.code.insert_text_at_caret("// more\n")
	await process_frame
	check("dock: a result for older text is marked", "changed since" in mix.status.text, mix.status.text)

	entry.editor.replace_text("state a:\n  s(\"nothing_of_the_kind\")\n")
	mix.button.pressed.emit()
	await wait_for(mix)
	check("dock: errors of the cue are listed", "has errors" in mix.status.text
			and mix.list.get_item_text(0).begins_with("line 2:"), mix.status.text)

	# Long enough that a check that runs on is noticed.
	var long := "tempo 30\nstate a:\n  s(\"kick*4\")\n  s(\"hat*8\")\n  note(\"[60,64]\").s(\"pad\")\n"
	entry.editor.replace_text(long)
	mix.button.pressed.emit()
	var job = mix._job
	await create_timer(0.3).timeout
	mix.cancel_button.pressed.emit()
	check("dock: cancel", not mix.is_checking() and "cancelled" in mix.status.text and mix.list.item_count == 0, mix.status.text)
	var began := Time.get_ticks_msec()
	while mix._task.is_busy() and Time.get_ticks_msec() - began < 30000:
		await process_frame
	check("dock: cancel stops the work", Time.get_ticks_msec() - began < 1000 and job.result.get("cancelled", false),
			"%d ms" % (Time.get_ticks_msec() - began))

	mix.button.pressed.emit()
	entry.editor.set_saved_text(entry.editor.get_text())
	panel.close(entry)
	check("dock: closing the tab during a check", not mix.is_checking() and not mix.visible)

	panel.open_file(path)
	panel.current_entry().editor.replace_text(long)
	mix.button.pressed.emit()
	job = mix._job
	await create_timer(0.3).timeout
	began = Time.get_ticks_msec()
	mix.shutdown()
	check("dock: shutting down stops the work", not mix.is_checking() and not mix._task.is_busy()
			and Time.get_ticks_msec() - began < 1000 and job.result.get("cancelled", false),
			"%d ms" % (Time.get_ticks_msec() - began))
	mix.button.pressed.emit()
	panel.shutdown()
	root.remove_child(panel)
	panel.free()   # with a check running
	DirAccess.remove_absolute(path)
	# What shutting down kept of the unsaved text.
	for name: String in DirAccess.get_files_at("user://mix_check_recovery"):
		DirAccess.remove_absolute("user://mix_check_recovery/" + name)
	DirAccess.remove_absolute("user://mix_check_recovery")
