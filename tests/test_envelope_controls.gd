extends SceneTree
# Envelope, modulation and pan controls: the names that reach inside a parameter, what a note's
# own value does to the next one, the cue catalog's mappings and the validator's warning. The
# sound is measured: a square wave far below hearing is the envelope itself, sample by sample.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_envelope_controls.gd

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

const SR := 44100
const NOTE := 12.0 # 16 Hz: a step only every 1349 samples
const LEVEL := 0.5 # The velocity, and so the envelope's height
const SQUARE := 1
const SINE := 0
const PATCH_PATH := "res://.godot/envelope_controls_test_patch.tres"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

# --- Sounds -------------------------------------------------------------------------

func param(base: float, source: ModulationSource = null, amount := 0.0, mode := 0, low := 0.0, high := 1.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = base
	p.source = source
	p.mod_amount = amount
	p.mod_type = mode
	return p

func envelope(attack := 0.002, decay := 0.1, sustain := 1.0, release := 0.05) -> ADSR:
	var adsr := ADSR.new()
	adsr.attack = attack
	adsr.decay = decay
	adsr.sustain_level = sustain
	adsr.release = release
	return adsr

# A square wave whose absolute value is the amplitude.
func probe(source: ModulationSource, amount := 1.0, mode := 2, base := 0.0) -> VASynthConfiguration:
	var c := VASynthConfiguration.new()
	c.bottom_waveform = SQUARE
	c.middle_waveform = SQUARE
	c.top_waveform = SQUARE
	c.waveform_modulation = param(0.0)
	c.amplitude_modulation = param(base, source, amount, mode)
	c.pitch_modulation = param(0.0, null, 0.0, 0, -24.0, 24.0)
	c.pulse_width_modulation = param(0.5)
	c.mod_update_rate = 1
	c.reset_phase_on_note = true
	return c

func mixer_for(config: SynthConfiguration, polyphony := 4) -> SynthOfflineMixer:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(config, polyphony)
	return m

func frames(seconds: float) -> int:
	return roundi(seconds * SR)

# One note with controls, rendered for `total` seconds.
func one(config: SynthConfiguration, controls: Dictionary, off: float, total: float, velocity := LEVEL) -> PackedVector2Array:
	var m := mixer_for(config)
	m.schedule_note(0, NOTE, velocity, 0, -1 if off < 0.0 else frames(off), controls)
	return m.render(frames(total))

# --- Measuring ----------------------------------------------------------------------

# The level around sample i, over the dip of a step of the square.
func level_at(s: PackedVector2Array, i: int) -> float:
	var peak := 0.0
	for j in range(maxi(0, i - 4), mini(s.size(), i + 5)):
		peak = maxf(peak, absf(s[j].x))
	return peak

# Seconds at which the level first rises to `level`.
func rises_to(s: PackedVector2Array, level: float, from := 0.0) -> float:
	for i in range(frames(from), s.size()):
		if absf(s[i].x) >= level:
			return float(i) / SR
	return -1.0

# Seconds at which the level is below `level` for good.
func falls_below(s: PackedVector2Array, level: float) -> float:
	for i in range(s.size() - 1, -1, -1):
		if absf(s[i].x) >= level:
			return float(i + 1) / SR
	return 0.0

# The largest change of level from one sample to the next, the square's own steps left out.
func largest_step(s: PackedVector2Array, from := 0.005, to := -1.0) -> float:
	var worst := 0.0
	var last := s.size() - 4 if to < 0.0 else frames(to)
	for i in range(frames(from), last):
		var edge := false
		for j in range(i - 3, i + 3):
			edge = edge or signf(s[j].x) * signf(s[j + 1].x) < 0.0
		if not edge:
			worst = maxf(worst, absf(absf(s[i + 1].x) - absf(s[i].x)))
	return worst

func near(value: float, wanted: float, share := 0.03) -> bool:
	return absf(value - wanted) <= wanted * share

# The first sample at which two renders differ by more than `tolerance`, or -1.
func first_difference(a: PackedVector2Array, b: PackedVector2Array, from := 0, to := -1, tolerance := 0.0) -> int:
	for i in range(from, a.size() if to < 0 else to):
		if absf(a[i].x - b[i].x) > tolerance or absf(a[i].y - b[i].y) > tolerance:
			return i
	return -1

# --- Times --------------------------------------------------------------------------

func test_times() -> void:
	var sound := probe(envelope(0.002, 0.1, 0.0, 0.05))
	for wanted: float in [0.1, 0.4, 1.5]:
		var controls := {} if wanted == 0.1 else {"amplitude.source.decay": wanted}
		var s := one(sound, controls, -1.0, wanted + 0.3)
		var half := falls_below(s, LEVEL * 0.5) - 0.002
		var end := falls_below(s, LEVEL * 0.02) - 0.002
		check("decay of %s s" % wanted, near(half, wanted * 0.5) and near(end, wanted * 0.98), "half after %f s, over after %f s" % [half, end])
	sound = probe(envelope(0.002, 0.1, 1.0, 0.05))
	for wanted: float in [0.05, 0.3, 1.2]:
		var s := one(sound, {"amplitude.source.attack": wanted}, -1.0, wanted + 0.2)
		var half := rises_to(s, LEVEL * 0.5)
		var full := rises_to(s, LEVEL * 0.99)
		check("attack of %s s" % wanted, near(half, wanted * 0.5) and near(full, wanted * 0.99), "half after %f s, full after %f s" % [half, full])
		var released := one(sound, {"amplitude.source.release": wanted}, 0.2, wanted + 0.5)
		half = falls_below(released, LEVEL * 0.5) - 0.2
		var end := falls_below(released, LEVEL * 0.02) - 0.2
		check("release of %s s" % wanted, near(half, wanted * 0.5) and near(end, wanted * 0.98), "half after %f s, over after %f s" % [half, end])
	var held := one(sound, {"amplitude.source.decay": 0.1, "amplitude.source.sustain": 0.25}, -1.0, 0.4)
	check("sustain of a note", near(level_at(held, frames(0.3)), LEVEL * 0.25), "level %f" % level_at(held, frames(0.3)))

	# "ring": the decay is heard in full however short the note; "decay" is cut by the release.
	sound = probe(envelope(0.002, 0.1, 0.0, 0.05))
	var cut := one(sound, {"amplitude.source.decay": 0.6}, 0.02, 1.0)
	var rung := one(sound, {"amplitude.source.ring": 0.6}, 0.02, 1.0)
	check("a short note's decay is cut by its release", falls_below(cut, LEVEL * 0.02) < 0.08, "over after %f s" % falls_below(cut, LEVEL * 0.02))
	check("a ringing decay is heard in full", near(falls_below(rung, LEVEL * 0.5), 0.302) and near(falls_below(rung, LEVEL * 0.02), 0.59),
			"half after %f s, over after %f s" % [falls_below(rung, LEVEL * 0.5), falls_below(rung, LEVEL * 0.02)])
	var silent_after := rung.slice(frames(0.7))
	check("and the note ends", first_difference(silent_after, _zeros(silent_after.size())) == -1, "")

func _zeros(n: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(n)
	return out

# --- Changes under a note -----------------------------------------------------------

func changed(config: SynthConfiguration, name: String, value: float, at: float, off: float, total: float) -> PackedVector2Array:
	var m := mixer_for(config)
	m.schedule_note(0, NOTE, LEVEL, 0, -1 if off < 0.0 else frames(off))
	m.schedule_parameter(0, name, value, frames(at))
	return m.render(frames(total))

func test_no_steps() -> void:
	# Each stage, sped up and slowed down halfway: the level goes on from where it is.
	var s := changed(probe(envelope(0.4, 0.1, 1.0, 0.05)), "amplitude.source.attack", 1.2, 0.2, -1.0, 1.0)
	check("attack slowed under the note: no step", largest_step(s) < 0.002, "largest %f" % largest_step(s))
	check("attack slowed: the rest takes the new time", near(rises_to(s, LEVEL * 0.99), 0.2 + 0.49 * 1.2), "full after %f s" % rises_to(s, LEVEL * 0.99))
	s = changed(probe(envelope(0.4, 0.1, 1.0, 0.05)), "amplitude.source.attack", 0.1, 0.2, -1.0, 0.6)
	check("attack sped up: no step", largest_step(s) < 0.002 and near(rises_to(s, LEVEL * 0.99), 0.2 + 0.49 * 0.1),
			"largest %f, full after %f s" % [largest_step(s), rises_to(s, LEVEL * 0.99)])

	for wanted: float in [1.2, 0.1]:
		s = changed(probe(envelope(0.002, 0.4, 0.0, 0.05)), "amplitude.source.decay", wanted, 0.202, -1.0, 1.2)
		var end := falls_below(s, LEVEL * 0.02)
		check("decay to %s s under the note: no step" % wanted, largest_step(s) < 0.002, "largest %f" % largest_step(s))
		check("decay to %s s: the rest takes the new time" % wanted, near(end, 0.202 + 0.48 * wanted), "over after %f s" % end)
		s = changed(probe(envelope(0.002, 0.05, 1.0, 0.4)), "amplitude.source.release", wanted, 0.4, 0.2, 1.4)
		end = falls_below(s, LEVEL * 0.02)
		check("release to %s s under the note: no step" % wanted, largest_step(s) < 0.002, "largest %f" % largest_step(s))
		check("release to %s s: the rest takes the new time" % wanted, near(end, 0.4 + 0.48 * wanted), "over after %f s" % end)

	s = changed(probe(envelope(0.002, 0.05, 1.0, 0.05)), "amplitude.source.sustain", 0.3, 0.3, -1.0, 0.6)
	check("sustain changed under the note: no step", largest_step(s) < 0.003 and near(level_at(s, frames(0.5)), LEVEL * 0.3),
			"largest %f, level %f" % [largest_step(s), level_at(s, frames(0.5))])

	var back := mixer_for(probe(envelope(0.002, 0.05, 0.5, 0.05)))
	back.schedule_note(0, NOTE, LEVEL, 0, -1)
	for change: Array in [[0.9, 0.2], [0.5, 0.2 + 1.0 / SR], [0.1, 0.4]]:
		back.schedule_parameter(0, "amplitude.source.sustain", change[0], frames(change[1]))
	s = back.render(frames(0.5))
	check("sustain changed and back, then changed: no step", largest_step(s) < 0.003 and near(level_at(s, frames(0.45)), LEVEL * 0.1),
			"largest %f, level %f" % [largest_step(s), level_at(s, frames(0.45))])

	# An LFO as the amplitude: its speed changes, its phase does not jump.
	var lfo := LFO.new()
	lfo.rate = 2.0
	var sound := probe(lfo, 0.6, 0, 1.0)
	sound.amplitude_modulation.base_value = 0.5
	sound.amplitude_modulation.mod_amount = 0.4
	# Not at a time where both speeds happen to meet.
	s = changed(sound, "amplitude.source.rate", 7.0, 0.63, -1.0, 2.0)
	check("LFO rate changed under the note: no step", largest_step(s) < 0.002, "largest %f" % largest_step(s))
	var peaks := _peaks(s, 0.7)
	check("LFO rate changed: the new speed", peaks.size() >= 3 and near(peaks[2] - peaks[1], 1.0 / 7.0), str(peaks))
	var ramped := mixer_for(sound)
	ramped.schedule_note(0, NOTE, LEVEL, 0, -1)
	ramped.schedule_parameter_ramp(0, "amplitude.source.rate", 9.0, frames(0.3), frames(0.8))
	s = ramped.render(frames(2.0))
	check("LFO rate ramped: no step", largest_step(s) < 0.002, "largest %f" % largest_step(s))
	peaks = _peaks(s, 1.2)
	check("LFO rate ramped: arrives", peaks.size() >= 3 and near(peaks[2] - peaks[1], 1.0 / 9.0), str(peaks))

# Where the level is highest, from `from` seconds on.
func _peaks(s: PackedVector2Array, from: float) -> Array[float]:
	var out: Array[float] = []
	var high := 0.0
	for i in range(frames(from), s.size()):
		high = maxf(high, absf(s[i].x))
	var levels := PackedFloat32Array()
	levels.resize(s.size())
	for i in range(frames(from), s.size()):
		levels[i] = level_at(s, i)
	var inside := false
	var best := 0.0
	var at := 0
	for i in range(frames(from), s.size()):
		var v := levels[i]
		if v > high * 0.97:
			if not inside or v > best:
				best = v
				at = i
			inside = true
		elif inside and v < high * 0.8:
			out.append(float(at) / SR)
			inside = false
	return out

# --- Whose value it is --------------------------------------------------------------

func two_notes(config: SynthConfiguration, first: Dictionary, second: Dictionary, polyphony: int) -> PackedVector2Array:
	var m := mixer_for(config, polyphony)
	m.schedule_note(0, NOTE, LEVEL, 0, frames(0.2), first)
	m.schedule_note(0, NOTE, LEVEL, frames(0.6), frames(0.8), second)
	return m.render(frames(1.2))

func test_note_scope() -> void:
	var adsr := envelope(0.01, 0.05, 0.5, 0.1)
	var sound := probe(adsr)
	var plain := two_notes(sound, {}, {}, 1)
	var from := frames(0.6)
	for name: String in ["attack", "decay", "sustain", "release", "ring"]:
		var value := 0.3 if name != "sustain" else 0.9
		var own := two_notes(sound, {"amplitude.source." + name: value}, {}, 1)
		check("%s of a note: it has an effect" % name, first_difference(own, plain, 0, from) >= 0, "")
		check("%s of a note: the next on the voice is as ever" % name, first_difference(own, plain, from) == -1,
				"first difference at %d" % first_difference(own, plain, from))
	# A second note shorter than its attack and decay, which "ring" would play out.
	var short := func(first: Dictionary) -> PackedVector2Array:
		var m := mixer_for(sound, 1)
		m.schedule_note(0, NOTE, LEVEL, 0, frames(0.2), first)
		m.schedule_note(0, NOTE, LEVEL, frames(0.6), frames(0.62))
		return m.render(frames(1.0))
	var rang := first_difference(short.call({"amplitude.source.ring": 0.3}), short.call({}), from)
	check("ring of a note: a short next one does not ring", rang == -1, "first difference at %d" % rang)
	var halved := two_notes(sound, {"amplitude.amount": 0.5}, {}, 1)
	check("amount of a note", near(level_at(halved, frames(0.1)), level_at(plain, frames(0.1)) * 0.5), "%f" % level_at(halved, frames(0.1)))
	check("amount of a note: the next is as ever", first_difference(halved, plain, from) == -1, "")

	# Another voice at the same time: the two together are the two alone.
	var a := {"amplitude.source.attack": 0.2, "amplitude.source.release": 0.4}
	var both := mixer_for(sound)
	both.schedule_note(0, NOTE, 0.3, 0, frames(0.2), a)
	both.schedule_note(0, 19.0, 0.3, 0, frames(0.2))
	var mixed := both.render(frames(0.8))
	var alone_a := one(sound, a, 0.2, 0.8, 0.3)
	var alone_b := mixer_for(sound)
	alone_b.schedule_note(0, 19.0, 0.3, 0, frames(0.2))
	var b := alone_b.render(frames(0.8))
	var sum := PackedVector2Array()
	for i in alone_a.size():
		sum.append(alone_a[i] + b[i])
	check("a note's value does not reach another voice", first_difference(mixed, sum, 0, -1, 1.0e-6) == -1,
			"first difference at %d" % first_difference(mixed, sum, 0, -1, 1.0e-6))

	# A voice taken from a sounding note: nothing of that note's values is left.
	var taken := mixer_for(sound, 1)
	taken.schedule_note(0, NOTE, LEVEL, 0, -1, {"amplitude.source.sustain": 0.9, "amplitude.source.attack": 0.3, "amplitude.source.ring": 0.5})
	taken.schedule_note(0, NOTE, LEVEL, frames(0.2), frames(0.4))
	var stolen := taken.render(frames(0.7))
	var fresh := mixer_for(sound, 1)
	fresh.schedule_note(0, NOTE, LEVEL, frames(0.2), frames(0.4))
	var wanted := fresh.render(frames(0.7))
	var after := frames(0.21) # The stolen note's fade
	check("a stolen voice plays the new note as a fresh one", taken.get_stolen_note_count() == 1 and first_difference(stolen, wanted, after, -1, 1.0e-6) == -1,
			"first difference at %d" % first_difference(stolen, wanted, after, -1, 1.0e-6))

	# A change for all voices takes over from a note's own value, and lasts.
	var m := mixer_for(sound, 1)
	m.schedule_note(0, NOTE, LEVEL, 0, -1, {"amplitude.source.sustain": 0.9})
	m.schedule_parameter(0, "amplitude.source.sustain", 0.2, frames(0.3))
	m.schedule_note(0, NOTE, LEVEL, frames(0.6), -1)
	var s := m.render(frames(1.0))
	check("a change for all voices takes over", near(level_at(s, frames(0.2)), LEVEL * 0.9) and near(level_at(s, frames(0.45)), LEVEL * 0.2),
			"%f then %f" % [level_at(s, frames(0.2)), level_at(s, frames(0.45))])
	check("and later notes have it", near(level_at(s, frames(0.9)), LEVEL * 0.2), "%f" % level_at(s, frames(0.9)))

	# A ramp for all voices goes on under a note's own value.
	m = mixer_for(sound, 1)
	m.schedule_note(0, NOTE, LEVEL, 0, frames(0.5))
	m.schedule_parameter_ramp(0, "amplitude.source.sustain", 0.2, frames(0.1), frames(0.6))
	m.schedule_note(0, NOTE, LEVEL, frames(0.55), frames(0.65), {"amplitude.source.sustain": 1.0})
	m.schedule_note(0, NOTE, LEVEL, frames(0.9), -1)
	s = m.render(frames(1.2))
	check("a ramp of a field arrives under a note's own value", near(level_at(s, frames(0.64)), LEVEL) and near(level_at(s, frames(1.1)), LEVEL * 0.2),
			"%f then %f" % [level_at(s, frames(0.64)), level_at(s, frames(1.1))])

	check("the resource is as it was", is_equal_approx(adsr.attack, 0.01) and is_equal_approx(adsr.decay, 0.05) and is_equal_approx(adsr.sustain_level, 0.5)
			and is_equal_approx(adsr.release, 0.1) and is_equal_approx(sound.amplitude_modulation.mod_amount, 1.0),
			"%f %f %f %f %f" % [adsr.attack, adsr.decay, adsr.sustain_level, adsr.release, sound.amplitude_modulation.mod_amount])

# --- A note's own value and a ramp for all voices --------------------------------------

# One voice: a note, ramps of one name, and a later note without a control of its own.
# `ramps` holds [value, start, length] in seconds. `ramp_first` queues them ahead of the
# second note, which matters when both fall on one frame.
func ramped_notes(name: String, first: Dictionary, first_off: float, ramps: Array, second: float, ramp_first := true) -> PackedVector2Array:
	var m := mixer_for(probe(envelope(0.002, 0.05, 0.5, 0.02)), 1)
	m.schedule_note(0, NOTE, LEVEL, 0, -1 if first_off < 0.0 else frames(first_off), first)
	if not ramp_first:
		m.schedule_note(0, NOTE, LEVEL, frames(second), frames(second + 0.4))
	for r: Array in ramps:
		m.schedule_parameter_ramp(0, name, r[0], frames(r[1]), frames(r[2]))
	if ramp_first:
		m.schedule_note(0, NOTE, LEVEL, frames(second), frames(second + 0.4))
	return m.render(frames(second + 0.5))

func test_ramp_after_note_value() -> void:
	# Control, the first note's own value, the value every voice has.
	for case: Array in [["pan", 0.0, 0.5], ["amplitude.source.sustain", 0.9, 0.5], ["amplitude.amount", 0.4, 1.0], ["pitch.note", 12.0, 0.0]]:
		var name: String = case[0]
		var own := {name: case[1]}
		var all: float = case[2]
		var other := all * 0.6
		# Name, first note's end, ramps, start of the second note, ramp queued first.
		for way: Array in [
				["begins after the note has ended", 0.1, [[all, 1.0, 2.0]], 1.5, true],
				["moves, under the sounding note", -1.0, [[other, 0.1, 1.0]], 0.5, true],
				["takes over a ramp", -1.0, [[other, 0.1, 1.0], [all, 0.3, 1.0]], 0.5, true],
				["begins on the frame of the next note", -1.0, [[other, 0.5, 1.0]], 0.5, true],
				["is queued behind a note on its first frame", -1.0, [[other, 0.5, 1.0]], 0.5, false],
				["takes over a ramp on the frame of the next note", -1.0, [[other, 0.1, 1.0], [all, 0.5, 1.0]], 0.5, false],
				["ends on the frame of the next note", -1.0, [[other, 0.1, 0.4]], 0.5, true]]:
			var s := ramped_notes(name, own, way[1], way[2], way[3], way[4])
			var wanted := ramped_notes(name, {}, way[1], way[2], way[3], way[4])
			# Past the fade of the note that was cut off, and the pan glide from its
			# place, which takes longer to settle while a ramp moves the goal.
			var difference := first_difference(s, wanted, frames(way[3] + 0.1), -1, 1.0e-6)
			check("%s, a ramp %s: the next note has the shared value" % [name, way[0]], difference == -1, "first difference at %d" % difference)

	# The note that sounds still glides from its own value, also under a second ramp
	# that takes over one the note has not followed.
	var glide := ramped_notes("amplitude.source.sustain", {"amplitude.source.sustain": 0.9}, -1.0, [[0.2, 0.3, 0.5]], 1.0)
	check("a ramp glides from the sounding note's own value", near(level_at(glide, frames(0.31)), LEVEL * 0.886)
			and near(level_at(glide, frames(0.55)), LEVEL * 0.55), "%f, %f" % [level_at(glide, frames(0.31)), level_at(glide, frames(0.55))])
	var m := mixer_for(probe(envelope(0.002, 0.05, 0.5, 0.02)), 1)
	m.schedule_parameter_ramp(0, "amplitude.source.sustain", 0.2, 0, frames(1.0))
	m.schedule_note(0, NOTE, LEVEL, frames(0.1), -1, {"amplitude.source.sustain": 0.9})
	m.schedule_parameter_ramp(0, "amplitude.source.sustain", 0.2, frames(0.4), frames(0.5))
	var s := m.render(frames(0.5))
	check("a second ramp goes on from a note's own value", near(level_at(s, frames(0.41)), LEVEL * 0.886), "%f" % level_at(s, frames(0.41)))

	# A plain name stays on the voice, and the next note ramps from it.
	m = mixer_for(probe(envelope(), 0.5, 0, 0.2), 1)
	m.schedule_note(0, NOTE, LEVEL, 0, frames(0.1), {"amplitude": 0.4})
	m.schedule_parameter_ramp(0, "amplitude", 0.2, frames(0.3), frames(1.0))
	m.schedule_note(0, NOTE, LEVEL, frames(0.8), -1)
	s = m.render(frames(1.0))
	check("a plain name's value is where the next note ramps from", near(level_at(s, frames(0.9)), LEVEL * (0.5 + 0.4 - 0.2 * 0.6)),
			"%f" % level_at(s, frames(0.9)))

# What a change to an LFO or a note duration source leaves for the next note.
func test_sources_under_notes() -> void:
	var lfo := LFO.new()
	lfo.rate = 2.0
	var sound := probe(lfo, 0.4, 0, 0.5)
	var render := func(change_at: float) -> PackedVector2Array:
		var m := mixer_for(sound, 1)
		m.schedule_note(0, NOTE, LEVEL, 0, frames(0.8))
		m.schedule_parameter(0, "amplitude.source.rate", 7.0, frames(change_at))
		m.schedule_note(0, NOTE, LEVEL, frames(1.0), -1)
		return m.render(frames(1.5))
	var difference := first_difference(render.call(0.63), render.call(0.0), frames(1.0), -1, 1.0e-6)
	check("an LFO rate changed under a note: the next starts its wave afresh", difference == -1, "first difference at %d" % difference)

	var duration := NoteDurationModSource.new()
	duration.attack_time = 0.5
	duration.max_time = 1.0
	sound = probe(duration)
	var timed := func(changes: bool) -> PackedVector2Array:
		var m := mixer_for(sound, 1)
		m.schedule_note(0, NOTE, LEVEL, 0, frames(0.6))
		if changes:
			m.schedule_parameter(0, "amplitude.source.attack_time", 0.1, frames(0.2))
		m.schedule_note(0, NOTE, LEVEL, frames(0.8), -1)
		return m.render(frames(1.2))
	var changed_time: PackedVector2Array = timed.call(true)
	var kept: PackedVector2Array = timed.call(false)
	difference = first_difference(changed_time, kept, 0, frames(0.6))
	check("a note duration time waits for the next note", difference == -1 and first_difference(changed_time, kept, frames(0.81)) >= 0,
			"first difference under the note at %d" % difference)

# --- Names and values ---------------------------------------------------------------

func test_names() -> void:
	var lfo := LFO.new()
	var sound := probe(envelope())
	var filter := LowPassFilter.new()
	filter.cutoff_parameter.source = lfo
	var chain := EffectChain.new()
	chain.add_effect(filter)
	sound.effect_chain = chain
	var master_filter := LowPassFilter.new()
	master_filter.cutoff_parameter.source = LFO.new()
	var master := EffectChain.new()
	master.add_effect(master_filter)
	sound.master_effect_chain = master
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	var good := ["amplitude.amount", "amplitude.source.attack", "amplitude.source.decay", "amplitude.source.sustain", "amplitude.source.release",
			"amplitude.source.ring", "fx0.cutoff.amount", "fx0.cutoff.source.rate", "fx0.cutoff.source.phase_offset", "amplitude.note", "pan",
			"master.fx0.cutoff.source.rate", "master.fx0.cutoff.amount"]
	for name: String in good:
		check("has_parameter(%s)" % name, player.has_parameter(name), "")
	var bad := ["amplitude.source.atack", "amplitude.source.", "amplitude.source", "amplitude.amounts", "pitch.amount", "pitch.source.rate",
			"nothing.amount", "nothing.source.rate", "fx0.cutoff.source.attack", "fx1.cutoff.amount", ".source.rate", "master.pan",
			"master.fx0.cutoff.note", "amplitude.source.attack.amount", "nothing.note"]
	for name: String in bad:
		check("no has_parameter(%s)" % name, not player.has_parameter(name), "")
	player.free()

	var m := mixer_for(sound)
	for name: String in good:
		check("schedule_parameter(%s)" % name, m.schedule_parameter(0, name, 0.5, 0), "")
	check("an unknown name is refused", not m.schedule_parameter(0, "amplitude.source.atack", 0.5, 0)
			and not m.schedule_parameter_ramp(0, "pitch.source.rate", 0.5, 0, 100), "")
	check("NaN is refused", not m.schedule_parameter(0, "amplitude.source.decay", NAN, 0)
			and not m.schedule_parameter_ramp(0, "amplitude.source.decay", INF, 0, 100), "")

	# The reason is given, so that a typo can be found.
	var engine := sound.create_engine()
	var why: String = engine.get_parameter("amplitude").source.get_class()
	check("the source in the message is an ADSR", why == "ADSR", why)

	# Out of range: held to the range of the field. NaN as a note's control: left out.
	var probe_sound := probe(envelope(0.01, 0.05, 0.5, 0.1))
	var plain := one(probe_sound, {}, 0.2, 0.5)
	var ignored := one(probe_sound, {"amplitude.source.attack": NAN, "amplitude.source.sustain": INF}, 0.2, 0.5)
	check("NaN and infinity as controls change nothing", first_difference(ignored, plain) == -1, "")
	var low := one(probe_sound, {"amplitude.source.attack": -5.0, "amplitude.source.sustain": -1.0}, 0.2, 0.5)
	check("a negative time is no time, a negative level silence", level_at(low, 20) > LEVEL * 0.9 and level_at(low, frames(0.15)) == 0.0,
			"%f, %f" % [level_at(low, 20), level_at(low, frames(0.15))])
	var high := one(probe_sound, {"amplitude.source.sustain": 7.0}, -1.0, 0.3)
	check("a sustain over 1 is 1", near(level_at(high, frames(0.2)), LEVEL), "%f" % level_at(high, frames(0.2)))

	# set_parameter is for good, like a base value: the configuration keeps it.
	var adsr := envelope(0.01, 0.05, 0.5, 0.1)
	var keeping := probe(adsr)
	player = AudioSynthPlayer.new()
	player.configuration = keeping
	player.set_parameter("amplitude.source.release", 0.7)
	player.set_parameter("amplitude.amount", 0.8)
	check("set_parameter keeps a field in the configuration", is_equal_approx(adsr.release, 0.7)
			and is_equal_approx(keeping.amplitude_modulation.mod_amount, 0.8), "%f" % adsr.release)
	player.free()
	# A release shorter than the check, so that only a ringing decay is heard there.
	var ringing := probe(envelope(0.01, 0.05, 0.0, 0.05))
	player = AudioSynthPlayer.new()
	player.configuration = ringing
	player.set_parameter("amplitude.source.ring", 0.6)
	var rung := one(ringing, {}, 0.02, 0.4)
	check("set_parameter of ring turns it on in the configuration", level_at(rung, frames(0.3)) > LEVEL * 0.2, "%f" % level_at(rung, frames(0.3)))
	player.free()

# A resonator has no envelope: its decay and release are parameters, ".note" for one note.
func test_resonator() -> void:
	var sound := ResonatorSynthConfiguration.new()
	sound.set_preset(HarpPreset.new())
	var before: float = sound.get_parameter("decay").base_value
	var render := func(first: Dictionary, second: Dictionary) -> PackedVector2Array:
		var m := mixer_for(sound, 1)
		m.schedule_note(0, 60.0, 0.8, 0, -1, first)
		m.schedule_note(0, 60.0, 0.8, frames(1.0), -1, second)
		return m.render(frames(2.0))
	var plain: PackedVector2Array = render.call({}, {})
	var short: PackedVector2Array = render.call({"decay.note": 0.1}, {})
	check("resonator: decay.note shortens the note", falls_below(short.slice(0, frames(1.0)), 0.001) < falls_below(plain.slice(0, frames(1.0)), 0.001) * 0.6,
			"%f against %f" % [falls_below(short.slice(0, frames(1.0)), 0.001), falls_below(plain.slice(0, frames(1.0)), 0.001)])
	var difference := first_difference(short, plain, frames(1.05), -1, 1.0e-5)
	check("resonator: the next note is as ever", difference == -1, "first difference at %d" % difference)
	check("resonator: the resource is as it was", sound.get_parameter("decay").base_value == before, "")

	# An amplitude envelope that falls silent ends the note: by the times the note has.
	sound.amplitude_modulation = param(0.0, envelope(0.005, 0.1, 0.0, 0.05), 1.0, 2)
	var longer: PackedVector2Array = render.call({"amplitude.source.decay": 0.8}, {})
	check("resonator: a lengthened envelope decay is not ended early", falls_below(longer.slice(0, frames(1.0)), 0.001) > 0.4,
			"over after %f s" % falls_below(longer.slice(0, frames(1.0)), 0.001))

# --- Pan ----------------------------------------------------------------------------

func test_pan() -> void:
	var sound := probe(envelope(0.002, 0.05, 1.0, 0.05))
	var plain := one(sound, {}, 0.2, 0.4)
	var centre := one(sound, {"pan": 0.5}, 0.2, 0.4)
	check("pan 0.5 is bit-identical to none", first_difference(plain, centre) == -1, "")
	var at := frames(0.1)
	var mid := level_at(plain, at)
	for position: float in [0.0, 0.25, 0.8, 1.0]:
		var s := one(sound, {"pan": position}, 0.2, 0.4)
		var left := absf(s[at].x)
		var right := absf(s[at].y)
		var want_left := mid * sqrt(2.0) * cos(position * PI / 2.0)
		var want_right := mid * sqrt(2.0) * sin(position * PI / 2.0)
		check("pan %s: equal power" % position, absf(left - want_left) < 1.0e-4 and absf(right - want_right) < 1.0e-4,
				"left %f (%f), right %f (%f)" % [left, want_left, right, want_right])
		check("pan %s: the same total power" % position, absf(left * left + right * right - 2.0 * mid * mid) < 1.0e-4, "")
	var low := one(sound, {"pan": -3.0}, 0.2, 0.4)
	check("pan below 0 is 0", absf(low[at].y) < 1.0e-6 and absf(low[at].x) > mid, "")

	var m := mixer_for(sound, 1)
	m.schedule_note(0, NOTE, LEVEL, 0, frames(0.2), {"pan": 0.0})
	m.schedule_note(0, NOTE, LEVEL, frames(0.6), frames(0.8))
	var s := m.render(frames(1.0))
	var next := frames(0.6)
	check("the next note on the voice is in the middle", first_difference(s, two_notes(sound, {}, {}, 1).slice(0, s.size()), next) == -1, "")

	# Moving a sounding voice glides: no step on either side.
	m = mixer_for(sound, 1)
	m.schedule_note(0, NOTE, LEVEL, 0, -1)
	m.schedule_parameter(0, "pan", 0.0, frames(0.2))
	m.schedule_parameter_ramp(0, "pan", 1.0, frames(0.3), frames(0.2))
	s = m.render(frames(0.7))
	var right := PackedVector2Array()
	for v in s:
		right.append(Vector2(v.y, v.y))
	check("a pan change does not step", largest_step(s) < 0.006 and largest_step(right) < 0.006, "%f and %f" % [largest_step(s), largest_step(right)])
	check("a pan ramp arrives", absf(s[frames(0.6)].x) < 1.0e-6 and absf(s[frames(0.6)].y) > LEVEL, "")

	# Through a master chain, the two sides stay apart.
	var delay := DelayEffect.new()
	var chain := EffectChain.new()
	chain.add_effect(delay)
	var with_master := probe(envelope())
	with_master.master_effect_chain = chain
	for side: float in [0.0, 1.0]:
		var sides := one(with_master, {"pan": side}, 0.1, 0.8)
		var right_peak := 0.0
		var left_peak := 0.0
		for v in sides:
			left_peak = maxf(left_peak, absf(v.x))
			right_peak = maxf(right_peak, absf(v.y))
		check("a master effect keeps the place, pan %s" % side, (left_peak if side == 0.0 else right_peak) > 0.1
				and (right_peak if side == 0.0 else left_peak) < 1.0e-6, "%f, %f" % [left_peak, right_peak])

# --- Catalog and cues ---------------------------------------------------------------

func codes(result: Dictionary) -> Array:
	var out: Array = []
	for d: Dictionary in result["diagnostics"]:
		out.append(d["code"])
	return out

func test_catalog() -> void:
	var catalog := CatalogScript.load_default()
	check("the default catalog loads cleanly", catalog.errors.is_empty() and catalog.warnings.is_empty(), str(catalog.errors))
	check("every target exists", catalog.validate_presets().is_empty(), str(catalog.validate_presets()))
	for name: String in ["arp", "bass", "hat", "kick", "lead", "pad", "snare"]:
		var controls := catalog.control_names(name)
		var wanted := ["attack", "decay", "release", "pan"]
		if not name in ["hat", "kick", "snare"]:
			wanted.append("sustain")
		var missing: Array = wanted.filter(func(c: String) -> bool: return not c in controls)
		check("%s has its envelope controls and pan" % name, missing.is_empty(), "missing " + str(missing))
	check("a silent instrument has no pan", not "pan" in catalog.control_names("marker"), "")

	# Every mapped envelope control changes the sound, at both ends of its range.
	for name: String in ["arp", "bass", "hat", "kick", "lead", "pad", "snare"]:
		for control: String in ["attack", "decay", "release"]:
			var config := catalog.create_configuration(name)
			var target := catalog.control_target(name, control)
			var span := catalog.control_range(name, control)
			var values: Array[PackedVector2Array] = []
			for v: float in [span.x, span.y]:
				var m := SynthOfflineMixer.new()
				m.init(SR)
				m.add_track(config, 1)
				# A release is heard from a note that ends while it sounds, a decay from
				# one that is held past a short attack.
				var controls := {target: v}
				if control == "decay":
					controls[catalog.control_target(name, "attack")] = 0.005
				m.schedule_note(0, float(catalog.default_note(name)), 0.8, 0, frames(0.03 if control == "release" else 0.3), controls)
				values.append(m.render(frames(1.0)))
			check("%s.%s is heard" % [name, control], first_difference(values[0], values[1], 0, -1, 1.0e-3) >= 0, "%s to %s" % [span.x, span.y])

	# The hi-hat: closed as it is, open with a longer decay, however short the step.
	var hat := catalog.create_configuration("hat")
	var closed := _hit(hat, {})
	var open := _hit(hat, catalog.map_controls("hat", {"decay": 0.5}))
	check("an open hi-hat rings", falls_below(closed, 0.002) < 0.14 and falls_below(open, 0.002) > 0.4,
			"closed %f s, open %f s" % [falls_below(closed, 0.002), falls_below(open, 0.002)])

	# A saved patch with an envelope gets the controls by itself.
	var patch := probe(envelope(0.01, 0.2, 0.0, 0.1))
	ResourceSaver.save(patch, PATCH_PATH)
	var own := CatalogScript.from_dict({"version": 1, "instruments": {
		"mine": {"config": PATCH_PATH},
		"kept": {"config": PATCH_PATH, "controls": {"decay": {"target": "amplitude.source.decay", "lo": 1, "hi": 2}}},
		"gone": {"config": "res://no_such_patch.tres"}}})
	var mine := own.control_names("mine")
	check("a saved patch gets envelope controls", "attack" in mine and "decay" in mine and "sustain" in mine and "release" in mine and "pan" in mine, str(mine))
	check("a patch without sustain rings out", own.control_target("mine", "decay") == "amplitude.source.ring", own.control_target("mine", "decay"))
	check("an entry's own mapping stays", own.control_target("kept", "decay") == "amplitude.source.decay" and own.control_range("kept", "decay") == Vector2(1, 2), "")
	check("a patch that is not there has pan only", own.control_names("gone") == PackedStringArray(["pan"]), str(own.control_names("gone")))
	check("the patch's targets exist", own.create_configuration("mine") != null and own.load_warnings(PackedStringArray(["mine"])).is_empty(), "")
	var resonator := ResonatorSynthConfiguration.new()
	ResourceSaver.save(resonator, PATCH_PATH)
	own = CatalogScript.from_dict({"version": 1, "instruments": {"mine": {"config": PATCH_PATH}}})
	check("a saved resonator gets decay and release", own.control_target("mine", "decay") == "decay.note" and own.control_target("mine", "release") == "release.note",
			str(own.control_names("mine")))
	DirAccess.remove_absolute(PATCH_PATH)

func _hit(config: SynthConfiguration, controls: Dictionary) -> PackedVector2Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(config, 1)
	m.schedule_note(0, 84.0, 0.8, 0, frames(0.08), controls)
	return m.render(frames(1.0))

func warned(source: String) -> Array:
	var result: Dictionary = CheckerScript.check_source(source, "t.cue", CatalogScript.load_default().validator_catalog())
	return result["diagnostics"].filter(func(d: Dictionary) -> bool: return d["code"] == "W_UNKNOWN_CONTROL")

func test_validator() -> void:
	var w := warned("state a:\n  s(\"kick\").sustain(0.5)\n")
	check("an unmapped control is a warning", w.size() == 1 and w[0]["severity"] == "warning" and w[0]["line"] == 2, str(w))
	if w.size() == 1:
		var message: String = w[0]["message"]
		check("it names the instrument and what it has", message.contains("'kick'") and message.contains("'sustain'") and message.contains("decay")
				and message.contains("lpf") and message.contains("pan"), message)
	for case: Array in [
			["state a:\n  s(\"bass kick\").sustain(0.5)\n", 1],
			["state a:\n  s(\"bass\").sustain(0.5)\n", 0],
			["state a:\n  s(\"hat\").lpf(900).hpf(900)\n", 1],
			["state a:\n  n(\"0\").scale(\"C:minor\").sustain(0.5).s(\"kick\")\n", 1],
			["let x = s(\"kick\")\nstate a:\n  x.sustain(0.5)\n", 1],
			["let x = n(\"0\").scale(\"C:minor\").sustain(0.5)\nstate a:\n  x.s(\"kick\")\n  x.s(\"bass\")\n", 1],
			["state a:\n  intro 1:\n    s(\"kick\").sustain(0.5)\n  s(\"bass\")\n", 1],
			["state a:\n  s(\"bass\")\n  outro 1:\n    s(\"kick\").sustain(0.5)\nstate b:\n  s(\"bass\")\n", 1],
			["let x = s(\"kick\")\nstate a:\n  intro 2:\n    x.sustain(0.5)\n  s(\"bass\")\n", 1],
			["state a:\n  s(\"kick\").every(4, sustain(0.5))\n", 1],
			["state a:\n  s(\"kick\").sometimes(fast(2).sustain(0.5))\n", 1],
			["state a:\n  stack(s(\"kick\"), s(\"bass\")).sustain(0.5)\n", 1],
			["state a:\n  stack(s(\"kick\"), s(\"bass\").sustain(0.5))\n", 0],
			["state a:\n  s(\"marker\").sustain(0.5).pan(0)\n", 0],
			["state a:\n  s(\"kick\").gain(0.5).legato(2).velocity(1).pan(0.2)\n", 0],
			["param p = 0\nstate a:\n  s(\"bass\")\n  layer d when p > 0.5:\n    s(\"kick\").sustain(0.5)\n", 1],
			["state a:\n  s(\"kick\")\nstinger x: s(\"snare\").sustain(1)\ntransition * -> a fill s(\"hat\").sustain(1)\n", 2]]:
		var found := warned(case[0])
		check("warnings of " + String(case[0]).replace("\n", " "), found.size() == case[1], str(found))

func test_validator_cost() -> void:
	var source := "let l0 = stack(s(\"kick\"), s(\"bass\")).sustain(0.5)\n"
	for i in range(1, 40):
		source += "let l%d = stack(l%d, l%d.decay(0.2))\n" % [i, i - 1, i - 1]
	source += "state a:\n  l39\n"
	var began := Time.get_ticks_msec()
	var found := warned(source)
	check("lets that stack each other are followed once", found.size() == 1 and Time.get_ticks_msec() - began < 20000,
			"%d warnings" % found.size())

func test_cues() -> void:
	var catalog := CatalogScript.load_default()
	var render := func(body: String, scenario: Dictionary = {}) -> Dictionary:
		var full := {"duration_cycles": 1.0, "sample_rate": SR}
		full.merge(scenario, true)
		return RendererScript.render("tempo 120\nstate a:\n  %s\n" % body, full, catalog)
	var closed: Dictionary = render.call("s(\"hat ~\")")
	var open: Dictionary = render.call("s(\"hat ~\").decay(0.6)")
	check("a cue opens the hi-hat", closed["ok"] and open["ok"] and falls_below(open["frames"], 0.002) > falls_below(closed["frames"], 0.002) + 0.3,
			"%f against %f" % [falls_below(open["frames"], 0.002), falls_below(closed["frames"], 0.002)])
	var short: Dictionary = render.call("s(\"pad\").release(0.1)")
	var long: Dictionary = render.call("s(\"pad\").release(4)")
	check("a render is as long as a lengthened release", short["ok"] and long["ok"] and long["frames"].size() == short["frames"].size() + SR * 2,
			"%d and %d" % [short["frames"].size(), long["frames"].size()])
	var given: Dictionary = render.call("s(\"pad\").release(4)", {"tail_sec": 1.0})
	check("a tail that is asked for is kept", given["frames"].size() == short["frames"].size() - SR, "%d" % given["frames"].size())
	var tail: Dictionary = RendererScript.render("tempo 120\nparam p 0..1 = 1\nstate a:\n  s(\"pad\")\nbind pad.release <- p 0.01..4\n",
			{"duration_cycles": 1.0, "sample_rate": SR}, catalog)
	check("a render is as long as a release that a bind lengthened", tail["ok"] and tail["frames"].size() == long["frames"].size(), "%d" % tail["frames"].size())
	var rings: Dictionary = render.call("s(\"arp\").attack(0.5).decay(2).sustain(0.8).release(3)", {"duration_cycles": 0.5})
	var last := 0.0
	for v: Vector2 in rings["frames"].slice(rings["frames"].size() - 200):
		last = maxf(last, maxf(absf(v.x), absf(v.y)))
	# Attack and ring are over at 2.5 s, then the release; what is left is the delay's echo.
	check("a render holds the release that follows a ringing attack and decay", rings["ok"] and rings["frames"].size() == frames(5.5) and last < 0.01,
			"%d frames, %f at the end" % [rings["frames"].size(), last])
	var bound := "tempo 120\nparam p 0..1 = %s\nstate a:\n  s(\"pad\")\nbind pad.attack <- p 0.005..2\n"
	var fast: Dictionary = RendererScript.render(bound % "0", {"duration_cycles": 0.5, "sample_rate": SR}, catalog)
	var slow: Dictionary = RendererScript.render(bound % "1", {"duration_cycles": 0.5, "sample_rate": SR}, catalog)
	var early := func(result: Dictionary) -> float:
		var peak := 0.0
		for i in frames(0.2):
			peak = maxf(peak, absf(result["frames"][i].x))
		return peak
	check("a bind softens the pad's attack", fast["ok"] and slow["ok"] and early.call(slow) < early.call(fast) * 0.3,
			"%f against %f" % [early.call(slow), early.call(fast)])

# --- Live ---------------------------------------------------------------------------

var capture := AudioEffectCapture.new()
var captured := PackedVector2Array()
var player: AudioSynthPlayer
var expected: PackedVector2Array
var step := 0
var wall := 0.0

func live_sound() -> VASynthConfiguration:
	var c := probe(envelope(0.01, 0.1, 0.6, 0.1))
	c.output_bus = "EnvelopeCapture"
	return c

# Notes with their own values, a stolen voice, pan and a change for all voices.
func live_schedule(target: Object, start: int) -> void:
	var notes := [
		[0, 8000, {"amplitude.source.attack": 0.1, "pan": 0.1}],
		[3000, 16000, {"amplitude.source.ring": 0.3}],
		[5000, 20000, {}],
		[21000, 26000, {"amplitude.source.sustain": 0.2, "amplitude.source.release": 0.3, "pan": 0.9}],
		[30000, 34000, {}]]
	for n: Array in notes:
		if target is SynthOfflineMixer:
			target.schedule_note(0, NOTE, LEVEL, start + n[0], start + n[1], n[2])
		else:
			target.schedule_note(int(NOTE), LEVEL, start + n[0], start + n[1], n[2])
	# A ramp after a note with a place of its own, and a note that starts under the ramp.
	if target is SynthOfflineMixer:
		target.schedule_parameter_ramp(0, "pan", 0.5, start + 28000, 12000)
	else:
		target.schedule_parameter_ramp("pan", 0.5, start + 28000, 12000)
	for p: Array in [["amplitude.source.decay", 0.4, 6000], ["amplitude.amount", 0.7, 23000]]:
		if target is SynthOfflineMixer:
			target.schedule_parameter(0, p[0], p[1], start + p[2])
		else:
			target.schedule_parameter(p[0], p[1], start + p[2])

func _initialize() -> void:
	test_times()
	test_no_steps()
	test_note_scope()
	test_ramp_after_note_value()
	test_sources_under_notes()
	test_names()
	test_resonator()
	test_pan()
	test_catalog()
	test_validator()
	test_validator_cost()
	test_cues()

	var bus := AudioServer.bus_count
	AudioServer.add_bus(bus)
	AudioServer.set_bus_name(bus, "EnvelopeCapture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(bus, capture)
	var m := mixer_for(live_sound(), 2)
	live_schedule(m, 0)
	expected = m.render(SR)
	player = AudioSynthPlayer.new()
	player.polyphony = 2
	player.configuration = live_sound()
	root.add_child(player)

func _process(delta: float) -> bool:
	wall += delta
	captured.append_array(capture.get_buffer(capture.get_frames_available()))
	if wall > 30.0:
		check("the live run finished in time", false, "timeout in step %d" % step)
		return finish()
	match step:
		0:
			if player.get_mixed_frames() > 0:
				capture.clear_buffer()
				captured = PackedVector2Array()
				live_schedule(player, player.get_mixed_frames() + 4096)
				step = 1
		1:
			# By samples, not by the clock: a slow machine just takes longer.
			if captured.size() > SR + 8192:
				compare_live()
				return finish()
	return false

func compare_live() -> void:
	var a := 0
	while a < captured.size() and captured[a] == Vector2.ZERO:
		a += 1
	var b := 0
	while b < expected.size() and expected[b] == Vector2.ZERO:
		b += 1
	var count := mini(captured.size() - a, expected.size() - b)
	var worst := 0.0
	for i in count:
		worst = maxf(worst, maxf(absf(captured[a + i].x - expected[b + i].x), absf(captured[a + i].y - expected[b + i].y)))
	check("live equals offline", int(AudioServer.get_mix_rate()) == SR and count > SR / 2 and worst < 1.0e-4,
			"%d samples, differs by %f, %d events late" % [count, worst, player.get_late_event_count()])

func finish() -> bool:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true
