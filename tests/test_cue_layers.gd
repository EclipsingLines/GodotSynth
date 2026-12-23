extends SceneTree
# Named layers, synced transitions, reversed crossfades and bound gains: the language, the
# conductor's events, the rendered sound and CuePlayer live.
# Run: bash tests/verify.sh --no-build tests/test_cue_layers.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const LiveSinkScript = preload("res://addons/godot_synth/cue/cue_live_sink.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")

const SR := 44100
const CYCLE := 44100          # frames per cycle at "tempo 240"
const STEP := 1.0 / 32.0      # the window of the offline render

var failures: Array[String] = []
var catalog: CueCatalog
var gbnf: GbnfScript

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func c2f(c: float) -> int:
	return roundi(c * CYCLE)

# [conductor, recording sink, compiled] of a source that must be clean.
func make(source: String, start: bool = true) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	assert(r["ok"], str(r["diagnostics"]))
	var compiled: Dictionary = LibScript.compile(r["ast"], 0)
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(compiled, catalog, sink, c2f, ScanScript.instruments(r["ast"]))
	if start:
		conductor.start()
	return [conductor, sink, compiled]

# Windows of STEP from `from` to `to`, calling `act` (cycle -> void) before each.
func run(conductor: ConductorScript, from: float, to: float, act: Callable = Callable()) -> void:
	var c := from
	while c < to - 1.0e-9:
		if act.is_valid():
			act.call(c)
		conductor.process_window(c, c + STEP)
		c += STEP

func ramps(sink: SinkScript, type: String, group: String) -> Array:
	return sink.of_type(type).filter(func(e: Dictionary) -> bool: return e.get("group", e.get("track")) == group)

# Whether the ramps are one fade: end to end from frame `from` to `to`, one way, to `gain`.
func one_fade(pieces: Array, from: int, to: int, gain: float) -> bool:
	if pieces.is_empty() or pieces[0]["frame"] != from or not is_equal_approx(pieces.back()["gain"], gain):
		return false
	var rising: bool = pieces.back()["gain"] >= pieces[0]["gain"]
	for i: int in range(1, pieces.size()):
		if pieces[i]["frame"] != pieces[i - 1]["frame"] + pieces[i - 1]["ramp_frames"] or (pieces[i]["gain"] >= pieces[i - 1]["gain"]) != rising:
			return false
	return pieces.back()["frame"] + pieces.back()["ramp_frames"] == to

func onsets(sink: SinkScript, track: String, from_frame: int = 0, types: Array = ["note", "muted_note"]) -> Array:
	var out: Array = []
	for e: Dictionary in sink.events:
		if e["type"] in types and e["track"] == track and e["on_frame"] >= from_frame:
			out.append([e["on_frame"], e["note"]])
	return out

func render(source: String, cycles: float, events: Array = []) -> Dictionary:
	var out: Dictionary = RendererScript.render(source,
			{"duration_cycles": cycles, "sample_rate": SR, "tail_sec": 0.0, "events": events}, catalog)
	assert(out["ok"], str(out["diagnostics"]))
	return out

# The offline render of a cue, its events at the given cycles. With `flat` every gain stays at 1,
# but the gain events are still there: they cut the engines' blocks, so only such a render differs
# from the other by the gains alone.
func heard(source: String, cycles: float, events: Array, flat: bool) -> PackedVector2Array:
	var r: Dictionary = ParserScript.parse(source)
	var scan: Dictionary = ScanScript.instruments(r["ast"])
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var sink: OfflineSinkScript = Flat.new(mixer) if flat else OfflineSinkScript.new(mixer)
	for group: String in scan:
		sink.register_group(group)
		for instrument: String in scan[group]:
			sink.register_track(group, instrument, mixer.add_track(catalog.create_configuration(instrument), catalog.polyphony(instrument)))
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, sink, c2f, scan)
	conductor.start()
	run(conductor, 0.0, cycles, func(c: float) -> void:
		for event: Array in events:
			if event[0] == c:
				if event[1] == "state":
					conductor.set_state(event[2])
				else:
					conductor.set_param(event[1], event[2]))
	return mixer.render(c2f(cycles))

class Flat extends OfflineSinkScript:
	func _group_ramp(group: String, _gain: float, frame: int, ramp_frames: int, stage: int) -> void:
		super(group, 1.0, frame, ramp_frames, stage)

	func level_gain_ramp(track: String, _gain: float, frame: int, ramp_frames: int) -> void:
		super(track, 1.0, frame, ramp_frames)

# The largest difference between `got` and `reference` scaled by gain.call(cycle).
func envelope_error(got: PackedVector2Array, reference: PackedVector2Array, gain: Callable, from: float, to: float) -> float:
	var worst := 0.0
	for i: int in range(roundi(from * CYCLE), roundi(to * CYCLE)):
		var g: float = gain.call(float(i) / CYCLE)
		worst = maxf(worst, maxf(absf(got[i].x - reference[i].x * g), absf(got[i].y - reference[i].y * g)))
	return worst

func peak(frames: PackedVector2Array, from: float, to: float) -> float:
	var out := 0.0
	for i: int in range(roundi(from * CYCLE), mini(frames.size(), roundi(to * CYCLE))):
		out = maxf(out, absf(frames[i].x))
	return out

# The equal-power crossfade as the conductor ramps it: 16 straight pieces.
static func segments(x: float, curve: Callable) -> float:
	if x <= 0.0:
		return curve.call(0.0)
	if x >= 1.0:
		return curve.call(1.0)
	var i := floorf(x * 16.0)
	return lerpf(curve.call(i / 16.0), curve.call((i + 1.0) / 16.0), x * 16.0 - i)

func _initialize() -> void:
	catalog = CatalogScript.load_default()
	gbnf = GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	test_language()
	test_layer_events()
	test_sync()
	test_sound()
	test_gains_over_time()
	test_sinks_and_short_ramps()
	root.add_child.call_deferred(Live.new(self))

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# --- the language ---------------------------------------------------------------------------

const HEAD := "param danger 0..1 = 0\nstate a:\n  s(\"pad\")\n"

func parse_codes(source: String) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	var diags: Array = r["diagnostics"]
	if r["ok"]:
		diags = ValidatorScript.validate(r["ast"], catalog.validator_catalog())
	return diags.map(func(d: Dictionary) -> String: return d["code"])

func test_language() -> void:
	var good := HEAD + "  layer drums when danger > 0.5 margin 0.1 fade 2: // c\n    s(\"kick*4\")\n\n// c\n    s(\"hat*8\")\n      .gain(0.4)\n  s(\"bass\")\n  layer low when danger<0.2:\n    s(\"lead\")\nstate b:\n  layer only when danger > 0 fade 0.5:\n    s(\"hat\")\ntransition a -> b on bar fade 1 sync fill s(\"snare\")\ntransition b -> a sync // c\n"
	var r: Dictionary = ParserScript.parse(good)
	check("layers and sync parse", r["ok"] and parse_codes(good).is_empty(), str(r["diagnostics"]) + str(parse_codes(good)))
	check("the grammar accepts them", gbnf.accepts(good), str(gbnf.error_position()))
	var state: Dictionary = r["ast"]["items"][1]
	var block: Dictionary = state["blocks"][0]
	check("lines and layers are kept apart", state["layers"].size() == 2 and state["blocks"].size() == 2 and block["lines"].size() == 2, str(state))
	check("the condition", block["name"] == "drums" and block["param"] == "danger" and block["above"] and block["threshold"] == 0.5 and block["margin"] == 0.1 and block["fade"] == 2.0 and not state["blocks"][1]["above"], str(block))
	var compiled: Dictionary = LibScript.compile(r["ast"], 0)
	check("a margin left out is a twentieth of the range", is_equal_approx(compiled["layers"]["a"][1]["margin"], 0.05) and compiled["transitions"][0]["sync"], str(compiled["layers"]))
	var groups: Dictionary = ScanScript.instruments(r["ast"])
	check("a group per layer", groups["a"] == PackedStringArray(["bass", "pad"]) and groups["a#drums"] == PackedStringArray(["hat", "kick"]) and groups["b"].is_empty() and groups["b#only"] == PackedStringArray(["hat"]), str(groups))

	# Words that only mean something where the language reads them stay free as names.
	var names := "param when = 0\nlet layer = s(\"kick\")\nlet sync = s(\"hat\")\nlet margin = s(\"snare\")\nstate a:\n  layer\n  layer.fast(2)\n  sync\n  margin\n  layer when when when > 0.5:\n    layer\n"
	check("layer, when, margin and sync are still free names", parse_codes(names).is_empty() and gbnf.accepts(names), str(parse_codes(names)))

	# Half-written lines: a syntax error on that line, at the place the grammar gives it.
	var block_head := HEAD + "  layer drums "
	var half := [
		HEAD + "  layer drums",
		block_head + "wh",
		block_head + "when",
		block_head + "when danger",
		block_head + "when danger >",
		block_head + "when danger = 1:",
		block_head + "when danger > 0.5",
		block_head + "when danger > 0.5 fa",
		block_head + "when danger > 0.5 fade",
		block_head + "when danger > 0.5 fade 2",
		block_head + "when danger > 0.5 margin:",
		block_head + "when danger > 0.5 fade 2 margin 1:",
		block_head + "when danger > 0.5:",
		block_head + "when danger > 0.5:\n  s(\"kick\")",
		block_head + "when danger > 0.5:\n   s(\"kick\")",
		block_head + "when danger > 0.5:\n    s(\"kick\")\n      s(\"hat\")",
		HEAD + "    s(\"kick\")",
		HEAD + "transition a -> a sy",
		HEAD + "transition a -> a syncx",
		HEAD + "transition a -> a sync fade 1",
		HEAD + "transition a -> a fill s(\"hat\") sync",
	]
	for source: String in half:
		var text := source + "\n"
		var last := source.get_slice("\n", source.count("\n"))
		var parsed: Dictionary = ParserScript.parse(text)
		var ok: bool = not parsed["ok"] and parsed["diagnostics"][0]["code"] == "E_SYNTAX" and not gbnf.accepts(text)
		var detail := str(parsed["diagnostics"])
		if ok:
			var at := gbnf.error_position()
			var line := text.substr(0, at).count("\n") + 1
			var col := at - (text.rfind("\n", at - 1) if at > 0 else -1)
			ok = parsed["diagnostics"][0]["line"] == line and parsed["diagnostics"][0]["col"] == col
			detail += " grammar %d:%d" % [line, col]
		check("half written: %s" % last.strip_edges(), ok, detail)

	# What a beginner is likeliest to write wrong says what would be right.
	var hints := {
		HEAD + "  layer d when danger >= 0.5:\n    s(\"kick\")\n": "not with >= or <=",
		HEAD + "  layer d when danger > 0.5 fade 1 margin 0.1:\n    s(\"kick\")\n": "margin comes before fade",
		HEAD + "  layer d when danger > 0.2 and danger < 0.5:\n    s(\"kick\")\n": "a layer has one condition",
		HEAD + "layer d when danger > 0.5:\n    s(\"kick\")\n": "belongs inside a state",
		HEAD + "  layer d when danger > 0.5:\n  s(\"kick\")\n": "indented by four spaces",
	}
	for source: String in hints:
		var parsed: Dictionary = ParserScript.parse(source)
		var message := "" if parsed["ok"] else String(parsed["diagnostics"][0]["message"])
		check("a hint: %s" % hints[source], message.contains(hints[source]) and parsed["diagnostics"][0]["code"] == "E_SYNTAX", message)

	var semantic := {
		"  layer drums when fear > 0.5:\n    s(\"kick\")\n": "E_UNKNOWN_PARAM",
		"  layer d when danger > 0.5:\n    s(\"kick\")\n  layer d when danger > 0.6:\n    s(\"hat\")\n": "E_DUPLICATE",
		"  layer stack when danger > 0.5:\n    s(\"kick\")\n": "E_RESERVED",
		"  layer d when danger > 0.5 margin -1:\n    s(\"kick\")\n": "E_RANGE",
		"  layer d when danger > 0.5 fade -1:\n    s(\"kick\")\n": "E_RANGE",
		"  layer d when danger > 1:\n    s(\"kick\")\n": "W_LAYER_NEVER",
		"  layer d when danger < 0:\n    s(\"kick\")\n": "W_LAYER_NEVER",
		"  layer d when danger > 0.2 margin 0.5:\n    s(\"kick\")\n": "W_LAYER_STAYS",
		"  layer d when danger > 0.5:\n    rev()\n": "E_KIND",
		"  layer d when danger > 0.5:\n    s(\"nope\")\n": "E_UNKNOWN_INSTRUMENT",
		"  layer d when danger > 0.5:\n    s(\"kick\").fast(5000)\n": "E_LIMIT_REPEAT",
		"  layer d when danger > 0.5 fade 2000000000:\n    s(\"kick\")\n": "E_LIMIT_NUMBER",
		"bind pad.velocity <- danger\n": "E_BIND_CONTROL",
		"bind pad.legato <- danger\n": "E_BIND_CONTROL",
	}
	for extra: String in semantic:
		var codes := parse_codes(HEAD + extra)
		check("%s: %s" % [semantic[extra], extra.get_slice("\n", 0).strip_edges()], codes == [semantic[extra]] and gbnf.accepts(HEAD + extra), str(codes))
	var many := HEAD
	for i: int in range(CueValidator.MAX_LAYERS + 1):
		many += "  layer l%d when danger > 0.5:\n    silence\n" % i
	check("too many layers in a state", parse_codes(many) == ["E_LIMIT_LAYERS"], str(parse_codes(many)))
	var heavy := HEAD + "  layer d when danger > 0.5:\n    s(\"hat*300\")\n  layer e when danger > 0.5:\n    s(\"hat*300\")\n"
	check("layers count towards the state's density", parse_codes(heavy) == ["E_LIMIT_DENSITY"], str(parse_codes(heavy)))
	var crowd := "param p = 0\n"
	for i: int in range(5):
		crowd += "state s%d:\n  s(\"kick\")\n" % i
		for j: int in range(9):
			crowd += "  layer l%d when p > 0.5:\n    s(\"hat snare lead\")\n" % j
	var refused: Array = ValidatorScript.validate(ParserScript.parse(crowd)["ast"], catalog.validator_catalog())
	check("layers count towards the players", parse_codes(crowd) == ["E_LIMIT_PLAYERS"] and String(refused[0]["message"]).contains("layers"), str(refused))
	check("bind on gain is accepted", parse_codes(HEAD + "bind pad.gain <- danger 0.2..1\n").is_empty())

	var highlighter := HighlighterScript.new()
	var keywords := func(line: String) -> Array:
		var spans: Array = highlighter.scan(line)
		var out: Array = []
		for i: int in range(spans.size()):
			if spans[i][1] == "keyword":
				out.append(line.substr(spans[i][0], (spans[i + 1][0] if i + 1 < spans.size() else line.length()) - spans[i][0]))
		return out
	check("highlighted words of a layer", keywords.call("  layer drums when danger > 0.5 margin 0.1 fade 2:") == ["layer", "when", "margin", "fade"], str(keywords.call("  layer drums when danger > 0.5 margin 0.1 fade 2:")))
	check("highlighted sync", keywords.call("transition a -> b on bar sync") == ["transition", "on", "bar", "sync"], str(keywords.call("transition a -> b on bar sync")))
	check("a let named layer stays plain", keywords.call("  layer.fast(2)") == [] and keywords.call("let sync = 1") == ["let"], "")

# --- the conductor --------------------------------------------------------------------------

const LAYERED := """tempo 240
param danger 0..1 = 0
state a:
  s("kick*4")
  layer drums when danger > 0.5 margin 0.1 fade 2:
    s("hat*8")
  layer alarm when danger > 0.8:
    s("hat*4")
    s("marker*4")
  layer high when danger > 0.95:
    note("60*4").s("lead")
state b:
  layer drums when danger > 0.5 margin 0.1 fade 2:
    s("snare*4")
transition a -> b on bar fade 1
transition b -> a on bar fade 1
"""

func test_layer_events() -> void:
	var m := make(LAYERED)
	var cond: ConductorScript = m[0]
	var sink: SinkScript = m[1]
	run(cond, 0.0, 1.0)
	var first := ramps(sink, "layer_gain_ramp", "a#drums")
	check("an off layer starts silent", first.size() == 1 and first[0]["gain"] == 0.0 and first[0]["frame"] == 0 and first[0]["ramp_frames"] == 0, str(first))
	check("a silent layer plays no drum hits", onsets(sink, "a#drums/hat").is_empty() and onsets(sink, "a#alarm/hat").is_empty(), str(onsets(sink, "a#drums/hat")))
	check("its other notes are played, muted", onsets(sink, "a#high/lead", 0, ["muted_note"]).size() == 4 and onsets(sink, "a#high/lead", 0, ["note"]).is_empty(), str(onsets(sink, "a#high/lead")))

	# A value that trembles around the threshold.
	sink.clear()
	var values := [0.49, 0.501, 0.499, 0.52, 0.48, 0.51, 0.41, 0.55]
	var i := [0]
	run(cond, 1.0, 2.0, func(_c: float) -> void:
		cond.set_param("danger", values[i[0] % values.size()])
		i[0] += 1)
	var trembled := ramps(sink, "layer_gain_ramp", "a#drums")
	var turns := cond.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "layer" and e["name"] == "drums")
	var came := (2.0 - 1.0 - STEP) / 2.0
	check("a trembling value turns the layer on once", turns.size() == 1 and turns[0]["on"] and one_fade(trembled, c2f(1.0 + STEP), c2f(2.0), came), "%s %s" % [turns, trembled.slice(-2)])
	check("the layer is on", cond._latch["a#drums"] and not cond._latch["a#alarm"], "")
	check("two layers on one instrument have their own tracks", not onsets(sink, "a#drums/hat").is_empty() and onsets(sink, "a#alarm/hat").is_empty(), "")

	# A fade that turns around goes back from where it is, in as long as it came.
	sink.clear()
	cond.set_param("danger", 0.3)
	run(cond, 2.0, 2.0 + STEP)
	var back := ramps(sink, "layer_gain_ramp", "a#drums")
	check("a reversed fade takes the time it took", one_fade(back, c2f(2.0), c2f(2.0 + STEP), came - STEP / 2.0) and is_equal_approx(cond._layer_env["a#drums"]["end"], 2.0 + came * 2.0), "%s %s" % [back, cond._layer_env["a#drums"]])

	# A layer without a fade time does not step.
	sink.clear()
	cond.set_param("danger", 0.9)
	run(cond, 2.0 + STEP, 2.0 + 2.0 * STEP)
	var alarm := ramps(sink, "layer_gain_ramp", "a#alarm")
	check("no fade is a short ramp", alarm.size() == 1 and alarm[0]["ramp_frames"] == ConductorScript.DECLICK_FRAMES, str(alarm))

	# Into b with the param inside the hysteresis band: b's layer is on, as the param's history says.
	cond.set_param("danger", 0.45)
	sink.clear()
	cond.set_state("b")
	run(cond, 2.0 + 2.0 * STEP, 3.0 + STEP)
	check("a state enters with its layer as it is", cond._latch["b#drums"] and ramps(sink, "layer_gain_ramp", "b#drums").is_empty() and not onsets(sink, "b#drums/snare", 3 * CYCLE, ["note"]).is_empty(), str(ramps(sink, "layer_gain_ramp", "b#drums")))
	check("a state's crossfade reaches its layers", ramps(sink, "gain_ramp", "b#drums") == ramps(sink, "gain_ramp", "b").map(func(e: Dictionary) -> Dictionary:
		var out := e.duplicate()
		out["group"] = "b#drums"
		return out) and ramps(sink, "gain_ramp", "a#drums").size() == ramps(sink, "gain_ramp", "a").size(), "")

	# While a still fades out its layers follow the param; once silent they are left alone.
	sink.clear()
	cond.set_param("danger", 0.0)
	run(cond, 3.0 + STEP, 3.0 + 2.0 * STEP)
	check("a layer of a state that fades out follows the param", ramps(sink, "layer_gain_ramp", "a#drums").size() == 1 and ramps(sink, "layer_gain_ramp", "a#drums")[0]["gain"] < 1.0, str(sink.of_type("layer_gain_ramp")))
	run(cond, 3.0 + 2.0 * STEP, 4.5)
	sink.clear()
	cond.set_param("danger", 1.0)
	run(cond, 4.5, 4.5 + STEP)
	var waits := ramps(sink, "layer_gain_ramp", "a#drums")
	check("a layer of a silent state is set as the param stands", waits.size() == 1 and waits[0]["gain"] == 1.0 and waits[0]["ramp_frames"] == 0 and ramps(sink, "layer_gain_ramp", "b#drums").size() >= 1, str(sink.of_type("layer_gain_ramp")))
	sink.clear()
	cond.set_state("a")
	run(cond, 4.5 + STEP, 5.0 + STEP)
	check("so on re-entry there is nothing left to set", ramps(sink, "layer_gain_ramp", "a#drums").is_empty(), str(ramps(sink, "layer_gain_ramp", "a#drums")))

	# A param set before the first window: the layer is simply there.
	m = make(LAYERED)
	cond = m[0]
	sink = m[1]
	cond.set_param("danger", 1.0)
	run(cond, 0.0, STEP)
	var preset := ramps(sink, "layer_gain_ramp", "a#drums")
	check("a param set before playing starts the layer at full", preset.size() == 1 and preset[0]["gain"] == 1.0 and preset[0]["ramp_frames"] == 0 and onsets(sink, "a#drums/hat", 0, ["note"]).size() == 1, str(preset))
	run(cond, STEP, 0.5)
	cond.set_param("danger", 0.0)
	run(cond, 0.5, 4.0)
	var heard := onsets(sink, "a#drums/hat", 0, ["note"])
	check("a layer is reported until its fade has ended", heard.back()[0] < c2f(2.5) and heard.back()[0] >= c2f(2.375), str(heard.back()))
	var silent_alarm := onsets(sink, "a#alarm/hat", c2f(0.5), ["note"])
	check("a layer without fade is not reported once off", silent_alarm.is_empty(), str(silent_alarm))

	# bind on gain: a gain of the player, gliding.
	m = make("tempo 240\nparam x 0..1 = 0.5\nstate a:\n  s(\"pad\")\n  layer l when x > 0.5:\n    s(\"pad\")\nstinger f: s(\"pad\")\nbind pad.gain <- x 0.2..1\n")
	cond = m[0]
	sink = m[1]
	run(cond, 0.0, STEP)
	var levels := sink.of_type("level_gain_ramp")
	check("bind on gain reaches every player of the instrument", levels.map(func(e: Dictionary) -> String: return e["track"]) == ["a/pad", "a#l/pad", "stingers/pad"] and is_equal_approx(levels[0]["gain"], 0.6) and levels[0]["ramp_frames"] == 0, str(levels))
	sink.clear()
	cond.set_param("x", 1.0)
	run(cond, STEP, 2.0 * STEP)
	levels = ramps(sink, "level_gain_ramp", "a/pad")
	check("and glides to a new value", levels.size() == 1 and levels[0]["gain"] == 1.0 and levels[0]["ramp_frames"] == c2f(STEP), str(levels))

# --- synced transitions ---------------------------------------------------------------------

const SYNC := """tempo 240
state a:
  note("<40 41>").s("bass")
state b:
  note("<50 51 52> 53").s("lead")
state c:
  note("<60 61 62 63 64>*2").s("pad")
transition a -> b on beat sync
transition b -> a on beat sync
transition a -> c on beat
transition c -> a on beat sync
transition c -> b on beat sync
"""

# The notes of `track` a cue gives when `state` plays from cycle 0.
func alone(state: String, track: String, from: float, to: float) -> Array:
	var m := make(SYNC, false)
	var cond: ConductorScript = m[0]
	cond.start(state)
	run(cond, 0.0, to)
	return onsets(m[1], track, c2f(from)).filter(func(n: Array) -> bool: return n[0] < c2f(to))

func moved(notes: Array, cycles: float) -> Array:
	return notes.map(func(n: Array) -> Array: return [n[0] + c2f(cycles), n[1]])

func test_sync() -> void:
	var m := make(SYNC)
	var cond: ConductorScript = m[0]
	var sink: SinkScript = m[1]
	var plan := {1.25: "b", 4.5: "a", 6.25: "c", 9.75: "a", 11.0: "c", 13.0: "b"}
	run(cond, 0.0, 16.0, func(c: float) -> void:
		if plan.has(c):
			cond.set_state(plan[c]))
	var b := onsets(sink, "b/lead").filter(func(n: Array) -> bool: return n[0] < c2f(4.5))
	check("sync enters where the state would be", b == alone("b", "b/lead", 1.25, 4.5), str(b))
	var a := onsets(sink, "a/bass", c2f(4.5)).filter(func(n: Array) -> bool: return n[0] < c2f(6.25))
	check("and again on the way back", a == alone("a", "a/bass", 4.5, 6.25), str(a))
	# c enters without sync at 6.25 and starts a count of its own, which a and b then take over.
	var c_notes := onsets(sink, "c/pad").filter(func(n: Array) -> bool: return n[0] < c2f(9.75))
	check("without sync a state starts over", c_notes == moved(alone("c", "c/pad", 0.0, 3.5), 6.25), str(c_notes))
	a = onsets(sink, "a/bass", c2f(9.75)).filter(func(n: Array) -> bool: return n[0] < c2f(11.0))
	check("a synced state counts from where the replaced one did", a == moved(alone("a", "a/bass", 3.5, 4.75), 6.25) and not a.is_empty(), str(a))
	check("the log says which switches were synced", cond.get_log().filter(func(e: Dictionary) -> bool: return e["type"] == "switch").map(func(e: Dictionary) -> bool: return e["sync"]) == [true, true, false, true, false, true], "")

	# A new tempo changes where the frames fall, not the place in the music.
	var transport := SynthTransport.new()
	transport.sample_rate = SR
	transport.reset_tempo(1.0)
	var r: Dictionary = ParserScript.parse(SYNC)
	var rec := SinkScript.new()
	cond = ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, rec, transport.cycle_to_frame, ScanScript.instruments(r["ast"]))
	cond.start()
	run(cond, 0.0, 8.0, func(c: float) -> void:
		if c == 2.0:
			transport.set_cps(1.7)
		if c == 4.25:
			cond.set_state("b"))
	var expected: Array = []
	for note: Array in alone("b", "b/lead", 4.25, 8.0):
		expected.append([transport.cycle_to_frame(float(note[0]) / CYCLE), note[1]])
	var got := onsets(rec, "b/lead").filter(func(n: Array) -> bool: return n[0] < transport.cycle_to_frame(8.0))
	check("sync holds after a tempo change", got == expected and not got.is_empty(), "%s / %s" % [got, expected])
	transport.free()

# --- the sound ------------------------------------------------------------------------------

const LEAD := "note(\"57 60 64 67 69 67 64 60\").s(\"lead\")"

func test_sound() -> void:
	var always := "tempo 240\nparam p 0..1 = 1\nstate a:\n  layer l when p > 0.5 fade 2:\n    " + LEAD + "\nstate x:\n  silence\n"
	var plain := "tempo 240\nparam p 0..1 = 1\nstate a:\n  " + LEAD + "\n"
	var reference: PackedVector2Array = render(always, 4.0)["frames"]
	check("the reference sounds", peak(reference, 0.0, 4.0) > 0.05, str(peak(reference, 0.0, 4.0)))
	check("a layer that is on is the line without a layer", reference == render(plain, 4.0)["frames"])

	# Off, on at cycle 1, off again at 1.5 while still fading in.
	var off := always.replace("= 1", "= 0")
	var events := [[1.0, "p", 1.0], [1.5, "p", 0.0]]
	var turn := func(t: float) -> float:
		return 0.0 if t < 1.0 else (t - 1.0) / 2.0 if t < 1.5 else maxf(0.0, 0.25 - (t - 1.5) / 2.0)
	var error := envelope_error(heard(off, 4.0, events, false), heard(off, 4.0, events, true), turn, 0.0, 4.0)
	check("a layer fades in and back over its fade, in the sound", error < 2.0e-4, str(error))
	# What was sounding through the silence comes in as it would have sounded. (The same events
	# with the gains held at 1: each one cuts an engine's block, which changes its samples a little.)
	var comes := render(off, 4.0, [{"at": 1.0, "set_param": "p", "value": 1.0}])["frames"] as PackedVector2Array
	check("after its fade a layer is whole", comes.slice(3 * CYCLE) == heard(off, 4.0, [[1.0, "p", 1.0]], true).slice(3 * CYCLE) and peak(comes, 3.0, 4.0) > 0.05)

	# A layer fading out while the state fades out: the two multiply.
	var two := always + "transition a -> x on bar fade 1\n"
	events = [[0.5, "p", 0.0], [0.5, "state", "x"]]
	var product := func(t: float) -> float:
		var layer := 1.0 if t < 0.5 else 1.0 - (t - 0.5) / 2.0
		return layer * segments(t - 1.0, func(x: float) -> float: return cos(x * PI / 2.0))
	var flat := heard(two, 2.0, events, true)
	error = envelope_error(heard(two, 2.0, events, false), flat, product, 0.0, 2.0)
	check("state fade times layer fade", error < 2.0e-4 and peak(flat, 1.0, 2.0) > 0.05, str(error))

	# Back to a state that still fades out: the gain turns around where it is.
	var turning := "tempo 240\nstate a:\n  " + LEAD + "\nstate x:\n  silence\ntransition a -> x on beat fade 2\ntransition x -> a on beat fade 1 sync\n"
	events = [[1.0, "state", "x"], [1.75, "state", "a"]]
	var out_curve := func(x: float) -> float: return cos(x * PI / 2.0)
	var held := segments(0.75 / 2.0, out_curve)
	var around := func(t: float) -> float:
		if t < 1.0:
			return 1.0
		if t < 1.75:
			return segments((t - 1.0) / 2.0, out_curve)
		var angle := asin(held)
		return segments(t - 1.75, func(x: float) -> float: return sin(angle + (PI / 2.0 - angle) * x))
	flat = heard(turning, 4.0, events, true)
	var reversed := heard(turning, 4.0, events, false)
	error = envelope_error(reversed, flat, around, 0.0, 4.0)
	check("a reversed crossfade goes on from its gain", error < 2.0e-4 and peak(flat, 1.75, 2.0) > 0.05, str(error))

	# A state entered without a fade: its off layer lets nothing through, its on layer is whole.
	var entering := "tempo 240\nparam p 0..1 = 0\nstate x:\n  silence\nstate a:\n  layer l when p > 0.5 fade 2:\n    " + LEAD + "\ntransition x -> a on beat\ntransition a -> x on beat\n"
	var silent := heard(entering, 3.0, [[0.5, "state", "a"], [1.25, "state", "x"], [2.0, "state", "a"]], false)
	check("an off layer of a state entered without fade is silent", peak(silent, 0.0, 3.0) == 0.0, str(peak(silent, 0.0, 3.0)))

	# A bound gain changes notes that are already sounding.
	var held_note := "tempo 240\nparam x 0..1 = 1\nstate a:\n  note(\"57\").s(\"pad\")\nbind pad.gain <- x\n"
	events = [[0.5, "x", 0.5]]
	var full := heard(held_note, 1.0, events, true)
	var glide := func(t: float) -> float:
		return 1.0 - 0.5 * clampf((t - 0.5) / STEP, 0.0, 1.0)
	error = envelope_error(heard(held_note, 1.0, events, false), full, glide, 0.0, 1.0)
	check("a bound gain reaches a sounding note", error < 2.0e-4 and peak(full, 0.5, 1.0) > 0.02, str(error))

	# Markers of a layer that is off are not for the game.
	var m := make("tempo 240\nparam p 0..1 = 0\nstate a:\n  layer l when p > 0.5:\n    s(\"marker*4\")\n")
	var cond: ConductorScript = m[0]
	var windows: Array = []
	cond.scheduler.on_window = func(entries: Array[Dictionary], _to: float) -> void: windows.append_array(entries)
	run(cond, 0.0, 1.0)
	cond.set_param("p", 1.0)
	run(cond, 1.0, 2.0)
	check("entries of an off layer are muted", windows.size() == 8 and windows.slice(0, 4).all(func(e: Dictionary) -> bool: return e["muted"]) and windows.slice(4).all(func(e: Dictionary) -> bool: return not e["muted"]), str(windows.size()))

# --- where a gain is, and when ------------------------------------------------------------------

const HELD := "note(\"57\").s(\"lead\").slow(8)"
const AHEAD := 4.0 * STEP     # how far a game's windows reach past its audio

# The mixer and conductor of a source. `flat` keeps every gain at 1 (see heard()).
func rig(source: String, flat: bool, to_frame: Callable = c2f) -> Array:
	var r: Dictionary = ParserScript.parse(source)
	assert(r["ok"], str(r["diagnostics"]))
	var scan: Dictionary = ScanScript.instruments(r["ast"])
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var sink: OfflineSinkScript = Flat.new(mixer) if flat else OfflineSinkScript.new(mixer)
	for group: String in scan:
		sink.register_group(group)
		for instrument: String in scan[group]:
			sink.register_track(group, instrument, mixer.add_track(catalog.create_configuration(instrument), catalog.polyphony(instrument)))
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, sink, to_frame, scan)
	conductor.start()
	return [mixer, conductor]

func act(conductor: ConductorScript, event: Array) -> void:
	if event[1] == "state":
		conductor.set_state(event[2])
	else:
		conductor.set_param(event[1], event[2])

# A cue as a game plays it: windows reach AHEAD past the audio, which is mixed a tick at a time.
# `events` are [cycle, param or "state", value]; the call at `stall_at` is followed by a frame of
# `stall` cycles, in which the audio goes on and nothing is scheduled.
func played(source: String, cycles: float, events: Array, stall_at: float, stall: float, flat: bool) -> PackedVector2Array:
	var made := rig(source, flat)
	var mixer: SynthOfflineMixer = made[0]
	var conductor: ConductorScript = made[1]
	var out := PackedVector2Array()
	var done := 0.0
	var tick := 0
	while out.size() < c2f(cycles):
		var at := tick * STEP
		for event: Array in events:
			if event[0] == at:
				act(conductor, event)
		if at == stall_at:
			out.append_array(mixer.render(c2f(stall)))
			tick += roundi(stall / STEP)
		var to := float(out.size()) / CYCLE + AHEAD
		conductor.process_window(done, to)
		done = maxf(done, to)
		tick += 1
		out.append_array(mixer.render(maxi(0, c2f(tick * STEP) - out.size())))
	return out

# The largest step from one sample to the next.
func largest_step(frames: PackedVector2Array, from: float, to: float) -> float:
	var out := 0.0
	for i: int in range(maxi(1, roundi(from * CYCLE)), mini(frames.size(), roundi(to * CYCLE))):
		out = maxf(out, absf(frames[i].x - frames[i - 1].x))
	return out

func test_gains_over_time() -> void:
	test_cut_off_fade_in()
	test_tempo_during_fade()
	test_reentry_click()
	test_late_ramps()
	test_margin_edge()

# A state left without a fade while it fades in is not "still fading": its next visit starts over.
func test_cut_off_fade_in() -> void:
	for quick: bool in [false, true]:
		var cue := "tempo 240\nstate a:\n  silence\nstate b:\n  s(\"bass\")\ntransition a -> b on beat fade 2\ntransition b -> a on now\n"
		if quick:
			cue += "transition * -> b on beat\n"
			cue = cue.replace("transition a -> b on beat fade 2", "transition a -> b on beat fade %s")
		var m := make(cue % "2" if quick else cue)
		var cond: ConductorScript = m[0]
		var sink: SinkScript = m[1]
		cond.set_state("b")
		run(cond, 0.0, 1.0)
		cond.set_state("a")
		run(cond, 1.0, 4.0)
		if quick:
			(cond.compiled["transitions"][0] as Dictionary)["fade"] = 0.0
		sink.clear()
		cond.set_state("b")
		run(cond, 4.0, 4.5)
		var again := ramps(sink, "gain_ramp", "b")
		if quick:
			check("a cut off fade-in: back without fade is a step, as the first time", again.size() == 1 and again[0]["gain"] == 1.0 and again[0]["ramp_frames"] == 0, str(again))
		else:
			check("a cut off fade-in: the next fade-in starts at 0", not again.is_empty() and again[0]["gain"] == 0.0, str(again.slice(0, 2)))

# A tempo change during a layer's fade leaves the fade where it is in the music.
func test_tempo_during_fade() -> void:
	for target: float in [0.0, 1.0]:
		var cue := "tempo 240\nparam p 0..1 = %d\nstate a:\n  layer l when p > 0.5 fade 4:\n    " % (1.0 - target) + HELD + "\n"
		var frames: Array = []
		var transport := SynthTransport.new()
		transport.sample_rate = SR
		for flat: bool in [false, true]:
			transport.reset_tempo(1.0)
			var made := rig(cue, flat, transport.cycle_to_frame)
			var cond: ConductorScript = made[1]
			run(cond, 0.0, 6.0, func(c: float) -> void:
				if c == 1.0:
					cond.set_param("p", target)
				if c == 1.5:
					transport._scheduled_to = c
					transport.set_cps(4.0))
			frames.append((made[0] as SynthOfflineMixer).render(transport.cycle_to_frame(6.0)))
		var got: PackedVector2Array = frames[0]
		var reference: PackedVector2Array = frames[1]
		var worst := 0.0
		for i: int in range(got.size()):
			var x := clampf((transport.frame_to_cycle(i) - 1.0) / 4.0, 0.0, 1.0)
			worst = maxf(worst, absf(got[i].x - reference[i].x * lerpf(1.0 - target, target, x)))
		check("a tempo change during a layer fade %s" % ("in" if target > 0.5 else "out"), worst < 1.0e-3 and peak(reference, 0.0, 1.0) > 0.02, str(worst))
		transport.free()

# A state entered again with its layer changed, while notes of the last visit ring.
func test_reentry_click() -> void:
	var cue := "tempo 240\nparam p 0..1 = 1\nstate a:\n  layer l when p > 0.5 fade 1:\n    note(\"57\").s(\"pad\").slow(4)\nstate x:\n  silence\ntransition a -> x on now\ntransition x -> a on now\n"
	for change: float in [2.0, 2.5]:
		var out := heard(cue, 3.0, [[1.5, "state", "x"], [change, "p", 0.0], [2.5, "state", "a"]], false)
		var before := largest_step(out, 1.0, 1.4)
		var worst := largest_step(out, 1.6, 3.0)
		check("no click entering a state whose layer changed at %.1f" % change, worst < before + 0.005 and peak(out, 1.9, 2.0) > 0.01, "%f, %f before" % [worst, before])

	# A first hit on the switch has its attack, whether the param changed before or with the switch.
	var drums := "tempo 240\nparam p 0..1 = %d\nstate x:\n  silence\nstate a:\n  layer l when p > 0.5 fade 2:\n    s(\"kick\")\ntransition x -> a on beat\ntransition a -> x on beat fade 0.25\n"
	var whole := heard(drums % 1, 3.0, [[1.0, "state", "a"], [1.25, "state", "x"], [2.0, "state", "a"]], false)
	for change: float in [1.5, 2.0]:
		var out := heard(drums % 0, 3.0, [[1.0, "state", "a"], [1.25, "state", "x"], [change, "p", 1.0], [2.0, "state", "a"]], false)
		var worst := 0.0
		for i: int in range(c2f(2.0), c2f(2.5)):
			worst = maxf(worst, absf(out[i].x - whole[i].x))
		check("a first hit on the switch is whole, param changed at %.1f" % change, worst < 1.0e-4 and peak(whole, 2.0, 2.1) > 0.05, str(worst))
	# The same for the very first visit.
	var first := heard(drums % 0, 2.0, [[1.0, "p", 1.0], [1.0, "state", "a"]], false)
	var there := heard(drums % 1, 2.0, [[1.0, "state", "a"]], false)
	check("a first hit of a first visit is whole", first.slice(CYCLE) == there.slice(CYCLE) and peak(there, 1.0, 1.1) > 0.05, "")

	# A layer that changes while its state fades out is at its target on the next visit, also one
	# that begins exactly where the fade ends, whatever the windows.
	var long := "tempo 240\nparam p 0..1 = 1\nstate a:\n  layer l when p > 0.5 fade 4:\n    note(\"60*4\").s(\"lead\")\nstate x:\n  silence\ntransition a -> x on bar fade 1\ntransition x -> a on bar\n"
	for step: float in [1.0 / 32.0, 0.3]:
		var m := make(long)
		var cond: ConductorScript = m[0]
		var sink: SinkScript = m[1]
		var c := 0.0
		while c < 3.0 - 1.0e-9:
			var to := minf(c + step, 3.0)
			if c <= 0.5 and to > 0.5:
				cond.set_state("x")
			if c <= 1.2 and to > 1.2:
				cond.set_param("p", 0.0)
			if c <= 1.8 and to > 1.8:
				cond.set_state("a")
			cond.process_window(c, to)
			c = to
		var last: Dictionary = ramps(sink, "layer_gain_ramp", "a#l").back()
		var reported := onsets(sink, "a#l/lead", c2f(2.0), ["note"])
		check("back where the fade-out ends, a layer is at its target (windows of %.3f)" % step, last["gain"] == 0.0 and last["frame"] + last["ramp_frames"] <= c2f(2.0) and reported.is_empty(), "%s %s" % [last, reported])

# After a long frame every ramp still ends where the music has it.
func test_late_ramps() -> void:
	var layer := "tempo 240\nparam p 0..1 = 1\nstate a:\n  layer l when p > 0.5 fade 1:\n    " + HELD + "\n"
	var cross := "tempo 240\nstate a:\n  " + HELD + "\nstate x:\n  silence\ntransition a -> x on now fade 1\n"
	var bound := "tempo 240\nparam p 0..1 = 1\nstate a:\n  " + HELD + "\nbind lead.gain <- p\n"
	# The change is applied where the windows had got to: AHEAD - STEP past the call.
	var change := 1.0 + AHEAD - STEP
	for case: Array in [["layer fade", layer, [1.0, "p", 0.0], change + 1.0], ["state fade", cross, [1.0, "state", "x"], change + 1.0], ["bound gain", bound, [1.0, "p", 0.0], 1.75 + AHEAD]]:
		var out := played(case[1], 2.5, [case[2]], 1.0, 0.7, false)
		var flat := played(case[1], 2.5, [case[2]], 1.0, 0.7, true)
		var end: float = case[3]
		check("after a stall a %s ends on time" % case[0], peak(out, end + 0.01, 2.5) < 1.0e-5 and peak(flat, end, 2.5) > 0.02, "peak %f" % peak(out, end + 0.01, 2.5))
		var steps := largest_step(out, 0.5, 2.5)
		check("and without a step (%s)" % case[0], steps < largest_step(flat, 0.5, 2.5) + 0.002, "%f, %f" % [steps, largest_step(flat, 0.5, 2.5)])

# "back at N - margin" holds for the number a game sets, however it rounds.
func test_margin_edge() -> void:
	var cases := [
		["param q 0..1 = 0", "q > 0.3 margin 0.1", 0.5, 0.2],
		["param q 0.2..1 = 0.2", "q > 0.3 margin 0.1", 0.5, 0.2],
		["param q -0.1..2.9 = -0.1", "q > 0.05", 1.0, -0.1],
		["param q 0..1 = 0", "q < 0.7 margin 0.1", 0.5, 0.8],
	]
	for case: Array in cases:
		var cue: String = case[0] + "\nstate a:\n  layer l when " + case[1] + ":\n    s(\"kick\")\n"
		var cond: ConductorScript = make(cue)[0]
		var states: Array = []
		for value: float in [case[2], case[3]]:
			cond.set_param("q", value)
			run(cond, states.size() * STEP, (states.size() + 1) * STEP)
			states.append(cond._latch["a#l"])
		var codes := parse_codes(cue)
		check("off at exactly the margin: %s, %s" % [case[0], case[1]], states == [true, false] and codes.is_empty(), "%s %s" % [states, codes])
	var stays := parse_codes("param q 0.21..1 = 1\nstate a:\n  layer l when q > 0.3 margin 0.1:\n    silence\n")
	check("a margin that does reach past the range is still reported", stays == ["W_LAYER_STAYS"], str(stays))

# --- ramps as they are sent ---------------------------------------------------------------------

func test_sinks_and_short_ramps() -> void:
	# A bound gain glides over 256 frames at least, however short the window.
	var m := make("tempo 240\nparam x 0..1 = 1\nstate a:\n  s(\"pad\")\nbind pad.gain <- x\n")
	var cond: ConductorScript = m[0]
	var rec: SinkScript = m[1]
	cond.process_window(0.0, 0.001)
	cond.set_param("x", 0.0)
	cond.process_window(0.001, 0.002)
	var glide: Dictionary = ramps(rec, "level_gain_ramp", "a/pad").back()
	check("a bound gain does not step in a short window", glide["gain"] == 0.0 and glide["ramp_frames"] == ConductorScript.DECLICK_FRAMES, str(glide))

	# A layer that is turned on below a value stays on within its margin.
	m = make("param q 0..1 = 1\nstate a:\n  layer l when q < 0.5 margin 0.2:\n    s(\"kick\")\n")
	cond = m[0]
	var states: Array = []
	for value: float in [0.4, 0.6, 0.69, 0.7, 0.6]:
		cond.set_param("q", value)
		cond.process_window(states.size() * STEP, (states.size() + 1) * STEP)
		states.append(cond._latch["a#l"])
	check("the margin of \"<\"", states == [true, true, true, false, false], str(states))

	# Back without a fade to a state that still fades out: a short ramp, not a step.
	m = make("tempo 240\nstate a:\n  s(\"pad\")\nstate x:\n  silence\ntransition a -> x on now fade 2\ntransition x -> a on now\n")
	cond = m[0]
	rec = m[1]
	run(cond, 0.0, 0.5)
	cond.set_state("x")
	run(cond, 0.5, 1.0)
	rec.clear()
	cond.set_state("a")
	run(cond, 1.0, 1.0 + STEP)
	var back := ramps(rec, "gain_ramp", "a")
	check("back to a fading state without a fade is a short ramp", back.size() == 1 and back[0]["gain"] == 1.0 and back[0]["ramp_frames"] == ConductorScript.DECLICK_FRAMES, str(back))

# In the tree and running: a player has a playback only there.
func test_full_player() -> void:
	# A full player: what waits is counted per gain, and each goes to its own stage.
	var player := AudioSynthPlayer.new()
	player.configuration = catalog.create_configuration("lead")
	root.add_child(player)
	var sink := LiveSinkScript.new()
	sink.register_player("a", "lead", player)
	const FAR := 1 << 40
	AudioServer.lock()
	while player.get_free_event_slots() > 0:
		player.schedule_gain_ramp(1.0, FAR, 0)
	sink.layer_gain_ramp("a", 0.5, FAR, 256)
	for i: int in range(6):
		sink.gain_ramp("a", 0.5, FAR + i, 256)
	sink.level_gain_ramp("a/lead", 0.5, FAR, 256)
	var stages: Array = sink._held.map(func(item: Dictionary) -> int: return (item["send"] as Callable).get_bound_arguments().back())
	AudioServer.unlock()
	check("a sweep of one gain pushes no other out of a full player", stages == [1, 0, 0, 0, 0, 2], str(stages))
	root.remove_child(player)
	player.free()

# --- live -----------------------------------------------------------------------------------

# CuePlayer on real players: what it plays is captured from its bus and compared with an offline
# render of the same windows.
#
# A main thread that is away for longer than the lookahead makes events late, whatever the code
# does. Such a run proves nothing and is played again. What tells it is the time that passed between
# two windows, not the late events: a window behind the clock without that time is the code's fault.
class Live extends Node:
	const LOOKAHEAD := 0.4
	const RUNS := 4
	const CUE := """tempo 240
param p 0..1 = 0
param x 0..1 = 1
state a:
  note("45 52").s("bass")
  layer l when p > 0.5 fade 1:
    note("57 60 64 67 69 67 64 60").s("lead")
    s("marker*4")
state b:
  note("48 55").s("bass")
  layer l when p > 0.5 fade 1:
    note("69 72").s("lead")
transition a -> b on beat fade 1 sync
bind bass.gain <- x
bind lead.gain <- x 0.5..1
"""
	var test: SceneTree
	var player: PlayerScript
	var capture := AudioEffectCapture.new()
	var captured := PackedVector2Array()
	var windows: Array = []        # [to_c, calls made before the window]
	var calls: Array = []
	var heard: Array = []          # instruments of note_played
	var upcoming_before := -1
	var upcoming_on := -1
	var told := 0
	var step := 0
	var waited := 0.0
	var run := 0
	var stalled := false
	var scheduled_at := 0          # ticks of the last window

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		AudioServer.add_bus()
		var bus := AudioServer.bus_count - 1
		AudioServer.set_bus_name(bus, "layers")
		capture.buffer_length = 8.0
		AudioServer.add_bus_effect(bus, capture)
		test.test_full_player()
		_load()

	# A new player for every run: the voices of an old one would not start as new ones do.
	func _load() -> void:
		if player != null:
			player.stop()
			player.free()
		windows = []
		calls = []
		heard = []
		told = 0
		step = 0
		waited = 0.0
		stalled = false
		player = PlayerScript.new()
		add_child(player)
		player.bus = &"layers"
		player.lookahead = LOOKAHEAD
		player.load_source(CUE)
		player.note_played.connect(func(instrument: String, _n: int, _v: float) -> void: heard.append(instrument))
		player.upcoming_notes_changed.connect(func() -> void: told += 1)
		if run == 0:
			test.check("live: a player per group and instrument", player.players.keys() == ["a/bass", "a#l/lead", "b/bass", "b#l/lead"], str(player.players.keys()))

	func _call(kind: String, name: String, value: float) -> void:
		calls.append([kind, name, value])
		if kind == "state":
			player.set_state(name)
		else:
			player.set_param(name, value)

	func _window(entries: Array[Dictionary], to_c: float) -> void:
		var from := 0.0 if windows.is_empty() else float(windows.back()[0])
		var now := Time.get_ticks_usec()
		# (The first window has only the transport's start delay of 0.1 s to spare.)
		var spare := player.transport.cycle_to_absolute_frame(from) - player.transport.now_frame()
		var away := (now - scheduled_at) / 1.0e6
		if spare < 1024 and away > (0.05 if windows.is_empty() else LOOKAHEAD - 0.1):
			stalled = true
		scheduled_at = now
		windows.append([to_c, calls.duplicate()])
		player._music.add_window(entries, to_c)

	func _process(delta: float) -> void:
		waited += minf(delta, 0.1)
		if waited > 30.0:
			test.check("live: finished in time", false, "step %d" % step)
			test.finish()
			return
		var available := capture.get_frames_available()
		if available > 0:
			captured.append_array(capture.get_buffer(available))
		if step == 0:
			if waited < 0.2 or (player.players["a/bass"].get_mixed_frames() == 0 and waited < 2.0):
				return
			capture.clear_buffer()
			captured.clear()
			scheduled_at = Time.get_ticks_usec()
			player.play()
			player.conductor.scheduler.on_window = _window
			step = 1
			return
		var at := player.get_current_cycle()
		if step == 1 and at > 0.6:
			upcoming_before = player.get_upcoming_notes("lead", 1.0)["notes"].size()
			told = 0
			_call("param", "p", 1.0)
			step = 2
		elif step == 2 and at > 1.0:
			upcoming_on = player.get_upcoming_notes("lead", 1.0)["notes"].size()
			_call("param", "x", 0.4)
			step = 3
		elif step == 3 and at > 1.4:
			_call("state", "b", 0.0)
			step = 4
		elif step == 4 and at > 2.0:
			_call("param", "p", 0.0)
			step = 5
		elif step == 5 and at > 3.6:
			run += 1
			if stalled and run < RUNS:
				print("the machine stalled: playing the live run again")
				_load()
				return
			step = 6
			if stalled:
				print("PASS live: not judged, the machine stalled in all %d runs" % RUNS)
			else:
				test.check("live: a silent layer is not announced", upcoming_before == 0 and upcoming_on >= 6 and told > 0, "%d %d %d" % [upcoming_before, upcoming_on, told])
				compare()
			player.stop()
			test.finish()

	func compare() -> void:
		test.check("live: the lead was reported once its layer was on", heard.has("lead") and heard.has("bass") and heard.slice(0, 2) == ["bass", "bass"], str(heard))
		# The same windows and calls, rendered without a device.
		var parsed: Dictionary = ParserScript.parse(CUE)
		var mixer := SynthOfflineMixer.new()
		mixer.init(int(AudioServer.get_mix_rate()))
		var sink := OfflineSinkScript.new(mixer)
		var scan: Dictionary = ScanScript.instruments(parsed["ast"])
		for group: String in scan:
			sink.register_group(group)
			for instrument: String in scan[group]:
				if not player.catalog.is_silent(instrument):
					sink.register_track(group, instrument, mixer.add_track(player.catalog.create_configuration(instrument), player.catalog.polyphony(instrument)))
		var transport := SynthTransport.new()
		transport.sample_rate = int(AudioServer.get_mix_rate())
		transport.reset_tempo(1.0)
		var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), player.catalog, sink, transport.cycle_to_frame, scan)
		# The same frames on the players' clock, so that the mixer cuts its blocks alike.
		sink.origin_frame = player.transport.origin_frame
		conductor.start()
		var from := 0.0
		var made := 0
		for window: Array in windows:
			for i: int in range(made, window[1].size()):
				var call: Array = window[1][i]
				if call[0] == "state":
					conductor.set_state(call[1])
				else:
					conductor.set_param(call[1], call[2])
			made = window[1].size()
			conductor.process_window(from, window[0])
			from = window[0]
		var offline := mixer.render(sink.origin_frame + transport.cycle_to_frame(3.0))
		transport.free()
		var start := _first_sound(captured)
		var start_offline := _first_sound(offline)
		var length := offline.size() - start_offline
		var worst := INF
		if start >= 0 and captured.size() >= start + length:
			worst = 0.0
			for i: int in range(length):
				worst = maxf(worst, absf(captured[start + i].x - offline[start_offline + i].x))
		test.check("live: the same music as the offline render", worst < 1.0e-3 and player.get_late_event_count() == 0 and player.get_skipped_note_count() == 0,
				"difference %f, %d late, %d skipped, %d captured" % [worst, player.get_late_event_count(), player.get_skipped_note_count(), captured.size()])

	static func _first_sound(frames: PackedVector2Array) -> int:
		for i: int in range(frames.size()):
			if frames[i] != Vector2.ZERO:
				return i
		return -1
