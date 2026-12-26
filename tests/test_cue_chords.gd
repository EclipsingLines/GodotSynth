extends SceneTree
# chord() and voiced(): patterns that play the chords of a cue.
# Run: bash tests/verify.sh --no-build tests/test_cue_chords.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const ResumeScript = preload("res://addons/godot_synth/cue/cue_resume.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

# tempo 240 in 4/4: a bar is one second.
const RUN := """tempo 240
key D:minor
chords "<0 5 3 4>"
param p 0..1 = 1
let line = n("[0,1,2]*4").chord().s("pad")

state a:
  line
  layer l when p > 0.5 margin 0:
    n("0*8").chord().s("bass")

state b:
  key F:major
  chords "<3 4 1>"
  line
  n("0 1 2 3").slow(2).chord().s("arp")
  n("0*2").late(0.125).chord().s("bass")
  intro 2:
    n("0*4").chord().s("lead")
  outro 2:
    n("0*4").chord().s("lead")

state c:
  key E:minor
  chords "[2 6] <0 ~>"
  n("0*8").chord().s("arp")

stinger sg len 3: n("0*4").chord().s("lead")
transition a -> b on bar fill n("0*4").chord().s("lead")
transition b -> a on beat
transition a -> c on 3 beats sync
transition c -> a on bar fade 1
"""

var failures: Array[String] = []
var catalog: CueCatalog
var clock := 0

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _initialize() -> void:
	catalog = CueCatalog.load_default()
	test_numbers()
	test_patterns()
	test_voiced()
	test_errors()
	test_whole_run()
	test_own_state()
	test_crossfade()
	test_switch_in_a_window()
	test_resume()
	test_render()
	test_colours()
	test_colour_numbers()
	test_colour_errors()
	test_colour_run()
	test_colour_editor()
	test_colour_docs()
	var node := Node.new()
	node.ready.connect(func() -> void:
		test_upcoming(node)
		test_colour_player(node)
		finish())
	root.add_child.call_deferred(node)

# --- helpers --------------------------------------------------------------------------------

func errors_of(source: String) -> Array:
	var parsed := CueParser.parse(source)
	var found: Array = parsed["diagnostics"]
	if parsed["ok"]:
		found = CueValidator.validate(parsed["ast"], catalog.validator_catalog())
	return found.filter(func(d: Dictionary) -> bool: return d["severity"] == "error").map(
			func(d: Dictionary) -> String: return "%s %d:%d %s" % [d["code"], d["line"], d["col"], d["message"]])

func compile(source: String) -> Dictionary:
	var parsed := CueParser.parse(source)
	if not parsed["ok"]:
		print("FAIL parse: " + str(parsed["diagnostics"]))
		quit(1)
	return CueLib.compile(parsed["ast"], 0)

# The notes of cycle `k` of state `state`, in order of time and then pitch.
func notes(source: String, k: int = 0, state: String = "a") -> Array:
	var pattern: CuePattern = compile(source)["states"][state]
	return events(pattern.onsets_in(CueFrac.new(k), CueFrac.new(k + 1))).map(
			func(e: Array) -> int: return e[1])

func events(haps: Array[CueHap]) -> Array:
	var out: Array = []
	for h: CueHap in haps:
		out.append([h.whole.begin.to_float(), int(h.value.get("note", -1))])
	out.sort()
	return out

# One state in D minor whose only line is `line`.
func one(line: String, chords: String = "0") -> String:
	return "key D:minor\nchords \"%s\"\nstate a:\n  %s\n" % [chords, line]

func conductor_of(source: String, sink: CueSink) -> ConductorScript:
	var ast: Dictionary = CueParser.parse(source)["ast"]
	var c2f := func(c: float) -> int: return roundi(c * 1000.0)
	return ConductorScript.new(CueLib.compile(ast, 0), catalog, sink, c2f, CueScan.instruments(ast))

func run_to(conductor: ConductorScript, cycle: float, window: float = 0.125) -> void:
	while conductor.get_scheduled_to() < cycle - 1.0e-9:
		conductor.process_window(conductor.get_scheduled_to(), minf(cycle, conductor.get_scheduled_to() + window))

# The notes CuePlayer.get_chord() would name at a cycle, [] without a chord.
func chord_at(c: ConductorScript, cycle: float) -> Array:
	var degree: Variant = c.chord_degree_at(cycle)
	if degree == null:
		return []
	var scale := c.scale_of(c.key_at(cycle))
	return [0, 2, 4].map(func(step: int) -> int: return CueTheory.degree_to_midi(int(degree) + step, scale))

# --- the language ---------------------------------------------------------------------------

func test_numbers() -> void:
	# D minor, the chord on the root: D3 F3 A3.
	for pair: Array in [[0, 50], [1, 53], [2, 57], [3, 62], [4, 65], [6, 74], [-1, 45], [-2, 41], [-3, 38],
			[30, 170], [-30, -70]]:
		var got := notes(one("n(\"%d\").chord().s(\"lead\")" % pair[0]))
		check("chord number %d" % pair[0], got == [pair[1]], str(got))
	check("a fraction counts as the number below", notes(one("n(\"1.5 -0.5\").chord().s(\"lead\")")) == [53, 45])
	var scale := CueTheory.parse_scale("C:majPent")
	# Degrees 0, 2 and 4 of a five-note key, and an octave up is five degrees.
	check("an octave up in a key of five notes", CueLib.chord_note(0, 3, scale, false) == CueLib.chord_note(0, 0, scale, false) + 12
			and CueLib.chord_note(0, 2, scale, false) == CueTheory.degree_to_midi(4, scale))

func test_patterns() -> void:
	check("the chord itself", notes(one("n(\"[0,1,2]\").chord().s(\"pad\")", "<0 5>"), 1) == [58, 62, 65])
	check("an arpeggio", notes(one("n(\"0 1 2 3 2 1\").chord().s(\"arp\")")) == [50, 53, 57, 62, 57, 53])
	check("a bass with rests, an octave down", notes(one("n(\"0 ~ 0 2\").chord().transpose(-12).s(\"bass\")")) == [38, 38, 45])
	check("add() before chord() moves through the chord, after it by semitones",
			notes(one("n(\"0 1\").add(1).chord().s(\"lead\")")) == [53, 57]
			and notes(one("n(\"0 1\").chord().add(1).s(\"lead\")")) == [51, 54])
	check("s() before chord()", notes(one("n(\"2\").s(\"lead\").chord()")) == [57])
	check("a patterned n", notes(one("n(\"<0 1 2>\").chord().s(\"lead\")"), 2) == [57])
	check("chords within a bar", notes(one("n(\"0*4\").chord().s(\"lead\")", "0 5")) == [50, 50, 58, 58])
	check("a note keeps the chord it started on", notes(one("n(\"0\").chord().s(\"lead\")", "0 5")) == [50])
	check("after slow() the chord is the one heard", notes(one("n(\"0 0\").slow(2).chord().s(\"lead\")", "<0 5>"), 1) == [58])
	check("before slow() the chords are slowed too", notes(one("n(\"0 0\").chord().slow(2).s(\"lead\")", "<0 5>"), 1) == [50])
	check("a transform", notes(one("n(\"0\").s(\"lead\").every(2, chord())")) == [50])
	var rest := compile(one("stack(n(\"0 0\").chord().s(\"lead\"), s(\"kick\").chord())", "0 ~"))["states"]["a"] as CuePattern
	var heard := rest.onsets_in(CueFrac.new(0), CueFrac.new(1)).map(func(h: CueHap) -> String: return h.value["s"])
	heard.sort()
	check("a rest in the chords is silent, events without n stay", heard == ["kick", "lead"], str(heard))

	var states := """key D:minor
chords "<0 5>"
let riff = n("0 1").chord().s("lead")
let twice = riff.fast(1)
state a:
  twice
state b:
  key F:major
  chords "3"
  twice
state c:
  key F:major
  twice
"""
	check("each state plays its own chords and key", notes(states, 1) == [58, 62] and notes(states, 1, "b") == [58, 62]
			and notes(states, 0, "b") == [58, 62] and notes(states, 0, "c") == [53, 57] and notes(states, 0) == [50, 53],
			str([notes(states, 1), notes(states, 0, "b"), notes(states, 0, "c")]))

	var own := "key D:minor\nstate a:\n  n(\"0 2\").chord(\"<0 3>\").s(\"lead\")\nstate b:\n  key F:major\n  n(\"0\").chord(\"3\").s(\"lead\")\n"
	check("a progression of its own, in the state's key", notes(own) == [50, 57] and notes(own, 1) == [55, 62]
			and notes(own, 0, "b") == [58], str([notes(own), notes(own, 1), notes(own, 0, "b")]))
	check("which needs no chords line", errors_of(own).is_empty(), str(errors_of(own)))

	for name: String in ["chord", "voiced"]:
		var source := "let %s = s(\"kick\")\nstate a:\n  %s\n" % [name, name]
		check("a let may still be called " + name, errors_of(source).is_empty(), str(errors_of(source)))

	var whole := compile(one("n(\"0 1 2 3 2 1 0 1\").chord().s(\"arp\").off(0.125, add(7))", "0 [5 3]"))["states"]["a"] as CuePattern
	var sliced: Array[CueHap] = []
	for i: int in 48:
		sliced.append_array(whole.onsets_in(CueFrac.new(i, 24), CueFrac.new(i + 1, 24)))
	check("the same notes in small windows", events(sliced) == events(whole.onsets_in(CueFrac.new(0), CueFrac.new(2))))

func test_voiced() -> void:
	var source := one("n(\"[0,1,2]\").voiced().s(\"pad\")", "<0 5 2 6>")
	var got := [notes(source, 0), notes(source, 1), notes(source, 2), notes(source, 3)]
	# Dm, Bb, F and C, each between D3 and C#4.
	check("voiced chords stay in one octave", got == [[50, 53, 57], [50, 53, 58], [53, 57, 60], [52, 55, 60]], str(got))
	check("voiced numbers past the chord go on by octaves", notes(one("n(\"3 -1\").voiced().s(\"lead\")", "5")) == [62, 46],
			str(notes(one("n(\"3 -1\").voiced().s(\"lead\")", "5"))))
	var again := compile(source)["states"]["a"] as CuePattern
	check("voiced does not depend on what came before",
			events(again.onsets_in(CueFrac.new(3), CueFrac.new(4))).map(func(e: Array) -> int: return e[1]) == got[3])

func expect(source: String, start: String, part: String = "") -> void:
	var found := errors_of(source)
	check("%s: %s" % [start, source.c_escape().left(70)], found.size() == 1
			and String(found[0]).begins_with(start + " ") and (part == "" or String(found[0]).contains(part)), str(found))

func test_errors() -> void:
	var gbnf := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	check("the grammar accepts chord() and voiced()", gbnf.accepts(RUN) and gbnf.accepts(one("n(\"0\").voiced(\"<0 3>\").s(\"lead\")")),
			str(gbnf.error_position()))
	expect("key C:major\nstate a:\n  n(\"0\").chord().s(\"lead\")\n", "E_NO_CHORDS 3:10", "chord(\"<0 3 4>\")")
	expect("key C:major\nstate a:\n  n(\"0\").voiced().s(\"lead\")\n", "E_NO_CHORDS 3:10", "voiced()")
	expect("state a:\n  n(\"0\").chord(\"0\").s(\"lead\")\n", "E_NO_KEY 2:10", "chord() needs a key")
	expect("chords \"0\"\nstate a:\n  n(\"0\").chord().s(\"lead\")\n", "E_NO_KEY 1:1", "chords needs a key")
	expect("key C:major\nlet x = n(\"0\").chord().s(\"lead\")\nstate a:\n  s(\"kick\")\n", "E_NO_CHORDS 2:16")
	expect("key C:major\nstate a:\n  chords \"0\"\n  s(\"kick\")\nstinger sg: n(\"0\").chord().s(\"lead\")\n",
			"E_NO_CHORDS 5:20", "a stinger needs the file's chords")
	expect("key C:major\nstate a:\n  chords \"0\"\n  s(\"kick\")\nstate b:\n  s(\"kick\")\ntransition a -> b on bar fill n(\"0\").chord().s(\"lead\")\n",
			"E_NO_CHORDS 7:38")
	expect(one("n(\"0\").chord(\"0,4\").s(\"lead\")"), "E_CHORD 4:17")
	expect(one("n(\"0\").chord(\"c\").s(\"lead\")"), "E_CHORD 4:17")
	expect(one("n(\"0\").chord(3).s(\"lead\")"), "E_ARG_TYPE 4:16")
	var with_state := "key C:major\nstate a:\n  chords \"0\"\n  n(\"0\").chord().s(\"lead\")\n  intro 1:\n    n(\"0\").chord().s(\"lead\")\n"
	check("a state's own chords are enough", errors_of(with_state).is_empty(), str(errors_of(with_state)))
	var into := "key C:major\nstate a:\n  s(\"kick\")\nstate b:\n  chords \"0\"\n  s(\"kick\")\ntransition a -> b on bar fill n(\"0\").chord().s(\"lead\")\n"
	check("a fill reads the chords of the state it leads to", errors_of(into).is_empty(), str(errors_of(into)))
	var warnings := CueValidator.validate(CueParser.parse(one("n(\"0\").chord().s(\"lead\")"))["ast"], catalog.validator_catalog())
	check("n() with chord() is not n() without a scale", warnings.is_empty(), str(warnings))

# --- playing --------------------------------------------------------------------------------

# The chord of a state at a cycle after it was left, counted as while it played.
func own_chord(c: ConductorScript, state: String, cycle: float) -> Array:
	var origin := 0.0
	for span: Dictionary in c._spans:
		if span["state"] == state and float(span["at"]) <= cycle:
			origin = span["origin"]
	var at := cycle - origin
	var pattern: CuePattern = c.compiled["chords"][state]
	var haps := pattern.query_arc(CueFrac.from_float(at), CueFrac.from_float(at))
	if haps.is_empty():
		return []
	var scale := CueTheory.parse_scale(c.compiled["keys"][state])
	return [0, 2, 4].map(func(step: int) -> int: return CueTheory.degree_to_midi(int(haps[0].value[0]) + step, scale))

# Every note of a run through intro, outro, sync, layers, a fill, stingers and a crossfade is the
# chord's at the cycle it starts on.
func test_whole_run() -> void:
	check("the run's cue is valid", errors_of(RUN).is_empty(), str(errors_of(RUN)))
	var sink := SinkScript.new()
	var c := conductor_of(RUN, sink)
	c.start()
	for step: Array in [[2.5, "sg"], [3.5, "b"], [5.25, "sg"], [10.5, "a"], [15.25, "c"], [15.5, "sg"],
			[18.5, "a"], [19.25, "sg"]]:
		run_to(c, step[0])
		if step[1] == "sg":
			c.stinger("sg")
		else:
			c.set_state(step[1])
	run_to(c, 24.0)

	var wrong: Array[String] = []
	var sources := {}
	var at_frame := {}   # "track frame" -> the notes there
	for e: Dictionary in sink.events:
		if e["type"] != "note" and e["type"] != "muted_note":
			continue
		var cycle: float = int(e["on_frame"]) / 1000.0
		var note := int(e["note"])
		var chord := chord_at(c, cycle)
		var track := String(e["track"])
		# Under the fade from c to a, c keeps its own chords.
		if track.begins_with("c/") and c.key_at(cycle) != "E:minor":
			chord = own_chord(c, "c", cycle)
		sources[track] = true
		if not chord.any(func(tone: int) -> bool: return posmod(tone - note, 12) == 0):
			wrong.append("%s at %s: %d, chord %s" % [track, cycle, note, chord])
		var key := "%s %d" % [track, e["on_frame"]]
		if track.ends_with("/pad"):
			at_frame[key] = at_frame.get(key, []) + [note]
		elif (track.ends_with("/lead") or track.ends_with("/bass")) and track != "b/bass":
			if chord.is_empty() or note != chord[0]:
				wrong.append("%s at %s: %d is not the root of %s" % [track, cycle, note, chord])
	for key: String in at_frame:
		var got: Array = at_frame[key]
		got.sort()
		var frame := int(key.get_slice(" ", 1))
		# Under a crossfade both states play the pad.
		var chord := chord_at(c, frame / 1000.0)
		if got != chord and got != [chord[0], chord[0], chord[1], chord[1], chord[2], chord[2]]:
			wrong.append("%s: %s, chord %s" % [key, got, chord])
	check("every note is in the chord get_chord() names there", wrong.is_empty(), str(wrong.slice(0, 8)))
	var reached := ["a/pad", "a#l/bass", "b/pad", "b/arp", "b/bass", "b/lead", "c/arp", "transitions/lead", "stingers/lead"]
	var missing := reached.filter(func(track: String) -> bool: return not sources.has(track))
	check("the run reached every part", missing.is_empty(), "%s of %s" % [missing, sources.keys()])
	var sections := c.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "section").map(
			func(e: Dictionary) -> String: return e["section"])
	check("with an intro and an outro", sections.has("intro") and sections.has("outro"), str(sections))

# [cycle, note] of the notes of one track, from the events of a sink.
func played(sink: SinkScript, track: String, from: float, to: float) -> Array:
	var out: Array = []
	for e: Dictionary in sink.events:
		var cycle: float = int(e.get("on_frame", -1)) / 1000.0
		if e["type"] == "note" and e["track"] == track and cycle >= from and cycle < to:
			out.append([cycle, int(e["note"])])
	out.sort()
	return out

# A pattern that moves its chords in time still reads its own state's chords and key.
func test_own_state() -> void:
	# After a sync switch: b enters at cycle 5 counting from a's start, and half the time has passed.
	var sync_cue := """tempo 240
key D:minor
chords "<0 5 2 6>"
state a:
  s("kick")
state b:
  key F#:major
  chords "<3 4 1>"
  n("0 1").chord().slow(2).s("arp")
transition a -> b on bar sync
"""
	var sink := SinkScript.new()
	var c := conductor_of(sync_cue, sink)
	c.start()
	run_to(c, 4.5)
	c.set_state("b")
	run_to(c, 9.0)
	var scale := CueTheory.parse_scale("F#:major")
	var want: Array = [5, 6, 7, 8].map(func(k: int) -> Array:
			return [float(k), CueLib.chord_note([3, 4, 1][(k / 2) % 3], k % 2, scale, false)])
	var got := played(sink, "b/arp", 5.0, 9.0)
	check("stretched after a sync switch: the state's own chords and key", got == want, "%s, not %s" % [got, want])

	# The same, saved at cycle 6 and resumed.
	var from: Dictionary = ResumeScript.describe(c, sync_cue, 6.0, 240.0, "")
	var whole := RendererScript.render(sync_cue, {"duration_cycles": 9.0, "events": [{"at": 4.5, "set_state": "b"}]}, catalog)
	var again := RendererScript.render(sync_cue, {"duration_cycles": 3.0, "from": from}, catalog)
	var notes_from := func(result: Dictionary, frame: int) -> Array:
		return (result.get("events", []) as Array).filter(func(e: Dictionary) -> bool:
				return e["type"] == "note" and int(e["on_frame"]) >= frame).map(
				func(e: Dictionary) -> Array: return [int(e["on_frame"]) - frame, int(e["note"])])
	var rate := int(whole.get("sample_rate", 0))
	var before: Array = notes_from.call(whole, 6 * rate)
	var after: Array = notes_from.call(again, 0)
	check("and the same after a resume", rate > 0 and before.size() == 3 and after == before,
			"%s, not %s %s" % [after, before, again.get("diagnostics", [])])

	# While a switch only waits.
	var waiting := """key D:minor
chords "<0 5 2 6>"
state a:
  n("0 0 0 0").chord().fast(2).s("arp")
  n("0 0").chord().every(2, fast(2)).s("lead")
  cat(n("0").chord(), n("2").chord()).s("bass")
state b:
  key F#:major
  chords "3"
  s("kick")
transition a -> b on 4 bars
"""
	var plain := SinkScript.new()
	c = conductor_of(waiting, plain)
	c.start()
	run_to(c, 4.0)
	var asked := SinkScript.new()
	c = conductor_of(waiting, asked)
	c.start()
	run_to(c, 0.5)
	c.set_state("b")
	run_to(c, 4.0)
	for track: String in ["a/arp", "a/lead", "a/bass"]:
		var same := played(plain, track, 0.0, 4.0)
		check("asking for a state changes nothing before it enters: " + track,
				not same.is_empty() and played(asked, track, 0.0, 4.0) == same, str(played(asked, track, 0.0, 4.0)))

	# Entering without sync, a shifted pattern starts before its state does.
	var late := """key D:minor
chords "0"
state a:
  s("kick")
state b:
  key F#:major
  chords "3"
  n("0*2").chord().s("arp").late(1)
transition a -> b on bar
"""
	sink = SinkScript.new()
	c = conductor_of(late, sink)
	c.start()
	run_to(c, 0.5)
	c.set_state("b")
	run_to(c, 3.0)
	got = played(sink, "b/arp", 1.0, 2.0)
	check("shifted on entering: the state's own chords and key", got == [[1.0, 59], [1.5, 59]], str(got))

# A state that fades out keeps its own chords and key, whatever comes.
func test_crossfade() -> void:
	for next: String in ["  key F#:major\n  chords \"3\"\n", "  key F#:major\n"]:
		var sink := SinkScript.new()
		var c := conductor_of("key D:minor\nstate a:\n  chords \"<0 5>\"\n  n(\"0*2\").chord().s(\"pad\")\nstate b:\n"
				+ next + "  s(\"kick\")\ntransition a -> b on bar fade 4\n", sink)
		c.start()
		run_to(c, 0.5)
		c.set_state("b")
		run_to(c, 6.0)
		var got := played(sink, "a/pad", 1.0, 6.0).map(func(n: Array) -> int: return n[1])
		check("a fading state keeps its chords" + ("" if next.contains("chords") else ", into one without any"),
				got == [58, 58, 50, 50, 58, 58, 50, 50], str(got))

# Notes on both sides of a switch that falls inside a window, and chords with random choices.
func test_switch_in_a_window() -> void:
	var source := """key C:major
chords "0"
state a:
  n("0*4").chord().s("lead")
state b:
  chords "4"
  n("0*4").chord().s("lead")
stinger sg len 2: n("0*8").chord().s("arp")
transition a -> b on bar
"""
	for window: float in [0.3, 1.0]:
		var sink := SinkScript.new()
		var c := conductor_of(source, sink)
		c.start()
		run_to(c, 0.5)
		c.stinger("sg")
		c.set_state("b")
		run_to(c, 3.0, window)
		var wrong: Array = []
		var count := 0
		for track: String in ["a/lead", "b/lead", "stingers/arp"]:
			for n: Array in played(sink, track, 0.0, 3.0):
				count += 1
				if n[1] != (48 if n[0] < 1.0 else 55):
					wrong.append([track, n])
		check("a switch inside a window of %s" % window, wrong.is_empty() and count > 12, "%d %s" % [count, wrong])

	var random := "key C:major\nchords \"0|3 4? [1|2 5]\"\nstate a:\n  n(\"0*8\").chord().s(\"lead\")\n"
	var out := SinkScript.new()
	var conductor := conductor_of(random, out)
	conductor.start()
	run_to(conductor, 8.0)
	var differs: Array = played(out, "a/lead", 0.0, 8.0).filter(func(n: Array) -> bool:
			var chord := chord_at(conductor, n[0])
			return chord.is_empty() or n[1] != chord[0])
	check("random chords are those get_chord() names", differs.is_empty() and played(out, "a/lead", 0.0, 8.0).size() > 30, str(differs))

# A note that still sounds when the music is resumed keeps its chord.
func test_resume() -> void:
	var sink := SinkScript.new()
	var c := conductor_of(one("n(\"0\").chord().slow(2).s(\"pad\")", "<0 5>").replace(
			"n(\"0\").chord().slow(2)", "n(\"0\").slow(2).chord()"), sink)
	c.start_at({"state": "a", "entry": 0.0, "intro_from": 0.0, "origin": 0.0, "at": 3.0, "params": {},
			"layers": [], "to": "", "asked": 0.0, "switch": -1.0})
	run_to(c, 4.0)
	var got := sink.of_type("note").map(func(e: Dictionary) -> int: return int(e["note"]))
	# The note began at cycle 2, on the first chord again.
	check("a held note after a resume has the chord of its start", got == [50], str(got))

func test_render() -> void:
	var source := one("n(\"0 2\").chord().s(\"lead\")", "<0 5>")
	var result := RendererScript.render(source, {"duration_cycles": 2.0}, catalog)
	var got: Array = (result.get("events", []) as Array).filter(func(e: Dictionary) -> bool: return e["type"] == "note").map(
			func(e: Dictionary) -> int: return int(e["note"]))
	check("an offline render plays the same", result["ok"] and got == [50, 57, 58, 65], str(result.get("diagnostics", got)))

func test_upcoming(at: Node) -> void:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.load_source("tempo 240\n" + one("n(\"0\").chord().s(\"lead\")", "<0 5>"))
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	cp.play()
	cp._music.latency_sec = 0.0
	var got: Array = cp.get_upcoming_notes("lead", 3.0)["notes"].map(func(n: Dictionary) -> int: return n["note"])
	check("upcoming notes have the chords to come", got.slice(0, 3) == [50, 58, 50] or got.slice(0, 2) == [58, 50], str(got))
	cp.stop()
	cp.free()

# --- chord colours --------------------------------------------------------------------------

# Degree 0 and 4 of D minor, then of C major, note by note.
const COLOUR_NOTES: Dictionary = {
	"": [[50, 53, 57], [57, 60, 64], [48, 52, 55], [55, 59, 62]],
	"7": [[50, 53, 57, 60], [57, 60, 64, 67], [48, 52, 55, 59], [55, 59, 62, 65]],
	"9": [[50, 53, 57, 60, 64], [57, 60, 64, 67, 70], [48, 52, 55, 59, 62], [55, 59, 62, 65, 69]],
	"6": [[50, 53, 57, 58], [57, 60, 64, 65], [48, 52, 55, 57], [55, 59, 62, 64]],
	"sus2": [[50, 52, 57], [57, 58, 64], [48, 50, 55], [55, 57, 62]],
	"sus4": [[50, 55, 57], [57, 62, 64], [48, 53, 55], [55, 60, 62]],
	"5": [[50, 57], [57, 64], [48, 55], [55, 62]],
	"maj": [[50, 54, 57], [57, 61, 64], [48, 52, 55], [55, 59, 62]],
	"min": [[50, 53, 57], [57, 60, 64], [48, 51, 55], [55, 58, 62]],
	"dim": [[50, 53, 56], [57, 60, 63], [48, 51, 54], [55, 58, 61]],
	"aug": [[50, 54, 58], [57, 61, 65], [48, 52, 56], [55, 59, 63]],
	"dom7": [[50, 54, 57, 60], [57, 61, 64, 67], [48, 52, 55, 58], [55, 59, 62, 65]],
	"maj7": [[50, 54, 57, 61], [57, 61, 64, 68], [48, 52, 55, 59], [55, 59, 62, 66]],
	"min7": [[50, 53, 57, 60], [57, 60, 64, 67], [48, 51, 55, 58], [55, 58, 62, 65]],
}

# The notes of one state whose only line plays the numbers 0 to count - 1 of the chord.
func spelled(chord: String, count: int, key: String = "D:minor", method: String = "chord") -> Array:
	var numbers := " ".join(range(count).map(func(i: int) -> String: return str(i)))
	return notes("key %s\nchords \"%s\"\nstate a:\n  n(\"[%s]\").%s().s(\"pad\")\n" % [key, chord,
			numbers.replace(" ", ","), method])

func test_colours() -> void:
	var listed := CueTheory.CHORD_COLOURS.keys()
	listed.sort()
	var expected := COLOUR_NOTES.keys()
	expected.sort()
	check("every colour has its notes here", listed == expected, str(listed))
	for colour: String in COLOUR_NOTES:
		var written := "" if colour == "" else ":" + colour
		var want: Array = COLOUR_NOTES[colour]
		var got := []
		for at: Array in [["0", "D:minor", 0], ["4", "D:minor", 1], ["0", "C:major", 2], ["4", "C:major", 3]]:
			got.append(spelled(at[0] + written, (want[at[2]] as Array).size(), at[1]))
		check("the notes of " + ("a plain chord" if colour == "" else colour), got == want, str(got))
	check("a negative degree", spelled("-1:7", 4) == [48, 52, 55, 58], str(spelled("-1:7", 4)))
	check("a chord given to chord()", notes(one("n(\"3\").chord(\"<4:dom7 0>\").s(\"lead\")")) == [67])
	# C D E G A: a step past the fifth note is in the next octave.
	check("colours in a key of five notes", spelled("0:6", 4, "C:majPent") == [48, 52, 57, 60]
			and spelled("0:7", 4, "C:majPent") == [48, 52, 57, 62] and spelled("0:9", 5, "C:majPent") == [48, 52, 57, 62, 67]
			and spelled("4:sus4", 3, "C:majPent") == [57, 64, 67],
			str([spelled("0:6", 4, "C:majPent"), spelled("0:7", 4, "C:majPent"), spelled("4:sus4", 3, "C:majPent")]))
	var pent := CueTheory.parse_scale("C:majPent")
	check("a doubled root is a number of its own, and once when voiced",
			CueLib.chord_note(0, 4, pent, false, "6") == 72 and CueLib.chord_note(0, 3, pent, true, "6") == 60)

func test_colour_numbers() -> void:
	var dm := CueTheory.parse_scale("D:minor")
	var of := func(colour: String, indexes: Array) -> Array:
		return indexes.map(func(i: int) -> int: return CueLib.chord_note(0, i, dm, false, colour))
	check("the numbers of a chord of four", of.call("7", [-2, -1, 3, 4, 5]) == [45, 48, 60, 62, 65], str(of.call("7", [-2, -1, 3, 4, 5])))
	check("a chord wider than an octave starts again two up", of.call("9", [-1, 4, 5]) == [40, 64, 74], str(of.call("9", [-1, 4, 5])))
	check("a plain chord as before", of.call("", [-1, 3, 4]) == [45, 62, 65])
	var wrong: Array = []
	for key: String in ["D:minor", "C:majPent", "A:minPent", "E:blues", "C:chromatic"]:
		var scale := CueTheory.parse_scale(key)
		for colour: String in CueTheory.CHORD_COLOURS:
			for degree: int in range(-8, 9):
				for voiced: bool in [false, true]:
					for i: int in range(-12, 12):
						if CueLib.chord_note(degree, i + 1, scale, voiced, colour) <= CueLib.chord_note(degree, i, scale, voiced, colour):
							wrong.append([key, colour, degree, voiced, i])
	check("a higher number is a higher note, in every colour", wrong.is_empty(), str(wrong.slice(0, 5)))
	check("voiced folds a ninth down", spelled("0:9", 5, "D:minor", "voiced") == [50, 52, 53, 57, 60]
			and spelled("4:dom7", 4, "D:minor", "voiced") == [52, 55, 57, 61],
			str([spelled("0:9", 5, "D:minor", "voiced"), spelled("4:dom7", 4, "D:minor", "voiced")]))

func test_colour_errors() -> void:
	var names := ", ".join(CueTheory.chord_colour_names())
	expect(one("s(\"kick\")", "0 4:dom9"), "E_CHORD 2:11", "unknown chord colour 'dom9': the colours are " + names)
	expect(one("n(\"0\").chord(\"4:Maj\").s(\"lead\")"), "E_CHORD 4:17", "unknown chord colour 'Maj'")
	for bad: String in ["1.5:7", "c:7", "0:7,4", "~:7"]:
		var found := errors_of(one("s(\"kick\")", bad))
		check("still an error: " + bad, found.size() == 1, str(found))
	var good := "<0:7 -1:7 5:maj7> [3:sus2!2 4:dom7@3] 0:5*2 1:6? 0:9|4:min 2:dim/2 3:aug(3,8) 0:sus4 6:maj 4:min7"
	var source := one("n(\"0 1\").chord().s(\"lead\")", good)
	check("colours with every modifier", errors_of(source).is_empty(), str(errors_of(source)))
	var gbnf := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	check("the grammar accepts them", gbnf.accepts(source), str(gbnf.error_position()))

# Every place that plays chords, and get_chord()'s notes there.
func test_colour_run() -> void:
	var source := """tempo 240
key D:minor
chords "<0:7 4:dom7>"
let riff = n("0 1 2 3").chord().s("arp")
state a:
  riff
  n("3").chord().s("pad")
state b:
  key F:major
  chords "<3:maj7 4:sus4>"
  riff
  n("3").chord().s("pad")
  intro 1:
    n("3").chord().s("lead")
  outro 1:
    n("3").chord().s("lead")
state c:
  key F:major
  riff
stinger sg: n("3").chord().s("lead")
transition a -> b on bar fill n("3").chord().s("bass")
transition b -> c on bar
transition c -> a on bar fade 1
"""
	check("the run's cue is valid", errors_of(source).is_empty(), str(errors_of(source)))
	var sink := SinkScript.new()
	var c := conductor_of(source, sink)
	c.start()
	for step: Array in [[0.5, "sg"], [0.75, "b"], [2.5, "sg"], [4.5, "c"], [6.5, "a"], [7.5, ""]]:
		run_to(c, step[0])
		if step[1] == "sg":
			c.stinger("sg")
		elif step[1] != "":
			c.set_state(step[1])
	run_to(c, 9.0)
	var wrong: Array = []
	var reached := {}
	for e: Dictionary in sink.of_type("note"):
		var cycle: float = int(e["on_frame"]) / 1000.0
		var track := String(e["track"])
		var chord := c.chord_at(cycle)
		# Fading out, c keeps its own chord.
		if chord.is_empty() or track.begins_with("c/") and c.key_at(cycle) != "F:major":
			continue
		reached[track] = true
		var tones := CueTheory.chord_tones(chord[0], chord[2], chord[1])
		var ok: bool = int(e["note"]) in tones or int(e["note"]) == tones[0] + 12
		if not track.ends_with("/arp"):
			ok = int(e["note"]) == CueLib.chord_note(chord[0], 3, chord[1], false, chord[2])
		if not ok:
			wrong.append([track, cycle, e["note"], tones])
	check("every note agrees with the chord at its cycle", wrong.is_empty(), str(wrong.slice(0, 8)))
	var missing := ["a/arp", "a/pad", "b/arp", "b/pad", "b/lead", "c/arp", "stingers/lead", "transitions/bass"].filter(
			func(track: String) -> bool: return not reached.has(track))
	check("the run reached every part", missing.is_empty(), "%s of %s" % [missing, reached.keys()])
	# One let, three states: A minor seventh, then F major's maj7 on Bb, then its file chords.
	var first := func(track: String, from: float) -> Array:
		return played(sink, track, from, from + 1.0).map(func(n: Array) -> int: return n[1])
	check("a let shared by states with their own keys and colours", first.call("a/arp", 0.0) == [50, 53, 57, 60],
			str(first.call("a/arp", 0.0)))
	var states := compile(source)["states"] as Dictionary
	var cycle_of := func(state: String, k: int) -> Array:
		var found := events((states[state] as CuePattern).onsets_in(CueFrac.new(k), CueFrac.new(k + 1)))
		return found.map(func(e: Array) -> int: return e[1])
	check("state key and chords against the file's", cycle_of.call("b", 0) == [58, 69, 62, 65, 69]
			and cycle_of.call("c", 0) == [53, 57, 60, 64], str([cycle_of.call("b", 0), cycle_of.call("c", 0)]))

func test_colour_player(at: Node) -> void:
	clock = 0
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.load_source("tempo 240\n" + one("n(\"0 1 2 3\").chord().s(\"lead\")", "<0:7 4:dom7 0:5 0:9>"))
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	cp.play()
	cp._music.latency_sec = 0.0
	check("get_chord() gives two to five notes", Array(cp.get_chord(0.0)) == [50, 53, 57, 60]
			and Array(cp.get_chord(1.0)) == [57, 61, 64, 67] and Array(cp.get_chord(2.0)) == [50, 57]
			and Array(cp.get_chord(3.0)) == [50, 53, 57, 60, 64], str([cp.get_chord(0.0), cp.get_chord(3.0)]))
	var snapped: int = cp.play_quantized("lead", 61, "now", {"snap": "chord"})["note"]
	check("snap chord lands on a seventh", snapped == 60, str(snapped))
	cp.stop()
	cp.free()

func test_colour_editor() -> void:
	var completion: RefCounted = load("res://addons/godot_synth/cue/editor/cue_completion.gd").new(catalog)
	var edit: CodeEdit = load("res://addons/godot_synth/cue/editor/cue_code_edit.gd").new()
	for text: String in ["chords \"0 4:", "state a:\n  chords \"4:d", "state a:\n  n(\"0\").chord(\"4:",
			"state a:\n  n(\"0\").voiced(\"<0 4:7"]:
		edit.text = text
		var line := edit.get_line_count() - 1
		var found: Array = completion.entries(edit, line, edit.get_line(line).length(), true).map(
				func(e: Dictionary) -> String: return e["name"])
		check("completes colours: " + text.c_escape(), found.has("dom7") or text.ends_with("7") and found.has("7"), str(found))
	edit.text = "chords \"0 4:dom7\""
	var help: String = completion.help(edit, 0, 13)
	check("hover explains a colour", help.begins_with("dom7: chord colour") and help.contains("0 4 7 10"), help)
	edit.free()

# Every colour is in the reference of the language.
func test_colour_docs() -> void:
	var docs := FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join("../docs/cue-language.md"))
	var section := docs.get_slice("#### Chord colours", 1).get_slice("### Tuning", 0)
	var missing := Array(CueTheory.chord_colour_names()).filter(func(name: String) -> bool:
			return not section.contains(":%s` |" % name))
	check("the docs list every colour", missing.is_empty(), str(missing))
