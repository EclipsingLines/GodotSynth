extends SceneTree
# Baked cues: CueBake, the cue it writes and how that sounds beside the live one.
# Writes to res://test_cue_bake_tmp and user://test_cue_bake and removes both again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_bake.gd

const BakeScript = preload("res://addons/godot_synth/cue/cue_bake.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

const DIR := "res://test_cue_bake_tmp"
const USER_DIR := "user://test_cue_bake"
const FOREST := "res://addons/godot_synth/cue/demo/forest_demo.cue"

# Pitched sounds only, so that two renders are alike.
const TONE := """tempo 128
state a:
  s("bass").note("c2 e2 g2 e2")
  s("lead").note("c4 ~ e4 ~")
"""
const HELD := """tempo 120
param heat 0..1 = 0

state calm:
  s("pad").note("<c4 e4>").slow(2)
  layer low when heat > 0.5 fade 0.5:
    s("bass*4").note("c2")

state other:
  s("lead*8").note("c5")

state quiet:
  silence

stinger ding on beat: s("lead").note("c6")

transition calm -> other on beat sync
transition other -> quiet on beat
transition quiet -> calm on bar
transition * -> quiet on now
"""
const LOUD := """tempo 120
state a:
  s("lead").note("[c3,e3,g3,c4]").velocity(1)
  s("pad").note("[c3,e3,g3,c4]").velocity(1)
  s("bass").note("c2").velocity(1)
  s("arp*4").note("[c4,e4]").velocity(1)
  s("kick*4").velocity(1)
  s("snare*4").velocity(1)
  s("hat*8").velocity(1)
"""
const FROZEN := """tempo 120
param p 0..1 = 1

state a:
  s("bass*8").note("c2").degradeBy(0.5)
  s("pad*4").note("c4").gain(game("p"))

bind pad.lpf <- p 400..2000
"""

var failures := 0


func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, ": ", detail)


func _initialize() -> void:
	_run()


func db(value: float) -> float:
	return 20.0 * log(maxf(value, 1.0e-9)) / log(10.0)


func rms(a: PackedVector2Array, from: int, to: int) -> float:
	var sum := 0.0
	for i: int in range(from, mini(to, a.size())):
		sum += (a[i].x * a[i].x + a[i].y * a[i].y) * 0.5
	return db(sqrt(sum / maxi(1, to - from)))


# The level of a - b, with b taken b_from frames later.
func apart(a: PackedVector2Array, from: int, to: int, b: PackedVector2Array, b_from: int) -> float:
	var sum := 0.0
	for i: int in range(from, to):
		sum += (a[i] - b[b_from + i - from]).length_squared() * 0.5
	return db(sqrt(sum / maxi(1, to - from)))


func largest_step(a: PackedVector2Array, from: int, to: int) -> float:
	var out := 0.0
	for i: int in range(maxi(1, from), mini(to, a.size())):
		out = maxf(out, maxf(absf(a[i].x - a[i - 1].x), absf(a[i].y - a[i - 1].y)))
	return out


func render(source: String, scenario: Dictionary) -> Dictionary:
	var result := RendererScript.render(source, scenario, CatalogScript.load_default())
	if not result["ok"]:
		check("render", false, str(result["diagnostics"]))
	return result


# Bakes `source` and returns {cue: the text of the new cue, result, bytes}.
func bake(source: String, name: String, options := {}) -> Dictionary:
	var given := options.duplicate()
	given["name"] = name
	var rendered := BakeScript.render(source, CatalogScript.load_default(), given)
	var written := BakeScript.write(rendered, DIR)
	if not written["ok"]:
		check("bake " + name, false, String(written["error"]))
		return {"cue": "", "result": written, "rendered": rendered}
	return {"cue": FileAccess.get_file_as_string(written["cue_path"]), "result": written, "rendered": rendered}


# The most notes that sound at once.
func most_at_once(events: Array) -> int:
	var edges: Array = []
	for event: Dictionary in events:
		if event["type"] == "note":
			edges.append(Vector2i(event["on_frame"], 1))
			edges.append(Vector2i(event["off_frame"], -1))
	edges.sort()
	var now := 0
	var most := 0
	for edge: Vector2i in edges:
		now += edge.y
		most = maxi(most, now)
	return most


func _run() -> void:
	await process_frame
	cleanup()
	test_loop()
	test_demo()
	test_switches()
	test_loud()
	test_frozen()
	test_files()
	await test_player()
	cleanup()
	quit(1 if failures > 0 else 0)


func test_loop() -> void:
	var baked := bake(TONE, "tone")
	if baked["cue"] == "":
		return
	var scenario := {"duration_cycles": 24.0, "tail_sec": 0.0}
	var live := render(TONE, scenario)
	var made := render(baked["cue"], scenario)
	var a: PackedVector2Array = live["frames"]
	var b: PackedVector2Array = made["frames"]
	var bar := 82687.5   # 4 beats at 128 BPM and 44100 Hz: no whole number
	var level := rms(a, roundi(bar), roundi(2.0 * bar))
	var worst := -200.0
	# The first passes of the live cue are what was recorded, the second with what rang on.
	for k: int in [1, 2, 3]:
		worst = maxf(worst, apart(a, roundi(k * bar), roundi((k + 1) * bar) - 2, b, roundi(k * bar)))
	check("a baked loop is the live cue, over its seam too", worst < level - 25.0, "%.1f dB apart at %.1f dB" % [worst, level])
	var drift := -200.0
	for k: int in [3, 11, 23]:
		drift = maxf(drift, apart(b, roundi(k * bar), roundi((k + 1) * bar) - 2, b, roundi(1.0 * bar) if k % 2 == 1 else roundi(2.0 * bar)))
	check("and stays in place for many bars, with bars of no whole number of frames", drift < level - 35.0, "%.1f dB apart" % drift)
	check("no click at a seam", largest_step(b, 0, b.size()) <= largest_step(a, 0, a.size()) * 1.1,
			"%.3f, live %.3f" % [largest_step(b, 0, b.size()), largest_step(a, 0, a.size())])
	var fast := scenario.duplicate()
	fast["sample_rate"] = 48000
	var live48: PackedVector2Array = render(TONE, fast)["frames"]
	var made48: PackedVector2Array = render(baked["cue"], fast)["frames"]
	var off := absf(rms(live48, 90000, live48.size()) - rms(made48, 90000, made48.size()))
	check("a 44100 Hz bake keeps its level on a 48000 Hz device", off < 0.2 and largest_step(made48, 0, made48.size()) <= largest_step(live48, 0, live48.size()) * 1.15, "%.2f dB" % off)


func test_demo() -> void:
	var source := FileAccess.get_file_as_string(FOREST)
	var baked := bake(source, "forest")
	if baked["cue"] == "":
		return
	var checked: Dictionary = CheckerScript.check_source(baked["cue"], "forest.cue", CatalogScript.load_default().validator_catalog())
	check("the baked cue passes the checker", checked["ok"] and (checked["diagnostics"] as Array).is_empty(), str(checked["diagnostics"]))
	var scenario := {"duration_cycles": 24.0, "tail_sec": 0.0, "events": [
		{"at": 2.5, "set_state": "tense"}, {"at": 5.3, "stinger": "found"},
		{"at": 7.5, "set_state": "combat"}, {"at": 15.5, "set_state": "explore"}]}
	var live := render(source, scenario)
	var made := render(baked["cue"], scenario)
	var parts := func(result: Dictionary) -> Array:
		return result["sections"].map(func(s: Dictionary) -> String: return "%s %s %.3f" % [s["state"], s.get("part", ""), s["start_cycle"]])
	check("states, intro and outro change at the same places", parts.call(live) == parts.call(made), str(parts.call(made)))
	var bar: float = 44100.0 / live["cps"]
	var worst := 0.0
	var where := 0
	for k: int in range(1, 24):
		# Where a state is entered, the live one still has the old state's tails.
		var limit := 0.8 if k in [3, 8, 16, 17] else 0.4
		var off := absf(rms(live["frames"], roundi(k * bar), roundi((k + 1) * bar)) - rms(made["frames"], roundi(k * bar), roundi((k + 1) * bar))) / limit
		if off > worst:
			worst = off
			where = k
	check("each bar is as loud as live, through switches, intro, outro, fill and stinger", worst < 1.0, "bar %d: %.2f times the limit" % [where, worst])
	check("fewer notes at once than live", most_at_once(made["events"]) < most_at_once(live["events"]),
			"%d and %d" % [most_at_once(made["events"]), most_at_once(live["events"])])
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("what is frozen is listed with its line", notes.contains("line 15: game()") and notes.contains("bind pad.lpf") and notes.contains("do not repeat"), notes)


func test_switches() -> void:
	var baked := bake(HELD, "held")
	if baked["cue"] == "":
		return
	var beat := 22050
	var scenario := {"duration_cycles": 12.0, "tail_sec": 0.0, "events": [
		{"at": 0.9, "set_param": "heat", "value": 1.0}, {"at": 2.55, "set_param": "heat", "value": 0.0},
		{"at": 3.3, "set_state": "other"},   # in the middle of a bar, in step
		{"at": 4.3, "set_state": "quiet"}, {"at": 5.5, "set_state": "calm"},
		{"at": 7.37, "set_state": "quiet"},   # "on now", in the middle of a beat
		{"at": 9.0, "stinger": "ding"}]}
	var live: PackedVector2Array = render(HELD, scenario)["frames"]
	var made: PackedVector2Array = render(baked["cue"], scenario)["frames"]
	var layer_on := rms(made, 6 * beat, 10 * beat)
	var layer_off := rms(made, 13 * beat, 14 * beat)
	check("a layer goes on and off with its param", layer_on > rms(made, 0, 4 * beat) + 1.0 and layer_off < layer_on - 1.0
			and absf(layer_on - rms(live, 6 * beat, 10 * beat)) < 0.8, "%.1f on, %.1f off, live %.1f" % [layer_on, layer_off, rms(live, 6 * beat, 10 * beat)])
	# The switch of "sync" is on beat 14, two beats into a bar. (The live render has the pad's
	# release there as well, which the bake ends with the state.)
	var entered := rms(made, 14 * beat, 15 * beat)
	check("a state entered in the middle with sync is heard at once", entered > -35.0 and absf(entered - rms(made, 16 * beat, 17 * beat)) < 1.0,
			"%.1f, a bar later %.1f" % [entered, rms(made, 16 * beat, 17 * beat)])
	check("a state that is left stops", rms(made, 19 * beat, 20 * beat) < -55.0 and rms(made, 31 * beat, 32 * beat) < -55.0,
			"%.1f and %.1f" % [rms(made, 19 * beat, 20 * beat), rms(made, 31 * beat, 32 * beat)])
	check("the stinger plays", absf(rms(made, 36 * beat, 37 * beat) - rms(live, 36 * beat, 37 * beat)) < 0.5,
			"%.1f, live %.1f" % [rms(made, 36 * beat, 37 * beat), rms(live, 36 * beat, 37 * beat)])
	check("no click at a cut, also in the middle of a beat", largest_step(made, 0, made.size()) <= largest_step(live, 0, live.size()) * 1.1,
			"%.3f, live %.3f" % [largest_step(made, 0, made.size()), largest_step(live, 0, live.size())])


func test_loud() -> void:
	var baked := bake(LOUD, "loud")
	if baked["cue"] == "":
		return
	var scenario := {"duration_cycles": 3.0, "tail_sec": 0.0}
	var live: PackedVector2Array = render(LOUD, scenario)["frames"]
	var made: PackedVector2Array = render(baked["cue"], scenario)["frames"]
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	var off := absf(rms(live, 88200, 176400) - rms(made, 88200, 176400))
	check("a sum above full scale keeps its level and is said", RendererScript._peak(live) > 1.0 and notes.contains("full scale") and off < 0.3,
			"peak %.2f, %.2f dB, %s" % [RendererScript._peak(live), off, notes])


func test_frozen() -> void:
	var baked := bake(FROZEN, "frozen", {"bars": 2})
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("random notes are said to be frozen", notes.contains("line 4: the notes of \"a\" do not repeat within 2 bars"), notes)
	check("game() and bind are said to be frozen", notes.contains("line 6: game()") and notes.contains("line 8: bind pad.lpf"), notes)


func test_files() -> void:
	var bad := BakeScript.render("state a:\n  s(\"gong\")\n", CatalogScript.load_default())
	check("an invalid cue is refused", not bad["ok"] and String(bad["error"]).contains("line 2"), str(bad.get("error")))
	check("and nothing is written", not BakeScript.write(bad, DIR + "/bad")["ok"] and not DirAccess.dir_exists_absolute(DIR + "/bad"))
	var silent := BakeScript.render("state a:\n  silence\n", CatalogScript.load_default())
	check("a cue without a sound is refused", not silent["ok"] and String(silent["error"]).contains("nothing to bake"), str(silent.get("error")))
	var again := BakeScript.render(FileAccess.get_file_as_string(DIR + "/tone.cue"), CatalogScript.load_default())
	check("a baked cue is not baked again", not again["ok"] and String(again["error"]).contains("baked already"), str(again.get("error")))

	var two := "state a:\n  s(\"kick\")\nstate b:\n  s(\"snare\")\n"
	bake(two, "own")
	var foreign := FileAccess.open(DIR + "/mine.txt", FileAccess.WRITE)
	foreign.store_string("keep")
	foreign.close()
	var second := bake("state a:\n  s(\"kick*2\")\n", "own")
	check("a second bake replaces its own files and removes the stale ones", second["result"]["ok"]
			and second["result"]["removed"] == ["own_b.res"] and not FileAccess.file_exists(DIR + "/own_b.res")
			and FileAccess.get_file_as_string(DIR + "/mine.txt") == "keep", str(second["result"]))
	foreign = FileAccess.open(DIR + "/new_a.res", FileAccess.WRITE)
	foreign.store_string("keep")
	foreign.close()
	var refused := BakeScript.write(BakeScript.render(two, CatalogScript.load_default(), {"name": "new"}), DIR)
	check("a file that no bake made is not replaced", not refused["ok"] and FileAccess.get_file_as_string(DIR + "/new_a.res") == "keep"
			and not FileAccess.file_exists(DIR + "/new.cue") and not FileAccess.file_exists(DIR + "/new_b.res"), str(refused))
	var over := BakeScript.bake_file(DIR + "/own.cue", DIR, CatalogScript.load_default())
	check("a cue is not replaced by its own bake", not over["ok"], str(over))
	check("the command line wants a res:// folder", BakeScript.run(PackedStringArray([FOREST, "--out", "/tmp/x"]))["exit_code"] == 2
			and BakeScript.run(PackedStringArray([]))["exit_code"] == 2)
	check("a cue cannot name sounds outside res://", CatalogScript.embedded_in(CatalogScript.EMBEDDED_PREFIX
			+ "{\"version\":1,\"instruments\":{\"a\":{\"config\":\"user://a.res\"}}}").instrument_names().is_empty())


func test_player() -> void:
	bake(HELD, "played")
	var player := CuePlayer.new()
	root.add_child(player)
	var found := player.load_cue(DIR + "/played.cue")
	check("CuePlayer loads a baked cue without a catalog of its own", found.is_empty() and player.is_loaded(), str(found))
	check("and plays it, with the same states, stingers and params", player.play() and player.get_state_names() == PackedStringArray(["calm", "other", "quiet"])
			and player.get_stinger_names() == PackedStringArray(["ding"]) and player.set_param("heat", 1.0) and player.stinger("ding") and player.set_state("other"))
	player.meter_enabled = true
	player.play()
	var changed: Array[String] = []
	player.state_changed.connect(func(_from: String, to: String) -> void: changed.append(to))
	player.set_state("other")
	var loudest := 0.0
	var began := Time.get_ticks_msec()
	while Time.get_ticks_msec() - began < 8000 and (changed.is_empty() or loudest < 0.01):
		await process_frame
		loudest = maxf(loudest, player.get_level())
	check("and is heard and switches states while the game runs", changed == ["other"] and loudest > 0.01, "%s, level %.3f" % [changed, loudest])
	player.stop()
	player.queue_free()
	var written := BakeScript.write(BakeScript.render(TONE, CatalogScript.load_default(), {"name": "usr"}), USER_DIR)
	var own := CuePlayer.new()
	own.catalog = written["catalog"]
	root.add_child(own)
	var diagnostics := own.load_cue(written["cue_path"]) if written["ok"] else []
	check("a bake into user:// plays with the catalog it returns", written["ok"] and own.is_loaded(), str(diagnostics) + str(written["error"]))
	own.queue_free()
	await process_frame


func cleanup() -> void:
	for dir: String in [DIR, USER_DIR]:
		if DirAccess.dir_exists_absolute(dir):
			for file: String in DirAccess.get_files_at(dir):
				DirAccess.remove_absolute(dir.path_join(file))
			DirAccess.remove_absolute(dir)
