extends SceneTree
# Tape stop: the pitch scale ramp of a playback, "stop B" of a transition in the conductor and the
# rendered sound, and CuePlayer.tape_stop().
# Run: bash tests/verify.sh --no-build tests/test_tape_stop.gd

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

const SR := 44100
const FRAMES := 88200         # per cycle in the event tests: a bar of 2 s
const ON := 1000
const AT := 22050             # where the ramps of the sound tests start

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
	if not ClassDB.class_has_method("SynthOfflineMixer", "schedule_pitch_scale_ramp") \
			or not ClassDB.class_has_method("AudioSynthPlayer", "schedule_pitch_scale_ramp"):
		check("the ramp methods exist", false)
		finish()
		return
	test_ramp()
	test_silence()
	test_language()
	test_wind_events()
	test_wind_changes_of_mind()
	test_wind_and_the_rest()
	test_wind_sound()
	test_outro_shorter_than_stop()
	test_silent_after()
	test_offline_sink_pitch()
	test_stems_and_loops()
	root.add_child.call_deferred(InTree.new(self))

# --- the ramp -------------------------------------------------------------------------------

func make_config() -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.5
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	sound.pulse_width_modulation = width
	sound.top_waveform = 0
	sound.middle_waveform = 0
	sound.bottom_waveform = 0
	return sound

# A held A4 sine from ON; `ramps` is [[scale, frame, length]], rendered in pieces of `piece`.
func render(ramps: Array, total: int = 66150, piece: int = 0, late_at: int = -1, late: Array = []) -> PackedVector2Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(make_config())
	m.schedule_note(t, 69.0, 1.0, ON, -1)
	for r: Array in ramps:
		m.schedule_pitch_scale_ramp(t, r[0], r[1], r[2])
	var out := PackedVector2Array()
	while out.size() < total:
		if late_at >= 0 and out.size() >= late_at:
			late_at = -1
			m.schedule_pitch_scale_ramp(t, late[0], late[1], late[2])
		var n := total - out.size()
		if piece > 0:
			n = mini(n, piece)
		elif late_at > out.size():
			n = mini(n, late_at - out.size())
		out.append_array(m.render(n))
	return out

# The frequency between two frames, from the rising zero crossings.
func hertz(a: PackedVector2Array, from: int, to: int) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i in range(from + 1, to):
		if a[i - 1].x < 0.0 and a[i].x >= 0.0:
			var at := i - a[i].x / (a[i].x - a[i - 1].x)
			if first < 0.0:
				first = at
			else:
				count += 1
			last = at
	return 0.0 if count == 0 else SR * count / (last - first)

func max_step(a: PackedVector2Array, from: int, to: int) -> float:
	var d := 0.0
	for i in range(from + 1, to):
		d = maxf(d, absf(a[i].x - a[i - 1].x))
	return d

func first_difference(a: PackedVector2Array, b: PackedVector2Array) -> int:
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			return i
	return -1

func test_ramp() -> void:
	var plain := render([])
	check("a ramp to 1 changes no bit", render([[1.0, AT, 0]]) == plain and render([[1.0, AT, 1000]]) == plain,
			str(first_difference(plain, render([[1.0, AT, 1000]]))))
	var step := render([[0.5, AT, 0]])
	var differs := first_difference(plain, step)
	check("a step lands on its frame", differs >= AT and differs <= AT + 2, str(differs))
	check("half the speed is an octave down", absf(hertz(step, AT, AT + 22050) - 220.0) < 0.5 and absf(hertz(plain, AT, AT + 22050) - 440.0) < 0.5,
			"%f %f" % [hertz(step, AT, AT + 22050), hertz(plain, AT, AT + 22050)])
	var length := 22050
	var ramp := render([[0.5, AT, length]])
	var wrong: Array[String] = []
	for k in 5:
		var from := AT + k * length / 5
		var want := 440.0 * (1.0 - 0.5 * (k + 0.5) / 5.0)
		var got := hertz(ramp, from, from + length / 5)
		if absf(got - want) > 3.0:
			wrong.append("%d: %f for %f" % [k, got, want])
	check("linear in the scale between", wrong.is_empty() and first_difference(plain, ramp) >= AT, str(wrong))
	check("and at the target from its end", absf(hertz(ramp, AT + length, 66150) - 220.0) < 0.5, str(hertz(ramp, AT + length, 66150)))
	check("no clicks during and at the end", max_step(ramp, 5000, 66150) <= max_step(plain, 5000, 66150) * 1.05,
			"%f %f" % [max_step(ramp, 5000, 66150), max_step(plain, 5000, 66150)])
	var ramps := [[0.5, AT, 10000], [2.0, AT + 5003, 7001], [1.0, AT + 30011, 333]]
	var whole := render(ramps, 61440)
	for piece: int in [1, 7, 64, 512]:
		var cut := render(ramps, 61440, piece)
		check("the same in blocks of %d" % piece, cut == whole, str(first_difference(whole, cut)))
	# Late: asked for at AT + 4096 for AT, it still ends on AT + length.
	var late := render([], 66150, 0, AT + 4096, [0.5, AT, length])
	check("a late ramp ends on its frame", absf(hertz(late, AT + length, 66150) - 220.0) < 0.5
			and hertz(late, AT + length - 4410, AT + length) > 221.0, "%f %f" % [hertz(late, AT + length - 4410, AT + length), hertz(late, AT + length, 66150)])
	var high := render([[100.0, AT, 0]])
	var low := render([[0.0, AT, 0]])
	check("the scale is kept within 0.01 and 4", absf(hertz(high, AT + 100, 66150) - 1760.0) < 2.0
			and hertz(low, AT + 100, 66150) < 6.0 and low.size() == 66150, "%f %f" % [hertz(high, AT + 100, 66150), hertz(low, AT + 100, 66150)])
	var taken := render([[0.5, AT, 20000], [1.0, AT + 10000, 10000]])
	check("a ramp takes over from where the running one is", hertz(taken, AT + 10000, AT + 12000) > 320.0
			and hertz(taken, AT + 10000, AT + 12000) < 370.0, str(hertz(taken, AT + 10000, AT + 12000)))
	# A note that starts during a held ramp has its pitch from the first sample.
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(make_config(), 4)
	m.schedule_pitch_scale_ramp(t, 0.5, 0, 0)
	m.schedule_note(t, 69.0, 1.0, AT, -1)
	var born := m.render(44100)
	check("a new note starts at the pitch of the moment", absf(hertz(born, AT, AT + 2000) - 220.0) < 1.0, str(hertz(born, AT, AT + 2000)))

# --- silence --------------------------------------------------------------------------------

func chain(effects: Array) -> EffectChain:
	var out := EffectChain.new()
	for e: SynthAudioEffect in effects:
		out.add_effect(e)
	return out

func echo() -> DelayEffect:
	var delay := DelayEffect.new()
	delay.delay_time = 0.05
	delay.feedback = 0.8
	delay.mix = 0.5
	return delay

# Two seconds of a 441 Hz sine as a WAV that plays to its end, whatever the note does.
func recording() -> SynthSampleConfiguration:
	var bytes := PackedByteArray()
	bytes.resize(SR * 4)
	for i in SR * 2:
		bytes.encode_s16(i * 2, roundi(sin(TAU * i / 100.0) * 16000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SR
	wav.data = bytes
	var out := SynthSampleConfiguration.new()
	out.sample = wav
	out.root_note = 69
	out.one_shot = true
	return out

# Notes of [on, off] on one track of `sound`, silenced at `at` (-1: not), then `later` notes queued.
func silenced(sound: SynthConfiguration, notes: Array, at: int, later: Array = [], total: int = 44100, voices: int = 4) -> PackedVector2Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(sound, voices)
	for n: Array in notes:
		m.schedule_note(t, 69.0, 1.0, n[0], n[1])
	if at >= 0:
		m.schedule_silence(t, at)
	for n: Array in later:
		m.schedule_note(t, 69.0, 1.0, n[0], n[1])
	return m.render(total)

func loudest(a: PackedVector2Array, from: int, to: int) -> float:
	var out := 0.0
	for i in range(from, mini(a.size(), to)):
		out = maxf(out, maxf(absf(a[i].x), absf(a[i].y)))
	return out

func test_silence() -> void:
	var sound := make_config()
	sound.effect_chain = chain([echo()])
	sound.master_effect_chain = chain([Reverb.new(), echo()])
	var ringing := silenced(sound, [[0, 8000]], -1)
	var cut := silenced(sound, [[0, 8000], [30000, 35000]], 10000)
	check("silence ends voices, their echoes and the master's", loudest(ringing, 10000, 20000) > 0.01 and loudest(cut, 10000, 44100) == 0.0
			and cut.slice(0, 10000) == ringing.slice(0, 10000), "%f %f" % [loudest(ringing, 10000, 20000), loudest(cut, 10000, 44100)])
	# Asked for after it, also on its frame: as on a mixer that never played.
	var after := silenced(sound, [[0, -1]], 10000, [[10000, 14000]])
	var fresh := silenced(sound, [], -1, [[10000, 14000]])
	var off := 0.0
	for i in range(10000, 44100):
		off = maxf(off, absf(after[i].x - fresh[i].x))
	check("a note asked for after it, on its frame, is untouched", off < 0.001 and loudest(after, 10000, 12000) > 0.05, str(off))
	# The effects of a voice, with no master chain: the one voice there is plays the next note.
	var voiced := make_config()
	voiced.effect_chain = chain([echo()])
	var reused := silenced(voiced, [[0, -1]], 10000, [[10000, 14000]], 44100, 1)
	var unused := silenced(voiced, [], -1, [[10000, 14000]], 44100, 1)
	off = 0.0
	for i in range(10000, 44100):
		off = maxf(off, absf(reused[i].x - unused[i].x))
	check("the echoes of a voice's effects are cleared", off < 0.001 and loudest(unused, 15000, 30000) > 0.01, str(off))
	# Mono: of two keys held, neither comes back, at once or when a later note ends.
	var mono := make_config()
	mono.voice_mode = SynthConfiguration.VOICE_MONO
	var held := silenced(mono, [[0, -1], [2000, -1]], 10000)
	var next := silenced(mono, [[0, -1], [2000, -1]], 10000, [[20000, 24000]])
	check("held mono notes do not come back", loudest(held, 2000, 10000) > 0.05 and loudest(held, 10000, 44100) == 0.0
			and loudest(next, 20000, 24000) > 0.05 and loudest(next, 30000, 44100) == 0.0,
			"%f %f" % [loudest(held, 10000, 44100), loudest(next, 30000, 44100)])
	# A stolen note that is still fading out, silenced 16 frames after the steal.
	var stolen := silenced(make_config(), [[0, -1], [5000, -1]], 5016, [], 44100, 1)
	check("a note that fades after a steal stops too", loudest(stolen, 4000, 5016) > 0.05 and loudest(stolen, 5016, 44100) == 0.0,
			str(loudest(stolen, 5016, 44100)))
	for row: Array in [["drum", SynthDrumConfiguration.new()], ["resonator", ResonatorSynthConfiguration.new()],
			["formant", SynthFormantConfiguration.new()], ["one-shot recording", recording()]]:
		var out := silenced(row[1], [[0, 8000]], 2000, [[20000, 28000]])
		check("%s: silent, then the next note sounds" % row[0], loudest(out, 2000, 20000) == 0.0 and loudest(out, 20000, 28000) > 0.001,
				"%f %f" % [loudest(out, 2000, 20000), loudest(out, 20000, 28000)])
	# A recording follows the ramp as an oscillator does.
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var track := mixer.add_track(recording())
	mixer.schedule_note(track, 69.0, 1.0, 0, -1)
	mixer.schedule_pitch_scale_ramp(track, 0.5, 11025, 0)
	var played := mixer.render(33075)
	check("a recording plays an octave down at half the scale", absf(hertz(played, 2000, 10000) - 441.0) < 2.0
			and absf(hertz(played, 13000, 33000) - 220.5) < 1.0, "%f %f" % [hertz(played, 2000, 10000), hertz(played, 13000, 33000)])
	# What it costs: a block of 512 frames with a reverb and a 2 s delay to empty.
	var long := echo()
	long.delay_time = 2.0
	var heavy := make_config()
	heavy.master_effect_chain = chain([Reverb.new(), long])
	var took: Array = []
	for silence: bool in [false, true]:
		var best := 1 << 30
		for k in 5:
			var m := SynthOfflineMixer.new()
			m.init(SR)
			var t := m.add_track(heavy)
			m.schedule_note(t, 69.0, 1.0, 0, -1)
			m.render(4096)
			if silence:
				m.schedule_silence(t, 4096)
			var from := Time.get_ticks_usec()
			m.render(512)
			best = mini(best, Time.get_ticks_usec() - from)
		took.append(best)
	print("PERF silence of a reverb and a 2 s delay: a block of 512 frames took %d us with it, %d us without" % [took[1], took[0]])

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
	for line: String in ["transition a -> b stop 1", "transition a -> b on bar stop 0.5", "transition * -> b on beat tempo 1 sync skip outro stop 4 fill s(\"hat\")"]:
		var source := HEAD + line + "\n"
		check("parses: " + line, codes(source).is_empty() and gbnf.accepts(source), str(codes(source)))
	for row: Array in [["stop 0", "E_RANGE 5"], ["stop 5", "E_RANGE 5"], ["fade 1 stop 1", "E_CLAUSE_CONFLICT 5"],
			["stop", "E_SYNTAX 5"], ["stop 1 sync", "E_SYNTAX 5"], ["fill s(\"hat\") stop 1", "E_SYNTAX 5"]]:
		var source: String = HEAD + "transition a -> b " + row[0] + "\n"
		check("refused: " + row[0], codes(source) == [row[1]], str(codes(source)))
	var named := "param stop = 0\nlet sync = s(\"hat\")\nstate stop:\n  s(\"kick\")\nstate b:\n  sync\ntransition stop -> b stop 1\ntransition b -> stop on bar\nwhen stop > 0.5: b -> stop\n"
	check("stop stays free as a name", codes(named).is_empty() and gbnf.accepts(named), str(codes(named)))
	var compiled: Dictionary = LibScript.compile(ParserScript.parse(HEAD + "transition a -> b stop 0.5\ntransition b -> a\n")["ast"], 0)
	check("compiled, and only where written", compiled["transitions"][0]["stop"] == 0.5 and not compiled["transitions"][1].has("stop"), str(compiled["transitions"]))

# --- the conductor --------------------------------------------------------------------------

func c2f(c: float) -> int:
	return roundi(c * FRAMES)

func make(source: String, initial: String = "") -> Array:
	var r: Dictionary = ParserScript.parse(source)
	assert(r["ok"], str(r["diagnostics"]))
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, sink, c2f, ScanScript.instruments(r["ast"]))
	conductor.start(initial)
	return [conductor, sink]

func run(conductor: ConductorScript, to: float, step: float = 0.0625) -> void:
	while conductor.get_scheduled_to() < to - 1.0e-9:
		var from := conductor.get_scheduled_to()
		conductor.process_window(from, minf(to, from + step))

func events(sink: SinkScript, type: String, group: String = "") -> Array:
	return sink.events.filter(func(e: Dictionary) -> bool:
		return e["type"] == type and (group == "" or String(e.get("track", e.get("group", ""))).get_slice("/", 0) == group))

# The note events of a group as [on frame, off frame, note], from `from` on.
func notes(sink: SinkScript, group: String, from: int = 0) -> Array:
	var out: Array = events(sink, "note", group).filter(func(e: Dictionary) -> bool: return e["on_frame"] >= from) \
			.map(func(e: Dictionary) -> Array: return [e["on_frame"], e["off_frame"], int(e["note"])])
	out.sort()
	return out

# What the gain of a group is at a frame, from its ramps.
func gain_at(sink: SinkScript, group: String, frame: int) -> float:
	var gain := 1.0
	var ramps := events(sink, "gain_ramp", group)
	ramps.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["frame"] < b["frame"])
	for r: Dictionary in ramps:
		if r["frame"] > frame:
			break
		var x := 1.0 if r["ramp_frames"] == 0 else clampf(float(frame - r["frame"]) / r["ramp_frames"], 0.0, 1.0)
		gain = lerpf(gain, r["gain"], x)
	return gain

# Eight notes a bar.
const CUE := """tempo 120
param p 0..1 = 0
param die 0..1 = 0
state combat:
  note("40 41 42 43 44 45 46 47").s("bass")
  layer drums when p > 0.5 margin 0:
    note("50 51 52 53 54 55 56 57").s("lead")
state over:
  note("60*4").s("lead")
state calm:
  note("70*4").s("lead")
transition combat -> over on bar stop 0.5
transition combat -> calm on bar fade 1
"""

# The warped frames of the eight notes of the bar `bar`, wound down over its last `length` cycles.
func wanted(bar: int, length: float, base: int) -> Array:
	var out: Array = []
	var w := bar + 1.0 - length
	for i in 8:
		var on := bar + i / 8.0
		var off := on + 0.125
		var x := (on - w) / length
		if x >= 0.5 - 1.0e-9:
			continue
		var f := func(c: float) -> int:
			var y := (c - w) / length
			return c2f(c) if y <= 0.0 else c2f(w + length * (1.0 - sqrt(maxf(0.0, 1.0 - 2.0 * y))))
		out.append([f.call(on), f.call(off), base + i])
	return out

func test_wind_events() -> void:
	var made := make(CUE)
	var c: ConductorScript = made[0]
	var sink: SinkScript = made[1]
	run(c, 0.25)
	c.set_state("over")
	run(c, 3.0)
	var old := notes(sink, "combat")
	check("notes at the warped frames, none after half", old == wanted(0, 0.5, 40), "%s for %s" % [old, wanted(0, 0.5, 40)])
	var new_notes := notes(sink, "over")
	check("the new state starts on the switch", new_notes[0] == [FRAMES, FRAMES + FRAMES / 4, 60], str(new_notes.slice(0, 1)))
	var pitch := events(sink, "pitch_ramp", "combat")
	check("the pitch falls over the half bar and is back on the switch", pitch.size() == 2
			and pitch[0]["frame"] == FRAMES / 2 and pitch[0]["scale"] == 0.01 and pitch[0]["ramp_frames"] == roundi(FRAMES / 2 * 0.99)
			and pitch[1]["frame"] == FRAMES and pitch[1]["scale"] == 1.0 and pitch[1]["ramp_frames"] == 0
			and events(sink, "pitch_ramp", "over").is_empty(), str(pitch))
	check("the old state is released on the switch", events(sink, "silence", "combat").map(func(e: Dictionary) -> int: return e["frame"]) == [FRAMES],
			str(events(sink, "silence")))
	var fade_from := FRAMES - roundi(FRAMES / 2 * 0.3)
	check("the gain goes to nothing over the last 30 %", absf(gain_at(sink, "combat", fade_from - 1) - 1.0) < 0.001
			and absf(gain_at(sink, "combat", (fade_from + FRAMES) / 2) - 0.5) < 0.01 and gain_at(sink, "combat", FRAMES) == 0.0
			and gain_at(sink, "combat#drums", FRAMES) == 0.0 and gain_at(sink, "over", FRAMES) == 1.0,
			"%f %f" % [gain_at(sink, "combat", fade_from - 1), gain_at(sink, "combat", FRAMES)])
	check("the switch is at the bar", c.get_log().any(func(e: Dictionary) -> bool: return e["type"] == "switch" and e["cycle"] == 1.0 and e["fade"] == 0.0))
	for step: float in [0.3, 0.77, 4.0]:
		var other := make(CUE)
		run(other[0], 0.25)
		other[0].set_state("over")
		run(other[0], 3.0, step)
		check("the same notes in windows of %s" % step, notes(other[1], "combat") == old and notes(other[1], "over") == new_notes
				and events(other[1], "pitch_ramp") == events(sink, "pitch_ramp"), str(notes(other[1], "combat")))
	# Back into the state that was left: full speed, full gain.
	c.set_state("combat")
	run(c, 5.0)
	var again := notes(sink, "combat", 3 * FRAMES)
	check("entered again it is as at first", again.slice(0, 8) == range(8).map(func(i: int) -> Array:
			return [3 * FRAMES + i * FRAMES / 8, 3 * FRAMES + (i + 1) * FRAMES / 8, 40 + i])
			and gain_at(sink, "combat", 3 * FRAMES) == 1.0 and events(sink, "pitch_ramp", "combat").back()["scale"] == 1.0, str(again.slice(0, 3)))

func test_wind_changes_of_mind() -> void:
	# Late: a quarter bar left.
	var made := make(CUE)
	var c: ConductorScript = made[0]
	run(c, 0.75)
	c.set_state("over")
	run(c, 2.0)
	var pitch := events(made[1], "pitch_ramp", "combat")
	var late := wanted(0, 0.25, 40)
	check("a late request winds down over what is left", pitch[0]["frame"] == c2f(0.75) and pitch[0]["ramp_frames"] == roundi(FRAMES / 4 * 0.99)
			and notes(made[1], "combat") == late, "%s %s for %s" % [pitch, notes(made[1], "combat"), late])
	# "on now", and less than 50 ms: a plain cut.
	for row: Array in [["on now", 0.5], ["on bar", 1.0 - 1.0 / 64.0]]:
		var cut := make(CUE.replace("combat -> over on bar", "combat -> over " + row[0]))
		run(cut[0], row[1], 1.0 / 64.0)
		cut[0].set_state("over")
		run(cut[0], 2.0, 1.0 / 64.0)
		check("no time for it (%s at %s): a plain cut" % row, events(cut[1], "pitch_ramp").is_empty() and events(cut[1], "silence").is_empty()
				and cut[0].get_state() == "over", str(events(cut[1], "pitch_ramp")))
	# Before it begins the request can be taken back.
	made = make(CUE)
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 0.375)
	c.set_state("combat")
	run(c, 2.0)
	check("taken back before it begins: nothing happens", events(made[1], "pitch_ramp").is_empty() and c.get_state() == "combat"
			and notes(made[1], "combat").size() == 16, str(notes(made[1], "combat").size()))
	# Begun: finished, then the state asked for last, without its fade.
	made = make(CUE)
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 0.625)
	c.set_state("calm")
	run(c, 2.0)
	check("a request during it changes only where it leads", c.get_state() == "calm" and notes(made[1], "over").is_empty()
			and notes(made[1], "calm")[0][0] == FRAMES and gain_at(made[1], "calm", FRAMES) == 1.0 and gain_at(made[1], "combat", FRAMES) == 0.0
			and events(made[1], "pitch_ramp", "combat").size() == 2 and notes(made[1], "combat") == wanted(0, 0.5, 40), str(notes(made[1], "calm").slice(0, 1)))
	made = make(CUE)
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 0.625)
	c.set_state("combat")
	check("and back to the state that winds down", c.get_pending_state() == "combat")
	run(c, 2.0)
	check("is entered anew on the switch at full speed and gain", c.get_state() == "combat" and events(made[1], "pitch_ramp", "combat").back()["scale"] == 1.0
			and events(made[1], "pitch_ramp", "combat").back()["frame"] == FRAMES and gain_at(made[1], "combat", FRAMES) == 1.0
			and notes(made[1], "combat", FRAMES).size() == 8, str(gain_at(made[1], "combat", FRAMES)))
	var release_at := -1
	var first_at := -1
	for i in made[1].events.size():
		var e: Dictionary = made[1].events[i]
		if e["type"] == "silence":
			release_at = i
		elif first_at < 0 and e["type"] == "note" and e["on_frame"] == FRAMES:
			first_at = i
	check("its silence is sent before its new notes", release_at >= 0 and release_at < first_at, "%d %d" % [release_at, first_at])
	# A stinger during it is not wound down.
	made = make(CUE + "stinger hit on beat: note(\"90\").s(\"lead\")\n")
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 0.625)
	c.stinger("hit")
	run(c, 2.0)
	check("a stinger keeps its place", events(made[1], "note", "stingers").map(func(e: Dictionary) -> int: return e["on_frame"]) == [c2f(0.75)],
			str(events(made[1], "note", "stingers")))

func test_wind_and_the_rest() -> void:
	# Layers and ducks.
	var made := make(CUE + "duck bass by lead to 0.5 over 0.125\n")
	var c: ConductorScript = made[0]
	c.set_param("p", 1.0)
	run(c, 0.25)
	c.set_state("over")
	run(c, 2.0)
	check("layers wind down with their state", notes(made[1], "combat#drums") == wanted(0, 0.5, 50), str(notes(made[1], "combat#drums")))
	var dips: Array = events(made[1], "duck_gain_ramp", "combat").map(func(e: Dictionary) -> int: return e["frame"])
	check("ducks follow the warped hits", wanted(0, 0.5, 50).all(func(n: Array) -> bool: return n[0] in dips), "%s %s" % [dips, wanted(0, 0.5, 50)])
	# A rule asks, and a second one waits for the switch.
	made = make(CUE.replace("transition combat -> over on bar stop 0.5", "transition combat -> over on bar stop 0.5\nwhen die > 0.5: combat -> over\nwhen p > 0.5: combat -> calm"))
	c = made[0]
	run(c, 0.25)
	c.set_param("die", 1.0)
	run(c, 0.625)
	c.set_param("die", 0.0)
	c.set_param("p", 1.0)
	c.rules_enabled = false
	run(c, 2.0)
	check("a rule's switch winds down, and nothing takes it back once begun", c.get_state() == "over" and events(made[1], "pitch_ramp", "combat").size() == 2
			and notes(made[1], "combat") == wanted(0, 0.5, 40), c.get_state())
	# Rules that are on wait for the switch, and the layers fall too.
	made = make(CUE + "when p > 0.5: combat -> calm\n")
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 0.625)
	c.set_param("p", 1.0)
	run(c, 0.9)
	check("a rule does not act during a wind-down", c.get_pending_state() == "over" and c.get_state() == "combat", c.get_pending_state())
	check("the layers fall in pitch too", events(made[1], "pitch_ramp", "combat#drums").size() == 1, str(events(made[1], "pitch_ramp")))
	# A rule's own switch, and another rule that would now lead elsewhere.
	made = make(CUE + "when p > 0.5: combat -> calm\nwhen die > 0.5: combat -> over\n")
	c = made[0]
	run(c, 0.25)
	c.set_param("die", 1.0)
	run(c, 0.625)
	c.set_param("die", 0.0)
	c.set_param("p", 1.0)
	run(c, 0.9)
	check("nor on a rule's own wind-down", c.get_pending_state() == "over" and c.get_state() == "combat", c.get_pending_state())
	# With an outro the wind-down is its end; skip outro leaves it out.
	var sectioned := CUE.replace("state over:", "  outro 1:\n    note(\"20 21 22 23 24 25 26 27\").s(\"bass\")\nstate over:")
	made = make(sectioned)
	c = made[0]
	run(c, 0.25)
	c.set_state("over")
	run(c, 3.0)
	var all := notes(made[1], "combat")
	var want: Array = range(8).map(func(i: int) -> Array: return [c2f(i / 8.0), c2f((i + 1) / 8.0), 40 + i])
	want.append_array(wanted(1, 0.5, 20))
	check("the end of an outro winds down", all == want and c.get_state() == "over" and notes(made[1], "over")[0][0] == 2 * FRAMES, str(all))
	# A tempo of the new state comes after the switch.
	var glide := CUE.replace("state over:", "state over tempo 60:").replace("on bar stop 0.5", "on bar tempo 1 stop 0.5")
	var r: Dictionary = ParserScript.parse(glide)
	var out: Dictionary = RendererScript.render(glide, {"duration_cycles": 3.0, "sample_rate": SR, "tail_sec": 0.0,
			"events": [{"at": 0.25, "set_state": "over"}]}, catalog)
	check("a tempo glide begins at the switch", r["ok"] and out["ok"] and out["log"].any(func(e: Dictionary) -> bool:
			return e["type"] == "switch" and e["cycle"] == 1.0 and e["frame"] == 2 * SR), str(out.get("diagnostics")))

func peak(frames: PackedVector2Array, from: int, to: int) -> float:
	var out := 0.0
	for i: int in range(from, mini(frames.size(), to)):
		out = maxf(out, absf(frames[i].x))
	return out

const SONG := """tempo 120
state a:
  note("57").s("lead").slow(4).legato(1)
state b:
  s("~")
state c:
  note("69*4").s("lead").legato(0.5)
transition a -> b on bar stop 0.5
transition a -> c on bar stop 0.5
"""

func song(source: String, script: Array, bars: float) -> Dictionary:
	return RendererScript.render(source, {"duration_cycles": bars, "sample_rate": SR, "tail_sec": 0.0, "events": script}, catalog)

func test_wind_sound() -> void:
	var bar := 2 * SR
	var out := song(SONG, [{"at": 0.25, "set_state": "b"}], 3.0)
	var frames: PackedVector2Array = out["frames"]
	check("the render winds down and ends in silence", out["ok"] and peak(frames, 0, bar / 2) > 0.02 and peak(frames, bar * 3 / 4, bar) < peak(frames, 0, bar / 2) * 1.2
			and peak(frames, bar + 64, 3 * bar) < 0.001, "%f %f" % [peak(frames, 0, bar / 2), peak(frames, bar + 64, 3 * bar)])
	# A rest in place of the old state: from the switch on the new state sounds the same.
	var clean := song(SONG.replace("note(\"57\").s(\"lead\").slow(4).legato(1)", "s(\"~\")"), [{"at": 0.25, "set_state": "c"}], 2.0)
	var wound := song(SONG, [{"at": 0.25, "set_state": "c"}], 2.0)
	var worst := 0.0
	for i in range(bar, 2 * bar):
		worst = maxf(worst, absf(wound["frames"][i].x - clean["frames"][i].x))
	check("the new state is clean from its first frame", worst < 0.001 and peak(wound["frames"], bar, bar + 2000) > 0.02, str(worst))
	# Back into the first state: its pitch and level are those of the start.
	var back := song(SONG.replace("state b:\n  s(\"~\")", "state b:\n  s(\"~\")\ntransition b -> a on bar"), [{"at": 0.25, "set_state": "b"}, {"at": 3.5, "set_state": "a"}], 6.0)
	var a: PackedVector2Array = back["frames"]
	var from := 4 * bar
	var off := 0.0
	for i in range(4410, 44100):
		off = maxf(off, absf(a[from + i].x - a[i].x))
	check("entered again, the state sounds as at first", off < 0.01 and peak(a, from, from + 22050) > 0.02, "%f %f" % [off, peak(a, from, from + 22050)])

func test_outro_shorter_than_stop() -> void:
	var source := CUE.replace("state over:", "  outro 1:\n    note(\"20 21 22 23 24 25 26 27\").s(\"bass\")\nstate over:").replace("on bar stop 0.5", "on bar stop 2")
	var first: Array = []
	for step: float in [1.0 / 64.0, 1.0 / 16.0, 0.0137, 0.11, 0.3, 0.77]:
		var made := make(source)
		run(made[0], 0.25, 0.25)
		made[0].set_state("over")
		run(made[0], 3.0, step)
		var pitch := events(made[1], "pitch_ramp", "combat")
		var outro: Array = notes(made[1], "combat").filter(func(n: Array) -> bool: return n[2] < 30)
		if first.is_empty():
			first = outro
		check("a short outro winds down from where it begins (windows of %.4f)" % step, not pitch.is_empty() and pitch[0]["frame"] == FRAMES
				and not outro.is_empty() and outro[0][0] == FRAMES and outro == first
				and notes(made[1], "combat").filter(func(n: Array) -> bool: return n[2] >= 30) == range(8).map(func(i: int) -> Array:
						return [c2f(i / 8.0), c2f((i + 1) / 8.0), 40 + i]), "%s %s" % [pitch.slice(0, 1), outro])
	var out := song(source, [{"at": 0.25, "set_state": "over"}], 3.0)
	var wound: Array = out["events"].filter(func(e: Dictionary) -> bool: return e["type"] == "pitch_ramp" and e["group"] == "combat")
	var rendered: Array = out["events"].filter(func(e: Dictionary) -> bool: return e["type"] == "note" and e["track"] == "combat/bass" and e["note"] < 30) \
			.map(func(e: Dictionary) -> Array: return [e["on_frame"], e["off_frame"], int(e["note"])])
	rendered.sort()
	# The render is at 44100 and a bar of 2 s, as the events above.
	check("and offline the same", wound[0]["frame"] == FRAMES and rendered == first, "%s %s for %s" % [wound.slice(0, 1), rendered, first])

# A state with a rest at its start, entered again after it has wound down.
func test_silent_after() -> void:
	for row: Array in [["bass", 0.75], ["lead", 0.75], ["pad", 0.75], ["pad", 0.55]]:
		var source := "tempo 120\nstate a:\n  s(\"[~ %s*4]\")\nstate b:\n  s(\"~\")\ntransition a -> b on bar stop 0.5\ntransition b -> a on %s\n" \
				% [row[0], "bar" if row[1] == 0.75 else "beat"]
		var out := song(source, [{"at": 0.1, "set_state": "b"}, {"at": 1.1 if row[1] != 0.75 else row[1], "set_state": "a"}], 3.0)
		var back: Array = out["log"].filter(func(e: Dictionary) -> bool: return e["type"] == "switch" and e["to"] == "a")
		var at := roundi(float(back[0]["cycle"]) * 2 * SR)
		var rest := roundi((ceilf(float(back[0]["cycle"])) - float(back[0]["cycle"]) + 0.5) * 2 * SR)
		rest = mini(rest, SR / 8)
		check("%s entered again at %s: silent until its first note" % [row[0], back[0]["cycle"]], loudest(out["frames"], at, at + rest) < 0.001
				and loudest(out["frames"], 0, at) > 0.02, str(loudest(out["frames"], at, at + rest)))

# The offline sink, judged by its sound: a sine held through a wind-down.
func test_offline_sink_pitch() -> void:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var sink := CueOfflineSink.new(mixer)
	sink.register_track("a", "lead", mixer.add_track(make_config()))
	sink.register_group("b")
	var r: Dictionary = ParserScript.parse("state a:\n  note(\"69\").s(\"lead\").slow(2).legato(1)\nstate b:\n  s(\"~\")\ntransition a -> b on bar stop 0.5\n")
	var conductor := ConductorScript.new(LibScript.compile(r["ast"], 0), catalog, sink, c2f, ScanScript.instruments(r["ast"]))
	conductor.start()
	run(conductor, 0.25)
	conductor.set_state("b")
	run(conductor, 2.0)
	var out := mixer.render(2 * FRAMES)
	var mid := hertz(out, FRAMES / 2 + FRAMES / 4 - 2000, FRAMES / 2 + FRAMES / 4 + 2000)
	check("offline: the sound falls in pitch and ends", absf(hertz(out, 4410, 22050) - 440.0) < 2.0 and mid > 180.0 and mid < 260.0
			and loudest(out, FRAMES, 2 * FRAMES) == 0.0, "%f %f %f" % [hertz(out, 4410, 22050), mid, loudest(out, FRAMES, 2 * FRAMES)])

# Stems of a wind-down add up to the mix, and a loop of a state is that of the cue without "stop".
func test_stems_and_loops() -> void:
	var source := "tempo 120\nstate a:\n  note(\"57*4\").s(\"lead\")\n  s(\"kick*4\")\nstate b:\n  s(\"hat*4\")\ntransition a -> b on bar stop 0.5\n"
	var out: Dictionary = RendererScript.render(source, {"duration_cycles": 2.0, "sample_rate": SR, "tail_sec": 0.0,
			"events": [{"at": 0.25, "set_state": "b"}]}, catalog, Callable(), {"stems": true})
	var worst := 0.0
	var frames: PackedVector2Array = out["frames"]
	for i in frames.size():
		var sum := Vector2()
		for name: String in out["stems"]:
			sum += out["stems"][name][i]
		worst = maxf(worst, (sum - frames[i]).length())
	var lead: PackedVector2Array = out["stems"]["lead"]
	check("stems of a wind-down add up to the mix", worst < 0.001 and loudest(lead, 0, SR) > 0.02 and loudest(lead, 2 * SR, 4 * SR) == 0.0,
			"%f %f" % [worst, loudest(lead, 2 * SR, 4 * SR)])
	var loops: Array = []
	for text: String in [source, source.replace(" stop 0.5", "")]:
		loops.append(RendererScript.render_loop(text, {"state": "a", "bars": 1, "sample_rate": SR}, catalog))
	check("a loop of a state is not changed by stop", loops[0]["ok"] and loops[0]["frames"] == loops[1]["frames"] and loudest(loops[0]["frames"], 0, SR) > 0.02)

# --- CuePlayer ------------------------------------------------------------------------------

func player(at: Node, source: String) -> PlayerScript:
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.set_process(false)
	cp.load_source(source)
	cp.transport.frame_source = func() -> int: return clock
	cp._music.mix_times_source = func() -> Vector2: return Vector2.ZERO
	cp._music.ticks_source = func() -> int: return 1_000_000 + roundi(clock * 1000000.0 / cp.transport.sample_rate)
	return cp

func run_to(cp: PlayerScript, frame: int) -> void:
	while clock < frame:
		clock = mini(frame, clock + 512)
		cp._process(0.0)

# Records what the player's conductor sends, beside playing it.
func record(cp: PlayerScript) -> SinkScript:
	var sink := SinkScript.new()
	var fan := FanoutScript.new([cp.conductor.sink, sink] as Array[CueSink])
	cp.conductor.sink = fan
	cp.conductor.scheduler.sink = fan
	return sink

func check_player(at: Node) -> void:
	var cp := player(at, CUE)
	var told: Array = []
	cp.tape_stopped.connect(func() -> void: told.append(clock))
	check("refused before play", not cp.tape_stop(1.0))
	clock = 0
	cp.play()
	var sink := record(cp)
	var origin := cp.transport.origin_frame
	run_to(cp, 20000)
	var made := cp.conductor.get_scheduled_to()
	check("accepted", cp.tape_stop(1.0) and cp.is_playing())
	var from := cp.transport.cycle_to_frame(made)
	var pitch := events(sink, "pitch_ramp")
	check("every group falls from what was scheduled", pitch.size() >= 3 and pitch.all(func(e: Dictionary) -> bool:
			return e["scale"] == 0.01 and e["frame"] == from and e["ramp_frames"] == roundi(cp.transport.sample_rate * 0.99)), str(pitch))
	check("a second call changes nothing", cp.tape_stop(0.2) and events(sink, "pitch_ramp").size() == pitch.size())
	check("nothing else is taken while it winds down", not cp.set_state("over") and not cp.set_tempo(90.0)
			and cp.change_source(CUE)[0]["severity"] == "error" and cp.play_quantized("lead", 60)["reason"] == "tape_stop")
	var end := origin + from + cp.transport.sample_rate
	run_to(cp, end - 600)
	check("still playing just before its end", cp.is_playing() and told.is_empty(), str(told))
	var late := notes(sink, "combat", from)
	var last_on: int = late.back()[0]
	check("half of the music of the span is left, stretched", last_on <= from + cp.transport.sample_rate
			and late.size() >= 1 and late.size() <= 3, str(late))
	run_to(cp, end + 2000)
	check("then stopped, and told once", not cp.is_playing() and told.size() == 1, "%s %s" % [cp.is_playing(), told])
	clock = 0
	cp.play()
	sink = record(cp)
	run_to(cp, cp.transport.origin_frame + 100000)
	check("play again is normal", cp.is_playing() and events(sink, "pitch_ramp").is_empty() and notes(sink, "combat").size() >= 8
			and notes(sink, "combat")[1][0] - notes(sink, "combat")[0][0] == cp.transport.sample_rate / 4
			and cp.set_state("over") and told.size() == 1, str(notes(sink, "combat").slice(0, 3)))
	cp.tape_stop(1.0)
	cp.play()
	run_to(cp, clock + 100000)
	check("play() ends it, without the signal", cp.is_playing() and told.size() == 1)
	cp.tape_stop(1.0)
	cp.stop()
	cp._process(0.0)
	check("so does stop()", not cp.is_playing() and told.size() == 1)
	cp.play()
	check("0 seconds is stop", cp.tape_stop(0.0) and not cp.is_playing() and told.size() == 1)
	cp._process(0.0)
	cp._process(0.0)
	check("with the signal on the next frame", told.size() == 2, str(told))
	cp.play()
	check("not for NaN or below 0", not cp.tape_stop(NAN) and not cp.tape_stop(-1.0) and cp.is_playing())
	cp.free()

# The contexts of notes that schedule_silence() ends, sounding or held by a mono voice.
func check_live_silence(at: Node) -> void:
	for mode: int in [SynthConfiguration.VOICE_POLY, SynthConfiguration.VOICE_MONO]:
		var synth := AudioSynthPlayer.new()
		var sound := make_config()
		sound.voice_mode = mode
		synth.configuration = sound
		at.add_child(synth)
		var notes: Array[SynthNoteContext] = []
		for pitch: int in [69, 72]:
			notes.append(synth.get_context())
			notes.back().note_on(pitch, 1.0)
			await pause(at, 0.1)
		var sounded := not notes[1].is_note_finished()
		synth.schedule_silence()
		await pause(at, 0.2)
		check("live: the contexts of silenced %s notes read as finished" % ("mono" if mode == SynthConfiguration.VOICE_MONO else "poly"),
				sounded and notes[0].is_note_finished() and notes[1].is_note_finished(),
				"%s %s %s" % [sounded, notes[0].is_note_finished(), notes[1].is_note_finished()])
		# Asked for before it and not yet started: a mono voice only has it waiting.
		var waiting := synth.get_context()
		await pause(at, 0.1)
		synth.schedule_silence()
		await pause(at, 0.1)
		waiting.note_on(69, 1.0)
		await pause(at, 0.1)
		check("live: a %s note that waits for its note_on() does not start" % ("mono" if mode == SynthConfiguration.VOICE_MONO else "poly"),
				waiting.is_note_finished(), str(waiting.is_note_finished()))
		synth.free()

# Live on the audio server: the sound falls and ends, on the node and through a host.
func check_live(at: Node) -> void:
	for hosted: bool in [false, true]:
		var host: AudioStreamPlayer2D = null
		var synth := AudioSynthPlayer.new()
		synth.configuration = make_config()
		at.add_child(synth)
		if hosted:
			host = AudioStreamPlayer2D.new()
			at.add_child(host)
			synth.set_host(host)
		var note: SynthNoteContext = synth.get_context()
		note.note_on(69, 1.0)
		await at.get_tree().create_timer(0.2).timeout
		var before := note.get_sounding_note()
		synth.schedule_pitch_scale_ramp(0.5, synth.get_mixed_frames(), 1000)
		await at.get_tree().create_timer(0.3).timeout
		check("live%s: an octave down" % (" through a host" if hosted else ""), absf(before - 69.0) < 0.1 and absf(note.get_sounding_note() - 57.0) < 0.1,
				"%f %f" % [before, note.get_sounding_note()])
		synth.restart_stream()
		var fresh: SynthNoteContext = synth.get_context()
		fresh.note_on(69, 1.0)
		await at.get_tree().create_timer(0.2).timeout
		check("live%s: restart_stream() resets it" % (" through a host" if hosted else ""), absf(fresh.get_sounding_note() - 69.0) < 0.1, str(fresh.get_sounding_note()))
		synth.free()
		if host != null:
			host.free()
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.load_source("state a:\n  note(\"69\").s(\"lead\").legato(1)\n")
	var told := [false]
	cp.tape_stopped.connect(func() -> void: told[0] = true)
	cp.play()
	await at.get_tree().create_timer(0.4).timeout
	cp.tape_stop(0.5)
	var waited := 0.0
	while not told[0] and waited < 5.0:
		await at.get_tree().create_timer(0.05).timeout
		waited += 0.05
	check("live: tape_stop() ends by itself", told[0] and not cp.is_playing(), "%s after %f s" % [told[0], waited])
	cp.free()

# What the bus of a CuePlayer gives while `script` runs.
func heard(at: Node, source: String, script: Callable, release: float = 2.0) -> PackedVector2Array:
	var bus := AudioServer.bus_count
	AudioServer.add_bus()
	AudioServer.set_bus_name(bus, "Tape")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 12.0
	AudioServer.add_bus_effect(bus, capture)
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.bus = &"Tape"
	cp.load_source(source)
	for name: String in cp.players:
		var sound := make_config()
		var amp := ModulatedParameter.new()
		amp.base_value = 0.0
		amp.mod_amount = 1.0
		amp.mod_type = 0
		var adsr := ADSR.new()
		adsr.attack = 0.005
		adsr.sustain_level = 1.0
		adsr.release = release
		amp.source = adsr
		sound.amplitude_modulation = amp
		cp.players[name].configuration = sound
	await script.call(cp)
	var out := capture.get_buffer(capture.get_frames_available())
	cp.free()
	AudioServer.remove_bus(bus)
	return out

func pause(at: Node, seconds: float) -> void:
	await at.get_tree().create_timer(seconds).timeout

# The first frame from `from` on that is, or is not, louder than 0.005 for 10 ms.
func edge(a: PackedVector2Array, from: int, sounds: bool) -> int:
	var step := 441
	var i := from
	while i + step <= a.size():
		if (loudest(a, i, i + step) > 0.005) == sounds:
			return i
		i += step
	return a.size()

func check_live_sound(at: Node) -> void:
	var rate := AudioServer.get_mix_rate()
	var held := "state a:\n  note(\"69\").s(\"lead\").slow(8).legato(1)\n"
	var out: PackedVector2Array = await heard(at, held, func(cp: PlayerScript) -> void:
		cp.play()
		await pause(at, 0.4)
		cp.tape_stop(1.0)
		await pause(at, 1.6))
	var start := edge(out, 0, true)
	var end := edge(out, start, false)
	var whole := loudest(out, start + 2000, start + 8000)
	var half := hertz(out, end - int(rate * 0.55), end - int(rate * 0.4)) * rate / SR
	check("live: tape_stop() falls in pitch", absf(hertz(out, start + 2000, start + 10000) * rate / SR - 440.0) < 5.0 and half > 120.0 and half < 320.0,
			"%f, %d frames" % [half, end - start])
	var near := loudest(out, end - int(rate * 0.09), end - int(rate * 0.05))
	check("live: and fades to nothing", near < whole * 0.5 and near > 0.0 and loudest(out, end + 441, out.size()) < 0.01,
			"%f of %f" % [near, whole])
	# a, its wind-down, a bar of rest, a again after a quarter bar of rest. The notes ring for 2 s unless silenced.
	var two := "tempo 240\nstate a:\n  note(\"~ 69 69 69\").s(\"lead\").legato(1)\nstate b:\n  s(\"~\")\ntransition a -> b on bar stop 0.5\ntransition b -> a on bar\n"
	out = await heard(at, two, func(cp: PlayerScript) -> void:
		cp.play()
		await pause(at, 0.3)
		cp.set_state("b")
		await pause(at, 1.0)
		cp.set_state("a")
		await pause(at, 1.7))
	start = edge(out, 0, true)
	var quiet := edge(out, start, false)
	var again := edge(out, quiet, true)
	var falls := hertz(out, quiet - int(rate * 0.25), quiet - int(rate * 0.12)) * rate / SR
	check("live: a transition's wind-down falls in pitch", falls > 60.0 and falls < 330.0, str(falls))
	check("live: entered again nothing comes back before its first note", again < out.size() and again - quiet > int(rate * 1.15),
			"%f s of silence" % ((again - quiet) / rate))
	check("live: and it is at its pitch", absf(hertz(out, again + 2000, again + 8000) * rate / SR - 440.0) < 5.0,
			str(hertz(out, again + 2000, again + 8000) * rate / SR))

# A cue that is taken over in the middle of its wind-down starts nothing more.
func check_live_takeover(at: Node) -> void:
	var source := "tempo 480\nstate a:\n  note(\"69*8\").s(\"lead\").legato(0.5)\nstate b:\n  s(\"~\")\ntransition a -> b on 3 bars stop 2\n"
	var seen := {"voices": 0, "told": false}
	var out: PackedVector2Array = await heard(at, source, func(cp: PlayerScript) -> void:
		cp.cue_changed.connect(func(_to: CueFile) -> void: seen["told"] = true)
		cp.play()
		await pause(at, 0.08)
		cp.set_state("b")
		await pause(at, 0.85)
		var old: Array = cp.players.values()
		cp.change_source("tempo 480\nstate c:\n  s(\"~\")\n", {"at": "beat"})
		var end: int = cp._deck.end_frame
		var clock: AudioSynthPlayer = old[0]
		while end < 0:
			await at.get_tree().process_frame
			end = cp._deck.end_frame if cp._deck.players.values() == old else cp._old[0].end_frame
		while is_instance_valid(clock) and clock.get_mixed_frames() < end + 1024:
			await at.get_tree().process_frame
		for i in 40:
			for p: Variant in old:
				if is_instance_valid(p):
					seen["voices"] = maxi(seen["voices"], p.get_active_voice_count())
			await pause(at, 0.01), 0.02)
	check("change of cue in a wind-down: nothing of the old cue after it", seen["told"] and seen["voices"] == 0, str(seen))
	# The same with a note that is held, so that there is sound where the old cue is silenced:
	# the last 5 ms of it have to be quiet already.
	out = await heard(at, "tempo 480\nstate a:\n  note(\"69\").s(\"lead\").slow(8).legato(1)\nstate b:\n  s(\"~\")\ntransition a -> b on 3 bars stop 2\n",
			func(cp: PlayerScript) -> void:
		cp.play()
		await pause(at, 0.08)
		cp.set_state("b")
		await pause(at, 0.85)
		cp.change_source("tempo 480\nstate c:\n  s(\"~\")\n", {"at": "beat"})
		await pause(at, 0.8), 0.02)
	var last := out.size() - 1
	while last > 0 and absf(out[last].x) < 1.0e-6:
		last -= 1
	var before := loudest(out, last - 3000, last - 1500)
	var at_end := loudest(out, last - 220, last + 1)
	check("and without a click", before > 0.1 and at_end < before * 0.5, "%f at the end, %f before" % [at_end, before])

# tape_stop() and what else there is: a change that waits, an earlier cue, one-shots, stop().
func check_live_others(at: Node) -> void:
	var rate := AudioServer.get_mix_rate()
	var held := "state a:\n  note(\"69\").s(\"lead\").slow(8).legato(1)\n"
	var rest := "state c:\n  s(\"~\")\n"
	var seen := {}
	var out: PackedVector2Array = await heard(at, held, func(cp: PlayerScript) -> void:
		cp.play()
		await pause(at, 0.3)
		cp.change_source(rest, {"at": "now"})
		await pause(at, 0.4)
		cp.change_source(held, {"at": "bar"})
		seen["waited"] = cp.get_pending_cue() != null
		cp.tape_stop(1.0)
		seen["dropped"] = cp.get_pending_cue() == null
		await pause(at, 0.5)
		seen["pitch_at"] = true
		await pause(at, 1.0))
	check("tape_stop() drops a change that waits", seen["waited"] and seen["dropped"], str(seen))
	var start := edge(out, 0, true)
	var end := edge(out, start, false)
	var half := hertz(out, end - int(rate * 0.55), end - int(rate * 0.4)) * rate / SR
	check("live: an earlier cue that rings out falls too", half > 100.0 and half < 340.0, str(half))
	out = await heard(at, rest, func(cp: PlayerScript) -> void:
		cp.play()
		cp.prepare_one_shots(PackedStringArray(["lead"]))
		var sound := make_config()
		var amp := ModulatedParameter.new()
		amp.base_value = 0.5
		sound.amplitude_modulation = amp
		cp._one_shots.players["lead"].configuration = sound
		await pause(at, 0.2)
		cp.play_quantized("lead", 69, "now", {"duration": 10.0, "snap": false})
		await pause(at, 0.3)
		cp.tape_stop(1.0)
		await pause(at, 1.5))
	start = edge(out, 0, true)
	end = edge(out, start, false)
	half = hertz(out, end - int(rate * 0.55), end - int(rate * 0.4)) * rate / SR
	check("live: a one-shot that sounds falls too", start < out.size() and half > 100.0 and half < 340.0, str(half))
	var cp := PlayerScript.new()
	at.add_child(cp)
	cp.load_source(held)
	cp.play()
	cp.tape_stop(1.0)
	var refused := cp.reload_source(rest)
	check("reload_source() during it is refused and keeps the text", refused[0]["severity"] == "error" and cp._deck.newer == rest, str(refused))
	cp.stop()
	check("after stop() nothing is refused any more", cp.play_quantized("lead", 60)["reason"] != "tape_stop" and cp.change_source(held).is_empty())
	cp.play()
	check("and the player plays on", cp.set_state("a"))
	cp.free()

class InTree extends Node:
	var test: SceneTree

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		test.check_player(self)
		await test.check_live(self)
		await test.check_live_silence(self)
		await test.check_live_sound(self)
		await test.check_live_takeover(self)
		await test.check_live_others(self)
		test.finish()
