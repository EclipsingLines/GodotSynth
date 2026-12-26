extends SceneTree
# Baked cues: CueBake, the cue it writes and how that sounds beside the live one.
# Writes to res://test_cue_bake_tmp and user://test_cue_bake and removes both again.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_bake.gd

const BakeScript = preload("res://addons/godot_synth/cue/cue_bake.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")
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

const STUTTER := """tempo 128
state build:
  s("kick*4")
  s("hat*8").gain(0.6)
  n("0 2 4 7 9 7 4 2").scale("A3:minor").s("lead")

state drop:
  s("kick*4, ~ snare ~ snare")
  note("a1*8").s("bass")

transition build -> drop on bar stutter 1 into 8
"""
const WALTZ := """tempo 120 3/4
state a:
  s("lead*3").note("c5")
state b:
  s("bass").note("c2")
transition a -> b on bar stutter 0.5
transition b -> a on now
"""
const TEMPOS := """tempo 120
state a:
  s("kick*4")
state b tempo 90:
  s("hat*4")
transition a -> b on bar fade 2
"""
const GLIDE := """tempo 120
state a:
  note("[c4,e4,g4]*4").s("pad")
state b tempo 70:
  s("hat*4")
transition a -> b on bar fade 2 tempo 2
"""
const RULES := """tempo 120
param heat 0..1 = 0
state calm:
  s("bass*2").note("c2")
state fight tempo 150:
  s("lead*4").note("c5")
state rest:
  s("pad").note("c4")
when heat > 0.5: calm -> fight
after 2: fight -> rest
"""
const TAILS := """tempo 120
state a:
  silence
  outro 1:
    s("pad").note("c4")
state b:
  silence
transition a -> b on bar fill s("pad").note("g4")
stinger ring len 0.25: s("pad").note("e5")
"""
const MARKERS := """tempo 120
param p 0..1 = 1
let pulse = s("marker*4")
  .gain(0.6)
state a:
  s("kick*2")
  pulse
  layer more when p > 0.5:
    s("marker*8")
state b:
  stack(s("marker"), s("snare"))
transition a -> b on bar fade 1 fill s("snare*4")
  .gain(0.5)
stinger cue: s("marker*3")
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
	test_stutter()
	test_tempo_changes()
	test_rules_and_tails()
	test_markers_and_text()
	test_lists()
	test_marker_checks()
	test_marker_rules()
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


# The loudest the baked render is over the live one, in dB, in pieces of `length` frames where
# either is above `floor_db`.
func louder(made: PackedVector2Array, live: PackedVector2Array, from: int, to: int, length: int, floor_db: float) -> float:
	var worst := 0.0
	for at: int in range(from, to - length + 1, length):
		worst = maxf(worst, maxf(rms(made, at, at + length), floor_db) - maxf(rms(live, at, at + length), floor_db))
	return worst


func test_stutter() -> void:
	var baked := bake(STUTTER, "stutter")
	var beat := 44100.0 * 60.0 / 128.0
	for asked: float in [2.05, 2.3, 2.45, 2.55]:
		var scenario := {"duration_cycles": 4.0, "tail_sec": 0.0, "events": [{"at": asked, "set_state": "drop"}]}
		var live: PackedVector2Array = render(STUTTER, scenario)["frames"]
		var made: PackedVector2Array = render(baked["cue"], scenario)["frames"]
		var quietest := 0.0
		for half: int in range(int(ceilf(asked * 8.0)) + 1, 24):
			var from := roundi(half * beat / 2.0)
			var to := roundi((half + 1) * beat / 2.0)
			if rms(live, from, to) > -40.0:
				quietest = minf(quietest, rms(made, from, to) - rms(live, from, to))
		check("a stutter asked for at bar %.2f is heard" % asked, quietest > -6.0, "%.1f dB under the live one" % quietest)
	var waltz := bake(WALTZ, "waltz")
	var scenario := {"duration_cycles": 3.0, "tail_sec": 0.0, "events": [{"at": 0.2, "set_state": "b"}]}
	var made: PackedVector2Array = render(waltz["cue"], scenario)["frames"]
	var live: PackedVector2Array = render(WALTZ, scenario)["frames"]
	var from := roundi(0.5 * 66150)
	check("a stutter in 3/4 is heard", absf(rms(made, from, 66150) - rms(live, from, 66150)) < 3.0,
			"%.1f, live %.1f" % [rms(made, from, 66150), rms(live, from, 66150)])
	check("on now is on beat beside a stutter, and said", waltz["cue"].contains("transition b -> a on beat")
			and "\n".join(PackedStringArray(waltz["result"]["notes"])).contains("on now"), str(waltz["result"]["notes"]))
	var never := bake(STUTTER.replace("stutter 1 into 8", "stutter 1 into 64"), "never")
	check("a stutter too fine to bake is left out and said", not never["cue"].contains("stutter 1") and never["cue"].contains("transition build -> drop on bar\n")
			and "\n".join(PackedStringArray(never["result"]["notes"])).contains("stutter is left out"), str(never["result"]["notes"]))


func test_tempo_changes() -> void:
	var baked := bake(TEMPOS, "tempos")
	var scenario := {"duration_cycles": 6.0, "tail_sec": 0.0, "events": [{"at": 1.5, "set_state": "b"}]}
	var live: PackedVector2Array = render(TEMPOS, scenario)["frames"]
	var made: PackedVector2Array = render(baked["cue"], scenario)["frames"]
	# The fade: two bars of 90 BPM from 4 s on. A slice that ran on would hit before each beat.
	var extra := louder(made, live, 176400, 411600, 2205, -45.0)
	check("a fade into a slower tempo doubles no hit", extra < 6.0, "%.1f dB over the live cue" % extra)
	baked = bake(GLIDE, "glide")
	live = render(GLIDE, scenario)["frames"]
	made = render(baked["cue"], scenario)["frames"]
	var bend := func(a: PackedVector2Array) -> float:
		var worst := 0.0
		for i: int in range(176400, mini(a.size() - 1, 500000)):
			worst = maxf(worst, absf(a[i + 1].x - 2.0 * a[i].x + a[i - 1].x))
		return worst
	check("nor does a slice click there or in a glide", bend.call(made) < bend.call(live) * 2.0 + 0.01,
			"%.4f, live %.4f" % [bend.call(made), bend.call(live)])


func test_rules_and_tails() -> void:
	var baked := bake(RULES, "rules")
	var scenario := {"duration_cycles": 6.0, "tail_sec": 0.0, "events": [{"at": 0.5, "set_param": "heat", "value": 1.0}]}
	var live := render(RULES, scenario)
	var made := render(baked["cue"], scenario)
	var places := func(result: Dictionary) -> Array:
		return result["sections"].map(func(s: Dictionary) -> String: return "%s %d" % [s["state"], s["start_frame"]])
	check("\"when\" and \"after\" switch a baked cue at the same frames", places.call(made).size() == 3 and places.call(made) == places.call(live),
			"%s, live %s" % [places.call(made), places.call(live)])
	var bar := 70560   # of 150 BPM
	var off := absf(rms(made["frames"], 88200 + bar, 88200 + 2 * bar) - rms(live["frames"], 88200 + bar, 88200 + 2 * bar))
	check("a state's own tempo is baked in", off < 0.5, "%.2f dB" % off)
	baked = bake(TAILS, "tails")
	scenario = {"duration_cycles": 4.0, "tail_sec": 0.0, "events": [{"at": 0.1, "set_state": "b"}, {"at": 3.0, "stinger": "ring"}]}
	var a: PackedVector2Array = render(TAILS, scenario)["frames"]
	var b: PackedVector2Array = render(baked["cue"], scenario)["frames"]
	# What rings after the outro and the fill (bar 2 to 2.25 of 2 s bars) and after the stinger.
	for window: Array in [["outro and fill", 180000, 190000], ["stinger", 290000, 300000]]:
		var live_db := rms(a, window[1], window[2])
		check("the tail of the %s is kept" % window[0], live_db > -50.0 and absf(rms(b, window[1], window[2]) - live_db) < 1.5,
				"%.1f, live %.1f" % [rms(b, window[1], window[2]), live_db])


# The notes of "marker" the game is told of in two bars of state a, a stinger in the second, and two
# of state b: "group cycle velocity".
func marker_hits(source: String) -> Array:
	var catalog := CatalogScript.load_default().with_source(source)
	var ast: Dictionary = preload("res://addons/godot_synth/cue/cue_parser.gd").parse(source)["ast"]
	var conductor := CueConductor.new(preload("res://addons/godot_synth/cue/cue_lib.gd").compile(ast, 0), catalog,
			preload("res://addons/godot_synth/cue/cue_recording_sink.gd").new(),
			func(cycle: float) -> int: return roundi(cycle * 88200.0),
			preload("res://addons/godot_synth/cue/cue_scan.gd").instruments(ast))
	var out := []
	conductor.start()
	conductor.scheduler.on_window = func(entries: Array[Dictionary], _to: float) -> void:
		for entry: Dictionary in entries:
			var value: Dictionary = entry["hap"].value
			if value.get("s") == "marker":
				out.append("%s %.3f %.2f" % [entry["src"]["group"], entry["on"], value.get("gain", 1.0)])
	for k: int in 128:
		if k == 40:
			conductor.stinger("cue")
		if k == 80:
			conductor.set_state("b")
		conductor.process_window(k / 32.0, (k + 1) / 32.0)
	return out


func test_markers_and_text() -> void:
	var baked := bake(MARKERS, "markers")
	var live := marker_hits(MARKERS)
	var made := marker_hits(baked["cue"])
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	var kept := live.filter(func(h: String) -> bool: return not h.begins_with("b "))
	check("markers of their own lines, layers and stingers are heard of as before", kept.size() > 10 and made == kept, "%s, live %s" % [made, kept])
	check("markers in one line with sounds are said to be lost", notes.contains("line 11: this line plays markers"), notes)
	check("a fill over two lines is replaced whole", baked["cue"].contains(" fill s(\"<markers_fill1") and not baked["cue"].contains(".gain(0.5)"), baked["cue"])
	var layers := "tempo 120 12/8\nparam p 0..1 = 0\nstate a:\n  s(\"hat*5\").degradeBy(0.3)\n"
	for i: int in 5:
		layers += "  layer l%d when p > 0.5:\n    s(\"hat*3\").degradeBy(0.5)\n" % i
	var dense := bake(layers, "dense", {"bars": 32, "sample_rate": 8000})
	check("five layers in 12/8 with 32 bars load", dense["result"]["ok"] and (CheckerScript.check_source(dense["cue"], "d.cue",
			CatalogScript.load_default().validator_catalog()) as Dictionary)["ok"], str(dense["result"]["error"]))
	var many := "tempo 120\nparam p 0..1 = 0\nstate a:\n  s(\"kick\")\n"
	for i: int in 16:
		many += "  layer l%d when p > 0.5:\n    s(\"kick\")\n" % i
	many += "state b:\n  silence\ntransition a -> b on bar stutter 1 into 48\n"
	var refused := BakeScript.render(many, CatalogScript.load_default(), {"name": "many", "sample_rate": 8000})
	check("a bake that would not load is refused", not refused["ok"] and String(refused["error"]).contains("would not load"), str(refused.get("error")))


func test_lists() -> void:
	var cue := "state a:\n  s(\"kick\")\n"
	var rendered := BakeScript.render(cue, CatalogScript.load_default(), {"name": "my theme", "source_path": "res://one/my theme.cue"})
	BakeScript.write(rendered, DIR)
	var other := BakeScript.write(BakeScript.render(cue, CatalogScript.load_default(), {"name": "my-theme", "source_path": "res://two/my-theme.cue"}), DIR)
	check("another cue of the same name does not replace a bake", not other["ok"] and String(other["error"]).contains("res://one/my theme.cue"), str(other["error"]))
	var outside := "res://test_cue_bake_outside.txt"
	FileAccess.open(outside, FileAccess.WRITE).store_string("keep")
	var list := FileAccess.open(DIR + "/my_theme.bake.json", FileAccess.WRITE)
	list.store_string(JSON.stringify({"files": ["my_theme.cue", "my_theme_a.res", 5, null, "../test_cue_bake_outside.txt", outside]}))
	list.close()
	var again := BakeScript.write(rendered, DIR)
	check("broken entries of the list are passed over", again["ok"] and FileAccess.file_exists(outside), str(again["error"]))
	DirAccess.remove_absolute(outside)
	check("--out cannot leave the project", BakeScript.run(PackedStringArray([FOREST, "--out", "../x"]))["exit_code"] == 2
			and BakeScript.run(PackedStringArray([FOREST, "--out", "res://../x"]))["exit_code"] == 2)
	var catalog: CueCatalog = again["catalog"]
	check("a recording has three voices and is never tuned", catalog.polyphony("my_theme_a") == 3 and catalog.role("my_theme_a") == "drums")
	var player := CuePlayer.new()
	player.catalog = CatalogScript.load_default()
	root.add_child(player)
	player.load_cue(DIR + "/my_theme.cue")
	check("the instruments a cue carries do not stay in the player's catalog", player.is_loaded() and not player.catalog.has_instrument("my_theme_a"))
	player.play()
	check("and the player still knows them by name", player.set_track_emitter("my_theme_a", null) and player.get_level("my_theme_a") >= 0.0
			and (player.get_upcoming_notes("my_theme_a", 2.0)["notes"] as Array).size() > 0)
	player.free()
	var mixed: Dictionary = MixCheckScript.run(FileAccess.get_file_as_string(DIR + "/my_theme.cue"), CatalogScript.load_default(), {"cost": false})
	check("the mix check reads a baked cue", mixed["ok"], str(mixed.get("diagnostics")))
	var ducked := bake(FileAccess.get_file_as_string("res://addons/godot_synth/cue/demo/duck_demo.cue"), "ducked")
	check("a lost duck is listed", "\n".join(PackedStringArray(ducked["result"]["notes"])).contains("duck bass by hat"), str(ducked["result"]["notes"]))


func test_marker_checks() -> void:
	var random := """tempo 240
seed 5
key C:minor
let h = s("hat*8").degradeBy(0.3).gain(0.1)
let r = n(irand(8).segment(8)).scale()
state a:
  h
  r.s("lead")
  r.s("marker")
state b:
  s("kick")
  s("marker*4")
"""
	var baked := bake(random, "random")
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("a marker line that would give other random notes is left out and said", not baked["cue"].contains("r.s(\"marker\")")
			and not baked["cue"].contains("let r") and notes.contains("line 9: these markers are left out"), baked["cue"] + notes)
	check("a plain marker line beside it is kept", baked["cue"].contains("s(\"marker*4\")"), baked["cue"])
	var long := """tempo 240
key C:minor
let r = n("<0 1 2 3 4 5 6 7 8 9 10 11>").scale()
state a:
  r.s("lead")
  r.s("marker")
state b:
  s("kick")
  s("marker*2")
"""
	baked = bake(long, "long")
	notes = "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("a marker line longer than the cut loop is left out and said", not baked["cue"].contains("r.s(\"marker\")")
			and notes.contains("line 6: these markers") and baked["cue"].contains("s(\"marker*2\")"), baked["cue"] + notes)
	baked = bake(long, "whole", {"bars": 12})
	check("and kept where the loop has all of it", baked["cue"].contains("r.s(\"marker\")"), str(baked["result"]["notes"]))
	baked = bake("""state a:
  intro 1:
    s("kick")
    s("marker*3")
  s("kick")
  outro 1:
    s("kick")
    s("marker*5")
""", "sections")
	check("marker lines of intros and outros are kept", baked["cue"].contains("    s(\"marker*3\")") and baked["cue"].contains("    s(\"marker*5\")"), baked["cue"])
	baked = bake(STUTTER.replace("  s(\"hat*8\").gain(0.6)\n", "  layer more when p > 0.5:\n    s(\"hat*8\")\n").replace("tempo 128\n", "tempo 128\nparam p 0..1 = 0\n"), "layered")
	var catalog: CueCatalog = baked["result"]["catalog"]
	check("a layer has the finer notes of its state's stutter", catalog.slice_seconds("layered_build_more") > 0.0
			and catalog.slice_seconds("layered_build_more") == catalog.slice_seconds("layered_build")
			and catalog.slice_seconds("layered_build") < 0.3, str(catalog.slice_seconds("layered_build_more")))
	var wound := bake("tempo 120\nstate a:\n  s(\"pad*4\")\nstate b:\n  s(\"kick\")\ntransition a -> b on bar stop 1\n", "wound")
	var events: Array = render(wound["cue"], {"duration_cycles": 2.0, "tail_sec": 0.0, "events": [{"at": 0.1, "set_state": "b"}]})["events"]
	check("a wind-down stretches the slices", events.any(func(e: Dictionary) -> bool:
			return e["type"] == "note" and e["off_frame"] - e["on_frame"] > 26000), str(events))
	var refused := BakeScript.bake_file(FOREST, "res://test_cue_bake_tmp/../x", CatalogScript.load_default())
	check("bake_file() does not take \"..\"", not refused["ok"] and String(refused["error"]).contains(".."), str(refused.get("error")))


func test_marker_rules() -> void:
	var head := "tempo 240\nkey C:minor\nparam p 0..1 = 0\nlet r = n(\"<0 1 2 3 4 5 6 7 8 9 10 11>\").scale()\n"
	var baked := bake(head + "state a:\n  r.s(\"lead\")\n  layer m when p < 0.5:\n    r.s(\"marker\")\n", "cutlead")
	var notes := "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("markers in a layer beside a cut loop are left out and said", not baked["cue"].contains("\"marker\"")
			and notes.contains("line 8: these markers are left out: a loop of \"a\""), baked["cue"] + notes)
	baked = bake(head + "state a:\n  s(\"marker*2\")\n  layer m when p < 0.5:\n    r.s(\"lead\")\n", "cutlayer")
	notes = "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("markers beside a layer with a cut loop are left out and said", not baked["cue"].contains("\"marker*2\"")
			and notes.contains("line 6: these markers are left out: a loop of"), baked["cue"] + notes)
	baked = bake("""param p 0..1 = 0
let h = s("marker*4").degradeBy(game("p"))
state a:
  s("kick*4")
  s("marker*8").degradeBy(game("p"))
state b:
  s("kick")
  h
""", "gamed")
	notes = "\n".join(PackedStringArray(baked["result"]["notes"]))
	check("markers that read game() are left out and said, also through a let", not baked["cue"].contains("s(\"marker")
			and notes.contains("line 5: these markers are left out: they read game()") and notes.contains("line 8: these markers are left out: they read game()"), baked["cue"] + notes)
	var random := """tempo 120 7/8
param p 0..1 = 0
state a:
  s("kick*7")
  layer m when p < 0.5:
    s("marker*8").degradeBy(0.5)
state b:
  s("kick")
transition a -> b on bar stutter 1 fill s("marker*8").degradeBy(0.5)
transition b -> a on now fill s("marker*3")
transition a -> a on bar stutter 0.5 into 7
stinger x: s("marker*8").degradeBy(0.5)
"""
	baked = bake(random, "seven")
	var cue: String = baked["cue"]
	check("a left-out stutter is out of a transition whose marker fill is left out too", cue.contains("transition a -> b on bar\n"), cue)
	check("and \"on now\" is \"on beat\" in one with a marker fill", cue.contains("transition b -> a on beat fill s(\"marker*3\")"), cue)
	check("random markers of a layer, a fill and a stinger are compared", not cue.contains("degradeBy") and cue.contains("stinger x: silence"), cue)
	var sound := BakeScript.render("state a:\n  s(\"kick\")\n", CatalogScript.load_default(), {"name": "again"})
	var written := BakeScript.write(sound, DIR)
	var text := FileAccess.get_file_as_string(written["cue_path"])
	var first: CueCatalog = CatalogScript.load_default().with_source(text)
	check("a new bake's voices and slice length are taken over the old ones", first.with_source(text) == first
			and first.with_source(text.replace("\"polyphony\":3", "\"polyphony\":6")).polyphony("again_a") == 6
			and first.with_source(text.replace("\"slice_sec\":0.5", "\"slice_sec\":0.25")).slice_seconds("again_a") == 0.25, text.get_slice("\n", 1))


func cleanup() -> void:
	for dir: String in [DIR, USER_DIR]:
		if DirAccess.dir_exists_absolute(dir):
			for file: String in DirAccess.get_files_at(dir):
				DirAccess.remove_absolute(dir.path_join(file))
			DirAccess.remove_absolute(dir)
