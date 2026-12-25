extends SceneTree
# Stems and seamless loops from a cue: CueRenderer and cue_render.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_stems_loops.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const SR := 22050
const DIR := "user://stems_loops"
# Two bars of 2 s; the pad's release and the lead's delay ring past the end.
const CUE := """tempo 120
seed 1
param heat 0..1 = 0
state calm:
  s("bass*2").note("c2 g1")
  s("lead").note("<c4 e4>")
  layer drums when heat > 0.5:
    s("kick*4")
state fight:
  s("kick*4")
  s("bass*4").note("c2")
state wander:
  s("lead").note("<c4 d4 e4>")
state dice:
  s("bass*8").note("c2").degradeBy(0.5)
"""

var failures := 0

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, ": ", detail)

func peak(a: PackedVector2Array, from: int = 0, to: int = -1) -> float:
	var p := 0.0
	for i: int in range(from, a.size() if to < 0 else mini(to, a.size())):
		p = maxf(p, maxf(absf(a[i].x), absf(a[i].y)))
	return p

# The largest difference between a and b from b_from on.
func apart(a: PackedVector2Array, b: PackedVector2Array, b_from: int = 0) -> float:
	var p := 0.0
	for i: int in a.size():
		p = maxf(p, maxf(absf(a[i].x - b[b_from + i].x), absf(a[i].y - b[b_from + i].y)))
	return p

func sum(stems: Dictionary, length: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(length)
	for stem: PackedVector2Array in stems.values():
		for i: int in length:
			out[i] += stem[i]
	return out

# The largest step from one frame to the next in [from, to).
func step(a: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i: int in range(from, to):
		p = maxf(p, (a[posmod(i + 1, a.size())] - a[posmod(i, a.size())]).length())
	return p

func _initialize() -> void:
	var catalog: CueCatalog = CatalogScript.load_default()
	_test_stems(catalog)
	_test_loop(catalog)
	_test_repeats(catalog)
	_test_wav(catalog)
	_test_cli()
	_test_echoes()
	_test_controls(catalog)
	_test_rules_and_lengths(catalog)
	_test_paths(catalog)
	if failures > 0:
		print("FAIL ", failures, " checks")
		quit(1)
		return
	quit(0)

func _test_stems(catalog: CueCatalog) -> void:
	var scenario := {"duration_cycles": 2, "sample_rate": SR, "tail_sec": 1.0,
			"events": [{"at": 1.0, "set_state": "fight"}]}
	var plain: Dictionary = RendererScript.render(CUE, scenario, catalog)
	var split: Dictionary = RendererScript.render(CUE, scenario, catalog, Callable(), {"stems": true})
	check("renders", plain["ok"] and split["ok"], str(split["diagnostics"]))
	if not (plain["ok"] and split["ok"]):
		return
	check("no stems unless asked", not plain.has("stems"), str(plain.keys()))
	check("asking for stems does not change the mix", plain["frames"] == split["frames"], str(apart(plain["frames"], split["frames"])))
	var stems: Dictionary = split["stems"]
	var names: Array = stems.keys()
	names.sort()
	# bass and kick play in two states each and have one stem each.
	check("one stem per instrument", names == ["bass", "kick", "lead"], str(names))
	var length: int = (plain["frames"] as PackedVector2Array).size()
	var same_length := true
	for stem: PackedVector2Array in stems.values():
		same_length = same_length and stem.size() == length
	check("stems have the mix's length", same_length, str(length))
	var off := apart(sum(stems, length), plain["frames"])
	check("stems sum to the mix", off < 1.0e-5, str(off))
	check("kick enters with its state", peak(stems["kick"], 0, SR * 2 - 100) == 0.0 and peak(stems["kick"], SR * 2) > 0.01, str(peak(stems["kick"])))
	var asked := [0]
	var cancelled: Dictionary = RendererScript.render(CUE, scenario, catalog, func() -> bool:
		asked[0] += 1
		return asked[0] > 70, {"stems": true})
	check("stems can be cancelled", not cancelled["ok"], str(asked[0]))

func _test_loop(catalog: CueCatalog) -> void:
	var looped: Dictionary = RendererScript.render_loop(CUE, {"bars": 2, "sample_rate": SR, "stems": true}, catalog)
	check("loop renders", looped["ok"], str(looped["diagnostics"]))
	if not looped["ok"]:
		return
	var frames: PackedVector2Array = looped["frames"]
	var length := SR * 4
	check("loop is exactly its bars", frames.size() == length, str(frames.size()))
	check("loop of the first state", looped["state"] == "calm" and looped["repeats"] and looped["repeat_bars"] == 2,
			str([looped["state"], looped["repeats"], looped["repeat_bars"]]))
	check("the tail was rendered", looped["tail_frames"] > 0 and not looped["tail_cut"], str(looped["tail_frames"]))
	check("a layer that is off is silent", peak((looped["stems"] as Dictionary)["kick"]) == 0.0)
	var off := apart(sum(looped["stems"], length), frames)
	check("loop stems sum to the loop", off < 1.0e-5, str(off))

	# Playing the loop twice is the second and third pass of a straight render. Only a sound that
	# starts every hit alike can show it, as a drum does; an oscillator's phase runs on.
	DirAccess.make_dir_recursive_absolute(DIR)
	var drum := SynthDrumConfiguration.new()
	drum.decay = 3.0
	drum.amplitude = 0.2
	drum.snap = 0.0   # no click: its noise differs from hit to hit
	# A catalog takes saved sounds from the project only; removed again below.
	const THUD := "res://test_stems_loops_thud.tres"
	ResourceSaver.save(drum, THUD)
	var drums: CueCatalog = CatalogScript.from_dict({"version": 1, "instruments": {"thud": {"config": THUD, "polyphony": 16}}})
	var steady := "tempo 120\nstate a:\n  s(\"thud ~ thud ~\")\n  s(\"~ ~ ~ thud\").slow(2)\n"
	var once: Dictionary = RendererScript.render_loop(steady, {"bars": 2, "sample_rate": SR}, drums)
	var long: Dictionary = RendererScript.render(steady, {"duration_cycles": 6, "sample_rate": SR, "tail_sec": 0.0}, drums)
	if not (once["ok"] and long["ok"]):
		check("steady cue renders", false, str(once["diagnostics"]))
		return
	var straight: PackedVector2Array = long["frames"]
	var steady_loop: PackedVector2Array = once["frames"]
	var twice := steady_loop.duplicate()
	twice.append_array(steady_loop)
	var folded := apart(twice, straight, length)
	var unfolded := apart(straight.slice(0, length), straight, length)
	check("loop sounds like the cue going round", folded < 0.01 and folded < unfolded * 0.25, "%f against %f without the tail, peak %f" % [folded, unfolded, peak(straight)])
	var seam := step(steady_loop, length - 1, length)
	var around := maxf(step(steady_loop, length - 200, length - 1), step(steady_loop, 0, 200))
	check("no click at the seam", seam <= around, "%f at the seam, %f beside it" % [seam, around])

	# A tail longer than the loop: a release of 3 s on a loop of 1 bar at 240.
	var long_tail := "tempo 240\nstate a:\n  s(\"thud\")\n"
	var short: Dictionary = RendererScript.render_loop(long_tail, {"bars": 1, "sample_rate": SR}, drums)
	check("tail longer than the loop", short["ok"] and short["tail_frames"] > (short["frames"] as PackedVector2Array).size() * 2,
			str([short.get("tail_frames"), short["diagnostics"]]))
	if short["ok"]:
		var one: PackedVector2Array = short["frames"]
		var run: Dictionary = RendererScript.render(long_tail, {"duration_cycles": 12, "sample_rate": SR, "tail_sec": 0.0}, drums)
		var near := apart(one, run["frames"], one.size() * 10)
		check("tail wraps as often as it needs", near < peak(run["frames"]) * 0.05, "%f of %f" % [near, peak(run["frames"])])

	DirAccess.remove_absolute(THUD)

	var warm: Dictionary = RendererScript.render_loop(CUE, {"bars": 2, "sample_rate": SR, "params": {"heat": 1.0}, "stems": true}, catalog)
	check("params turn layers on", warm["ok"] and peak((warm["stems"] as Dictionary)["kick"]) > 0.01, str(warm["diagnostics"]))

	var sectioned := "tempo 120\nstate a tempo 100:\n  s(\"kick*4\")\n  intro 1:\n    s(\"hat*8\")\n  outro 1:\n    s(\"hat*8\")\n"
	var own: Dictionary = RendererScript.render_loop(sectioned, {"bars": 1, "sample_rate": SR, "stems": true}, catalog)
	check("a state's own tempo sets the length", own["ok"] and (own["frames"] as PackedVector2Array).size() == roundi(2.4 * SR), str(own["diagnostics"]))
	check("no intro in a loop", own["ok"] and peak((own["stems"] as Dictionary)["hat"]) == 0.0)

	for bad: Dictionary in [{"state": "nope"}, {"bars": 0}, {"bars": 1.5}, {"params": {"nope": 1}}, {"sample_rate": 1}, {"tail": 1}]:
		var refused: Dictionary = RendererScript.render_loop(CUE, bad, catalog)
		check("refused " + str(bad), not refused["ok"] and not (refused["diagnostics"] as Array).is_empty())

func _test_repeats(catalog: CueCatalog) -> void:
	# [state, bars, repeats, repeat_bars]
	for row: Array in [["fight", 1, true, 1], ["wander", 4, false, 3], ["wander", 6, true, 3], ["wander", 1, false, 3], ["dice", 2, false, 0]]:
		var got: Dictionary = RendererScript.render_loop(CUE, {"state": row[0], "bars": row[1], "sample_rate": 8000}, catalog)
		check("repeats %s %d" % [row[0], row[1]], got["ok"] and got["repeats"] == row[2] and got["repeat_bars"] == row[3],
				str([got.get("repeats"), got.get("repeat_bars"), got["diagnostics"]]))
		var said := " ".join(RendererScript.loop_notes(got))
		check("told about %s %d" % [row[0], row[1]], said.contains("do not repeat") == (not row[2]), said)

func _test_wav(catalog: CueCatalog) -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	# A ramp, so that every frame says which one it is, at the rate of the output.
	var rate := int(AudioServer.get_mix_rate())
	var ramp := PackedVector2Array()
	for i: int in 1000:
		ramp.append(Vector2(i, i) * 16.0 / 32767.0)
	var path := DIR.path_join("ramp.wav")
	check("loop wav written", RendererScript.save_loop_wav(ramp, rate, path) == OK)
	var bytes := FileAccess.get_file_as_bytes(path)
	check("riff size", bytes.decode_u32(4) == bytes.size() - 8, "%d of %d" % [bytes.decode_u32(4), bytes.size()])
	var at := bytes.size() - 68
	check("smpl chunk", bytes.slice(at, at + 4).get_string_from_ascii() == "smpl" and bytes.decode_u32(at + 36) == 1
			and bytes.decode_u32(at + 48) == 0 and bytes.decode_u32(at + 52) == 0 and bytes.decode_u32(at + 56) == 1000)
	var wav := AudioStreamWAV.load_from_file(path)
	check("imports as a forward loop", wav.loop_mode == AudioStreamWAV.LOOP_FORWARD and wav.loop_begin == 0 and wav.loop_end == 1000,
			str([wav.loop_mode, wav.loop_begin, wav.loop_end]))
	var playback := wav.instantiate_playback()
	playback.start()
	var played := playback.mix_audio(1.0, 3500)
	# The resampler is two frames behind.
	var wrong := -1
	for i: int in range(3400):
		if roundi(played[i + 2].x * 32768.0 / 16.0) != i % 1000:
			wrong = i
			break
	check("plays round with every frame once", wrong == -1, "frame %d is %f" % [wrong, played[maxi(wrong, 0) + 2].x * 32768.0 / 16.0])

	var looped: Dictionary = RendererScript.render_loop(CUE, {"bars": 1, "sample_rate": SR}, catalog)
	var saved: Dictionary = RendererScript.save_stems({"a/b:c": looped["frames"], "A_b_c": looped["frames"], "mute": _silence(10),
			"loud": PackedVector2Array([Vector2(2, 0)])}, SR, DIR.path_join("made/here"), "cue")
	var files: Array = (saved["files"] as Array).map(func(file: String) -> String: return file.get_file())
	check("stem file names are valid and distinct", files == ["cue_A_b_c.wav", "cue_a_b_c_2.wav", "cue_loud.wav"], str(files))
	check("silent stems are left out", saved["silent"] == ["mute"], str(saved["silent"]))
	check("clipping is told", (saved["clipped"] as Dictionary).values() == [2.0], str(saved["clipped"]))

func _silence(length: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(length)
	return out

func _test_cli() -> void:
	var cue_path := DIR.path_join("song.cue")
	var file := FileAccess.open(cue_path, FileAccess.WRITE)
	file.store_string(CUE)
	file.close()
	var out := DIR.path_join("loop.wav")
	for bad: Array in [["--loop", "calm"], ["--bars", "2", "--out", out], ["--param", "heat=1", "--out", out],
			["--loop", "calm", "--out", out, "--midi", DIR.path_join("a.mid")], ["--loop", "calm", "--out", out, "--bars", "two"],
			["--loop", "calm", "--out", out, "--scenario", "x.json"], ["--loop", "calm", "--out", out, "--param", "heat"], ["--stems"]]:
		var args := PackedStringArray([cue_path])
		args.append_array(PackedStringArray(bad))
		var refused: Dictionary = RendererScript.run(args)
		check("usage error " + " ".join(PackedStringArray(bad)), refused["exit_code"] == 2, str(refused))

	var stems: Dictionary = RendererScript.run(PackedStringArray([cue_path, "--stems", DIR.path_join("stems")]))
	var said: Variant = JSON.parse_string(stems["lines"][0]) if stems["exit_code"] == 0 else {}
	check("--stems without --out", said is Dictionary and said.get("ok", false) and not said.has("out") and (said.get("files", []) as Array).size() == 2
			and said.get("silent") == ["kick"], str(stems))
	check("--stems files", FileAccess.file_exists(DIR.path_join("stems/song_bass.wav")))

	var run: Dictionary = RendererScript.run(PackedStringArray([cue_path, "--loop", "calm", "--bars", "1", "--param", "heat=1",
			"--out", out, "--stems", DIR.path_join("loops")]))
	said = JSON.parse_string(run["lines"][0]) if run["exit_code"] == 0 else {}
	check("--loop", said is Dictionary and said.get("repeats") == false and said.get("repeat_bars") == 2.0
			and (said.get("notes", []) as Array).size() == 1 and (said.get("files", []) as Array).size() == 3, str(run))
	var lengths: Array = [AudioStreamWAV.load_from_file(out).loop_end]
	for name: String in ["bass", "kick", "lead"]:
		lengths.append(AudioStreamWAV.load_from_file(DIR.path_join("loops/song_calm_%s.wav" % name)).loop_end)
	check("loop and loop stems have one length", lengths == [88200, 88200, 88200, 88200], str(lengths))
	var unknown: Dictionary = RendererScript.run(PackedStringArray([cue_path, "--loop", "nope", "--out", out]))
	check("--loop of an unknown state fails", unknown["exit_code"] == 1, str(unknown))

# Echoes further apart than the least a loop waits for quiet, at the cue's tempo.
func _test_echoes() -> void:
	const HIT := "res://test_stems_loops_hit.tres"
	for where: String in ["effect_chain", "master_effect_chain"]:
		var drum := SynthDrumConfiguration.new()
		drum.decay = 0.2
		drum.amplitude = 0.2
		drum.snap = 0.0
		var echo := DelayEffect.new()
		echo.delay_beats = 4.0   # 4 s at 60 BPM, 2 s at the 120 a sound starts with
		echo.get_parameter("feedback").base_value = 0.2
		echo.get_parameter("mix").base_value = 0.5
		var effects := EffectChain.new()
		effects.add_effect(echo)
		drum.set(where, effects)
		ResourceSaver.save(drum, HIT)
		var drums: CueCatalog = CatalogScript.from_dict({"version": 1, "instruments": {"hit": {"config": HIT}}})
		var cue := "tempo 60\nstate a:\n  s(\"hit\")\n"
		var looped: Dictionary = RendererScript.render_loop(cue, {"bars": 1, "sample_rate": 8000}, drums)
		var long: Dictionary = RendererScript.render(cue, {"duration_cycles": 16, "sample_rate": 8000, "tail_sec": 0.0}, drums)
		if not (looped["ok"] and long["ok"]):
			check("echo cue renders, " + where, false, str(looped["diagnostics"]))
			continue
		var frames: PackedVector2Array = looped["frames"]
		var off := apart(frames, long["frames"], frames.size() * 15)
		check("late echoes are in the loop, " + where, off < peak(long["frames"]) * 0.02 and not looped["tail_cut"],
				"%f of %f" % [off, peak(long["frames"])])
	# An echo that is still loud when the longest tail ends.
	var endless := SynthDrumConfiguration.new()
	var long_echo := DelayEffect.new()
	long_echo.get_parameter("delay_time").base_value = 2.0
	long_echo.get_parameter("feedback").base_value = 0.95
	var chain := EffectChain.new()
	chain.add_effect(long_echo)
	endless.effect_chain = chain
	ResourceSaver.save(endless, HIT)
	var ringing: CueCatalog = CatalogScript.from_dict({"version": 1, "instruments": {"hit": {"config": HIT}}})
	var cut: Dictionary = RendererScript.render_loop("tempo 120\nstate a:\n  s(\"hit\")\n", {"bars": 1, "sample_rate": 8000}, ringing)
	check("a cut tail is told", cut["ok"] and cut["tail_cut"] and " ".join(RendererScript.loop_notes(cut)).contains("had not died 30 s"),
			str([cut.get("tail_cut"), cut.get("tail_frames"), cut["diagnostics"]]))
	DirAccess.remove_absolute(HIT)

func _test_controls(catalog: CueCatalog) -> void:
	# [pattern, bars, repeats, repeat_bars]
	for row: Array in [
			["s(\"hat*8\").pan(sine)", 1, true, 1],
			["note(\"60*4\").s(\"bass\").lpf(sine.range(200,2000).slow(4))", 4, true, 4],
			["note(\"60*4\").s(\"bass\").lpf(sine.range(200,2000).slow(2))", 1, false, 2],
			["s(\"hat*8\").gain(sine.slow(2))", 1, false, 2]]:
		var got: Dictionary = RendererScript.render_loop("state a:\n  %s\n" % row[0], {"bars": row[1], "sample_rate": 8000}, catalog)
		check("repeats %s" % row[0], got["ok"] and got["repeats"] == row[2] and got["repeat_bars"] == row[3],
				str([got.get("repeats"), got.get("repeat_bars"), got["diagnostics"]]))

func _test_rules_and_lengths(catalog: CueCatalog) -> void:
	var ruled := "param heat 0..1 = 1\nstate a:\n  s(\"kick*4\")\nstate b:\n  s(\"hat*8\")\nwhen heat > 0.5: a -> b\n"
	var got: Dictionary = RendererScript.render_loop(ruled, {"bars": 4, "sample_rate": 8000, "stems": true}, catalog)
	check("no rule switches a loop", got["ok"] and peak((got["stems"] as Dictionary)["hat"]) == 0.0, str(got["diagnostics"]))
	var odd: Dictionary = RendererScript.render_loop("tempo 97\nstate a:\n  s(\"kick\")\n", {"bars": 1, "sample_rate": 8000}, catalog)
	check("a rounded length is told", odd["ok"] and " ".join(RendererScript.loop_notes(odd)).contains("rounded to 19794"),
			str(RendererScript.loop_notes(odd) if odd["ok"] else odd["diagnostics"]))
	var huge: Dictionary = RendererScript.render_loop("tempo 20\nstate a:\n  s(\"kick\")\n", {"bars": 100, "sample_rate": 192000}, catalog)
	check("a loop too long is refused", not huge["ok"] and str(huge["diagnostics"]).contains("loop too long"), str(huge["diagnostics"]))
	var loud := {"repeats": true, "exact_frames": 1.0, "tail_cut": false, "peak": 1.25}
	check("clipping of a loop is told", " ".join(RendererScript.loop_notes(loud)).contains("1.250"), "")

func _test_paths(catalog: CueCatalog) -> void:
	var tone := PackedVector2Array([Vector2(0.5, 0.5), Vector2(-0.5, -0.5)])
	var bare := DIR.path_join("bare")
	var victim := FileAccess.open(bare, FileAccess.WRITE)
	victim.store_string("not a wav, and not to be touched")
	victim.close()
	check("loop path without .wav", RendererScript.save_loop_wav(tone, SR, bare) == OK)
	check("the loop goes where save_to_wav writes", AudioStreamWAV.load_from_file(bare + ".wav").loop_end == 2)
	check("no other file is touched", FileAccess.get_file_as_string(bare) == "not a wav, and not to be touched")
	var run: Dictionary = RendererScript.run(PackedStringArray([DIR.path_join("song.cue"), "--loop", "fight", "--bars", "1",
			"--out", DIR.path_join("noext")]))
	var said: Variant = JSON.parse_string(run["lines"][0]) if run["exit_code"] == 0 else {}
	check("--loop --out without .wav", said is Dictionary and String(said.get("out", "")).ends_with("noext.wav")
			and FileAccess.file_exists(DIR.path_join("noext.wav")), str(run))
	var empty: Dictionary = RendererScript.run(PackedStringArray([DIR.path_join("song.cue"), "--loop", "", "--out", bare]))
	check("an empty --loop is a usage error", empty["exit_code"] == 2, str(empty))
	var saved: Dictionary = RendererScript.save_stems({"mix": tone}, SR, DIR.path_join("mixed"), "cue", false, Callable(), tone)
	var files: Array = (saved["files"] as Array).map(func(file: String) -> String: return file.get_file())
	check("a stem never takes the mix's name", String(saved["mix"]).get_file() == "cue_mix.wav" and files == ["cue_mix_2.wav"],
			str([saved["mix"], files]))
