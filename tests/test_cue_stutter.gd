extends SceneTree
# Stutter: "stutter B [into N]" of a transition and CuePlayer.stutter(), the beat repeat.
# Run: bash tests/verify.sh --no-build tests/test_cue_stutter.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const FanoutScript = preload("res://addons/godot_synth/cue/cue_fanout_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const RecorderScript = preload("res://addons/godot_synth/live/synth_live_recorder.gd")

const FRAMES := 88200   # a bar of 2 s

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
	catalog = CatalogScript.load_default()
	if not ConductorScript.new(LibScript.compile(ParserScript.parse(CUE)["ast"], 0), catalog, SinkScript.new(), c2f).has_method("stutter"):
		check("there is a stutter", false)
		finish()
		return
	test_language()
	test_clause_events()
	test_windows_and_layers()
	test_held_and_silent()
	test_outro_and_intro()
	test_late_and_changes_of_mind()
	test_around_the_switch()
	test_same_values()
	test_game_call()
	test_game_call_and_the_rest()
	test_renderer()
	test_voices_and_sound()
	root.add_child.call_deferred(InTree.new(self))

# --- the language ---------------------------------------------------------------------------

func codes(source: String) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	var diags: Array = r["diagnostics"]
	if r["ok"]:
		diags = ValidatorScript.validate(r["ast"], catalog.validator_catalog())
	return diags.map(func(d: Dictionary) -> String: return "%s %d" % [d["code"], d["line"]])

const HEAD := "state a:\n  s(\"kick\")\nstate b:\n  s(\"hat\")\n"

func test_language() -> void:
	var gbnf := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	for line: String in ["transition a -> b stutter 1", "transition a -> b on bar stutter 1 into 8",
			"transition a -> b on bar fade 1 stutter 0.5 into 64",
			"transition * -> b on beat tempo 1 sync skip outro stutter 4 into 2 fill s(\"hat\")"]:
		var source := HEAD + line + "\n"
		check("parses: " + line, codes(source).is_empty() and gbnf.accepts(source), str(codes(source)))
	for row: Array in [["stutter 0", "E_RANGE 5"], ["stutter 5", "E_RANGE 5"], ["stutter 1 into 1", "E_RANGE 5"],
			["stutter 1 into 65", "E_RANGE 5"], ["stutter 1 into 2.5", "E_RANGE 5"],
			["stop 1 stutter 1", "E_CLAUSE_CONFLICT 5"], ["stutter", "E_SYNTAX 5"], ["stutter 1 into", "E_SYNTAX 5"],
			["into 8", "E_SYNTAX 5"], ["stutter 1 sync", "E_SYNTAX 5"]]:
		var source: String = HEAD + "transition a -> b " + row[0] + "\n"
		check("refused: " + row[0], codes(source) == [row[1]], str(codes(source)))
	var named := "param stutter = 0\nlet into = s(\"hat\")\nstate stutter:\n  s(\"kick\")\nstate b:\n  into\ntransition stutter -> b stutter 1 into 4\ntransition b -> stutter on bar\nwhen stutter > 0.5: b -> stutter\n"
	check("stutter and into stay free as names", codes(named).is_empty() and gbnf.accepts(named), str(codes(named)))
	var compiled: Dictionary = LibScript.compile(ParserScript.parse(HEAD + "transition a -> b stutter 0.5\ntransition b -> a\n")["ast"], 0)
	check("compiled, and only where written", compiled["transitions"][0]["stutter"] == 0.5 and compiled["transitions"][0]["into"] == 0
			and not compiled["transitions"][1].has("stutter"), str(compiled["transitions"]))
	check("slices of an eighth of a bar by default, at least 2", ConductorScript.default_into(1.0) == 8
			and ConductorScript.default_into(0.1) == 2 and ConductorScript.default_into(4.0) == 32)

# --- helpers --------------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func make(source: String, initial: String = "", seed_value: int = 0) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	assert(r["ok"], str(r["diagnostics"]))
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], seed_value), catalog, sink, c2f, ScanScript.instruments(r["ast"]))
	conductor.start(initial)
	return [conductor, sink]

func run(conductor: ConductorScript, to: float, step: float = 0.0625) -> void:
	while conductor.get_scheduled_to() < to - 1.0e-9:
		var from := conductor.get_scheduled_to()
		conductor.process_window(from, minf(to, from + step))

# The note events of a group as [on in 64ths of a bar, off in 64ths, note], between two bars.
func notes(sink: SinkScript, group: String, from: float = 0.0, to: float = 100.0, type: String = "note") -> Array:
	var out: Array = []
	for e: Dictionary in sink.events:
		if e["type"] == type and String(e["track"]).get_slice("/", 0) == group \
				and e["on_frame"] >= c2f(from) - 1 and e["on_frame"] < c2f(to) - 1:
			out.append([snappedf(e["on_frame"] * 64.0 / FRAMES, 0.01), snappedf(e["off_frame"] * 64.0 / FRAMES, 0.01), int(e["note"])])
	out.sort()
	return out

# [on, off, note] for the notes of `pitches` in turn, `step` 64ths each, from `from` 64ths on.
func row(from: float, step: float, pitches: Array) -> Array:
	var out: Array = []
	for i in pitches.size():
		out.append([from + step * i, from + step * (i + 1), pitches[i]])
	return out

# Sixteen notes a bar: 40 to 55.
const CUE := """tempo 120
param p 0..1 = 0
state a:
  note("40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55").s("bass")
  layer drums when p > 0.5 margin 0 fade 0:
    note("60 61 62 63 64 65 66 67").s("lead")
state b:
  note("70*4").s("lead")
state c:
  note("72*4").s("lead")
transition a -> b on bar stutter 0.5 into 4
transition a -> c on bar
transition b -> a on bar
"""

const FIRST_HALF := [40, 41, 42, 43, 44, 45, 46, 47]

# --- the clause -----------------------------------------------------------------------------

func stuttered(step: float = 0.0625, p: float = 0.0) -> Array:
	var made := make(CUE)
	made[0].set_param("p", p)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 3.0, step)
	return made

func test_clause_events() -> void:
	var made := stuttered()
	var c: ConductorScript = made[0]
	var sink: SinkScript = made[1]
	# Half a bar before the switch, 4 slices of an eighth of a bar: the notes 48 and 49.
	var want := row(0, 4, FIRST_HALF) + row(32, 4, [48, 49, 48, 49, 48, 49, 48, 49])
	check("the first slice of the span, four times", notes(sink, "a") == want, str(notes(sink, "a")))
	check("the new state starts on the switch", notes(sink, "b")[0] == [64.0, 80.0, 70], str(notes(sink, "b").slice(0, 1)))
	check("the switch is where it was without", c.get_log().any(func(e: Dictionary) -> bool: return e["type"] == "switch" and e["cycle"] == 1.0))
	check("logged", c.get_log().any(func(e: Dictionary) -> bool:
			return e["type"] == "stutter" and e["cycle"] == 0.5 and e["until"] == 1.0 and e["into"] == 4 and not e.has("game")), str(c.get_log()))
	var plain := make(CUE.replace(" stutter 0.5 into 4", ""))
	run(plain[0], 0.25)
	plain[0].set_state("b")
	run(plain[0], 3.0)
	check("before the span and after the switch as without", notes(plain[1], "a", 0.0, 0.5) == notes(sink, "a", 0.0, 0.5)
			and notes(plain[1], "b") == notes(sink, "b"))

func test_windows_and_layers() -> void:
	var made := stuttered(0.0625, 1.0)
	var all: Array = made[1].events.filter(func(e: Dictionary) -> bool: return e["type"] == "note")
	check("the layer repeats with its state", notes(made[1], "a#drums", 0.5, 1.0) == row(32, 8, [64, 64, 64, 64]), str(notes(made[1], "a#drums", 0.5, 1.0)))
	for step: float in [0.013, 0.07, 0.3, 0.77, 1.9, 4.0]:
		var other := stuttered(step, 1.0)
		var got: Array = other[1].events.filter(func(e: Dictionary) -> bool: return e["type"] == "note")
		var key := func(e: Dictionary) -> String: return "%09d %09d %s %s" % [e["on_frame"], e["off_frame"], e["track"], e["note"]]
		var a := all.map(key)
		var b := got.map(key)
		a.sort()
		b.sort()
		check("the same in windows of %s" % step, a == b, "%d events for %d" % [b.size(), a.size()])
	var off := stuttered(0.0625, 0.0)
	check("a layer that is off repeats muted", notes(off[1], "a#drums", 0.5, 1.0, "muted_note") == row(32, 8, [64, 64, 64, 64]),
			str(notes(off[1], "a#drums", 0.5, 1.0, "muted_note")))
	# Switched on half way through the span: heard in the repeats from there on.
	var on := make(CUE)
	run(on[0], 0.25)
	on[0].set_state("b")
	run(on[0], 0.75)
	on[0].set_param("p", 1.0)
	run(on[0], 2.0)
	check("a layer switched on during the span joins the repeats", notes(on[1], "a#drums", 0.75, 1.0) == row(48, 8, [64, 64]),
			str(notes(on[1], "a#drums", 0.75, 1.0)))

func test_held_and_silent() -> void:
	var source := "tempo 120\nstate a:\n  note(\"30\").s(\"pad\").legato(1)\n  note(\"~ ~ ~ 50\").s(\"lead\")\n  note(\"41 42\").s(\"bass\").legato(3)\nstate b:\n  s(\"kick\")\ntransition a -> b on bar stutter 0.5 into 2\n"
	var made := make(source)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 2.0)
	var got := notes(made[1], "a", 0.0, 1.0)
	# The pad at 0 sounds on to its end. 41 (legato 3, from 0) too. 42 is in the second half, where
	# the slice [1/2, 3/4) holds 42 alone: it repeats, cut to the slice. 50 (at 3/4) is not played.
	check("held notes go on, the slice's are cut to it, the rest is left out",
			got == [[0.0, 64.0, 30], [0.0, 96.0, 41], [32.0, 48.0, 42], [48.0, 64.0, 42]], str(got))

func test_outro_and_intro() -> void:
	var source := """tempo 120
state a:
  s("hat")
  outro 1:
    note("40 41 42 43 44 45 46 47").s("bass")
state b:
  intro 1:
    note("60 61 62 63").s("lead")
  note("70*4").s("lead")
state c:
  note("72*4").s("lead")
transition a -> b on bar stutter 0.5 into 4
transition b -> c on bar stutter 0.5 into 2
"""
	var made := make(source)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 2.25)
	var outro := notes(made[1], "a", 1.0, 2.0)
	check("the outro stutters where it plays", outro == row(64, 8, [40, 41, 42, 43]) + row(96, 8, [44, 44, 44, 44]), str(outro))
	# Asked in the intro of b (bar 2 to 3): the switch is at bar 3, and the intro repeats.
	made[0].set_state("c")
	run(made[0], 5.0)
	var intro := notes(made[1], "b", 2.0, 3.0)
	check("an intro stutters", intro == row(128, 16, [60, 61, 62, 62]), str(intro))
	var long := make(source.replace("stutter 0.5 into 4", "stutter 2 into 16"))
	run(long[0], 0.25)
	long[0].set_state("b")
	run(long[0], 2.0)
	outro = notes(long[1], "a", 1.0, 2.0)
	check("an outro shorter than the stutter stutters whole, in slices of the same length",
			outro == row(64, 8, [40, 40, 40, 40, 40, 40, 40, 40]), str(outro))

func test_late_and_changes_of_mind() -> void:
	# Asked with 0.3 bars left: two slices of an eighth fit, counted back from the switch.
	var made := make(CUE)
	run(made[0], 0.7, 0.05)
	made[0].set_state("b")
	run(made[0], 2.0)
	var got := notes(made[1], "a", 0.7, 1.0)
	check("a late request repeats what fits, on the grid", got == row(48, 4, [52, 53, 52, 53]), str(got))
	made = make(CUE)
	run(made[0], 0.8, 0.05)
	made[0].set_state("b")
	run(made[0], 2.0)
	got = notes(made[1], "a", 0.75, 1.0)
	check("with less than two slices left there is none", got == row(48, 4, [52, 53, 54, 55]), str(got))
	# Once it has begun it is finished: another state only changes where it leads.
	made = make(CUE)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 0.625)
	made[0].set_state("c")
	run(made[0], 2.0)
	check("another state asked during it follows on the same beat", notes(made[1], "c")[0] == [64.0, 80.0, 72] and notes(made[1], "b").is_empty()
			and notes(made[1], "a", 0.5, 1.0) == row(32, 4, [48, 49, 48, 49, 48, 49, 48, 49]), str(notes(made[1], "c").slice(0, 1)))
	made = make(CUE)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 0.625)
	made[0].set_state("a")
	run(made[0], 2.0)
	check("asking for the state that stutters brings it back anew on the switch",
			notes(made[1], "a", 1.0, 1.25) == row(64, 4, [40, 41, 42, 43]), str(notes(made[1], "a", 1.0, 1.25)))
	made = make(CUE)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 0.375)
	made[0].set_state("c")
	run(made[0], 2.0)
	check("before it begins the request is replaced", notes(made[1], "a", 0.5, 1.0) == row(32, 4, [48, 49, 50, 51, 52, 53, 54, 55]))

func test_around_the_switch() -> void:
	var made := make(CUE.replace("on bar stutter", "on bar fade 0.5 stutter").replace("state b:", "state b:\n  s(\"hat\")"))
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 2.0)
	var faded := notes(made[1], "a", 1.0, 1.5)
	check("with a fade the old state plays its own notes again after the switch", faded == row(64, 4, FIRST_HALF), str(faded))
	made = make(CUE.replace("into 4", "into 4 fill note(\"80 81\").s(\"lead\")").replace("transition a -> b", "stinger hit on bar: note(\"90*8\").s(\"lead\")\ntransition a -> b"))
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 0.4375)
	made[0].stinger("hit")
	run(made[0], 3.0)
	check("stingers are not repeated", notes(made[1], "stingers").size() == 8 and notes(made[1], "stingers")[0][0] == 64.0,
			str(notes(made[1], "stingers")))
	check("the fill plays at the switch as written", notes(made[1], "transitions") == row(64, 32, [80, 81]), str(notes(made[1], "transitions")))
	var synced := make(CUE.replace("stutter 0.5 into 4", "sync stutter 0.5 into 4"))
	run(synced[0], 0.25)
	synced[0].set_state("b")
	run(synced[0], 2.0)
	check("sync counts on as if nothing had happened", notes(synced[1], "b")[0] == [64.0, 80.0, 70], str(notes(synced[1], "b").slice(0, 1)))
	# A tempo glide begins at the switch: frames are those of the tempo map, whatever the windows.
	var tempo := "tempo 120\nstate a:\n  s(\"kick*16\")\nstate b tempo 90:\n  s(\"hat*4\")\ntransition a -> b on bar tempo 1 stutter 0.5 into 4\n"
	var events: Array = []
	for step: float in [0.0625, 0.77, 4.0]:
		var result := render(tempo, {"duration_cycles": 4.0, "events": [{"at": 0.0, "set_state": "a"}]})
		var sink := SinkScript.new()
		var transport := SynthTransport.new()
		transport.reset_tempo(0.5)
		var parsed: Dictionary = ParserScript.parse(tempo)
		var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), catalog, sink, transport.cycle_to_frame, ScanScript.instruments(parsed["ast"]))
		conductor.set_cps_at = transport.set_cps_at
		conductor.cps_at = transport.get_cps_at
		conductor.start()
		run(conductor, 0.0625)
		conductor.set_state("b")
		run(conductor, 4.0, step)
		var got: Array = sink.events.filter(func(e: Dictionary) -> bool: return e["type"] == "note").map(func(e: Dictionary) -> String: return "%09d %s" % [e["on_frame"], e["track"]])
		got.sort()
		events.append(got)
		transport.free()
		check("rendered with a tempo glide", result["ok"], str(result["diagnostics"]))
	check("a tempo glide: the same events in any windows", events[0] == events[1] and events[0] == events[2] and events[0].size() > 20, str(events[0].size()))

func test_same_values() -> void:
	var source := "tempo 120\nparam p 0..1 = 0\nstate a:\n  note(irand(24).segment(16)).s(\"bass\").gain(rand.segment(16))\n  note(\"60*8\").s(\"lead\").gain(game(\"p\").range(0.4, 0.9))\nstate b:\n  s(\"kick\")\ntransition a -> b on bar stutter 0.5 into 4\n"
	var made := make(source, "", 7)
	run(made[0], 0.25)
	made[0].set_state("b")
	run(made[0], 0.625)
	made[0].set_param("p", 1.0)
	run(made[0], 2.0)
	var by_slice: Array = [[], [], [], []]
	for e: Dictionary in made[1].events:
		if e["type"] == "note" and String(e["track"]).begins_with("a/") and e["on_frame"] >= c2f(0.5) - 1 and e["on_frame"] < c2f(1.0) - 1:
			var k := clampi(floori((e["on_frame"] + 2.0 - c2f(0.5)) / (FRAMES / 8.0)), 0, 3)
			by_slice[k].append("%s %s %.4f %d" % [e["track"], e["note"], e["velocity"], e["on_frame"] - c2f(0.5 + 0.125 * k)])
	for part: Array in by_slice:
		part.sort()
	var same := func(a: Array, b: Array) -> bool:
		if a.size() != b.size():
			return false
		for i in a.size():
			var x: PackedStringArray = a[i].split(" ")
			var y: PackedStringArray = b[i].split(" ")
			if x[0] != y[0] or x[1] != y[1] or x[2] != y[2] or absi(int(x[3]) - int(y[3])) > 1:
				return false
		return true
	check("random choices and game() values are those of the first time, also when a param changes",
			by_slice[0].size() == 3 and same.call(by_slice[0], by_slice[1]) and same.call(by_slice[0], by_slice[2])
			and same.call(by_slice[0], by_slice[3]), str(by_slice))
	var ducked := make("tempo 120\nstate a:\n  s(\"kick ~ ~ ~\")\n  note(\"40\").s(\"pad\")\nstate b:\n  s(\"hat\")\nduck pad by kick\ntransition a -> b on 2 bars stutter 1 into 4\n")
	run(ducked[0], 0.25)
	ducked[0].set_state("b")
	run(ducked[0], 3.0)
	var dips: Array = ducked[1].events.filter(func(e: Dictionary) -> bool:
			return e["type"] == "duck_gain_ramp" and e["gain"] < 1.0 and e["frame"] >= c2f(1.0) - 2 and e["frame"] < c2f(2.0) - 2)
	check("duck dips on the repeated hits", dips.size() >= 4, str(dips.size()))

# --- the game's call ------------------------------------------------------------------------

func test_game_call() -> void:
	var made := make(CUE)
	var c: ConductorScript = made[0]
	run(c, 0.25)
	check("taken", c.stutter(0.5, 4))
	run(c, 2.0)
	var got := notes(made[1], "a", 0.0, 1.0)
	check("from the next beat, then on where it would have been",
			got == row(0, 4, [40, 41, 42, 43]) + row(16, 4, [44, 45, 44, 45, 44, 45, 44, 45]) + row(48, 4, [52, 53, 54, 55]), str(got))
	check("logged as the game's", c.get_log().any(func(e: Dictionary) -> bool:
			return e["type"] == "stutter" and e.get("game", false) and e["cycle"] == 0.25 and e["bars"] == 0.5 and e["into"] == 4))
	for step: float in [0.013, 0.3, 4.0]:
		var other := make(CUE)
		run(other[0], 0.25)
		other[0].stutter(0.5, 4)
		run(other[0], 2.0, step)
		check("the game's stutter the same in windows of %s" % step, notes(other[1], "a") == notes(made[1], "a"), str(notes(other[1], "a", 0.0, 1.0)))
	var between := make(CUE)
	run(between[0], 0.3, 0.05)
	between[0].stutter(0.25, 2)
	run(between[0], 2.0)
	got = notes(between[1], "a", 0.5, 0.75)
	check("asked between beats, it begins on the next", got == row(32, 4, [48, 49, 48, 49]), str(got))
	var refused := make(CUE)
	check("nonsense is refused", not refused[0].stutter(0.0) and not refused[0].stutter(-1.0) and not refused[0].stutter(4.5)
			and not refused[0].stutter(NAN) and not refused[0].stutter(INF) and not refused[0].stutter(1.0, 1)
			and not refused[0].stutter(1.0, 65) and not refused[0].stutter(1.0, -2))
	run(refused[0], 1.0)
	check("and changes nothing", notes(refused[1], "a") == row(0, 4, FIRST_HALF + [48, 49, 50, 51, 52, 53, 54, 55]))

func test_game_call_and_the_rest() -> void:
	var second := make(CUE)
	run(second[0], 0.25)
	second[0].stutter(1.0, 8)
	run(second[0], 0.5)
	second[0].stutter(0.25, 2)
	run(second[0], 2.0)
	var got := notes(second[1], "a", 0.25, 1.0)
	check("a second call replaces the rest", got == row(16, 4, [44, 45, 44, 45]) + row(32, 4, [48, 49, 48, 49]) + row(48, 4, [52, 53, 54, 55]), str(got))
	var switched := make(CUE)
	run(switched[0], 0.25)
	switched[0].stutter(2.0, 16)
	switched[0].set_state("c")
	run(switched[0], 2.0)
	check("a switch during it brings the new state in as ever", notes(switched[1], "c")[0] == [64.0, 80.0, 72]
			and notes(switched[1], "a", 1.0, 2.0).is_empty() and notes(switched[1], "a", 0.25, 1.0).size() == 12,
			"%s %d" % [notes(switched[1], "c").slice(0, 2), notes(switched[1], "a", 0.25, 1.0).size()])
	# A stingers' notes go on; a clause stutter and the game's meet.
	var stung := make(CUE.replace("transition a -> b", "stinger hit on beat: note(\"90 91 92 93\").s(\"lead\")\ntransition a -> b"))
	run(stung[0], 0.25)
	stung[0].stinger("hit")
	stung[0].stutter(1.0, 8)
	run(stung[0], 2.0)
	check("not stingers", notes(stung[1], "stingers") == row(16, 16, [90, 91, 92, 93]), str(notes(stung[1], "stingers")))
	var both := make(CUE)
	run(both[0], 0.25)
	both[0].set_state("b")
	run(both[0], 0.625)
	both[0].stutter(1.0, 8)
	run(both[0], 2.0)
	# The clause repeats 48 49 from 0.5; asked at 0.625, the call takes the slice at the next beat, 52 53.
	got = notes(both[1], "a", 0.5, 1.0)
	check("the call during a transition's stutter replaces the rest up to the switch",
			got == row(32, 4, [48, 49, 48, 49]) + row(48, 4, [52, 53, 52, 53]) and notes(both[1], "b")[0][0] == 64.0, str(got))
	var winding := make(CUE.replace("stutter 0.5 into 4", "stop 0.5"))
	run(winding[0], 0.25)
	winding[0].set_state("b")
	run(winding[0], 0.625)
	check("refused during a wind-down", not winding[0].stutter(1.0))
	var tape := make(CUE)
	run(tape[0], 0.25)
	tape[0].stutter(1.0, 8)
	run(tape[0], 0.5)
	tape[0].wind_down(0.5, 0.5)
	run(tape[0], 2.0)
	got = notes(tape[1], "a", 0.5, 2.0)
	check("a tape stop ends it", not tape[0].stutter(1.0) and got[0][2] == 48 and got[1][2] == 49, str(got))

# --- offline --------------------------------------------------------------------------------

func render(source: String, scenario: Dictionary) -> Dictionary:
	return RendererScript.render(source, scenario, catalog)

func test_renderer() -> void:
	var result := render(CUE, {"duration_cycles": 2.0, "events": [{"at": 0.25, "stutter": 0.5, "into": 4}]})
	check("a scenario event", result["ok"], str(result["diagnostics"]))
	var got: Array = []
	for e: Dictionary in result["events"]:
		if e["type"] == "note" and e["on_frame"] < 66000:
			got.append(int(e["note"]))
	check("rendered as played", got == [40, 41, 42, 43, 44, 45, 44, 45, 44, 45, 44, 45], str(got))
	var clause := render(CUE, {"duration_cycles": 2.0, "events": [{"at": 0.25, "set_state": "b"}]})
	var live := stuttered()
	var key := func(e: Dictionary) -> String: return "%09d %09d %s %s" % [e["on_frame"], e["off_frame"], e["track"], e["note"]]
	var a: Array = clause["events"].filter(func(e: Dictionary) -> bool: return e["type"] == "note" and e["on_frame"] < FRAMES * 2 - 5).map(key)
	var b: Array = live[1].events.filter(func(e: Dictionary) -> bool: return e["type"] == "note" and e["on_frame"] < FRAMES * 2 - 5).map(key)
	a.sort()
	b.sort()
	check("the renderer's events are the conductor's", a == b and a.size() > 16, "%d %d" % [a.size(), b.size()])
	for bad: Dictionary in [{"at": 0.0, "stutter": 0}, {"at": 0.0, "stutter": 1, "into": 1}, {"at": 0.0, "stutter": "1"},
			{"at": 0.0, "stutter": 1, "value": 2}, {"at": 0.0, "set_state": "b", "into": 4}]:
		check("scenario refused: %s" % bad, not render(CUE, {"events": [bad]})["ok"])

# A bar of the "lead" of `source`, from `from` on: {audio, stolen, notes}.
func sounded(source: String, switch_at: float, from: int) -> Dictionary:
	var made := make(source)
	run(made[0], switch_at)
	if switch_at > 0.0:
		made[0].set_state("b")
	run(made[0], 3.0)
	var mixer := SynthOfflineMixer.new()
	mixer.init(44100)
	var track := mixer.add_track(catalog.create_configuration("lead"), catalog.polyphony("lead"))
	var count := 0
	for e: Dictionary in made[1].events:
		if e["type"] == "note" and String(e["track"]).ends_with("/lead") and e["on_frame"] < from + FRAMES - 100:
			mixer.schedule_note(track, e["note"], e["velocity"], e["on_frame"], e["off_frame"])
			count += 1 if e["on_frame"] >= from - 1 else 0
	var audio := mixer.render(from + FRAMES).slice(from)
	return {"audio": audio, "stolen": mixer.get_stolen_note_count(), "notes": count}

func max_step(a: PackedVector2Array) -> float:
	var d := 0.0
	for i in range(1, a.size()):
		d = maxf(d, absf(a[i].x - a[i - 1].x))
	return d

func test_voices_and_sound() -> void:
	# The 64 repeats of one note, against the same 64 notes written out.
	var head := "tempo 120\nstate a:\n  note(\"69*16\").s(\"lead\")\nstate b:\n  s(\"kick\")\n"
	var repeated := sounded(head + "transition a -> b on 2 bars stutter 1 into 64\n", 0.5, FRAMES)
	var written := sounded("tempo 120\nstate a:\n  note(\"69*64\").s(\"lead\")\n", 0.0, FRAMES)
	check("64 repeats of the slice", repeated["notes"] == 64 and written["notes"] == 64, "%d %d" % [repeated["notes"], written["notes"]])
	check("no voice pile-up: no more notes stolen than when written out", repeated["stolen"] <= written["stolen"],
			"%d %d" % [repeated["stolen"], written["stolen"]])
	# A bar of the plain notes, each long enough to reach its full level and to end as any note does.
	var plain := sounded(head, 0.0, 0)
	check("no click at the slice ends beyond what a note has", max_step(repeated["audio"]) <= max_step(plain["audio"]) * 1.1,
			"%f %f" % [max_step(repeated["audio"]), max_step(plain["audio"])])
	print("INFO stolen %d, written out %d; step %f, plain %f, written out %f" % [repeated["stolen"], written["stolen"],
			max_step(repeated["audio"]), max_step(plain["audio"]), max_step(written["audio"])])

# --- the player -----------------------------------------------------------------------------

func run_to(cp: PlayerScript, frame: int) -> void:
	while clock < frame:
		clock = mini(frame, clock + 512)
		cp._process(0.0)

func check_player(at: Node) -> void:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.load_source(CUE)
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	check("player: refused before play", not cp.stutter())
	clock = 0
	cp.play()
	var sink := SinkScript.new()
	var fan := FanoutScript.new([cp.conductor.sink, sink] as Array[CueSink])
	cp.conductor.sink = fan
	cp.conductor.scheduler.sink = fan
	var played: Array = []
	cp.note_played.connect(func(instrument: String, note: int, _velocity: float) -> void:
			if instrument == "bass":
				played.append(note))
	run_to(cp, cp.transport.origin_frame + 2000)
	var voided := [0]
	cp.upcoming_notes_changed.connect(func() -> void: voided[0] += 1)
	var made_to := cp.conductor.get_scheduled_to()
	var beat := ceilf(made_to * 4.0 - 1.0e-6) / 4.0
	check("player: nonsense is refused", not cp.stutter(0.0) and not cp.stutter(1.0, 100))
	check("player: taken", cp.stutter(0.5, 4))
	var upcoming: Array = cp.get_upcoming_notes("bass", 2.0)["notes"].filter(func(n: Dictionary) -> bool: return n["cycle"] >= beat - 1.0e-6)
	var first := roundi(beat * 16.0) % 16
	var slice := [40 + first, 40 + (first + 1) % 16]
	var want: Array = slice + slice + slice + slice
	check("player: the upcoming notes are those that will sound",
			upcoming.slice(0, 8).map(func(n: Dictionary) -> int: return n["note"]) == want, "%s for %s" % [upcoming.slice(0, 8), want])
	cp._process(0.0)
	check("player: and are told to be new", voided[0] >= 1)
	var position: Dictionary = cp.get_position_data()
	check("player: the position can be saved during it", position.get("state") == "a", str(position))
	run_to(cp, cp.transport.origin_frame + roundi((beat + 0.75) * 2.0 * cp.transport.sample_rate))
	var from := roundi(beat * 16.0)
	check("player: note_played tells the repeats", played.slice(from, from + 8) == want, "%s for %s" % [played.slice(from, from + 8), want])
	cp.tape_stop(1.0)
	check("player: refused while a tape stop runs", not cp.stutter())
	cp.stop()
	check("player: refused when stopped", not cp.stutter())
	# The dock's saved session says the call, and renders as it was played.
	clock = 0
	cp.play()
	var recorder := RecorderScript.new()
	run_to(cp, cp.transport.origin_frame + 2000)
	recorder.update(cp)
	cp.stutter(0.5, 4)
	run_to(cp, cp.transport.origin_frame + 2 * cp.transport.sample_rate)
	recorder.update(cp)
	var session: Dictionary = recorder.session(cp)
	var said: Array = (session.get("scenario", {}) as Dictionary).get("events", []).filter(func(e: Dictionary) -> bool: return e.has("stutter"))
	var replay := render(CUE, session.get("scenario", {}))
	var replayed: Array = (replay.get("events", []) as Array).filter(func(e: Dictionary) -> bool: return e["type"] == "note") \
			.slice(0, 16).map(func(e: Dictionary) -> int: return int(e["note"]))
	check("player: a saved session has the call and renders it", said.size() == 1 and said[0]["stutter"] == 0.5 and said[0]["into"] == 4
			and replay["ok"] and replayed.slice(4, 12) == [44, 45, 44, 45, 44, 45, 44, 45], "%s %s %s" % [said, replayed, replay.get("diagnostics")])
	cp.stop()
	# A transition's stutter is not foretold as the plain notes.
	clock = 0
	cp.play()
	run_to(cp, cp.transport.origin_frame + 2000)
	cp.set_state("b")
	var answer: Dictionary = cp.get_upcoming_notes("bass", 2.0)
	check("player: upcoming stops where a transition's stutter begins", is_equal_approx(answer["until_cycle"], 0.5), str(answer["until_cycle"]))
	run_to(cp, cp.transport.origin_frame + roundi(1.1 * cp.transport.sample_rate))
	answer = cp.get_upcoming_notes("bass", 2.0)
	var next: Array = answer["notes"].map(func(n: Dictionary) -> int: return n["note"])
	check("player: and tells the repeats once it runs", answer["until_cycle"] == 1.0 and next.size() >= 4
			and next.all(func(n: int) -> bool: return n == 48 or n == 49), str(answer))
	cp.free()

class InTree extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.check_player(self)
		test.finish()
