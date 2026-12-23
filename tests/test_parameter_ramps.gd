extends SceneTree
# Parameter ramps and master chain targets: AudioSynthPlayer.schedule_parameter_ramp,
# SynthOfflineMixer and cue binds.
# The probe is an output gain after a sine (a ClipDistortion that does not clip), so every
# sample of a render is a known multiple of the same render at gain 1: what a ramp did on
# each frame can be read off exactly.
# Run: bash tests/verify.sh --no-build tests/test_parameter_ramps.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RecordingScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const LiveSinkScript = preload("res://addons/godot_synth/cue/cue_live_sink.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")

const SR := 44100
# Values change on a grid of this many frames while a ramp runs.
const GRID := 16
const TOLERANCE := 1.0e-5

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

# --- Sounds ---------------------------------------------------------------------

func gain_effect(gain: float) -> ClipDistortion:
	var d := ClipDistortion.new()
	d.get_parameter("drive").base_value = 1.0
	d.get_parameter("mix").base_value = 1.0
	d.get_parameter("output_gain").base_value = gain
	d.get_parameter("output_gain").mod_max = 1.0
	return d

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	return chain

# A sine (or another waveform) of level 0.4 through `voice` effects, then `master` ones.
func patch(voice: Array = [], master: Array = [], wave := 0) -> VASynthConfiguration:
	var c := VASynthConfiguration.new()
	c.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 0.4
	var adsr := ADSR.new()
	adsr.attack = 0.001
	adsr.decay = 0.001
	adsr.sustain_level = 1.0
	adsr.release = 0.001
	amp.source = adsr
	c.amplitude_modulation = amp
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -24.0
	pitch.mod_max = 24.0
	c.pitch_modulation = pitch
	c.pulse_width_modulation = ModulatedParameter.new()
	c.bottom_waveform = wave
	c.middle_waveform = wave
	c.top_waveform = wave
	if not voice.is_empty():
		c.effect_chain = chain_of(voice)
	if not master.is_empty():
		c.master_effect_chain = chain_of(master)
	return c

func mixer_for(sound: SynthConfiguration, polyphony := 4) -> SynthOfflineMixer:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(sound, polyphony)
	return m

# The same notes at gain 1: what every expected render is a multiple of.
func unit(notes: Array, frames: int, polyphony := 4) -> PackedVector2Array:
	var m := mixer_for(patch([gain_effect(1.0)]), polyphony)
	for n: Array in notes:
		m.schedule_note(0, n[0], 1.0, n[1], n[2])
	return m.render(frames)

# The value on `frame` of a single ramp: held for GRID frames at a time, `to` from its end on.
func ramp_value(frame: int, from: float, to: float, start: int, length: int) -> float:
	if frame < start:
		return from
	if frame >= start + length:
		return to
	return from + (to - from) * float((frame - start) / GRID * GRID) / float(length)

# The first frame where out differs from reference * gain(frame), or -1.
func first_off(out: PackedVector2Array, reference: PackedVector2Array, gain: Callable, from := 0, to := -1) -> int:
	var end := out.size() if to < 0 else to
	for i in range(from, end):
		var g: float = gain.call(i)
		if absf(out[i].x - reference[i].x * g) > TOLERANCE or absf(out[i].y - reference[i].y * g) > TOLERANCE:
			return i
	return -1

func differs(a: PackedVector2Array, b: PackedVector2Array) -> int:
	if a.size() != b.size():
		return 0
	for i in a.size():
		if absf(a[i].x - b[i].x) > TOLERANCE or absf(a[i].y - b[i].y) > TOLERANCE:
			return i
	return -1

# Error of a against b over [from, to) in dB relative to b.
func error_db(a: PackedVector2Array, b: PackedVector2Array, from: int, to: int) -> float:
	var num := 0.0
	var den := 0.0
	for i in range(from, to):
		num += pow(a[i].x - b[i].x, 2.0)
		den += b[i].x * b[i].x
	return 10.0 * log(maxf(num / den, 1.0e-20)) / log(10.0)

func note_mixer(master := false, polyphony := 4) -> SynthOfflineMixer:
	var effects := [gain_effect(0.2)]
	var m := mixer_for(patch([], effects) if master else patch(effects), polyphony)
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	return m

# --- Shape of a ramp --------------------------------------------------------------

func test_shape() -> void:
	var reference := unit([[69.0, 0, -1]], 8000)
	var constant := mixer_for(patch([gain_effect(0.2)]))
	constant.schedule_note(0, 69.0, 1.0, 0, -1)
	var steady := constant.render(8000)
	check("the probe is linear", first_off(steady, reference, func(_i: int) -> float: return 0.2) == -1, "")

	for target: Array in [["voice", "fx0.output_gain", false], ["master", "master.fx0.output_gain", true]]:
		var start := 1001
		var length := 3000
		var m := note_mixer(target[2])
		check("%s: a ramp is taken" % target[0], m.schedule_parameter_ramp(0, target[1], 1.0, start, length), "")
		var out := m.render(8000)
		var off := first_off(out, reference, func(i: int) -> float: return ramp_value(i, 0.2, 1.0, start, length))
		check("%s: straight line, start and end on their frames" % target[0], off == -1, "first difference at %d" % off)
		check("%s: exactly the target from the end on" % target[0], first_off(out, reference, func(_i: int) -> float: return 1.0, start + length) == -1
				and absf(out[start + length - 1].x - reference[start + length - 1].x) > TOLERANCE, "")
		check("%s: no late event" % target[0], m.get_late_event_count() == 0 and m.get_ramp_overflow_count() == 0, "")

	var zero := note_mixer()
	zero.schedule_parameter_ramp(0, "fx0.output_gain", 0.7, 1001, 0)
	var step := note_mixer()
	step.schedule_parameter(0, "fx0.output_gain", 0.7, 1001)
	var zero_out := zero.render(4000)
	check("a ramp of 0 frames is a step", differs(zero_out, step.render(4000)) == -1
			and first_off(zero_out, reference, func(i: int) -> float: return 0.2 if i < 1001 else 0.7) == -1, "")

func test_meeting_changes() -> void:
	var reference := unit([[69.0, 0, -1]], 8000)
	var two := note_mixer()
	two.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3000)
	two.schedule_parameter_ramp(0, "fx0.output_gain", 0.6, 1000, 2000)
	var out := two.render(8000)
	var off := first_off(out, reference, func(i: int) -> float: return ramp_value(i, 0.2, 0.6, 1000, 2000))
	check("two ramps on one frame: the later call wins", off == -1, "first difference at %d" % off)

	# A second ramp half way, on the grid of the first: it starts from 0.6.
	var again := note_mixer()
	again.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3200)
	again.schedule_parameter_ramp(0, "fx00.output_gain", 0.0, 2600, 1600) # Another spelling, the same parameter
	out = again.render(8000)
	off = first_off(out, reference, func(i: int) -> float:
		return ramp_value(i, 0.2, 1.0, 1000, 3200) if i < 2600 else ramp_value(i, 0.6, 0.0, 2600, 1600))
	check("a new ramp takes over where the old one is", off == -1, "first difference at %d" % off)

	var stepped := note_mixer()
	stepped.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3200)
	stepped.schedule_parameter(0, "fx0.output_gain", 0.3, 2000)
	out = stepped.render(8000)
	off = first_off(out, reference, func(i: int) -> float:
		return ramp_value(i, 0.2, 1.0, 1000, 3200) if i < 2000 else 0.3)
	check("a step ends a ramp", off == -1, "first difference at %d" % off)

	var late := note_mixer()
	late.render(2000)
	late.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3000)
	out = late.render(6000)
	# Starts at the next block (2000) and still ends on 4000.
	off = first_off(out, reference.slice(2000), func(i: int) -> float: return ramp_value(i + 2000, 0.2, 1.0, 2000, 2000))
	check("a late ramp ends on its frame", off == -1 and late.get_late_event_count() == 1, "first difference at %d, late %d" % [off, late.get_late_event_count()])

	var over := note_mixer()
	over.render(2000)
	over.schedule_parameter_ramp(0, "fx0.output_gain", 0.8, 100, 500)
	out = over.render(2000)
	check("a ramp that is over when it arrives jumps", first_off(out, reference.slice(2000), func(_i: int) -> float: return 0.8) == -1, "")

# --- Blocks -----------------------------------------------------------------------

func swept_mixer() -> SynthOfflineMixer:
	var low := LowPassFilter.new()
	low.cutoff_parameter.base_value = 300.0
	var high := LowPassFilter.new()
	high.cutoff_parameter.base_value = 9000.0
	var m := mixer_for(patch([low], [high, gain_effect(0.5)], 3), 4)
	m.schedule_note(0, 45.0, 1.0, 0, -1)
	m.schedule_note(0, 52.0, 1.0, 3333, -1)
	m.schedule_parameter_ramp(0, "fx0.cutoff", 4000.0, 777, 5000)
	m.schedule_parameter_ramp(0, "master.fx0.cutoff", 500.0, 2001, 4000)
	m.schedule_parameter_ramp(0, "master.fx1.output_gain", 1.0, 2002, 33)
	m.schedule_parameter_ramp(0, "pitch", 3.0, 4000, 2000)
	return m

func test_block_sizes() -> void:
	var whole := swept_mixer().render(9000)
	for size: int in [1, 7, 100, 512, 1000]:
		var m := swept_mixer()
		var out := PackedVector2Array()
		while out.size() < 9000:
			out.append_array(m.render(mini(size, 9000 - out.size())))
		var at := differs(out, whole)
		check("rendered %d frames at a time" % size, at == -1, "first difference at %d" % at)
	var same := true
	for v: Vector2 in whole:
		same = same and v.x == v.y
	check("master: left and right move on the same frame", same, "")

# --- Noise ------------------------------------------------------------------------

# A 0.5 s sweep sent as "ref" (every frame), "ramp", or "steps" (every 735 frames).
func sweep(how: String, target: String, from: float, to: float, geometric: bool) -> PackedVector2Array:
	var sound: VASynthConfiguration
	if target.ends_with("cutoff"):
		var f := LowPassFilter.new()
		f.resonance_parameter.base_value = 0.5
		f.cutoff_parameter.base_value = from
		sound = patch([f], [], 3)
	else:
		sound = patch([gain_effect(from)])
	var m := mixer_for(sound, 1)
	m.schedule_note(0, 45.0, 1.0, 0, -1)
	var start := 4000
	var length := 22050
	var value := func(frame: int) -> float:
		var t := clampf(float(frame - start) / length, 0.0, 1.0)
		return from * pow(to / from, t) if geometric else lerpf(from, to, t)
	if how == "ramp":
		m.schedule_parameter_ramp(0, target, to, start, length)
	else:
		var f := start
		while f <= start + length:
			m.schedule_parameter(0, target, value.call(f), f)
			f += 1 if how == "ref" else 735
	return m.render(start + length + 1000)

func test_noise() -> void:
	for c: Array in [["gain", "fx0.output_gain", 0.1, 1.0, false, -55.0], ["cutoff", "fx0.cutoff", 200.0, 6000.0, true, -38.0]]:
		var reference := sweep("ref", c[1], c[2], c[3], c[4])
		var ramp := error_db(sweep("ramp", c[1], c[2], c[3], c[4]), reference, 4000, 26050)
		var steps := error_db(sweep("steps", c[1], c[2], c[3], c[4]), reference, 4000, 26050)
		check("%s sweep: a ramp is close to stepping every frame" % c[0], ramp < c[5] and steps > ramp + 20.0,
				"ramp %.1f dB, stepped every 16.7 ms %.1f dB" % [ramp, steps])
	var linear := sweep("ref", "fx0.cutoff", 200.0, 6000.0, false)
	check("cutoff moves in equal ratios, not in a straight line in Hz",
			error_db(sweep("ramp", "fx0.cutoff", 200.0, 6000.0, true), linear, 4000, 26050) > -10.0, "")

# --- Table ------------------------------------------------------------------------

# 66 master parameters, two more than the table holds.
func many_filters() -> VASynthConfiguration:
	var filters := []
	for i in 22:
		var f := LowPassFilter.new()
		f.cutoff_parameter.base_value = 15000.0
		filters.append(f)
	return patch([], filters)

func many_names() -> Array[String]:
	var names: Array[String] = []
	for i in 22:
		for p: String in ["cutoff", "resonance", "gain"]:
			names.append("master.fx%d.%s" % [i, p])
	return names

func test_full_table() -> void:
	var names := many_names()
	var targets := {"cutoff": 9000.0, "resonance": 0.2, "gain": 1.0}
	var ramped := mixer_for(many_filters(), 1)
	var expected := mixer_for(many_filters(), 1)
	for m: SynthOfflineMixer in [ramped, expected]:
		m.schedule_note(0, 57.0, 1.0, 0, -1)
	for i in names.size():
		var to: float = targets[names[i].get_slice(".", 2)]
		ramped.schedule_parameter_ramp(0, names[i], to, 500, 2000)
		if i < 64:
			expected.schedule_parameter_ramp(0, names[i], to, 500, 2000)
		else:
			expected.schedule_parameter(0, names[i], to, 500)
	# A parameter that already has a ramp needs no new place.
	ramped.schedule_parameter_ramp(0, names[0], 9000.0, 500, 2000)
	expected.schedule_parameter_ramp(0, names[0], 9000.0, 500, 2000)
	var out := ramped.render(4000)
	var at := differs(out, expected.render(4000))
	check("a full table: the ramps over 64 jump to their value", at == -1, "first difference at %d" % at)
	check("and are counted", ramped.get_ramp_overflow_count() == 2 and expected.get_ramp_overflow_count() == 0,
			"%d overflows" % ramped.get_ramp_overflow_count())

# --- Notes and ramps ---------------------------------------------------------------

func test_notes_during_ramps() -> void:
	var gain := func(i: int) -> float: return ramp_value(i, 0.2, 1.0, 100, 20000)
	# Nothing plays when the ramp starts; a note that starts later hears the ramp's value.
	var m := mixer_for(patch([gain_effect(0.2)]), 4)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 100, 20000)
	m.schedule_note(0, 69.0, 1.0, 5001, -1)
	var off := first_off(m.render(9000), unit([[69.0, 5001, -1]], 9000), gain)
	check("a note starting during a ramp hears the ramp's value", off == -1, "first difference at %d" % off)

	# One voice: a note with a control keeps it through the ramp, the next one follows again.
	var notes := [[69.0, 100, 4000], [69.0, 6000, 10000], [69.0, 12000, 16000]]
	m = mixer_for(patch([gain_effect(0.2)]), 1)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 100, 20000)
	m.schedule_note(0, 69.0, 1.0, 100, 4000)
	m.schedule_note(0, 69.0, 1.0, 6000, 10000, {"fx0.output_gain": 0.3})
	m.schedule_note(0, 69.0, 1.0, 12000, 16000)
	var out := m.render(17000)
	var reference := unit(notes, 17000, 1)
	off = first_off(out, reference, func(i: int) -> float: return 0.3 if i >= 6000 and i < 12000 else gain.call(i))
	check("a note's control holds against the ramp, and only for that note", off == -1, "first difference at %d" % off)

	# Two voices: only the one with the control leaves the ramp.
	m = mixer_for(patch([gain_effect(0.2)]), 2)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 100, 20000)
	m.schedule_note(0, 57.0, 1.0, 100, -1)
	m.schedule_note(0, 69.0, 1.0, 3000, -1, {"fx0.output_gain": 0.5})
	out = m.render(9000)
	var first := unit([[57.0, 100, -1]], 9000, 1)
	var second := unit([[69.0, 3000, -1]], 9000, 1)
	var worst := 0.0
	for i in 9000:
		worst = maxf(worst, absf(out[i].x - first[i].x * gain.call(i) - second[i].x * 0.5))
	check("a note's control leaves the other voices on the ramp", worst < TOLERANCE, "worst %f" % worst)

	# A control sent before the ramp is where that voice's ramp starts from.
	m = mixer_for(patch([gain_effect(0.2)]), 1)
	m.schedule_note(0, 69.0, 1.0, 0, -1, {"fx0.output_gain": 0.6})
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3000)
	off = first_off(m.render(6000), unit([[69.0, 0, -1]], 6000, 1), func(i: int) -> float: return ramp_value(i, 0.6, 1.0, 1000, 3000))
	check("a voice ramps from the value its note set", off == -1, "first difference at %d" % off)

# --- Names and errors --------------------------------------------------------------

func test_names() -> void:
	var sound := patch([gain_effect(0.5)], [gain_effect(0.5), PingPongDelay.new()])
	var m := mixer_for(sound)
	for name: String in ["master.fx0.output_gain", "master.fx1.mix", "fx0.output_gain", "pitch"]:
		check("mixer takes " + name, m.schedule_parameter(0, name, 0.5, 0) and m.schedule_parameter_ramp(0, name, 0.4, 10, 10), "")
	for name: String in ["master.fx2.mix", "master.fx0.nope", "master.pitch", "master.", "master.fx0.", "Master.fx0.mix", "fx1.mix"]:
		check("mixer refuses " + name, not m.schedule_parameter(0, name, 0.5, 0) and not m.schedule_parameter_ramp(0, name, 0.5, 0, 10), "")
	check("mixer refuses a value that is not a number", not m.schedule_parameter_ramp(0, "pitch", NAN, 0, 10)
			and not m.schedule_parameter_ramp(0, "pitch", INF, 0, 10), "")
	check("mixer refuses a negative frame", not m.schedule_parameter_ramp(0, "pitch", 0.0, -1, 10), "")

	# The configuration's own parameters still say when they change (main thread).
	var said := [0]
	var parameter := ModulatedParameter.new()
	parameter.changed.connect(func() -> void: said[0] += 1)
	parameter.base_value = 0.5
	check("set_base_value() still emits changed", said[0] == 1, str(said[0]))

	# A player outside the tree has no playback: it answers from the configuration.
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	check("has_parameter: master names without a playback", player.has_parameter("master.fx1.mix")
			and not player.has_parameter("master.fx2.mix") and not player.has_parameter("master.pitch"), "")
	player.free()

	# A master control of a note sets the chain on the note's frame.
	m = mixer_for(patch([], [gain_effect(0.2)]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	m.schedule_note(0, 57.0, 0.0, 3000, -1, {"master.fx0.output_gain": 0.8}) # A silent note
	var off := first_off(m.render(6000), unit([[69.0, 0, -1]], 6000),
			func(i: int) -> float: return 0.2 if i < 3000 else 0.8)
	check("a note control can name the master chain", off == -1, "first difference at %d" % off)

	# A longer master echo asked for while nothing plays is heard to its end.
	var echo := DelayEffect.new()
	echo.delay_time_parameter.base_value = 0.05
	echo.feedback_parameter.base_value = 0.0
	m = mixer_for(patch([], [echo]))
	m.schedule_note(0, 69.0, 1.0, 0, 2000)
	m.schedule_parameter(0, "master.fx0.feedback", 0.9, 1000)
	var tail := m.render(SR / 2)
	var peak := 0.0
	for i in range(SR / 4, SR / 4 + SR / 10):
		peak = maxf(peak, absf(tail[i].x))
	check("a master tail made longer by a change is not cut off", peak > 0.02, "peak %f" % peak)

# --- Tails under a ramp -------------------------------------------------------------

# A master echo whose feedback ramps up after the note: the ramped render must equal
# one that steps the value on every grid frame, to the end of the tail. Every step
# measures the tail; a ramp measures it now and then.
func echo_sound(effect: SynthAudioEffect) -> VASynthConfiguration:
	effect.get_parameter("feedback").base_value = 0.0
	return patch([], [effect])

func short_delay() -> DelayEffect:
	var d := DelayEffect.new()
	d.delay_time_parameter.base_value = 0.05
	return d

func short_taps() -> MultiTapDelay:
	var d := MultiTapDelay.new()
	d.get_parameter("base_delay").base_value = 0.05
	return d

func render_in(m: SynthOfflineMixer, frames: int, size: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(m.render(mini(size, frames - out.size())))
	return out

func last_sound(a: PackedVector2Array) -> int:
	for i in range(a.size() - 1, -1, -1):
		if a[i] != Vector2.ZERO:
			return i
	return -1

func test_master_tails() -> void:
	var start := 1000
	for kind: Array in [["delay", short_delay], ["multi-tap delay", short_taps]]:
		# A ramp that goes on past the tail, and one that ends inside it.
		for length: int in [SR, 6001]:
			var frames := SR * 3 / 2
			var sound := echo_sound(kind[1].call())
			var ramped := mixer_for(sound)
			var stepped := mixer_for(echo_sound(kind[1].call()))
			for m: SynthOfflineMixer in [ramped, stepped]:
				m.schedule_note(0, 69.0, 1.0, 0, 2000)
			ramped.schedule_parameter_ramp(0, "master.fx0.feedback", 0.9, start, length)
			var f := start
			while f < mini(start + length, frames):
				stepped.schedule_parameter(0, "master.fx0.feedback", ramp_value(f, 0.0, 0.9, start, length), f)
				f += GRID
			if start + length < frames:
				stepped.schedule_parameter(0, "master.fx0.feedback", 0.9, start + length)
			var out := ramped.render(frames)
			var reference := stepped.render(frames)
			var at := differs(out, reference)
			check("%s, ramp of %d: the master tail is never cut short" % [kind[0], length],
					at == -1 and last_sound(out) > SR / 5, "first difference at %d, sound up to %d and %d" % [at, last_sound(out), last_sound(reference)])
			for size: int in [7, 1000]:
				var m := mixer_for(echo_sound(kind[1].call()))
				m.schedule_note(0, 69.0, 1.0, 0, 2000)
				m.schedule_parameter_ramp(0, "master.fx0.feedback", 0.9, start, length)
				var pieces := render_in(m, frames, size)
				# The same samples. The count of the tail starts and stops on a block boundary,
				# so its very end can be two blocks apart: under 32 frames while
				# the master ramp runs, under two mixer blocks of 512 after it.
				var both := mini(last_sound(pieces), last_sound(out))
				var apart := absi(last_sound(pieces) - last_sound(out))
				check("%s, ramp of %d: the same tail %d frames at a time" % [kind[0], length, size],
						differs(pieces.slice(0, both), out.slice(0, both)) == -1 and apart < 2 * (GRID if start + length > both else 512),
						"ends %d apart at %d" % [apart, both])

	# A step ends the ramp while it rises: the tail is as long as the ramp had made it.
	for kind: Array in [["delay", short_delay], ["multi-tap delay", short_taps]]:
		var cut := 6100
		var ramped := mixer_for(echo_sound(kind[1].call()))
		var stepped := mixer_for(echo_sound(kind[1].call()))
		for m: SynthOfflineMixer in [ramped, stepped]:
			m.schedule_note(0, 69.0, 1.0, 0, 2000)
		ramped.schedule_parameter_ramp(0, "master.fx0.feedback", 0.9, start, 8000)
		for f in range(start, cut, GRID):
			stepped.schedule_parameter(0, "master.fx0.feedback", ramp_value(f, 0.0, 0.9, start, 8000), f)
		for m: SynthOfflineMixer in [ramped, stepped]:
			m.schedule_parameter(0, "master.fx0.feedback", 0.5, cut)
		var out := ramped.render(SR)
		var reference := stepped.render(SR)
		var at := differs(out, reference)
		check("%s: a step down during a rising ramp keeps the tail it had" % kind[0], at == -1 and last_sound(out) == last_sound(reference),
				"first difference at %d, sound up to %d and %d" % [at, last_sound(out), last_sound(reference)])

	# Two ramps against each other: the tail is longest half way, while the note is still on.
	var both: Array[SynthOfflineMixer] = []
	for i in 2:
		var echo := short_delay()
		echo.delay_time_parameter.base_value = 0.5
		both.append(mixer_for(echo_sound(echo)))
		both[i].schedule_note(0, 69.0, 1.0, 0, SR * 6 / 5)
	both[0].schedule_parameter_ramp(0, "master.fx0.delay_time", 0.02, start, SR)
	both[0].schedule_parameter_ramp(0, "master.fx0.feedback", 0.9, start, SR)
	var f := start
	while f <= start + SR:
		both[1].schedule_parameter(0, "master.fx0.delay_time", ramp_value(f, 0.5, 0.02, start, SR), f)
		both[1].schedule_parameter(0, "master.fx0.feedback", ramp_value(f, 0.0, 0.9, start, SR), f)
		f = mini(f + GRID, start + SR) if f < start + SR else f + GRID
	var ends: Array[int] = []
	for m: SynthOfflineMixer in both:
		ends.append(last_sound(m.render(SR * 5)))
	check("opposed ramps: the tail keeps its longest length", absi(ends[0] - ends[1]) < 600 and ends[1] > SR * 2,
			"sound up to %d and %d" % [ends[0], ends[1]])

func tail_mixer() -> SynthOfflineMixer:
	var taps := short_taps()
	var wobble := ModulatedParameter.new()
	wobble.base_value = 0.5
	wobble.mod_amount = 0.5
	wobble.mod_max = 1.0
	wobble.source = LFO.new()
	taps.mix_parameter = wobble # A level that can close: silence alone ends nothing
	taps.get_parameter("feedback").base_value = 0.1
	var echo := short_delay()
	echo.feedback_parameter.base_value = 0.1
	var m := mixer_for(patch([taps], [echo]), 2)
	m.schedule_note(0, 57.0, 1.0, 0, 1500)
	m.schedule_note(0, 69.0, 1.0, 700, 3000)
	m.schedule_parameter_ramp(0, "fx0.feedback", 0.7, 2000, 30000)
	m.schedule_parameter_ramp(0, "master.fx0.feedback", 0.8, 2005, 20011)
	return m

func test_tail_block_sizes() -> void:
	var frames := SR * 3
	var whole := tail_mixer().render(frames)
	for size: int in [7, 100, 1000]:
		var out := render_in(tail_mixer(), frames, size)
		var at := differs(out, whole)
		check("tails under ramps, %d frames at a time" % size, at == -1 and last_sound(out) == last_sound(whole),
				"first difference at %d, ends %d and %d" % [at, last_sound(out), last_sound(whole)])

# A voice echo that gets longer while it rings out: the limit of the ring-out follows.
func test_ring_limit() -> void:
	var echo := DelayEffect.new()
	echo.delay_time_parameter.base_value = 1.0
	echo.feedback_parameter.base_value = 0.0
	var m := mixer_for(patch([echo]), 1)
	m.schedule_note(0, 69.0, 1.0, 0, 4000)
	m.schedule_parameter_ramp(0, "fx0.feedback", 0.9, 4000, SR)
	var out := m.render(SR * 10)
	var peak := 0.0
	for i in range(SR * 9, SR * 10):
		peak = maxf(peak, absf(out[i].x))
	check("a voice echo made longer while it rings is not cut at the old limit", peak > 0.02, "peak %f after 9 s" % peak)

# --- More on ramps and names ----------------------------------------------------------

func test_ramp_details() -> void:
	# A new ramp is for all voices: one that had a note's control joins it, from its own value.
	var m := mixer_for(patch([gain_effect(0.2)]), 1)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 100, 20000)
	m.schedule_note(0, 69.0, 1.0, 100, -1, {"fx0.output_gain": 0.3})
	m.schedule_parameter_ramp(0, "fx0.output_gain", 0.9, 4004, 3000)
	var off := first_off(m.render(9000), unit([[69.0, 100, -1]], 9000, 1),
			func(i: int) -> float: return 0.3 if i < 4004 else ramp_value(i, 0.3, 0.9, 4004, 3000))
	check("a new ramp takes a voice with its own control along", off == -1, "first difference at %d" % off)

	# The 17th voice has a control: the first stays on the ramp.
	m = mixer_for(patch([gain_effect(0.2)]), 20)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 100, 20000)
	m.schedule_note(0, 57.0, 1.0, 100, -1)
	for i in 15:
		m.schedule_note(0, 60.0, 0.0, 200 + i, -1)
	m.schedule_note(0, 69.0, 1.0, 3000, -1, {"fx0.output_gain": 0.5})
	var out := m.render(9000)
	var first := unit([[57.0, 100, -1]], 9000, 1)
	var second := unit([[69.0, 3000, -1]], 9000, 1)
	var worst := 0.0
	for i in 9000:
		worst = maxf(worst, absf(out[i].x - first[i].x * ramp_value(i, 0.2, 1.0, 100, 20000) - second[i].x * 0.5))
	check("a control on the 17th voice leaves the first on the ramp", worst < TOLERANCE, "worst %f" % worst)

	# A second ramp starts off the grid: the first one's steps stay where they were.
	m = mixer_for(patch([gain_effect(0.2)]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 1000, 3000)
	m.schedule_parameter_ramp(0, "pitch", 0.0, 1005, 4000) # Moves nothing
	off = first_off(m.render(6000), unit([[69.0, 0, -1]], 6000), func(i: int) -> float: return ramp_value(i, 0.2, 1.0, 1000, 3000))
	check("another ramp does not move the grid", off == -1, "first difference at %d" % off)

	# Lengths past 32 bits are very long ramps, not short or negative ones.
	for length: int in [3000000000, 4294967301, 1 << 62]:
		m = note_mixer()
		m.schedule_parameter_ramp(0, "fx0.output_gain", 1.0, 0, length)
		off = first_off(m.render(3000), unit([[69.0, 0, -1]], 3000), func(_i: int) -> float: return 0.2, 0)
		check("a ramp of %d frames does not wrap" % length, off == -1, "first difference at %d" % off)

	# set_parameter("master....") is what a later chain starts from, and numbers the
	# effects like the chain that plays: empty entries do not count.
	var sound := patch([], [gain_effect(0.5)])
	sound.master_effect_chain.effects = [null, sound.master_effect_chain.effects[0]]
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	player.set_parameter("master.fx0.output_gain", 0.7)
	var kept: float = sound.master_effect_chain.effects[1].get_parameter("output_gain").base_value
	check("set_parameter keeps a master value in the configuration", is_equal_approx(kept, 0.7), str(kept))
	check("empty master entries have no number", player.has_parameter("master.fx0.output_gain")
			and not player.has_parameter("master.fx1.output_gain"), "")
	player.free()

# --- Cues --------------------------------------------------------------------------

class StepsOnly extends CueSink:
	var values: Array = []
	func param(_track: String, _name: String, value: float, frame: int) -> void:
		values.append([value, frame])

func test_cue_binds() -> void:
	var parsed: Dictionary = ParserScript.parse("""param q 0..1 = 0
state a:
  s("pad")
bind pad.lpf <- q 400..4000
""")
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0)
	var c2f := func(c: float) -> int: return roundi(c * SR)
	var recording := RecordingScript.new()
	var steps := StepsOnly.new()
	for sink: CueSink in [recording, steps]:
		var conductor = ConductorScript.new(compiled, CatalogScript.load_default(), sink, c2f, {"a": PackedStringArray(["pad"])})
		conductor.start()
		conductor.process_window(0.0, 0.5)
		conductor.set_param("q", 1.0)
		conductor.process_window(0.5, 0.75)
		conductor.process_window(0.75, 1.0)
		conductor.set_param("q", 0.5)
		conductor.process_window(1.0, 1.25)
	var sent: Array = recording.of_type("param")
	check("cue: three values for three changes", sent.size() == 3, str(sent))
	if sent.size() == 3:
		check("cue: the first value is set at once", not sent[0].has("ramp_frames") and is_equal_approx(sent[0]["value"], 400.0), str(sent[0]))
		check("cue: a change glides over its window", is_equal_approx(sent[1]["value"], 4000.0) and sent[1]["frame"] == SR / 2
				and sent[1].get("ramp_frames", -1) == SR / 4 and is_equal_approx(sent[2]["value"], 2200.0) and sent[2].get("ramp_frames", -1) == SR / 4, str(sent))
	check("cue: a sink without param_ramp() gets steps", steps.values.size() == 3 and is_equal_approx(steps.values[1][0], 4000.0)
			and steps.values[1][1] == SR / 2, str(steps.values))

# --- Live --------------------------------------------------------------------------

var capture := AudioEffectCapture.new()
var captured := PackedVector2Array()
var player: AudioSynthPlayer
var step := 0
var wall := 0.0
var start := 0
var expected: PackedVector2Array
var context: SynthNoteContext

# The schedule both sinks get: two notes, and ramps and steps of voice and master
# parameters, the second ramp while the first runs.
func live_events() -> Array:
	return [
		[0, "note", 45.0, 30000],
		[1001, "ramp", "fx0.cutoff", 5000.0, 9000],
		[2000, "ramp", "master.fx0.output_gain", 1.0, 4000],
		[5003, "note", 57.0, 20000],
		[6000, "ramp", "fx0.cutoff", 700.0, 3001],
		[12000, "param", "master.fx0.output_gain", 0.4],
		[14000, "ramp", "pitch", 5.0, 5000],
		[20000, "ramp", "pitch", -2.0, 100],
	]

func live_sound() -> VASynthConfiguration:
	var f := LowPassFilter.new()
	f.cutoff_parameter.base_value = 400.0
	var c := patch([f], [gain_effect(0.3)], 3)
	c.output_bus = "Capture"
	return c

func send(sink: CueSink, e: Array) -> void:
	match e[1]:
		"note":
			sink.note("g/x", e[2], 1.0, e[0], e[3], {})
		"ramp":
			sink.param_ramp("g/x", e[2], e[3], e[0], e[4])
		"param":
			sink.param("g/x", e[2], e[3], e[0])

var live_sink: CueLiveSink

func expect_offline() -> void:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var sink := OfflineSinkScript.new(m)
	sink.register_track("g", "x", m.add_track(live_sound(), 4))
	for e: Array in live_events():
		send(sink, e)
	expected = m.render(SR)

func compare_live(label: String) -> void:
	# The capture starts at an arbitrary point: both from their first sound on.
	var a := 0
	while a < captured.size() and captured[a] == Vector2.ZERO:
		a += 1
	var b := 0
	while b < expected.size() and expected[b] == Vector2.ZERO:
		b += 1
	var count := mini(captured.size() - a, expected.size() - b)
	var worst := 0.0
	for i in count:
		worst = maxf(worst, absf(captured[a + i].x - expected[b + i].x))
	check("cue sinks: live equals offline, " + label, int(AudioServer.get_mix_rate()) == SR and count > SR / 2 and worst < 1.0e-4,
			"%d samples, differs by %f" % [count, worst])

func held_patch(gain: float, master: Array = []) -> VASynthConfiguration:
	var c := patch([gain_effect(gain)], master)
	c.output_bus = "Capture"
	return c

func new_player(sound: VASynthConfiguration, polyphony := 4) -> AudioSynthPlayer:
	var p := AudioSynthPlayer.new()
	p.polyphony = polyphony
	p.configuration = sound
	root.add_child(p)
	return p

var full := 0.0 # The peak of the probe at gain 1

# The level of the last 50 ms captured: the gain that would give it.
func level() -> float:
	var peak := 0.0
	for i in range(maxi(0, captured.size() - SR / 20), captured.size()):
		peak = maxf(peak, absf(captured[i].x))
	return peak / full

func next_step() -> void:
	step += 1
	wall = 0.0
	captured = PackedVector2Array()

# --- set_parameter() while nothing plays -----------------------------------------------

# An older change that the mixer has not applied yet must not undo set_parameter().
var held_cases: Array = []
var held_case := 0
var held_phase := 0

func make_held_cases() -> void:
	for how: String in ["paused", "paused in one frame", "tree paused", "stopped"]:
		for change: String in ["ramp", "step", "running ramp"]:
			for target: String in ["fx0.output_gain", "master.fx0.output_gain"]:
				held_cases.append([how, change, target])

func set_held(how: String, on: bool) -> void:
	if how == "tree paused":
		paused = on
	elif how == "stopped":
		if on:
			player.stop()
	else:
		player.stream_paused = on

# A change to 0.1 (due now) or a long ramp towards it, then set_parameter(0.7).
# What the probes' gains sound like, from an offline render: the peak over the unit probe's.
func level_of(voice_gain: float, master_gain: float) -> float:
	var m := mixer_for(held_patch(voice_gain, [gain_effect(master_gain)]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	var peak := 0.0
	for v: Vector2 in m.render(2000):
		peak = maxf(peak, absf(v.x))
	return peak / full

func run_held_case() -> bool:
	var how: String = held_cases[held_case][0]
	var change: String = held_cases[held_case][1]
	var target: String = held_cases[held_case][2]
	var label := "%s, %s of %s" % [how, change, target]
	if player == null:
		player = new_player(held_patch(0.5, [gain_effect(1.0)]))
		held_phase = 0
	match held_phase:
		0:
			if player.get_mixed_frames() > 0:
				context = player.schedule_note(69, 1.0, 0, -1)
				if change == "running ramp":
					player.schedule_parameter_ramp(target, 0.1, player.get_mixed_frames(), SR * 30)
				wall = 0.0
				held_phase = 1
		1:
			if wall > 0.1:
				var at_once := how == "paused in one frame" or how == "stopped"
				if at_once:
					AudioServer.lock() # Nothing is mixed between the calls.
				else:
					set_held(how, true)
				var now := player.get_mixed_frames()
				if change == "ramp":
					player.schedule_parameter_ramp(target, 0.1, now, 4410)
				elif change == "step":
					player.schedule_parameter(target, 0.1, now)
				if at_once:
					set_held(how, true)
					player.set_parameter(target, 0.7)
					AudioServer.unlock()
				held_phase = 2
				wall = 0.0
		2:
			if wall > 0.1:
				if how == "paused" or how == "tree paused":
					player.set_parameter(target, 0.7)
				held_phase = 3
				wall = 0.0
		3:
			# A stopped player gives up its playback after a while.
			if wall > (0.5 if how == "stopped" else 0.05):
				if how == "stopped":
					context = player.schedule_note(69, 1.0, 0, -1)
				else:
					set_held(how, false)
				held_phase = 4
				wall = 0.0
				captured = PackedVector2Array()
		4:
			if wall > 0.4:
				var want := level_of(0.7, 1.0) if target.begins_with("fx0") else level_of(0.5, 0.7)
				check("set_parameter wins: " + label, absf(level() - want) < 0.01, "level %f, want %f" % [level(), want])
				player.free()
				player = null
				context = null
				held_case += 1
	return held_case >= held_cases.size()

# Notes, note-offs and later changes that wait out a pause, and two threads setting values.
var second: SynthNoteContext

func run_waiting_events() -> bool:
	if player == null:
		player = new_player(held_patch(0.5, [gain_effect(1.0)]))
		held_phase = 0
	match held_phase:
		0:
			if player.get_mixed_frames() > 0:
				context = player.schedule_note(57, 1.0, 0, -1)
				wall = 0.0
				held_phase = 1
		1:
			if wall > 0.1:
				player.stream_paused = true
				wall = 0.0
				held_phase = 2
		2:
			if wall > 0.1:
				var now := player.get_mixed_frames()
				var late := player.get_late_event_count()
				second = player.schedule_note(69, 1.0, now, -1)
				player.play_note_off_context(context)
				player.schedule_parameter("fx0.output_gain", 0.2, now + SR / 2)
				player.schedule_parameter_ramp("master.fx0.output_gain", 0.5, now + SR / 2, 4294967301 - SR)
				var threads: Array[Thread] = []
				for name: String in ["fx0.output_gain", "master.fx0.output_gain"]:
					var thread := Thread.new()
					thread.start(func() -> void:
						for i in 200:
							player.set_parameter(name, 0.3))
					threads.append(thread)
				for thread in threads:
					thread.wait_to_finish()
				player.set_parameter("fx0.output_gain", 0.7)
				player.set_parameter("master.fx0.output_gain", 1.0)
				check("events due in a pause are not late", player.get_late_event_count() == late and player.get_stolen_note_count() == 0,
						"%d late, %d stolen" % [player.get_late_event_count() - late, player.get_stolen_note_count()])
				player.stream_paused = false
				wall = 0.0
				captured = PackedVector2Array()
				held_phase = 3
		3:
			if wall > 0.3:
				check("a note-off and a note that waited out a pause", context.is_note_finished() and second.is_note_on(),
						"%s, %s" % [context.get_note_state_name(), second.get_note_state_name()])
				check("set_parameter before the frame of a later change", absf(level() - level_of(0.7, 1.0)) < 0.01, "level %f" % level())
				wall = 0.0
				held_phase = 4
		4:
			if wall > 0.6:
				# The step, at its frame; the very long ramp hardly moves.
				check("a change for a later frame still applies", absf(level() - level_of(0.2, 1.0)) < 0.01, "level %f" % level())
				player.free()
				player = null
				context = null
				second = null
				return true
	return false

# A longer master echo set in the pause in which the chain was replaced.
func echo_patch() -> VASynthConfiguration:
	var echo := short_delay()
	echo.feedback_parameter.base_value = 0.0
	var c := patch([], [echo])
	c.output_bus = "Capture"
	return c

func run_replaced_chain() -> bool:
	if player == null:
		player = new_player(echo_patch())
		held_phase = 0
	match held_phase:
		0:
			if player.get_mixed_frames() > 0:
				player.stream_paused = true
				wall = 0.0
				held_phase = 1
		1:
			if wall > 0.1:
				player.configuration = echo_patch()
				player.set_parameter("master.fx0.feedback", 0.9)
				var now := player.get_mixed_frames()
				context = player.schedule_note(69, 1.0, now, now + 2000)
				player.stream_paused = false
				captured = PackedVector2Array()
				wall = 0.0
				held_phase = 2
		2:
			if captured.size() > SR / 2:
				var a := 0
				while a < captured.size() and captured[a] == Vector2.ZERO:
					a += 1
				var peak := 0.0
				for i in range(a + SR / 4, mini(a + SR / 4 + SR / 10, captured.size())):
					peak = maxf(peak, absf(captured[i].x))
				check("a longer echo on a chain replaced in the same pause is heard", peak > 0.02, "peak %f" % peak)
				player.free()
				player = null
				context = null
				return true
	return false

func finish() -> bool:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true

func _initialize() -> void:
	test_shape()
	test_meeting_changes()
	test_block_sizes()
	test_noise()
	test_full_table()
	test_notes_during_ramps()
	test_names()
	test_master_tails()
	test_tail_block_sizes()
	test_ring_limit()
	test_ramp_details()
	test_cue_binds()
	make_held_cases()
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Capture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)
	expect_offline()
	for v: Vector2 in unit([[69.0, 0, -1]], 2000):
		full = maxf(full, absf(v.x))

func _process(delta: float) -> bool:
	wall += delta
	if wall > 15.0:
		check("live step finished in time", false, "step %d" % step)
		return finish()
	captured.append_array(capture.get_buffer(capture.get_frames_available()))
	match step:
		0, 1: # All at once, then 0.1 s ahead of time.
			if player == null:
				player = new_player(live_sound())
				live_sink = LiveSinkScript.new()
				live_sink.register_player("g", "x", player)
				start = -1
			elif start < 0 and player.get_mixed_frames() > 0:
				AudioServer.lock()
				player.restart_stream()
				AudioServer.unlock()
				start = 512 * 40 # On the block grid, as an offline render's frame 0 is.
				live_sink.origin_frame = start
				capture.clear_buffer()
				captured = PackedVector2Array()
				set_meta("next", 0)
			elif start >= 0:
				var events := live_events()
				var lead := 1 << 30 if step == 0 else 4410
				var at: int = get_meta("next")
				while at < events.size() and start + events[at][0] < player.get_mixed_frames() + lead:
					send(live_sink, events[at])
					at += 1
				set_meta("next", at)
				if player.get_mixed_frames() > start + SR + 4096:
					compare_live("all at once" if step == 0 else "0.1 s ahead")
					check("no late events live", player.get_late_event_count() == 0, str(player.get_late_event_count()))
					player.free()
					player = null
					next_step()
		2: # One event for all voices.
			if player == null:
				player = new_player(held_patch(0.2, [gain_effect(1.0)]), 32)
			elif player.get_mixed_frames() > 0:
				var far := player.get_mixed_frames() + 100 * SR
				AudioServer.lock()
				for name: String in ["fx0.output_gain", "master.fx0.output_gain"]:
					var free := player.get_free_event_slots()
					player.schedule_parameter(name, 0.5, far)
					player.schedule_parameter_ramp(name, 0.5, far, 100)
					check("32 voices: a change and a ramp of %s take a place each" % name, free - player.get_free_event_slots() == 2,
							str(free - player.get_free_event_slots()))
				AudioServer.unlock()
				player.free()
				player = null
				next_step()
		3, 6: # stop() and restart_stream() during a ramp: it arrives.
			if player == null:
				player = new_player(held_patch(0.2))
			elif context == null and player.get_mixed_frames() > 0:
				var now := player.get_mixed_frames()
				context = player.schedule_note(69, 1.0, now, -1)
				player.schedule_parameter_ramp("fx0.output_gain", 0.9, now, SR * 30)
				wall = 0.0
			elif context != null and not has_meta("stopped") and wall > 0.2:
				check("a ramp is under way", level() < 0.4, "level %f" % level())
				if step == 3:
					player.stop()
				else:
					player.restart_stream()
				set_meta("stopped", true)
				wall = 0.0
			elif has_meta("stopped") and wall > 0.3 and not has_meta("again"):
				check("the note is over", context.is_note_finished(), context.get_note_state_name())
				player.schedule_note(69, 1.0, 0, -1)
				set_meta("again", true)
				captured = PackedVector2Array()
				wall = 0.0
			elif has_meta("again") and wall > 0.3:
				check("after %s the ramp has arrived" % ("stop()" if step == 3 else "restart_stream()"), absf(level() - 0.9) < 0.02, "level %f" % level())
				player.free()
				player = null
				context = null
				remove_meta("stopped")
				remove_meta("again")
				next_step()
		4: # A pause holds the ramp.
			if player == null:
				player = new_player(held_patch(0.1))
			elif context == null and player.get_mixed_frames() > 0:
				var now := player.get_mixed_frames()
				context = player.schedule_note(69, 1.0, now, -1)
				player.schedule_parameter_ramp("fx0.output_gain", 0.9, now, SR)
				wall = 0.0
			elif context != null and not has_meta("paused") and wall > 0.3:
				player.stream_paused = true
				set_meta("paused", level())
				wall = 0.0
			elif has_meta("paused") and player.stream_paused and wall > 1.5:
				player.stream_paused = false
				captured = PackedVector2Array()
				wall = 0.0
				set_meta("resumed", true)
			elif has_meta("resumed") and captured.size() >= SR / 10 and not has_meta("checked"):
				set_meta("checked", true)
				var before: float = get_meta("paused")
				check("a pause holds the ramp", level() < before + 0.35 and level() < 0.75, "%f before the pause, %f after it" % [before, level()])
			elif has_meta("checked") and wall > 1.3:
				check("and the ramp ends after it", absf(level() - 0.9) < 0.02, "level %f" % level())
				player.free()
				player = null
				context = null
				for key: String in ["paused", "resumed", "checked"]:
					remove_meta(key)
				next_step()
		5: # New voices and a new master chain during a ramp start from the configuration.
			if player == null:
				player = new_player(held_patch(0.5, [gain_effect(1.0)]))
			elif context == null and player.get_mixed_frames() > 0:
				var now := player.get_mixed_frames()
				context = player.schedule_note(69, 1.0, now, -1)
				player.schedule_parameter_ramp("fx0.output_gain", 1.0, now, SR * 2)
				player.schedule_parameter_ramp("master.fx0.output_gain", 0.0, now, SR * 2)
				player.schedule_parameter("master.fx0.output_gain", 0.0, now + SR / 2)
				wall = 0.0
			elif context != null and not has_meta("changed") and wall > 0.2:
				player.configuration = held_patch(0.3, [gain_effect(0.8)])
				player.schedule_note(69, 1.0, 0, -1)
				set_meta("changed", true)
				wall = 0.0
			elif has_meta("changed") and wall > 1.0:
				# What the new sound does by itself, with nothing scheduled.
				var m := mixer_for(held_patch(0.3, [gain_effect(0.8)]))
				m.schedule_note(0, 69.0, 1.0, 0, -1)
				var want := 0.0
				for v: Vector2 in m.render(2000):
					want = maxf(want, absf(v.x) / full)
				check("new voices and a new master chain keep their own values", absf(level() - want) < 0.01, "level %f, want %f" % [level(), want])
				player.free()
				player = null
				context = null
				remove_meta("changed")
				next_step()
		7: # A replaced master chain's ramps, running or waiting, take no places afterwards.
			if player == null:
				player = new_player(many_filters())
			elif not has_meta("changed") and player.get_mixed_frames() > 0:
				var now := player.get_mixed_frames()
				var names := many_names()
				for i in 64:
					player.schedule_parameter_ramp(names[i], 0.5, now if i < 32 else now + SR / 5, SR * 30)
				set_meta("changed", false)
				wall = 0.0
			elif has_meta("changed") and not get_meta("changed") and wall > 0.1:
				player.configuration = many_filters()
				set_meta("changed", true)
				wall = 0.0
			elif has_meta("changed") and get_meta("changed") and wall > 0.4 and not has_meta("again"):
				var names := many_names()
				for i in 64:
					player.schedule_parameter_ramp(names[i], 0.5, player.get_mixed_frames(), SR * 30)
				set_meta("again", true)
				wall = 0.0
			elif has_meta("again") and wall > 0.2:
				check("ramps of a replaced master chain are forgotten", player.get_ramp_overflow_count() == 0, "%d overflows" % player.get_ramp_overflow_count())
				player.schedule_parameter_ramp(many_names()[64], 0.5, player.get_mixed_frames(), SR)
				set_meta("over", true)
				remove_meta("again")
				remove_meta("changed")
				next_step()
		8:
			if wall > 0.2:
				check("a player counts the ramps that find the table full", player.get_ramp_overflow_count() == 1, str(player.get_ramp_overflow_count()))
				player.free()
				player = null
				next_step()
		9:
			if run_held_case():
				next_step()
		10:
			if run_waiting_events():
				next_step()
		11:
			if run_replaced_chain():
				next_step()
		12:
			return finish()
	return false
