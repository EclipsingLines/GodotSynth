extends SceneTree
# Macros: SynthMacro, SynthMacroModSource, AudioSynthPlayer.set_macro/schedule_macro,
# SynthOfflineMixer.schedule_macro and "macro." names.
# The probe is an output gain after a sine (a ClipDistortion that does not clip) that
# follows a macro, so every sample of a render is a known multiple of the same render at
# gain 1: the value on each frame can be read off exactly.
# Run: bash tests/verify.sh --no-build tests/test_macros.gd

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

const SR := 44100
# Values move on a grid of this many frames of the mix clock while a macro glides.
const GRID := 16
# The default smoothing_ms, 20 ms, in frames.
const GLIDE := 882
const TOLERANCE := 1.0e-5

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

# --- Sounds ---------------------------------------------------------------------

func follow(macro: String, low := 0.0, high := 1.0, curve := 1.0) -> SynthMacroModSource:
	var source := SynthMacroModSource.new()
	source.macro = macro
	source.min_value = low
	source.max_value = high
	source.curve = curve
	return source

# The parameter is the macro's value, shaped by the source.
func drive(p: ModulatedParameter, source: ModulationSource, amount := 1.0, base := 0.0) -> void:
	p.base_value = base
	p.source = source
	p.mod_amount = amount

# A gain that is `gain`, or follows `source`.
func gain_effect(gain: float, source: ModulationSource = null) -> ClipDistortion:
	var d := ClipDistortion.new()
	d.get_parameter("drive").base_value = 1.0
	d.get_parameter("mix").base_value = 1.0
	d.get_parameter("output_gain").base_value = gain
	d.get_parameter("output_gain").mod_max = 1.0
	if source != null:
		drive(d.get_parameter("output_gain"), source)
	return d

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	return chain

func macro(name: String, value := 0.0, ms := 20.0) -> SynthMacro:
	var m := SynthMacro.new()
	m.name = name
	m.default_value = value
	m.smoothing_ms = ms
	return m

# A sine of level 0.4 through `voice` effects, then `master` ones.
func patch(voice: Array = [], master: Array = [], macros: Array = []) -> VASynthConfiguration:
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
	var pw := ModulatedParameter.new()
	pw.base_value = 0.5
	c.pulse_width_modulation = pw
	c.bottom_waveform = 0
	c.middle_waveform = 0
	c.top_waveform = 0
	if not voice.is_empty():
		c.effect_chain = chain_of(voice)
	if not master.is_empty():
		c.master_effect_chain = chain_of(master)
	var typed: Array[SynthMacro] = []
	typed.assign(macros)
	c.macros = typed
	return c

func mixer_for(sound: SynthConfiguration, polyphony := 4) -> SynthOfflineMixer:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(sound, polyphony)
	return m

# A held note at gain 1: what every expected render is a multiple of.
func unit(frames: int, on := 0) -> PackedVector2Array:
	var m := mixer_for(patch([gain_effect(1.0)]))
	m.schedule_note(0, 69.0, 1.0, on, -1)
	return m.render(frames)

# The value on `frame` of one glide from `from` to `to` that starts on `start`.
func glide(frame: int, from: float, to: float, start: int, length := GLIDE) -> float:
	if frame < start:
		return from
	if frame >= start + length:
		return to
	return from + (to - from) * float(maxi(frame / GRID * GRID, start) - start) / float(length)

# The first frame where out differs from reference * gain(frame), or -1.
func first_off(out: PackedVector2Array, reference: PackedVector2Array, gain: Callable) -> int:
	for i in out.size():
		var g: float = gain.call(i)
		if absf(out[i].x - reference[i].x * g) > TOLERANCE or absf(out[i].y - reference[i].y * g) > TOLERANCE:
			return i
	return -1

func differs(a: PackedVector2Array, b: PackedVector2Array) -> int:
	if a.size() != b.size():
		return 0
	for i in a.size():
		if a[i] != b[i]:
			return i
	return -1

func peak(a: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(from, mini(to, a.size())):
		p = maxf(p, maxf(absf(a[i].x), absf(a[i].y)))
	return p

# The largest second difference: a sine gives almost none, a step in level or colour a lot.
func roughness(a: PackedVector2Array, from: int, to: int) -> float:
	var worst := 0.0
	for i in range(from + 2, to):
		worst = maxf(worst, absf(a[i].x - 2.0 * a[i - 1].x + a[i - 2].x))
	return worst

# --- Offline ------------------------------------------------------------------

func test_values() -> void:
	var reference := unit(3000)
	# Declared default, min, max and curve: 0.2 + 0.6 * 0.5^2.
	var shaped := patch([gain_effect(1.0, follow("a", 0.2, 0.8, 2.0))], [], [macro("a", 0.5)])
	var m := mixer_for(shaped)
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	var out := m.render(3000)
	var off := first_off(out, reference, func(_i: int) -> float: return 0.35)
	check("values: default, min, max and curve", off < 0 and peak(out, 100, 3000) > 0.1, "off at %d" % off)

	# The same default in a render without a player, on a voice effect and a master one.
	var voice_only := SynthOfflineRenderer.render_note(shaped, 69.0, 1.0, 0.05)
	var at_one := SynthOfflineRenderer.render_note(patch([gain_effect(1.0)]), 69.0, 1.0, 0.05)
	check("values: render_note uses the declared default", absf(voice_only[1000] - at_one[1000] * 0.35) < TOLERANCE and at_one[1000] != 0.0,
			"%f against %f" % [voice_only[1000], at_one[1000] * 0.35])
	var on_master := patch([], [gain_effect(1.0, follow("a"))], [macro("a", 0.5)])
	var stereo := SynthOfflineRenderer.render_note_stereo(on_master, 69.0, 1.0, 0.05)
	var dry := SynthOfflineRenderer.render_note_stereo(patch([], [gain_effect(1.0)]), 69.0, 1.0, 0.05)
	check("values: a master effect too", absf(stereo[1000].x - dry[1000].x * 0.5) < TOLERANCE and dry[1000].x != 0.0,
			"%f against %f" % [stereo[1000].x, dry[1000].x * 0.5])

	# An undeclared name works, from 0; a source on its own answers without a player.
	var context := SynthNoteContext.new()
	check("values: a source on its own gives the default", is_equal_approx(follow("x", 0.25, 1.0).get_value(context), 0.25),
			str(follow("x", 0.25, 1.0).get_value(context)))
	var undeclared := mixer_for(patch([gain_effect(1.0, follow("u"))]))
	undeclared.schedule_note(0, 69.0, 1.0, 0, -1)
	check("values: an undeclared macro can be scheduled", undeclared.schedule_macro(0, "u", 1.0, 0), "")
	off = first_off(undeclared.render(3000), reference, func(_i: int) -> float: return 1.0)
	check("values: and sets the parameter", off < 0, "off at %d" % off)

func test_schedule() -> void:
	var reference := unit(6000)
	var expected := func(i: int) -> float:
		return glide(i, 1.0, 0.25, 3000) if i >= 3000 else glide(i, 0.0, 1.0, 1001)
	for where: String in ["voice", "master"]:
		var effect := gain_effect(1.0, follow("g"))
		var sound := patch([effect], [], [macro("g")]) if where == "voice" else patch([], [effect], [macro("g")])
		var m := mixer_for(sound)
		m.schedule_note(0, 69.0, 1.0, 0, -1)
		m.schedule_macro(0, "g", 1.0, 1001)
		m.schedule_macro(0, "g", 0.25, 3000)
		var out := m.render(6000)
		var off := first_off(out, reference, expected)
		check("schedule: the glide on a %s effect" % where, off < 0 and peak(out, 0, 1000) == 0.0 and peak(out, 2000, 3000) > 0.3,
				"off at %d" % off)

	# The smoothing time is the macro's, and 0 is a step on the very frame.
	for case: Array in [[100.0, 4410], [0.0, 1]]:
		var m := mixer_for(patch([gain_effect(1.0, follow("g"))], [], [macro("g", 0.0, case[0])]))
		m.schedule_note(0, 69.0, 1.0, 0, -1)
		m.schedule_macro(0, "g", 1.0, 1001)
		var off := first_off(m.render(6000), reference, func(i: int) -> float:
			return (1.0 if i >= 1001 else 0.0) if case[1] == 1 else glide(i, 0.0, 1.0, 1001, case[1]))
		check("schedule: smoothing_ms %d" % int(case[0]), off < 0, "off at %d" % off)

	# The same schedule gives the same samples, however the render is cut up.
	var make := func() -> SynthOfflineMixer:
		var m := mixer_for(patch([gain_effect(1.0, follow("g"))], [gain_effect(1.0, follow("h", 0.5, 1.0))], [macro("g"), macro("h", 0.0, 7.0)]))
		m.schedule_note(0, 69.0, 1.0, 0, 7000)
		m.schedule_macro(0, "g", 1.0, 1001)
		m.schedule_macro(0, "h", 1.0, 1700)
		m.schedule_macro(0, "g", 0.1, 4003)
		return m
	var whole: PackedVector2Array = make.call().render(9000)
	check("schedule: twice the same", differs(make.call().render(9000), whole) < 0 and peak(whole, 2000, 4000) > 0.1, "")
	var pieces := PackedVector2Array()
	var cut: SynthOfflineMixer = make.call()
	for size: int in [1, 700, 309, 17, 2000, 13, 960, 5000]:
		pieces.append_array(cut.render(size))
	check("schedule: render() cut into pieces", differs(pieces, whole) < 0, "differs at %d" % differs(pieces, whole))

# The first note after silence starts at the value, it does not glide from the old one.
func test_silence() -> void:
	var reference := unit(3000)
	var m := mixer_for(patch([gain_effect(1.0, follow("g"))], [], [macro("g")]))
	m.schedule_macro(0, "g", 1.0, 0)
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	var off := first_off(m.render(3000), reference, func(_i: int) -> float: return 1.0)
	check("silence: the first note starts at the value", off < 0, "off at %d" % off)

	m = mixer_for(patch([gain_effect(1.0, follow("g"))], [], [macro("g", 1.0)]))
	m.schedule_note(0, 69.0, 1.0, 0, 1000)
	m.schedule_macro(0, "g", 0.5, 8000)
	m.schedule_note(0, 69.0, 1.0, 8000, -1)
	var out := m.render(10000)
	var alone := mixer_for(patch([gain_effect(0.5)]))
	alone.schedule_note(0, 69.0, 1.0, 0, -1)
	var half := alone.render(2000)
	check("silence: also a later one", absf(out[8500].x) > 0.01 and absf(absf(out[8500].x) / maxf(peak(half, 100, 2000), 1.0e-9)) <= 1.001
			and peak(out, 8000, 8400) <= peak(half, 100, 2000) + TOLERANCE, "peak %f against %f" % [peak(out, 8000, 8400), peak(half, 100, 2000)])

# A jump of a macro must sound like a ramp, not like a step.
func test_zipper() -> void:
	# A jump from 0 to 1 at frame 4096; `gain` puts the macro on the engine's amplitude.
	var jump := func(voice: SynthAudioEffect, ms: float, gain: bool) -> PackedVector2Array:
		var sound := patch([] if voice == null else [voice], [], [macro("g", 0.0, ms)])
		if gain:
			drive(sound.amplitude_modulation, follow("g"), 0.4)
		var m := mixer_for(sound)
		m.schedule_note(0, 57.0, 1.0, 0, -1)
		m.schedule_macro(0, "g", 1.0, 4096)
		return m.render(8192)
	var glided: PackedVector2Array = jump.call(null, 20.0, true)
	var stepped: PackedVector2Array = jump.call(null, 0.0, true)
	var measured := [roughness(glided, 4000, 6000), roughness(stepped, 4000, 6000), roughness(glided, 6000, 8192)]
	# Each step of the glide is 16 / 882 of the jump, as in a parameter ramp.
	check("zipper: gain: no step to hear", measured[0] < 0.4 * GRID / GLIDE * 1.2 and measured[1] > 10.0 * measured[0],
			"glide %f, step %f, steady %f" % measured)

	var filter := func() -> LowPassFilter:
		var f := LowPassFilter.new()
		drive(f.cutoff_parameter, follow("g"), 7800.0, 200.0)
		return f
	glided = jump.call(filter.call(), 20.0, false)
	stepped = jump.call(filter.call(), 0.0, false)
	var slow: PackedVector2Array = jump.call(filter.call(), 500.0, false)
	measured = [roughness(glided, 4000, 6000), roughness(stepped, 4000, 6000), roughness(slow, 4000, 8192)]
	check("zipper: cutoff: as smooth as a slow ramp", measured[0] < 3.0 * measured[2] and measured[1] > 5.0 * measured[0],
			"glide %f, step %f, 500 ms %f" % measured)

# A glide cut off by the next value goes on from where it is: a game sets one every frame.
func test_interrupted() -> void:
	var changes: Array = []
	for k in 8:
		changes.append([1001 + 735 * k, [1.0, 0.2, 0.9, 0.4][k % 4]])
	# The same number again, as a game that sends it on every frame does.
	for k in 4:
		changes.append([changes[7][0] + 300 * (k + 1), changes[7][1]])
	var m := mixer_for(patch([gain_effect(1.0, follow("g"))], [], [macro("g")]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	for change: Array in changes:
		m.schedule_macro(0, "g", change[1], change[0])
	var expected := func(i: int) -> float:
		var from := 0.0
		var to := 0.0
		var at := 0
		for k in 8:
			if changes[k][0] > i:
				break
			from = lerpf(from, to, minf(float(changes[k][0] - at) / GLIDE, 1.0))
			to = changes[k][1]
			at = changes[k][0]
		return from if at == 0 else glide(i, from, to, at)
	var off := first_off(m.render(9000), unit(9000), expected)
	check("interrupted: a new value goes on from where the glide is", off < 0, "off at %d" % off)

	# The same target during a long ramp: the shorter glide takes over.
	m = mixer_for(patch([gain_effect(1.0, follow("g"))], [], [macro("g")]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	m.schedule_parameter_ramp(0, "macro.g", 1.0, 0, 2 * SR)
	m.schedule_macro(0, "g", 1.0, 1001)
	off = first_off(m.render(4000), unit(4000), func(i: int) -> float:
		return glide(i, 0.0, 1.0, 0, 2 * SR) if i < 1001 else glide(i, 1001.0 / (2 * SR), 1.0, 1001))
	check("interrupted: the same target takes over from a longer ramp", off < 0, "off at %d" % off)

# A ramp that was asked for runs its length, with the first note and in the gaps.
func test_ramps_in_silence() -> void:
	var sound := patch([gain_effect(1.0, follow("g"))], [], [macro("g")])
	for case: Array in [[0, 0, 44100], [0, 22050, 44100], [1000, 1000, 500]]:
		var start: int = case[0]
		var length: int = case[2]
		var m := mixer_for(sound)
		m.schedule_note(0, 69.0, 1.0, case[1], -1)
		m.schedule_parameter_ramp(0, "macro.g", 1.0, start, length)
		var off := first_off(m.render(46000), unit(46000, case[1]), func(i: int) -> float:
			return glide(i, 0.0, 1.0, start, maxi(length, GLIDE)))
		check("silence: a ramp of %d from %d, note at %d" % [length, start, case[1]], off < 0, "off at %d" % off)

	# A scheduled value is clamped, as one that is set.
	var m := mixer_for(patch([gain_effect(1.0, follow("g", 0.0, 0.5))]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	m.schedule_macro(0, "g", 3.0, 0)
	var off := first_off(m.render(3000), unit(3000), func(_i: int) -> float: return 0.5)
	check("values: a scheduled value is clamped", off < 0, "off at %d" % off)

# Whether a change glides or jumps does not depend on how the render is cut up.
func test_block_sizes() -> void:
	for tail: bool in [false, true]:
		var master: Array = []
		if tail:
			var delay := DelayEffect.new()
			delay.get_parameter("delay_time").base_value = 0.05
			delay.get_parameter("feedback").base_value = 0.0
			master = [delay]
		var sound := patch([gain_effect(1.0, follow("g"))], master, [macro("g", 0.0, 1000.0)])
		# Without a master chain, around where the voice leaves; with one, around
		# where its tail ends too.
		var frames: Array = []
		for f in range(3010, 3500, 13):
			frames.append(f)
		for f in range(5298, 5482, 26):
			frames.append(f)
		if tail:
			var length := int(delay_tail(master[0]) * SR)
			for f in range(3000 + length - 600, 3000 + length + 1100, 31):
				frames.append(f)
		var differing: Array = []
		var glided := 0
		var jumped := 0
		for f: int in frames:
			var make := func() -> SynthOfflineMixer:
				var m := mixer_for(sound)
				m.schedule_note(0, 69.0, 1.0, 0, 3000)
				m.schedule_macro(0, "g", 1.0, f)
				m.schedule_note(0, 69.0, 1.0, f, -1)
				return m
			var total := f + 700
			var whole: PackedVector2Array = make.call().render(total)
			if peak(whole, f, total) > 0.1:
				jumped += 1
			else:
				glided += 1
			for size: int in [64, 441, 512, 1000]:
				var m: SynthOfflineMixer = make.call()
				var pieces := PackedVector2Array()
				while pieces.size() < total:
					pieces.append_array(m.render(mini(size, total - pieces.size())))
				if differs(pieces.slice(f), whole.slice(f)) >= 0:
					differing.append([f, size])
		check("block sizes: glide or jump, master tail %s" % tail, differing.is_empty() and jumped > 0 and (not tail or glided > 0),
				"%d glide, %d jump, differ: %s" % [glided, jumped, str(differing.slice(0, 6))])

# A voice on one side is not in the mono mix. Its master tail counts as sounding all the same: a
# change during it glides.
func test_panned_tail() -> void:
	for pan: float in [0.5, 0.0, 1.0]:
		var renders: Array = []
		for change: bool in [false, true]:
			var delay := DelayEffect.new()
			delay.get_parameter("delay_time").base_value = 0.2
			delay.get_parameter("feedback").base_value = 0.0
			var m := mixer_for(patch([], [delay, gain_effect(1.0, follow("g"))], [macro("g", 1.0, 1000.0)]))
			m.schedule_note(0, 69.0, 1.0, 0, 6000, {"pan": pan})
			if change:
				m.schedule_macro(0, "g", 0.0, 9500) # Between the note and its echo
			renders.append(m.render(14000))
		var kept := peak(renders[1], 10500, 13000) / maxf(peak(renders[0], 10500, 13000), 1.0e-9)
		check("a change during the master tail glides, pan %.1f" % pan, peak(renders[0], 10500, 13000) > 0.01 and kept > 0.9, "%.3f of the echo is left" % kept)

func delay_tail(effect: SynthAudioEffect) -> float:
	return effect.get_tail_length()

# "macro.<name>" in the parameter calls and in a note's controls.
func test_names() -> void:
	var reference := unit(6000)
	var sound := patch([gain_effect(1.0, follow("g"))], [], [macro("g")])
	var held := func(m: SynthOfflineMixer) -> void: m.schedule_note(0, 69.0, 1.0, 0, -1)

	var m := mixer_for(sound)
	held.call(m)
	m.schedule_parameter(0, "macro.g", 1.0, 1001)
	var off := first_off(m.render(6000), reference, func(i: int) -> float: return glide(i, 0.0, 1.0, 1001))
	check("names: schedule_parameter", off < 0, "off at %d" % off)

	m = mixer_for(sound)
	held.call(m)
	m.schedule_parameter_ramp(0, "macro.g", 1.0, 1001, 4000)
	off = first_off(m.render(6000), reference, func(i: int) -> float: return glide(i, 0.0, 1.0, 1001, 4000))
	check("names: schedule_parameter_ramp", off < 0, "off at %d" % off)

	m = mixer_for(sound)
	held.call(m)
	m.schedule_parameter_ramp(0, "macro.g", 1.0, 1001, 100)
	off = first_off(m.render(6000), reference, func(i: int) -> float: return glide(i, 0.0, 1.0, 1001))
	check("names: a ramp shorter than the smoothing takes the smoothing time", off < 0, "off at %d" % off)

	m = mixer_for(sound)
	held.call(m)
	m.schedule_note(0, 81.0, 0.0, 1001, -1, {"macro.g": 1.0})
	off = first_off(m.render(6000), reference, func(i: int) -> float: return glide(i, 0.0, 1.0, 1001))
	check("names: a note's control sets the macro for every voice", off < 0, "off at %d" % off)

	m = mixer_for(sound)
	check("names: the mixer refuses a macro the sound does not have", not m.schedule_macro(0, "nope", 1.0, 0)
			and not m.schedule_parameter(0, "macro.nope", 1.0, 0), "")

	# Two tracks with one configuration have values of their own.
	m = mixer_for(sound)
	m.add_track(sound, 4)
	held.call(m)
	m.schedule_note(1, 69.0, 1.0, 0, -1)
	m.schedule_macro(1, "g", 1.0, 0)
	off = first_off(m.render(3000), reference, func(_i: int) -> float: return 1.0)
	check("names: two tracks do not share values", off < 0, "off at %d" % off)

func test_player_values() -> void:
	var player := AudioSynthPlayer.new()
	check("player: a value set before there is a configuration", player.set_macro("danger", 0.6)
			and is_equal_approx(player.get_macro("danger"), 0.6) and not player.has_macro("danger"), str(player.get_macro("danger")))
	var sound := patch([gain_effect(1.0, follow("used"))], [gain_effect(1.0, follow("on_master"))],
			[macro("danger", 0.2), macro("speed", 0.3), macro("", 0.5), macro("speed", 0.9)])
	player.configuration = sound
	check("player: declared and used names, empty and twice left out", player.get_macro_names() == PackedStringArray(["danger", "speed", "used", "on_master"]),
			str(player.get_macro_names()))
	check("player: the game's value stays, the others are the defaults", is_equal_approx(player.get_macro("danger"), 0.6)
			and is_equal_approx(player.get_macro("speed"), 0.3) and player.get_macro("used") == 0.0,
			str([player.get_macro("danger"), player.get_macro("speed")]))
	check("player: values are clamped", player.set_macro("speed", 7.0) and player.get_macro("speed") == 1.0
			and player.set_macro("speed", -1.0) and player.get_macro("speed") == 0.0, str(player.get_macro("speed")))
	player.set_macro("speed", 0.5)
	check("player: NaN and inf are refused", not player.set_macro("speed", NAN) and not player.set_macro("speed", INF)
			and player.get_macro("speed") == 0.5, str(player.get_macro("speed")))
	check("player: an unknown name", not player.set_macro("nope", 1.0) and not player.has_macro("nope") and not player.has_parameter("macro.nope"), "")
	check("player: has_parameter and set_parameter", player.has_parameter("macro.danger") and player.has_parameter("macro.used")
			and sound.get_parameter("macro.danger") == null, "")
	player.set_parameter("macro.used", 0.8)
	check("player: set_parameter sets the macro", is_equal_approx(player.get_macro("used"), 0.8), str(player.get_macro("used")))

	var other := AudioSynthPlayer.new()
	other.configuration = sound
	check("player: two players with one configuration do not share values", is_equal_approx(other.get_macro("danger"), 0.2)
			and is_equal_approx(player.get_macro("danger"), 0.6), str(other.get_macro("danger")))

	player.configuration = patch([], [], [macro("danger", 0.9), macro("speed", 0.9)])
	check("player: a new configuration keeps what the game set", is_equal_approx(player.get_macro("danger"), 0.6)
			and player.get_macro("speed") == 0.5 and not player.has_macro("used"), str([player.get_macro("danger"), player.get_macro("speed")]))
	other.configuration = patch([], [], [macro("danger", 0.9)])
	check("player: and takes its default otherwise", is_equal_approx(other.get_macro("danger"), 0.9), str(other.get_macro("danger")))

	var many: Array = []
	for i in 20:
		many.append(macro("m%d" % i))
	other.configuration = patch([], [], many)
	check("player: at most 16 macros", other.get_macro_names().size() == 16 and other.has_macro("m15") and not other.has_macro("m16"),
			str(other.get_macro_names().size()))
	player.free()
	other.free()

func test_saved() -> void:
	var sound := patch([gain_effect(1.0, follow("g", 0.2, 0.8, 2.0))], [], [macro("g", 0.5, 35.0)])
	var path := "user://test_macros.tres"
	check("saved: written", ResourceSaver.save(sound, path) == OK, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var kept: bool = loaded != null and loaded.macros.size() == 1 and loaded.macros[0].name == "g" \
			and loaded.macros[0].default_value == 0.5 and loaded.macros[0].smoothing_ms == 35.0
	check("saved: the macros", kept, "")
	var source: SynthMacroModSource = loaded.effect_chain.get_effects()[0].get_parameter("output_gain").source
	check("saved: the source", source != null and source.macro == "g" and is_equal_approx(source.min_value, 0.2)
			and is_equal_approx(source.max_value, 0.8) and source.curve == 2.0, "")
	DirAccess.remove_absolute(path)

# Macro values do not disturb how notes end and voices are taken.
func test_amplitude() -> void:
	var sound := patch([], [], [macro("level", 1.0)])
	drive(sound.amplitude_modulation, follow("level"), 0.4)
	var m := mixer_for(sound, 1)
	m.schedule_note(0, 69.0, 1.0, 0, 20000)
	m.schedule_macro(0, "level", 0.0, 4000)
	m.schedule_macro(0, "level", 1.0, 10000)
	m.schedule_note(0, 57.0, 1.0, 30000, -1)
	var out := m.render(34000)
	check("amplitude: a held note at 0 is silent and comes back", peak(out, 5000, 10000) == 0.0 and peak(out, 11000, 19000) > 0.3,
			"%f, %f" % [peak(out, 5000, 10000), peak(out, 11000, 19000)])
	check("amplitude: a released note ends and frees its voice", peak(out, 21000, 29000) == 0.0 and peak(out, 31000, 34000) > 0.3
			and m.get_stolen_note_count() == 0, "stolen %d" % m.get_stolen_note_count())
	m = mixer_for(sound, 1)
	m.schedule_macro(0, "level", 0.0, 0)
	m.schedule_note(0, 69.0, 1.0, 0, 2000)
	m.schedule_macro(0, "level", 1.0, 6000)
	m.schedule_note(0, 57.0, 1.0, 8000, -1)
	out = m.render(12000)
	check("amplitude: a note released at 0 ends", peak(out, 0, 8000) == 0.0 and peak(out, 9000, 12000) > 0.3 and m.get_stolen_note_count() == 0,
			"stolen %d" % m.get_stolen_note_count())

# A reverb that a macro lengthens rings as long as one that is set that long.
func test_tails() -> void:
	var reverb := func(source: ModulationSource) -> Reverb:
		var r := Reverb.new()
		r.room_size_parameter.base_value = 0.9 if source == null else 0.1
		if source != null:
			drive(r.room_size_parameter, source, 0.8, 0.1)
		return r
	for where: String in ["voice", "master"]:
		var renders: Array = []
		for source: ModulationSource in [null, follow("size")]:
			var effect: Reverb = reverb.call(source)
			var sound := patch([effect], [], [macro("size", 1.0)]) if where == "voice" else patch([], [effect], [macro("size", 1.0)])
			var m := mixer_for(sound)
			m.schedule_note(0, 69.0, 1.0, 0, 3000)
			renders.append(m.render(5 * SR))
		var set_long: PackedVector2Array = renders[0]
		var by_macro: PackedVector2Array = renders[1]
		var worst := 0.0
		var last := 0
		for i in set_long.size():
			worst = maxf(worst, absf(set_long[i].x - by_macro[i].x))
			if absf(set_long[i].x) > 1.0e-4:
				last = i
		check("tails: %s reverb" % where, worst < TOLERANCE and last > SR / 2, "differs by %f, rings to %d" % [worst, last])

# A configuration that changes leaves a macro where a schedule or the game put it.
func test_defaults_change() -> void:
	var sound := patch([], [], [macro("g", 0.2), macro("h", 0.2)])
	var p := AudioSynthPlayer.new()
	p.configuration = sound
	p.set_macro("h", 0.7)
	sound.macros[0].default_value = 0.4
	sound.macros[1].default_value = 0.4
	sound.headroom_db = 3.0 # Emits changed, as does every edit of the list.
	sound.macros = sound.macros
	check("changed: a new default applies unless the game set the macro", is_equal_approx(p.get_macro("g"), 0.4)
			and is_equal_approx(p.get_macro("h"), 0.7), str([p.get_macro("g"), p.get_macro("h")]))
	p.free()

# A tail that a slow ramp is lengthening is measured while it moves.
func test_tail_while_moving() -> void:
	var renders: Array = []
	for by_macro: bool in [false, true]:
		var r := Reverb.new()
		r.room_size_parameter.base_value = 0.1
		r.mix_parameter.base_value = 1.0
		if by_macro:
			drive(r.room_size_parameter, follow("size"), 0.8, 0.1)
		var m := mixer_for(patch([], [r], [macro("size")]))
		m.schedule_note(0, 69.0, 1.0, 0, 2 * SR)
		m.schedule_parameter_ramp(0, "macro.size" if by_macro else "master.fx0.room_size", 1.0 if by_macro else 0.9, 0, 3 * SR)
		renders.append(m.render(5 * SR))
	var worst := 0.0
	for i in renders[0].size():
		worst = maxf(worst, absf(renders[0][i].x - renders[1][i].x))
	check("tails: measured while a ramp moves", worst < TOLERANCE, "differs by %f" % worst)

# Edits of a SynthMacro and sources added before the pool is built again reach a player.
func test_live_edits() -> void:
	var sound := patch([gain_effect(1.0, follow("g"))], [], [macro("g")])
	var p := AudioSynthPlayer.new()
	p.configuration = sound
	sound.macros[0].default_value = 0.6
	check("edits: a macro's default reaches the player", is_equal_approx(p.get_macro("g"), 0.6), str(p.get_macro("g")))
	sound.effect_chain.get_effects()[0].get_parameter("mix").source = follow("late")
	p.polyphony = 4
	check("edits: a source added later is known once the voices are built", p.has_macro("late") and p.set_macro("late", 0.5),
			str(p.get_macro_names()))
	p.free()

# What a playback does with its macros, on the player's own clock: a late ramp,
# a smoothing time changed while playing, and a value set by schedule when the
# configuration is swapped.
func test_on_playback() -> void:
	var sound := patch([gain_effect(1.0, follow("g"))], [], [macro("g")])
	var p := AudioSynthPlayer.new()
	p.configuration = sound
	root.add_child(p)
	AudioServer.lock()
	p.restart_stream()
	var playback: SynthAudioStreamPlayback = p.get_stream_playback()
	p.schedule_note(69, 1.0, 0, -1)
	var out := playback.render_offline(20480)
	p.schedule_parameter_ramp("macro.g", 1.0, 10240, 20480) # Late: ends on frame 30720.
	out.append_array(playback.render_offline(20480))
	var off := first_off(out, unit(40960), func(i: int) -> float: return glide(i, 0.0, 1.0, 20480, 10240))
	check("late: a ramp still ends on its frame", off < 0, "off at %d" % off)

	sound.macros[0].smoothing_ms = 100.0
	p.schedule_macro("g", 0.0, 40960)
	out.append_array(playback.render_offline(8192))
	off = first_off(out, unit(49152), func(i: int) -> float:
		return glide(i, 0.0, 1.0, 20480, 10240) if i < 40960 else glide(i, 1.0, 0.0, 40960, 4410))
	check("edits: a changed smoothing_ms applies while playing", off < 0, "off at %d" % off)

	p.schedule_macro("g", 0.5, 49152)
	playback.render_offline(8192)
	p.configuration = patch([], [], [macro("g", 0.9)])
	check("changed: a scheduled value stays", is_equal_approx(p.get_macro("g"), 0.5), str(p.get_macro("g")))
	AudioServer.unlock()
	p.free()

# A new playback counts its frames from 0: a glide under way must not be left behind.
func test_new_playback() -> void:
	var sound := patch([gain_effect(1.0, follow("g"))], [], [macro("g", 0.0, 1000.0)])
	var p := AudioSynthPlayer.new()
	p.configuration = sound
	root.add_child(p)
	AudioServer.lock()
	p.restart_stream()
	p.schedule_parameter_ramp("macro.g", 1.0, 0, SR)
	var first: SynthAudioStreamPlayback = p.get_stream_playback()
	p.schedule_note(69, 1.0, 0, -1)
	first.render_offline(1024)
	p.restart_stream()
	p.schedule_note(69, 1.0, 0, -1)
	var second: SynthAudioStreamPlayback = p.get_stream_playback()
	var out := second.render_offline(2000)
	AudioServer.unlock()
	check("new playback: a glide under way is finished", second != first and peak(out, 1000, 2000) > 0.3, str(peak(out, 1000, 2000)))
	p.free()

# A cue drives a macro through a catalog target.
func test_cue() -> void:
	var sound := patch([gain_effect(1.0, follow("danger"))], [], [macro("danger")])
	# A catalog takes only res:// configurations.
	var path := "res://test_macros_cue_tmp.tres"
	ResourceSaver.save(sound, path)
	var data := {"version": 1, "instruments": {"hum": {"config": path, "role": "pad", "description": "Test.", "polyphony": 2,
			"default_note": 69, "trim_db": 0.0, "controls": {
				"danger": {"target": "macro.danger", "lo": 0, "hi": 1},
				"typo": {"target": "macro.dnager", "lo": 0, "hi": 1}}}}}
	var catalog: CueCatalog = CatalogScript.from_dict(data)
	check("cue: a macro target gives no warning", catalog.errors.is_empty() and not str(catalog.warnings).contains("hum.danger"),
			str(catalog.errors) + str(catalog.warnings))
	var source := "param threat 0..1 = 0\nstate a:\n  s(\"hum\")\nbind hum.danger <- threat\n"
	var scenario := {"duration_cycles": 2.0, "tail_sec": 0.0, "events": [{"at": 1.0, "set_param": "threat", "value": 1.0}]}
	var result: Dictionary = RendererScript.render(source, scenario, catalog)
	var again: Dictionary = RendererScript.render(source, scenario, catalog)
	var frames: PackedVector2Array = result.get("frames", PackedVector2Array())
	var half := frames.size() / 2
	check("cue: a bind drives the macro", bool(result.get("ok", false)) and peak(frames, 0, half - 4000) == 0.0 and peak(frames, half + 8000, frames.size()) > 0.1,
			str(result.get("diagnostics", [])) + " %d frames, %f then %f" % [frames.size(), peak(frames, 0, half - 4000), peak(frames, half + 8000, frames.size())])
	check("cue: the same twice", differs(frames, again.get("frames", PackedVector2Array())) < 0, "")
	check("cue: a target the sound does not have is reported", catalog.is_dead_control("hum", "typo") and not catalog.is_dead_control("hum", "danger"), "")
	DirAccess.remove_absolute(path)

# --- Live ----------------------------------------------------------------------

var capture := AudioEffectCapture.new()
var captured := PackedVector2Array()
var player: AudioSynthPlayer
var step := 0
var wall := 0.0
var start := -1
var mark := 0

func live_sound() -> VASynthConfiguration:
	var f := LowPassFilter.new()
	drive(f.cutoff_parameter, follow("bright"), 5000.0, 300.0)
	var c := patch([f], [gain_effect(1.0, follow("level", 0.0, 0.5))], [macro("bright"), macro("level", 1.0)])
	c.output_bus = "Capture"
	return c

# The same three changes: through the mixer's schedule_macro(), and through every way
# a player takes them.
func live_schedule_mixer(m: SynthOfflineMixer) -> void:
	m.schedule_macro(0, "bright", 1.0, 1001)
	m.schedule_macro(0, "level", 0.25, 9000)
	m.schedule_macro(0, "bright", 0.3, 15000)
	m.schedule_macro(0, "level", 0.75, 19000)

func live_schedule_player() -> void:
	player.schedule_parameter_ramp("macro.bright", 1.0, start + 1001, 100)
	player.schedule_parameter("macro.level", 0.25, start + 9000)
	player.schedule_note(81, 0.0, start + 15000, -1, {"macro.bright": 0.3})
	player.schedule_macro("level", 0.75, start + 19000)

func play_again_sound() -> VASynthConfiguration:
	var c := patch([gain_effect(1.0, follow("g"))], [], [macro("g")])
	c.output_bus = "Capture"
	return c

func captured_from_sound(buffer: PackedVector2Array) -> int:
	var a := 0
	while a < buffer.size() and buffer[a] == Vector2.ZERO:
		a += 1
	return a

func next_step() -> void:
	step += 1
	wall = 0.0
	captured = PackedVector2Array()
	capture.clear_buffer()

func _initialize() -> void:
	test_values()
	test_schedule()
	test_silence()
	test_interrupted()
	test_ramps_in_silence()
	test_block_sizes()
	test_panned_tail()
	test_tail_while_moving()
	test_live_edits()
	test_zipper()
	test_names()
	test_player_values()
	test_saved()
	test_amplitude()
	test_tails()
	test_defaults_change()
	test_cue()
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Capture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)

func _process(delta: float) -> bool:
	wall += delta
	if wall > 20.0:
		check("live step finished in time", false, "step %d" % step)
		return finish()
	captured.append_array(capture.get_buffer(capture.get_frames_available()))
	match step:
		0: # Scheduled changes, against the offline mixer.
			if player == null:
				player = AudioSynthPlayer.new()
				player.configuration = live_sound()
				root.add_child(player)
			elif start < 0 and player.get_mixed_frames() > 0:
				AudioServer.lock()
				player.restart_stream()
				start = 512 * 40
				player.schedule_note(57, 1.0, start, -1)
				live_schedule_player()
				AudioServer.unlock()
				captured = PackedVector2Array()
				capture.clear_buffer()
			elif start >= 0 and player.get_mixed_frames() > start + 24000 + 4096:
				var m := mixer_for(live_sound())
				m.schedule_note(0, 57.0, 1.0, 0, -1)
				live_schedule_mixer(m)
				var expected := m.render(24000)
				var a := captured_from_sound(captured)
				var b := captured_from_sound(expected)
				var count := mini(captured.size() - a, expected.size() - b)
				var worst := 0.0
				for i in count:
					worst = maxf(worst, absf(captured[a + i].x - expected[b + i].x))
				check("live: scheduled macros equal the offline mixer", int(AudioServer.get_mix_rate()) == SR and count > 20000 and worst < 1.0e-4
						and peak(expected, 0, 24000) > 0.05, "%d samples, differs by %f" % [count, worst])
				check("live: get_macro gives the scheduled value", is_equal_approx(player.get_macro("level"), 0.75), str(player.get_macro("level")))
				next_step()
		1: # Set on every frame of the game, with no event.
			var free := player.get_free_event_slots()
			# Between two mixes: one in the middle of the loop would rightly play the 0.9.
			AudioServer.lock()
			for i in 50:
				player.set_macro("level", 0.9 if i < 49 else 0.0)
			AudioServer.unlock()
			check_once("live: set_macro queues nothing", player.get_free_event_slots() >= free, "%d, %d" % [free, player.get_free_event_slots()])
			if wall > 0.5 and captured.size() > 4096:
				check("live: the last value wins", peak(captured, captured.size() - 2048, captured.size()) == 0.0,
						str(peak(captured, captured.size() - 2048, captured.size())))
				player.set_macro("level", 1.0)
				next_step()
		2:
			if wall > 0.5 and captured.size() > 4096:
				var full := peak(captured, captured.size() - 2048, captured.size())
				check("live: set_macro is heard on a sounding note", full > 0.05, str(full))
				player.stream_paused = true
				player.set_macro("level", 0.0)
				next_step()
		3: # Set while paused: applied when it goes on, after what was due before.
			if wall > 0.2 and mark == 0:
				mark = 1
				player.schedule_macro("level", 1.0, player.get_mixed_frames())
				player.set_macro("level", 0.0)
			elif wall > 0.4:
				check("live: get_macro while paused", player.get_macro("level") == 0.0, str(player.get_macro("level")))
				player.stream_paused = false
				next_step()
		4:
			if wall > 0.5 and captured.size() > 4096:
				check("live: a value set while paused applies", peak(captured, captured.size() - 2048, captured.size()) == 0.0,
						str(peak(captured, captured.size() - 2048, captured.size())))
				player.set_macro("level", 0.6)
				player.stop()
				player.restart_stream()
				player.schedule_note(57, 1.0, 0, -1)
				next_step()
		5:
			if wall > 0.5 and captured.size() > 4096:
				var level := peak(captured, captured.size() - 2048, captured.size())
				check("live: a value stays across restart_stream", level > 0.02 and is_equal_approx(player.get_macro("level"), 0.6), str(level))
				player.free()
				player = null
				test_new_playback()
				test_on_playback()
				next_step()
		6: # play() on a player that is playing keeps the old playback for 100 ms.
			if player == null:
				player = AudioSynthPlayer.new()
				player.configuration = play_again_sound()
				root.add_child(player)
				mark = 0
			elif mark == 0 and wall > 0.3:
				mark = 1
				wall = 0.0
				AudioServer.lock()
				# Due in the block that fades the old playback out: not for the new one.
				player.schedule_macro("g", 0.3, player.get_mixed_frames() + 100)
				player.play()
				player.schedule_note(69, 1.0, 0, -1)
				player.schedule_parameter_ramp("macro.g", 1.0, 0, 2 * SR)
				AudioServer.unlock()
				captured = PackedVector2Array()
				capture.clear_buffer()
			elif mark == 1 and wall > 1.0 and captured.size() > 24000:
				var m := mixer_for(play_again_sound())
				m.schedule_note(0, 69.0, 1.0, 0, -1)
				m.schedule_parameter_ramp(0, "macro.g", 1.0, 0, 2 * SR)
				var expected := m.render(24000)
				var a := captured_from_sound(captured)
				var b := captured_from_sound(expected)
				var count := mini(captured.size() - a, expected.size() - b)
				var worst := 0.0
				for i in count:
					worst = maxf(worst, absf(captured[a + i].x - expected[b + i].x))
				check("live: a ramp glides after play() on a playing player", count > 20000 and worst < 1.0e-4 and peak(expected, 0, 24000) > 0.05,
						"%d samples, differs by %f" % [count, worst])
				player.free()
				return finish()
	return false

var checked_once: Array[String] = []

func check_once(name: String, ok: bool, detail: String) -> void:
	if not ok or not checked_once.has(name):
		checked_once.append(name)
		check(name, ok, detail)

func finish() -> bool:
	print("%d failure(s)" % failures.size())
	quit(0 if failures.is_empty() else 1)
	return true
