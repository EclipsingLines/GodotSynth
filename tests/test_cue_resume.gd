extends SceneTree
# Saving and resuming a cue's music: CuePlayer.get_position_data(), play_from() and the renderer's
# "from" (CueResume).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_resume.gd

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const SR := 22050
const RATE := 44100

# Random operators, a state with intro and outro, a layer, a key with chords, a duck and a second
# state to come from.
const CUE := """tempo 120
seed 5
key C:minor
chords "<0 5 3 4>"
param danger 0..1 = 0
state calm:
  s("kick*4").degradeBy(0.4)
  n("<0 2 4>").scale().s("bass")
state fight:
  n(irand(8).segment(8)).scale().s("lead")
  s("hat*8").sometimes(fast(2))
  s("kick").every(3, fast(4))
  layer drums when danger > 0.5 margin 0.2 fade 2:
    s("snare*4").degrade()
  intro 2:
    s("snare*4")
  outro 1:
    s("hat*16")
transition calm -> fight on bar
transition fight -> calm on bar
duck lead by kick
"""

# State tempos and a bound tempo: two cues, as a cue has one or the other.
const TEMPOS := """tempo 120
state easy:
  s("hat*8")
state quick tempo 150:
  s("hat*8").degrade()
  s("kick*4")
transition easy -> quick on bar tempo 1
"""

const BOUND := """tempo 120
param speed 0..1 = 0
bind tempo <- speed 90..150
state a:
  s("hat*8").degrade()
"""

const PAD := """tempo 120
state a:
  n("<0 4>").scale("C:minor").s("pad").slow(4)
  s("hat*4")
"""

var failures := 0
var clock := 0
var cp: CuePlayer
var recording: CueRecordingSink
var got: Array = []
var catalog: CueCatalog

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, ": ", detail)

func _fake_clock() -> int:
	return clock

func _make(source: String) -> CuePlayer:
	if cp != null and is_instance_valid(cp):
		cp.free()
	clock = 0
	got = []
	cp = PlayerScript.new()
	cp.set_process(false)
	root.add_child(cp)
	cp.set_process(false)
	var diagnostics: Array = cp.load_source(source)
	if not cp.is_loaded():
		check("cue loads", false, str(diagnostics))
		return cp
	cp.transport.frame_source = _fake_clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2(0.0, 0.0)
	cp._music.latency_source = func() -> float: return 0.0
	cp._music.ticks_source = func() -> int: return roundi(clock * 1000000.0 / RATE)
	cp.beat.connect(func(bar_index: int, beat_in_bar: int) -> void: got.append([bar_index, beat_in_bar]))
	return cp

# Records what the conductor sends from now on: after play() or play_from(), before a frame.
func _record() -> void:
	recording = CueRecordingSink.new()
	cp.conductor.sink = CueFanoutSink.new([cp.conductor.sink, recording])
	cp.conductor.scheduler.sink = cp.conductor.sink

func _run_to_cycle(c: float) -> void:
	var target: int = cp.transport.origin_frame + cp.transport.cycle_to_frame(c)
	while clock < target:
		clock = mini(clock + 1000, target)
		cp._process(0.0)

func _render(source: String, scenario: Dictionary) -> Dictionary:
	var out: Dictionary = CueRenderer.render(source, scenario, catalog)
	if not out["ok"]:
		check("render", false, str(out["diagnostics"]))
	return out

func _notes(events: Array) -> Array:
	return events.filter(func(e: Dictionary) -> bool: return e["type"] == "note")

func _text(e: Dictionary, shift: int) -> String:
	return "%s %.2f %.4f %d %d" % [e["track"], e["note"], e["velocity"], int(e["on_frame"]) - shift, int(e["off_frame"]) - shift]

# The notes of `part` against those of `whole` from frame `base` on. Returns what differs, "" if
# nothing; the notes `part` starts anew at frame 0 must be ones that sound across `base`.
func _compare(whole: Array, part: Array, base: int, slack: int = 0) -> String:
	var want: Array = []
	var across: Array = []
	for e: Dictionary in _notes(whole):
		if int(e["on_frame"]) >= base - slack:
			want.append(e)
		elif int(e["off_frame"]) > base:
			across.append(e)
	var rest: Array = _notes(part)
	for e: Dictionary in want:
		var found := -1
		for i in rest.size():
			var r: Dictionary = rest[i]
			if r["track"] == e["track"] and is_equal_approx(r["note"], e["note"]) and is_equal_approx(r["velocity"], e["velocity"]) \
					and absi(int(r["on_frame"]) - (int(e["on_frame"]) - base)) <= slack \
					and absi(int(r["off_frame"]) - (int(e["off_frame"]) - base)) <= slack * 2:
				found = i
				break
		if found < 0:
			return "missing " + _text(e, base)
		rest.remove_at(found)
	for r: Dictionary in rest:
		var held := int(r["on_frame"]) == 0 and across.any(func(e: Dictionary) -> bool:
			return r["track"] == e["track"] and is_equal_approx(r["note"], e["note"]) and absi(int(r["off_frame"]) - (int(e["off_frame"]) - base)) <= 1 + slack)
		if not held:
			return "extra " + _text(r, 0)
	return "" if not want.is_empty() else "nothing to compare"

# Plays with the fake clock: fight asked at cycle 2.5, danger up at 1, then saved at `save_at`.
func _play_and_save(save_at: float) -> Dictionary:
	_make(CUE)
	cp.play()
	_run_to_cycle(1.0)
	cp.set_param("danger", 0.9)
	_run_to_cycle(2.5)
	cp.set_state("fight")
	_run_to_cycle(save_at)
	return cp.get_position_data()

# The same switches offline, at the cycles the scheduling had reached when they were made.
func _full_render(duration: float) -> Dictionary:
	var lead := float(roundi(RATE * 0.15)) / float(RATE * 2)
	return _render(CUE, {"duration_cycles": duration, "sample_rate": SR, "tail_sec": 0.0, "events": [
			{"at": 1.0 + lead, "set_param": "danger", "value": 0.9},
			{"at": 2.5 + lead, "set_state": "fight"}]})

# In the first frame: a CuePlayer plays only inside the tree.
func _process(_delta: float) -> bool:
	catalog = CueCatalog.load_default()
	_test_save_and_render()
	_test_play_from()
	_test_outro_and_pending()
	_test_long_notes()
	_test_tempos()
	_test_by_hand()
	_test_rules()
	_test_refused()
	_test_fuzz()
	_test_old_behaviour()
	cp.free()
	print("ALL PASS" if failures == 0 else "FAILED: %d" % failures)
	quit(0 if failures == 0 else 1)
	return true

func _test_save_and_render() -> void:
	var data := _play_and_save(7.6)
	var unloaded: CuePlayer = PlayerScript.new()
	check("nothing while stopped before play", unloaded.get_position_data() == {})
	check("nothing loaded", not unloaded.play_from({}))
	unloaded.free()
	check("what is heard is saved", data.get("state") == "fight" and data.get("section") == "body" and data.get("seed") == 5
			and is_equal_approx(data.get("position", 0.0), 7.6) and data.get("entry") == 3.0 and data.get("origin") == 5.0 and data.get("intro_from") == 3.0
			and data.get("params") == {"danger": 0.9} and data.get("layers") == ["fight#drums"] and not data.has("to") and not data.has("tempo"), str(data))
	cp.stop()
	check("nothing while stopped", cp.get_position_data() == {})
	var json: Variant = JSON.parse_string(JSON.stringify(data))
	var config := ConfigFile.new()
	config.set_value("save", "music", data)
	var other := ConfigFile.new()
	other.parse(config.encode_to_text())
	var full := _full_render(14.0)
	var base: int = 7 * SR * 2
	for saved: Array in [["as it was", data], ["through JSON", json], ["through ConfigFile", other.get_value("save", "music")],
			["through var_to_str", str_to_var(var_to_str(data))]]:
		var part := _render(CUE, {"duration_cycles": 7, "sample_rate": SR, "tail_sec": 0.0, "from": saved[1]})
		var differs := _compare(full["events"], part["events"], base)
		check("render from a saved position (%s) is the tail of the full render" % saved[0], differs == "" and part["start_cycle"] == 7.0, differs)
	var tail := _render(CUE, {"duration_cycles": 7, "sample_rate": SR, "tail_sec": 0.0, "from": data})
	check("frames and sections count from the start of the render", tail["frames"].size() == 7 * SR * 2
			and tail["sections"][0]["start_cycle"] == 0.0 and tail["sections"][0]["start_frame"] == 0 and tail["sections"][0]["state"] == "fight", str(tail["sections"]))
	var loud := 0.0
	for i in SR:
		loud = maxf(loud, absf(tail["frames"][i].x))
	check("the render from a position sounds", loud > 0.02, str(loud))
	# In the intro: it goes on in the intro, at that bar.
	data = _play_and_save(4.3)
	check("saved in the intro", data.get("section") == "intro", str(data))
	var from_intro := _render(CUE, {"duration_cycles": 5, "sample_rate": SR, "tail_sec": 0.0, "from": data})
	var differs := _compare(_full_render(9.0)["events"], from_intro["events"], 4 * SR * 2)
	check("an intro resumes in the intro", differs == "" and from_intro["sections"][0].get("part") == "intro", differs)
	# Before the switch is heard: the old state, with the switch to come.
	data = _play_and_save(2.95)
	check("a switch not heard yet is saved as pending", data.get("state") == "calm" and data.get("to") == "fight", str(data))
	var before := _render(CUE, {"duration_cycles": 8, "sample_rate": SR, "tail_sec": 0.0, "from": data})
	differs = _compare(_full_render(10.0)["events"], before["events"], 2 * SR * 2)
	check("the pending switch happens on the same bar", differs == "", differs)

func _test_play_from() -> void:
	var data := _play_and_save(7.6)
	_make(CUE)
	check("play_from() a saved position", cp.play_from(data))
	_record()
	check("the position while starting is the bar", cp.get_heard_cycle() == 7.0 and cp.get_current_cycle() == 7.0 and cp.get_state() == "fight", str(cp.get_heard_cycle()))
	var again: Dictionary = cp.get_position_data()
	var expected := data.duplicate()
	expected["position"] = 7.0
	check("save, load, save gives the same data, on the bar line", again == expected, "%s / %s" % [again, expected])
	cp._process(0.0)
	check("no beats before the start", got.is_empty(), str(got))
	check("the next beat is the one it starts on", absf(cp.get_time_to_next("beat") - 0.1) < 0.01
			and cp.transport.get_segments()[0]["start_cycle"] == 7.0, "%f %s" % [cp.get_time_to_next("beat"), cp.transport.get_segments()])
	var shot: Dictionary = cp.play_quantized("lead", 60, "bar")
	check("a one-shot lands on the bar it starts on", shot["scheduled"] and shot["frame"] == cp.transport.origin_frame, str(shot))
	_run_to_cycle(9.0)
	check("beats and bars go on from the bar", got.size() == 9 and got[0] == [7, 0] and got[8] == [9, 0], str(got))
	check("layers that were on are on at full gain", recording.of_type("layer_gain_ramp").any(func(e: Dictionary) -> bool:
			return e["group"] == "fight#drums" and e["gain"] == 1.0 and e["ramp_frames"] == 0), str(recording.of_type("layer_gain_ramp")))
	check("no late events", cp.get_late_event_count() == 0 and cp.get_skipped_note_count() == 0, "%d %d" % [cp.get_late_event_count(), cp.get_skipped_note_count()])
	# The chords count from where the state's lines began, bar 5: bar 9 has the first chord again.
	check("the chord is that of the bar", cp.get_chord(9.5) == PackedInt32Array([48, 51, 55]), str(cp.get_chord(9.5)))
	# Between the threshold and the margin a layer stays as it was.
	var between := data.duplicate(true)
	between["params"]["danger"] = 0.4
	cp.play_from(between)
	_run_to_cycle(7.5)
	check("a layer that was on stays on inside its margin", cp.get_position_data()["layers"] == ["fight#drums"], str(cp.get_position_data()))
	between["layers"] = []
	cp.play_from(between)
	_run_to_cycle(7.5)
	check("and one that was off stays off", cp.get_position_data()["layers"] == [], str(cp.get_position_data()))
	# While playing it restarts there, and play() begins from the start again.
	check("play_from() while playing", cp.play_from({"state": "calm", "bar": 3}) and cp.get_state() == "calm" and cp.get_heard_cycle() == 3.0)
	got.clear()
	cp.stop()
	check("stopped after play_from()", cp.get_heard_cycle() == 0.0 and cp.get_current_cycle() == 0.0)
	clock = 0
	cp.play()
	_run_to_cycle(0.5)
	check("play() after it starts from the beginning", got.size() == 3 and got[0] == [0, 0] and cp.get_state() == "calm" and cp.get_param("danger") == 0.0, str(got))
	# Another seed for the time of the resumed run only.
	cp.play_from({"seed": 99})
	var seed_then: int = cp.conductor.compiled["seed"]
	cp.stop()
	cp.play()
	check("the seed of the data counts until the next play()", seed_then == 99 and cp.conductor.compiled["seed"] == 5, "%d %d" % [seed_then, cp.conductor.compiled["seed"]])
	# The game's key and tempo are saved and come back.
	cp.key = "D:major"
	cp.set_tempo(90.0)
	data = cp.get_position_data()
	_make(CUE)
	cp.play_from(data)
	check("tempo and key come back", is_equal_approx(cp.get_tempo(), 90.0) and cp.key == "D:major", "%f %s" % [cp.get_tempo(), cp.key])
	cp.play_from(_play_and_save(1.0))
	check("saved data without them gives the cue's own", is_equal_approx(cp.get_tempo(), 120.0) and cp.key == "")
	# A preset written while stopped stays, unless the data says otherwise.
	cp.stop()
	cp.set("params/danger", 0.3)
	cp.set("state", "fight")
	cp.play_from({"bar": 4})
	check("presets count for what the data leaves out", cp.get_state() == "fight" and is_equal_approx(cp.get_param("danger"), 0.3), cp.get_state())
	cp.stop()
	cp.set("params/danger", 0.3)
	cp.set("state", "fight")
	cp.play_from({"state": "calm", "params": {"danger": 0.7}})
	check("data wins over presets", cp.get_state() == "calm" and is_equal_approx(cp.get_param("danger"), 0.7), cp.get_state())
	# The fade-in.
	_make(CUE)
	cp.play_from({"bar": 2}, 0.5)
	cp._process(0.0)
	check("a fade-in is taken", cp.is_playing() and cp._deck._fade_in_length == roundi(0.5 * RATE), str(cp._deck._fade_in_length))
	# change_cue() afterwards, from a position part way through.
	got.clear()
	var other := CueFile.new()
	other.source = PAD
	cp.change_cue(other)
	for i in 400:
		clock += 1000
		if cp._next != null:
			cp._next.transport.frame_source = _fake_clock
		cp._process(0.0)
	check("change_cue() after play_from()", cp.get_pending_cue() == null and cp.players.has("a/pad"), str(cp.players.keys()))

func _test_outro_and_pending() -> void:
	_make(CUE)
	cp.play_from({"state": "fight", "bar": 6})
	_run_to_cycle(6.5)
	cp.set_state("calm")
	_run_to_cycle(7.4)
	var data: Dictionary = cp.get_position_data()
	check("saved in the outro", data.get("section") == "outro" and data.get("state") == "fight" and data.get("to") == "calm", str(data))
	_make(CUE)
	cp.play_from(data)
	check("the outro's state resumes in its body with the switch pending", cp.get_state() == "fight" and cp.get_pending_state() == "calm"
			and cp.conductor.get_pending_cycle() == 8.0, "%s %s %f" % [cp.get_state(), cp.get_pending_state(), cp.conductor.get_pending_cycle()])
	_run_to_cycle(9.5)
	check("and gets there after the outro", cp.get_state() == "calm", cp.get_state())

func _test_long_notes() -> void:
	# A pad of four bars, resumed in its third.
	var full := _render(PAD, {"duration_cycles": 8, "sample_rate": SR, "tail_sec": 0.0})
	var part := _render(PAD, {"duration_cycles": 6, "sample_rate": SR, "tail_sec": 0.0, "from": {"position": 2.5}})
	var pads: Array = _notes(part["events"]).filter(func(e: Dictionary) -> bool: return e["track"] == "a/pad")
	check("a long pad is started with what is left of it", pads.size() == 2 and pads[0]["on_frame"] == 0 and pads[0]["off_frame"] == 2 * SR * 2, str(pads))
	var differs := _compare(full["events"], part["events"], 2 * SR * 2)
	check("and the rest is as in the full render", differs == "", differs)
	var loud := 0.0
	for i in range(SR, SR * 2):
		loud = maxf(loud, absf(part["frames"][i].x))
	check("the pad is heard in the first bar", loud > 0.01, str(loud))
	_make(PAD)
	cp.play_from({"bar": 2})
	_record()
	_run_to_cycle(3.0)
	check("live too", recording.of_type("note").any(func(e: Dictionary) -> bool: return e["track"] == "a/pad" and e["on_frame"] == 0))
	# Less than an eighth left, and drum hits of long steps, are not started again.
	var short := "state a:\n  note(\"c3\").s(\"bass\").slow(2).legato(1.05)\n  s(\"kick\").slow(4)\n"
	var events: Array = _notes(_render(short, {"duration_cycles": 1, "sample_rate": SR, "from": {"bar": 2}})["events"])
	check("no short rests and no drum hits are started again", events.size() == 1 and events[0]["track"] == "a/bass" and events[0]["on_frame"] == 0, str(events))
	var far := "state a:\n  note(\"c3\").s(\"pad\").slow(64)\n  s(\"hat\")\n"
	events = _notes(_render(far, {"duration_cycles": 1, "sample_rate": SR, "from": {"bar": 40}})["events"])
	check("a note that began too far back is left out", events.size() == 1 and events[0]["track"] == "a/hat", str(events))

func _test_tempos() -> void:
	_make(TEMPOS)
	cp.play()
	_run_to_cycle(1.5)
	cp.set_state("quick")
	_run_to_cycle(5.25)
	var data: Dictionary = cp.get_position_data()
	var lead := 0.0751
	var full := _render(TEMPOS, {"duration_cycles": 9, "sample_rate": SR, "tail_sec": 0.0, "events": [{"at": 1.5 + lead, "set_state": "quick"}]})
	var part := _render(TEMPOS, {"duration_cycles": 4, "sample_rate": SR, "tail_sec": 0.0, "from": data})
	var base := 0
	for section: Dictionary in full["sections"]:
		if section["state"] == "quick":
			# From the switch at cycle 2, after a glide of a bar, at 150 BPM.
			var segments: Array = full["tempo_map"]
			var last: Dictionary = segments[segments.size() - 1]
			base = int(last["start_frame"]) + roundi((5.0 - float(last["start_cycle"])) / float(last["cps"]) * SR)
	var differs := _compare(full["events"], part["events"], base, 1)
	check("a state tempo is resumed", differs == "" and is_equal_approx(part["cps"], 150.0 / 240.0), differs + " %f" % part["cps"])
	_make(TEMPOS)
	cp.play_from(data)
	_run_to_cycle(6.0)
	check("live too", is_equal_approx(cp.get_tempo(), 150.0), str(cp.get_tempo()))
	full = _render(BOUND, {"duration_cycles": 6, "sample_rate": SR, "tail_sec": 0.0, "events": [{"at": 0.0, "set_param": "speed", "value": 1.0}]})
	part = _render(BOUND, {"duration_cycles": 3, "sample_rate": SR, "tail_sec": 0.0, "from": {"bar": 3, "params": {"speed": 1.0}}})
	var cycle_frames := float(SR) * 240.0 / 150.0
	var segments: Array = full["tempo_map"]
	var last: Dictionary = segments[segments.size() - 1]
	base = int(last["start_frame"]) + roundi((3.0 - float(last["start_cycle"])) * cycle_frames)
	differs = _compare(full["events"], part["events"], base, 2)
	check("a bound tempo is that of its param at once", differs == "" and part["frames"].size() == roundi(3.0 * cycle_frames), differs)

func _test_by_hand() -> void:
	_make(CUE)
	check("by hand: a state and a bar", cp.play_from({"state": "fight", "bar": 8}) and cp.get_state() == "fight" and cp.get_section() == "body")
	var data: Dictionary = cp.get_position_data()
	check("as if it had played that long", data["entry"] == 0.0 and data["origin"] == 2.0 and data["position"] == 8.0, str(data))
	check("by hand: in the intro", cp.play_from({"state": "fight", "bar": 1}) and cp.get_section() == "intro")
	check("by hand: nothing at all", cp.play_from({}) and cp.get_state() == "calm" and cp.get_heard_cycle() == 0.0)
	check("by hand: the middle of a bar is its start", cp.play_from({"bar": 2.75}) and cp.get_heard_cycle() == 2.0)

func _test_rules() -> void:
	_make("tempo 240\nparam d 0..1 = 0\nstate a:\n  s(\"kick\")\nstate b hold 8:\n  s(\"hat\")\ntransition * -> a on beat\nwhen d < 0.5: b -> a\n")
	cp.play_from({"state": "b", "bar": 6})
	_run_to_cycle(7.5)
	var held := cp.get_state()
	_run_to_cycle(9.0)
	check("\"hold\" counts from where the state was entered", held == "b" and cp.get_state() == "a", "%s %s" % [held, cp.get_state()])

func _test_refused() -> void:
	var data := _play_and_save(7.6)
	_make(CUE)
	cp.play()
	_run_to_cycle(1.0)
	var junk: Array = [
		{"cue": "0000"}, {"state": "nope"}, {"state": 3}, {"to": []}, {"bar": "8"}, {"bar": -1}, {"bar": NAN}, {"bar": INF},
		{"bar": 1.0e12}, {"position": [1]}, {"bar": 1, "position": 1}, {"entry": 9, "bar": 2}, {"origin": 50, "bar": 60},
		{"state": "fight", "intro_from": 3, "origin": 2, "bar": 6, "entry": 3}, {"params": 3}, {"params": {"nope": 1}},
		{"params": {"danger": "x"}}, {"params": {"danger": NAN}}, {"params": {1: 1}}, {"layers": "fight#drums"}, {"layers": ["nope"]},
		{"layers": [1]}, {"seed": 1.5}, {"seed": "x"}, {"seed": INF}, {"tempo": 0}, {"tempo": "120"}, {"tempo": 1.0e9}, {"tempo": NAN},
		{"key": "H:nope"}, {"key": 3}, {"section": 1}, {"version": "1"}, {"version": 2}, {"extra": 1}, {3: 3},
		{"cue": 5}, data.merged({"cue": "x"}, true),
	]
	var playing_before: Dictionary = cp.get_position_data()
	var taken: Array = []
	for bad: Dictionary in junk:
		if cp.play_from(bad):
			taken.append(bad)
	check("junk is refused", taken.is_empty(), str(taken))
	check("and changes nothing", cp.get_position_data() == playing_before and cp.is_playing(), str(cp.get_position_data()))
	check("a fade that is none is refused", not cp.play_from({}, -1.0) and not cp.play_from({}, NAN) and not cp.play_from({}, 1.0e9))
	check("saved text with other line endings is the same cue", CueResume.hash_of(CUE) == CueResume.hash_of(CUE.replace("\n", "\r\n")))
	_make(CUE + "// changed\n")
	check("data of another version of the cue is refused", not cp.play_from(data) and not cp.is_playing())
	var out: Dictionary = CueRenderer.render(CUE, {"from": 3}, catalog)
	check("the renderer refuses a from that is no object", not out["ok"] and out["diagnostics"][-1]["code"] == "E_SCENARIO", str(out["diagnostics"]))
	out = CueRenderer.render(CUE, {"from": {"state": "nope"}}, catalog)
	check("and a bad one", not out["ok"] and out["diagnostics"][-1]["code"] == "E_SCENARIO", str(out["diagnostics"]))

func _test_fuzz() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var values: Array = [null, true, false, 0, 1, -1, 2, 1 << 62, -(1 << 62), 0.5, 3.999999999, 1.0e6, 1.0e300, -0.0, NAN, INF, "", "calm", "fight",
			"body", "5", "99999999999999999999", "C:minor", [], [1], ["fight#drums"], ["fight#drums", "fight#drums"], {}, {"danger": 1}, {"danger": []},
			Vector2.ZERO, PackedByteArray(), StringName("calm")]
	var keys: Array = ["version", "cue", "state", "section", "position", "bar", "entry", "origin", "intro_from", "params", "layers", "to",
			"seed", "tempo", "key", "nope"]
	_make(CUE)
	var started := 0
	for i in 600:
		var data: Dictionary = {}
		for k in random.randi_range(0, 4):
			data[keys[random.randi() % keys.size()]] = values[random.randi() % values.size()]
		if cp.play_from(data):
			started += 1
			cp._process(0.0)
			clock += 3000
			cp._process(0.0)
			cp.get_position_data()
	check("600 random dictionaries: no error, some taken", started > 20 and started < 600, str(started))
	cp.play_from({"state": "fight", "bar": CueResume.MAX_BARS})
	_record()
	for i in 40:
		clock += 3000
		cp._process(0.0)
	check("the furthest position still plays", not recording.of_type("note").is_empty() and cp.get_heard_cycle() >= CueResume.MAX_BARS, str(cp.get_heard_cycle()))

func _test_old_behaviour() -> void:
	var plain := _render(CUE, {"duration_cycles": 4, "sample_rate": SR})
	var zero := _render(CUE, {"duration_cycles": 4, "sample_rate": SR, "from": {}})
	check("from the start is the plain render, to the sample", plain["start_cycle"] == 0.0 and plain["frames"] == zero["frames"]
			and str(plain["events"]) == str(zero["events"]))
