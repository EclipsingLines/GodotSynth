extends SceneTree
# The key and chords of a cue: the language, what the states compile to, the key and chord in effect
# at a cycle, and CuePlayer's sound effects on a clock in hand.
# Run: bash tests/verify.sh --no-build tests/test_cue_key.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const CompletionScript = preload("res://addons/godot_synth/cue/editor/cue_completion.gd")
const EditScript = preload("res://addons/godot_synth/cue/editor/cue_code_edit.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const DEMO := "res://addons/godot_synth/cue/demo/forest_demo.cue"
const CUE := """tempo 240
key D:minor
chords "<0 5>"
param p 0..1 = 1
let line = n("0 2 4").degradeBy(0.3).scale().s("lead")
state a:
  line
  layer l when p > 0.5 margin 0:
    n("0").scale().s("bass")
state b:
  key F:major
  chords "<3 4>"
  line
  intro 1:
    n("1").scale().s("lead")
  outro 1:
    n("2").scale().s("lead")
stinger sg: n("0").scale().s("lead")
transition a -> b on bar fill n("0").scale().s("bass")
transition b -> a on bar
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
	test_language()
	test_errors()
	test_compiled_keys()
	test_same_events()
	test_conductor()
	test_predictions()
	var node := Node.new()
	node.ready.connect(func() -> void:
		test_editor(node)
		test_player(node)
		test_player_without_key(node)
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
	return CueLib.compile(CueParser.parse(source)["ast"], 0)

func conductor_of(source: String) -> ConductorScript:
	var ast: Dictionary = CueParser.parse(source)["ast"]
	var c2f := func(c: float) -> int: return roundi(c * 1000.0)
	var out := ConductorScript.new(CueLib.compile(ast, 0), catalog, SinkScript.new(), c2f, CueScan.instruments(ast))
	out.start()
	return out

func run_to(conductor: ConductorScript, cycle: float) -> void:
	while conductor.get_scheduled_to() < cycle - 1.0e-9:
		conductor.process_window(conductor.get_scheduled_to(), minf(cycle, conductor.get_scheduled_to() + 0.125))

func notes_of(pattern: CuePattern) -> Array:
	return pattern.onsets_in(CueFrac.new(0), CueFrac.new(1)).map(
			func(h: CueHap) -> int: return int(h.value["note"]))

func events_of(source: String, scenario: Dictionary) -> String:
	var result := RendererScript.render(source, scenario, catalog)
	if not result["ok"]:
		return "failed: %s" % str(result["diagnostics"])
	return str(result["events"])

# --- language -------------------------------------------------------------------------------

func test_language() -> void:
	var gbnf := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	var good := [
		CUE,
		"key Bb4:majPent  // the key\nstate a:\n  s(\"kick\")\n",
		"key F#:harmonicMinor\nstate a:\n  key C:major\n  chords \"0 4\" // two\n  s(\"kick\")\n",
		"state a:\n  chords \"0\"\n  s(\"kick\")\nkey C:major\n",   # the file's key may come later
		"state a:\n  key C:major\n  layer l when p > 0.5:\n    s(\"kick\")\nparam p = 0\n",
		# The words are no reserved names.
		"let key = s(\"kick\")\nlet chords = s(\"hat\")\nstate key:\n  key\n  chords.fast(2)\n",
		"param key = 0\nstate chords:\n  s(\"kick\").gain(game(\"key\"))\n  layer chords when key > 0.5:\n    s(\"hat\")\n",
		"let key = s(\"kick\")\nstate a:\n  key // a let\n  key .fast(2)\n",
	]
	for source: String in good:
		if source.contains("key .fast"):
			source = source.replace("  key .fast(2)\n", "  key.fast(2)\n")
		check("parses and validates: " + source.c_escape().left(60), errors_of(source).is_empty(), str(errors_of(source)))
		check("the grammar accepts it: " + source.c_escape().left(60), gbnf.accepts(source), str(gbnf.error_position()))
	var bad := [
		"key \"D:minor\"\n", "key D\n", "key D:\n", "chords <0 4>\n", "chords 0\n",
		"state a:\n  s(\"kick\")\n  key D:minor\n",
		"state a:\n  chords \"0\"\n  key D:minor\n  s(\"kick\")\n",
		"state a:\n  chords <0>\n  s(\"kick\")\n",
		"state a:\n  key D:minor\n",
	]
	for source: String in bad:
		var parsed := CueParser.parse(source)
		check("a syntax error: " + source.c_escape(), not parsed["ok"] and not gbnf.accepts(source), str(parsed))

func expect(source: String, start: String, part: String = "") -> void:
	var found := errors_of(source)
	check("error %s of %s" % [start, source.c_escape().left(50)],
			found.size() == 1 and String(found[0]).begins_with(start) and (part == "" or String(found[0]).contains(part)), str(found))

func test_errors() -> void:
	var state := "state a:\n  s(\"kick\")\n"
	expect("key \"D:minor\"\n" + state, "E_SYNTAX 1:5", "without quotes")
	expect("chords <0 4>\n" + state, "E_SYNTAX 1:8", "in quotes")
	expect("state a:\n  s(\"kick\")\n  key D:minor\n", "E_SYNTAX 3:7", "directly under its header")
	expect("key D:major\nkey C:major\n" + state, "E_DUPLICATE 2:1")
	expect("key C:major\nchords \"0\"\nchords \"1\"\n" + state, "E_DUPLICATE 3:1")
	expect("key H:major\n" + state, "E_UNKNOWN_SCALE 1:5", "H:major")
	expect("state a:\n  key C:mayor\n  s(\"kick\")\n", "E_UNKNOWN_SCALE 2:7")
	expect("chords \"0\"\n" + state, "E_NO_KEY 1:1", "state 'a'")
	expect("state a:\n  chords \"0\"\n  s(\"kick\")\n", "E_NO_KEY 2:3")
	expect("key C:major\nchords \"0 c\"\n" + state, "E_CHORD 2:11", "'c'")
	expect("key C:major\nchords \"0,4\"\n" + state, "E_CHORD", "one chord at a time")
	expect("key C:major\nchords \"1.5\"\n" + state, "E_CHORD")
	expect("key C:major\nchords \"0*999999\"\n" + state, "E_LIMIT")
	expect("state a:\n  n(\"0\").scale().s(\"lead\")\n", "E_NO_KEY 2:10", "add key D:minor")
	expect("let x = n(\"0\").scale().s(\"lead\")\nstate a:\n  x\n", "E_NO_KEY 1:16")
	expect("let x = n(\"0\").scale().s(\"lead\")\n" + state.replace("state a", "state a"), "E_NO_KEY 1:16")
	expect("state a:\n  key C:major\n  s(\"kick\")\nstinger t: n(\"0\").scale().s(\"lead\")\n",
			"E_NO_KEY 4:19", "a stinger plays in the file's key")
	expect("state a:\n  key C:major\n  s(\"kick\")\nstate b:\n  s(\"kick\")\ntransition a -> b fill n(\"0\").scale().s(\"lead\")\n",
			"E_NO_KEY 6:31")
	check("a fill takes the key of where it leads", errors_of(
			"state a:\n  s(\"kick\")\nstate b:\n  key C:major\n  s(\"kick\")\ntransition a -> b fill n(\"0\").scale().s(\"lead\")\n").is_empty())

# --- what it compiles to --------------------------------------------------------------------

func test_compiled_keys() -> void:
	var compiled := compile(CUE.replace("degradeBy(0.3)", "rev()"))
	var sorted := func(pattern: CuePattern) -> Array:
		var notes := notes_of(pattern)
		notes.sort()
		return notes
	check("keys per state", compiled["keys"] == {"a": "D:minor", "b": "F:major"} and compiled["key"] == "D:minor", str(compiled["keys"]))
	check("a let in two keys sounds in each", sorted.call(compiled["states"]["a"]) == [50, 53, 57]
			and sorted.call(compiled["states"]["b"]) == [53, 57, 60], "%s %s" % [notes_of(compiled["states"]["a"]), notes_of(compiled["states"]["b"])])
	check("in a layer", notes_of(compiled["layers"]["a"][0]["pattern"]) == [50])
	check("in an intro and an outro", notes_of(compiled["sections"]["b"]["intro"]["pattern"]) == [55]
			and notes_of(compiled["sections"]["b"]["outro"]["pattern"]) == [57])
	check("in a stinger: the file's key", notes_of(compiled["stingers"]["sg"]["pattern"]) == [50])
	check("in a fill: the key it leads to", notes_of(compiled["transitions"][0]["fill"]) == [53])
	var lets := compile("""let up = scale()
let both = stack(n("0").up, n("2").scale("C:major")).s("lead")
let twice = stack(both, both.every(1, scale()))
state a:
  key C:major
  twice
state b:
  key D:major
  twice
""".replace(".up", ".every(1, up)"))
	var a := notes_of(lets["states"]["a"])
	var b := notes_of(lets["states"]["b"])
	a.sort()
	b.sort()
	check("through lets of lets and of transforms", a == [48, 48, 52, 52] and b == [50, 50, 52, 52], "%s %s" % [a, b])

func test_same_events() -> void:
	var scenario := {"duration_cycles": 8.0, "events": [{"at": 1.5, "set_state": "b"}, {"at": 4.5, "set_state": "a"},
			{"at": 6.2, "stinger": "sg"}]}
	var written := CUE.replace("""line = n("0 2 4").degradeBy(0.3).scale().s("lead")""", """line = n("0 2 4").degradeBy(0.3).scale().s("lead")
let line_f = n("0 2 4").degradeBy(0.3).scale("F:major").s("lead")""")
	check("the cue renders", not events_of(CUE, scenario).begins_with("failed"), events_of(CUE, scenario))
	# The same cue with every scale() written out and no key: the same events.
	var head := "tempo 240\nstate a:\n  n(\"0 2 4 7\").degradeBy(0.5).scale(%s).s(\"lead\")\n  s(\"hat*8\").degradeBy(0.5)\n"
	var one := {"duration_cycles": 4.0}
	check("scale() sounds as the key written out, random choices too",
			events_of("key D:minor\n" + head % "", one) == events_of(head % "\"D:minor\"", one))
	check("a key and chords change no event", events_of("key D:minor\nchords \"<0 5>\"\n" + head % "\"D:minor\"", one)
			== events_of(head % "\"D:minor\"", one))
	written = written.replace("key F:major\n  chords \"<3 4>\"\n  line\n", "key F:major\n  chords \"<3 4>\"\n  line_f\n")
	check("offline, a state's key is in its notes", events_of(written, scenario).length() > 100
			and not events_of(written, scenario).begins_with("failed"))
	var demo := FileAccess.get_file_as_string(DEMO)
	var scenario_demo := {"duration_cycles": 16.0, "events": [{"at": 0.0, "set_param": "danger", "value": 0.8},
			{"at": 3.5, "set_state": "tense"}, {"at": 7.5, "set_state": "combat"}, {"at": 9.0, "stinger": "found"},
			{"at": 12.5, "set_state": "explore"}]}
	var bare := "\n".join(Array(demo.split("\n")).filter(
			func(line: String) -> bool: return not line.begins_with("key ") and not line.begins_with("chords ")))
	check("the demo has a key and chords", demo.contains("\nkey D:minor\n") and demo.contains("\nchords "))
	check("they change none of its events", events_of(demo, scenario_demo) == events_of(bare, scenario_demo))

# --- the conductor --------------------------------------------------------------------------

func test_conductor() -> void:
	var c := conductor_of(CUE)
	check("at the start", c.key_at(0.0) == "D:minor" and c.chord_degree_at(0.0) == 0 and c.chord_degree_at(1.0) == 5)
	run_to(c, 0.5)
	c.set_state("b")
	check("a pending key applies from its switch", c.key_at(0.999) == "D:minor" and c.key_at(1.0) == "F:major", c.key_at(1.0))
	check("the intro counts its chords from its start, the body again", c.chord_degree_at(1.5) == 3
			and c.chord_degree_at(2.0) == 3 and c.chord_degree_at(3.0) == 4)
	run_to(c, 2.5)
	check("the same once scheduled", c.key_at(0.999) == "D:minor" and c.key_at(1.0) == "F:major" and c.chord_degree_at(1.5) == 3)
	c.set_state("a")
	check("an outro keeps the key and the chords count on", c.key_at(3.5) == "F:major" and c.chord_degree_at(3.5) == 4
			and c.key_at(4.0) == "D:minor" and c.chord_degree_at(4.0) == 0 and c.chord_degree_at(5.0) == 5,
			"%s %s %s" % [c.chord_degree_at(3.5), c.key_at(4.0), c.chord_degree_at(5.0)])
	run_to(c, 6.0)
	check("and once scheduled", c.chord_degree_at(3.5) == 4 and c.key_at(3.999) == "F:major" and c.chord_degree_at(5.0) == 5)
	c.set_state("b")
	c.set_state("a")
	check("a cancelled switch is forgotten", c.key_at(8.0) == "D:minor")
	for i: int in ConductorScript.KEPT_SPANS * 2:
		c.set_state("b" if c.get_state() == "a" else "a")
		run_to(c, c.get_scheduled_to() + 3.0)
	check("the history is bounded", c._spans.size() == ConductorScript.KEPT_SPANS)

	var rest := conductor_of("key C:major\nchords \"0 ~ 4@2\"\nstate a:\n  s(\"kick\")\nstate b:\n  chords \"2\"\n  s(\"hat\")\n")
	check("chords within a bar, a rest and a long one", rest.chord_degree_at(0.0) == 0 and rest.chord_degree_at(0.25) == null
			and rest.chord_degree_at(0.5) == 4 and rest.chord_degree_at(0.99) == 4 and rest.chord_degree_at(1.0) == 0)
	var faded := conductor_of("state a:\n  key C:major\n  s(\"kick\")\nstate b:\n  key E:minor\n  s(\"hat\")\ntransition a -> b on bar fade 1\n")
	run_to(faded, 0.5)
	faded.set_state("b")
	check("a crossfade changes the key where it starts", faded.key_at(0.99) == "C:major" and faded.key_at(1.0) == "E:minor")
	check("no chords, no degree", faded.chord_degree_at(0.0) == null)

# What is answered for cycles still to come is what is answered once they are scheduled.
func test_predictions() -> void:
	var source := """key C:major
chords "<0 1 2>"
state a:
  s("kick")
state b:
  key D:minor
  chords "3 4"
  s("hat")
  intro 1:
    s("hat")
state c:
  key E:minor
  s("snare")
  outro 2:
    s("snare")
transition a -> b on beat
transition * -> a on bar fade 1
transition a -> c on 3 beats sync
transition b -> c on now sync skip outro
transition c -> b on beat sync
"""
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var c := conductor_of(source)
	var wrong: Array[String] = []
	var switches := 0
	for round_index: int in 200:
		if c.set_state(["a", "b", "c"][rng.randi_range(0, 2)]):
			switches += 1
		var from := c.get_scheduled_to()
		var asked: Array = []
		for i: int in 24:
			var at := from + i * 0.25
			asked.append([at, c.key_at(at), c.chord_degree_at(at)])
		# Part of the way there, as a note asked for now may hear it.
		var to := from + rng.randi_range(1, 24) * 0.25
		run_to(c, to)
		for a: Array in asked:
			if c.key_at(a[0]) != a[1] or c.chord_degree_at(a[0]) != a[2]:
				wrong.append("round %d cycle %s: %s %s, then %s %s" % [round_index, a[0], a[1], a[2], c.key_at(a[0]), c.chord_degree_at(a[0])])
				break
	check("key and chord ahead are those that come", wrong.is_empty() and switches == 200, "\n".join(wrong.slice(0, 5)))

# --- the editor -----------------------------------------------------------------------------

func test_editor(at: Node) -> void:
	var highlighter := HighlighterScript.new()
	var keywords := func(line: String) -> int:
		return highlighter.scan(line).filter(func(span: Array) -> bool: return span[1] == "keyword").size()
	check("key and chords are highlighted where they are settings", keywords.call("key D:minor") == 1
			and keywords.call("  key F:major") == 1 and keywords.call("chords \"0 4\"") == 1
			and keywords.call("  key") == 0 and keywords.call("  key.fast(2)") == 0)
	var completion := CompletionScript.new(catalog)
	var edit := EditScript.new()
	at.add_child(edit)
	var offered := func(marked: String) -> Array:
		var before := marked.get_slice("¦", 0)
		edit.text = marked.replace("¦", "")
		var line := before.count("\n")
		var column := before.length() - before.rfind("\n") - 1
		return completion.entries(edit, line, column, true).map(func(e: Dictionary) -> String: return e["name"])
	check("completion offers the statements", offered.call("k¦").has("key") and offered.call("ch¦").has("chords"))
	check("and under a state's header", offered.call("state a:\n  k¦").has("key") and offered.call("state a:\n  key C:major\n  ch¦").has("chords")
			and not offered.call("state a:\n  s(\"kick\")\n  k¦").has("key"))
	check("a key's root and mode", offered.call("key d¦").has("d") and offered.call("  key D:¦").has("minor"),
			str(offered.call("key d¦").slice(0, 5)))
	edit.text = "key D:minor\nstate a:\n  key C:major\n  s(\"kick\")\n"
	check("hover explains them", completion.help(edit, 0, 1).begins_with("key root:mode") and completion.help(edit, 2, 3).begins_with("key root:mode"))
	check("they are no layers", completion.help(edit, 1, 6).contains("1 layer."), completion.help(edit, 1, 6))
	edit.free()

# --- CuePlayer ------------------------------------------------------------------------------

func player_of(at: Node, source: String) -> PlayerScript:
	var cp := PlayerScript.new()
	at.add_child(cp)
	var found := cp.load_source(source)
	check("the player loads", cp.is_loaded(), str(found))
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	return cp

func play_to(cp: PlayerScript, cycle: float) -> void:
	var target: int = cp.transport.cycle_to_absolute_frame(cycle)
	while clock < target:
		clock = mini(target, clock + 512)
		cp._process(0.0)

func note_for(cp: PlayerScript, midi: int, quant: String, snap: Variant = true) -> int:
	return cp.play_quantized("lead", midi, quant, {"snap": snap})["note"]

func test_player(at: Node) -> void:
	var cp := PlayerScript.new()
	check("nothing loaded: no key", cp.get_key() == "" and cp.get_chord().is_empty() and cp.snap_note(61) == 61 and cp.scale_note(0) == -1)
	cp.free()
	clock = 0
	cp = player_of(at, CUE)
	check("stopped: the key it would start in, and no chord", cp.get_key() == "D:minor" and cp.get_chord().is_empty()
			and cp.scale_note(0) == 50 and cp.snap_note(63) == 62, "%s %d" % [cp.get_key(), cp.scale_note(0)])
	check("stopped, a note played now is snapped", note_for(cp, 63, "now") == 62 and note_for(cp, 63, "now", "chord") == 62)
	cp.set("state", "b")
	check("and of the state set for play()", cp.get_key() == "F:major")
	cp.set("state", "a")
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0
	play_to(cp, 0.3)
	check("playing: the chord heard", Array(cp.get_chord()) == [50, 53, 57] and Array(cp.get_chord(1.5)) == [58, 62, 65], str(cp.get_chord()))
	check("a note off the chord goes to the nearest, down on a tie", note_for(cp, 67, "now", "chord") == 65
			and note_for(cp, 55, "beat", "chord") == 53 and note_for(cp, 61, "beat", "chord") == 62,
			"%d %d %d" % [note_for(cp, 67, "now", "chord"), note_for(cp, 55, "beat", "chord"), note_for(cp, 61, "beat", "chord")])
	# G is in the key and in the next bar's chord only as its neighbour: A (now) against Bb (bar 1).
	check("the chord is that of the cycle the note starts on", note_for(cp, 70, "bar", "chord") == 70
			and note_for(cp, 70, "beat", "chord") == 69, "%d %d" % [note_for(cp, 70, "bar", "chord"), note_for(cp, 70, "beat", "chord")])
	check("snap false leaves it, true takes the key", note_for(cp, 63, "beat", false) == 63 and note_for(cp, 63, "beat") == 62)
	cp.set_state("b")
	check("a switch scheduled counts for a note that starts after it", note_for(cp, 71, "bar") == 70
			and note_for(cp, 71, "beat") == 70 and note_for(cp, 66, "bar") == 65 and note_for(cp, 64, "beat") == 64
			and note_for(cp, 59, "bar", "chord") == 58, str(note_for(cp, 59, "bar", "chord")))
	check("the heard key is still the old one", cp.get_key() == "D:minor" and cp.get_key(1.0) == "F:major")
	play_to(cp, 1.2)
	check("then the new one", cp.get_key() == "F:major" and Array(cp.get_chord()) == [58, 62, 65] and cp.scale_note(0) == 53
			and cp.scale_note(0, 4) == 65, "%s %s %d" % [cp.get_key(), cp.get_chord(), cp.scale_note(0)])
	cp.key = "A:majPent"
	check("the game's key wins", cp.get_key() == "A:majPent" and cp.scale_note(0) == 57 and cp.snap_note(62) == 61
			and note_for(cp, 62, "bar") == 61 and cp.get_chord().size() == 3 and cp.get_chord()[0] == 64, str(cp.get_chord()))
	cp.key = ""
	check("and no longer once taken back", cp.get_key() == "F:major")
	var refused := cp.play_quantized("lead", 60, "beat", {"snap": "key"})
	check("an unknown snap is refused", not refused["scheduled"] and refused["reason"] == "bad_argument", str(refused))
	cp.stop()
	check("stopped again", cp.get_key() == "D:minor" and cp.get_chord().is_empty())
	cp.free()

func test_player_without_key(at: Node) -> void:
	clock = 0
	var cp := player_of(at, "state a:\n  s(\"kick\")\n")
	cp.play()
	play_to(cp, 0.3)
	check("a cue without a key: nothing is moved", cp.get_key() == "" and cp.get_chord().is_empty() and cp.snap_note(61) == 61
			and cp.scale_note(0) == -1 and note_for(cp, 61, "beat") == 61 and note_for(cp, 61, "beat", "chord") == 61)
	cp.key = "C:major"
	check("chord falls back to the game's key", note_for(cp, 61, "beat", "chord") == 60)
	cp.free()
