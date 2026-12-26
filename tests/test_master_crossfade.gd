extends SceneTree
# Changing the master effect chain while it plays: AudioSynthPlayer's
# crossfade_master_effects/schedule_master_effects/get_master_effects and
# SynthOfflineMixer.schedule_master_effects.
# Run: Godot --headless --path project -s ../tests/test_master_crossfade.gd
# Exits with code 0 when every check passes, 1 otherwise.

const RATE := 44100
const SWITCH := 353 # The fade of a change that asks for none: 8 ms

var failures: Array[String] = []
var player: AudioSynthPlayer
var waited := 0.0
var checked_live := false
var waiting_done := false
var closing := -1.0

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

# --- Sounds ---------------------------------------------------------------------

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	return chain

# A gain: a ClipDistortion that does not clip.
func gain(value: float, source: ModulationSource = null) -> ClipDistortion:
	var d := ClipDistortion.new()
	d.get_parameter("drive").base_value = 0.0
	d.get_parameter("threshold").base_value = 1.0
	d.get_parameter("hardness").base_value = 1.0
	d.get_parameter("mix").base_value = 1.0
	var out: ModulatedParameter = d.get_parameter("output_gain")
	out.mod_max = 1.0
	out.base_value = value
	if source != null:
		out.base_value = 0.0
		out.source = source
		out.mod_amount = 1.0
	return d

func delay(time: float, feedback: float, wet: float) -> DelayEffect:
	var d := DelayEffect.new()
	d.delay_time = time
	d.feedback_parameter.mod_max = 100.0
	d.feedback = feedback
	d.mix = wet
	return d

func reverb() -> Reverb:
	var r := Reverb.new()
	r.get_parameter("mix").base_value = 0.6
	r.get_parameter("room_size").base_value = 0.8
	return r

func low_pass(cutoff: float) -> LowPassFilter:
	var f := LowPassFilter.new()
	f.get_parameter("cutoff").base_value = cutoff
	return f

# A sine of level 0.2; `pad` swells and dies away slowly.
func patch(master: EffectChain = null, pad := false) -> VASynthConfiguration:
	var c := VASynthConfiguration.new()
	c.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 0.1
	var adsr := ADSR.new()
	adsr.attack = 0.3 if pad else 0.005
	adsr.decay = 0.01
	adsr.sustain_level = 1.0
	adsr.release = 0.4 if pad else 0.005
	amp.source = adsr
	c.amplitude_modulation = amp
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -24.0
	pitch.mod_max = 24.0
	c.pitch_modulation = pitch
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	c.pulse_width_modulation = width
	c.bottom_waveform = 0
	c.middle_waveform = 0
	c.top_waveform = 0
	c.master_effect_chain = master
	return c

# --- Rendering ------------------------------------------------------------------

# One note held from frame 0 to `off` (-1: to the end). `plan` schedules on the mixer.
func render(master: EffectChain, plan: Callable, frames: int, off := -1, block := 512, pad := false) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(patch(master, pad), 8)
	mixer.schedule_note(0, 69, 1.0, 0, off)
	if pad:
		mixer.schedule_note(0, 61, 1.0, 0, off)
		mixer.schedule_note(0, 64, 1.0, 0, off)
	plan.call(mixer)
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(mixer.render(mini(block, frames - out.size())))
	return out

func nothing(_m: SynthOfflineMixer) -> void:
	pass

func to(chain: EffectChain, frame: int, fade := 0) -> Callable:
	return func(m: SynthOfflineMixer) -> void: m.schedule_master_effects(0, chain, frame, fade)

# The largest step (order 1) or second difference (order 2: the high band).
func roughness(s: PackedVector2Array, from: int, upto: int, order: int) -> float:
	var worst := 0.0
	for i in range(maxi(from, order), mini(upto, s.size())):
		var d := s[i] - s[i - 1] if order == 1 else s[i] - 2.0 * s[i - 1] + s[i - 2]
		worst = maxf(worst, maxf(absf(d.x), absf(d.y)))
	return worst

func peak(s: PackedVector2Array, from: int, upto: int) -> float:
	var worst := 0.0
	for i in range(from, mini(upto, s.size())):
		worst = maxf(worst, maxf(absf(s[i].x), absf(s[i].y)))
	return worst

func difference(a: PackedVector2Array, b: PackedVector2Array, from: int, upto: int) -> float:
	var worst := 0.0
	for i in range(from, mini(upto, mini(a.size(), b.size()))):
		worst = maxf(worst, maxf(absf(a[i].x - b[i].x), absf(a[i].y - b[i].y)))
	return worst

# --- Checks ---------------------------------------------------------------------

func test_shares() -> void:
	var frames := 8000
	var dry := render(null, nothing, frames)
	var unity := chain_of([gain(1.0)])
	for pair: Array in [["empty to empty", null, EffectChain.new()], ["dry to unity", null, unity], ["unity to unity", unity, chain_of([gain(1.0)])], ["unity to dry", unity, null]]:
		var out := render(pair[1], to(pair[2], 3000, 2000), frames)
		var d := difference(dry, out, 0, frames)
		check("crossfade %s leaves the signal alone" % pair[0], d < 1e-6, "differs by %f" % d)

	# A scheduled change starts on its frame and the two shares add up to 1.
	var half := render(null, to(chain_of([gain(0.5)]), 3001, 1000), frames)
	var worst := 0.0
	for i in frames:
		var t := clampf((i - 3001) / 1000.0, 0.0, 1.0)
		worst = maxf(worst, absf(half[i].x - dry[i].x * (1.0 - 0.5 * t)))
	check("the fade is linear from the frame asked for", worst < 1e-6, "off by %f" % worst)
	var at := render(null, to(chain_of([gain(0.0)]), 3001), frames)
	check("untouched before that frame", difference(dry, at, 0, 3002) == 0.0 and difference(dry, at, 3002, 3100) > 0.0)
	check("a change without a time fades over 8 ms", peak(at, 3001 + SWITCH, frames) == 0.0 and peak(at, 3001 + SWITCH - 40, 3001 + SWITCH) > 0.0,
			"peak after %f" % peak(at, 3001 + SWITCH, frames))

func test_tail() -> void:
	var frames := RATE
	var chain := chain_of([delay(0.1, 0.6, 0.5)])
	# The note ends at 0.25 s; the change is at 0.3 s.
	var kept := render(chain, nothing, frames, RATE / 4)
	var changed := render(chain, to(null, RATE * 3 / 10), frames, RATE / 4)
	var a := peak(kept, RATE * 4 / 10, RATE * 6 / 10)
	var b := peak(changed, RATE * 4 / 10, RATE * 6 / 10)
	check("the old delay rings on after the change", a > 0.01 and b > 0.9 * a, "%f against %f without a change" % [b, a])
	var rev := chain_of([reverb()])
	kept = render(rev, nothing, frames, RATE / 4)
	changed = render(rev, to(chain_of([low_pass(2000.0)]), RATE * 3 / 10), frames, RATE / 4)
	a = peak(kept, RATE / 2, RATE * 3 / 4)
	b = peak(changed, RATE / 2, RATE * 3 / 4)
	check("the old reverb rings on after the change", a > 0.001 and b > 0.9 * a, "%f against %f without a change" % [b, a])
	check("a delay rings out to the end", difference(kept, changed, 0, RATE * 3 / 10) == 0.0)

func test_clicks() -> void:
	var at := RATE / 2 + 17
	var frames := RATE
	var cases := {
		"reverb to dry": [chain_of([reverb()]), null],
		"dry to low pass": [null, chain_of([low_pass(300.0)])],
		"delay to delay": [chain_of([delay(0.11, 0.5, 0.5)]), chain_of([delay(0.073, 0.5, 0.5)])],
		"low pass to dry": [chain_of([low_pass(300.0)]), null],
	}
	for pad: bool in [false, true]:
		for label: String in cases:
			var out := render(cases[label][0], to(cases[label][1], at), frames, -1, 512, pad)
			var before := render(cases[label][0], nothing, frames, -1, 512, pad)
			var after := render(cases[label][1], nothing, frames, -1, 512, pad)
			for order: int in [1, 2]:
				var steady := maxf(roughness(before, RATE / 4, frames, order), roughness(after, RATE / 4, frames, order))
				var seen := roughness(out, at - 64, at + RATE / 4, order)
				# The corners of a linear fade over 8 ms give a second difference
				# of the size of the sound's own; a jump gives a hundred times it.
				var allowed := steady * (1.15 if order == 1 else 2.5)
				check("no click, %s, %s, order %d" % [label, "pad" if pad else "sine", order], seen < allowed,
						"%f against %f in steady sound" % [seen, steady])

func test_blocks() -> void:
	var first := chain_of([delay(0.05, 0.5, 0.5)])
	var plan := func(m: SynthOfflineMixer) -> void:
		m.schedule_master_effects(0, chain_of([reverb()]), 5000, 3000)
		m.schedule_master_effects(0, chain_of([low_pass(900.0)]), 6000, 3000)
		m.schedule_master_effects(0, null, 6100, 3000)
		m.schedule_master_effects(0, chain_of([gain(0.5)]), 6150, 3000)
		m.schedule_master_effects(0, chain_of([delay(0.03, 0.3, 0.5)]), 6170)
	var reference := render(first, plan, 30000, 20000, 512)
	for block: int in [64, 1000]:
		var out := render(first, plan, 30000, 20000, block)
		var d := difference(reference, out, 0, 30000)
		check("the same samples in blocks of %d" % block, d == 0.0, "differs by %f" % d)

func test_quick_changes() -> void:
	var frames := RATE
	var dry := render(null, nothing, frames)
	for count: int in [3, 10]:
		for step: int in [0, 20, 600]:
			var plan := func(m: SynthOfflineMixer) -> void:
				for i in count - 1:
					m.schedule_master_effects(0, chain_of([delay(0.02 + 0.003 * i, 0.3, 0.3)]), 10000 + step * i, 4000)
				m.schedule_master_effects(0, chain_of([gain(0.5)]), 10000 + step * (count - 1), 4000)
			var out := render(chain_of([delay(0.04, 0.3, 0.3)]), plan, frames)
			var steady := roughness(render(chain_of([delay(0.04, 0.3, 0.3)]), nothing, frames), 4000, frames, 2)
			var label := "%d changes %d frames apart" % [count, step]
			check("no click with " + label, roughness(out, 9000, frames, 2) < steady * 2.5,
					"%f against %f" % [roughness(out, 9000, frames, 2), steady])
			var worst := 0.0
			for i in range(RATE * 3 / 4, frames):
				worst = maxf(worst, absf(out[i].x - 0.5 * dry[i].x))
			check("the last one stays after " + label, worst < 1e-5, "off by %f" % worst)

func test_idle_and_start() -> void:
	var frames := 8000
	var chain := chain_of([delay(0.01, 0.5, 0.5)])
	var configured := render(chain, nothing, frames)
	var asked := render(null, to(chain, 0, 4000), frames)
	check("a chain asked for before anything sounds is there from the first sample", difference(configured, asked, 0, frames) == 0.0,
			"differs by %f" % difference(configured, asked, 0, frames))
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(patch(chain_of([delay(0.01, 0.5, 0.5)])), 8)
	mixer.render(4000)
	mixer.schedule_master_effects(0, chain_of([gain(0.5)]), 5000, 4000)
	mixer.schedule_note(0, 69, 1.0, 6000, -1)
	var out := mixer.render(8000)
	var later := SynthOfflineMixer.new()
	later.init(RATE)
	later.add_track(patch(chain_of([gain(0.5)])), 8)
	later.render(4000)
	later.schedule_note(0, 69, 1.0, 6000, -1)
	var d := difference(out, later.render(8000), 0, 8000)
	check("while idle the change is made at once", d == 0.0, "differs by %f" % d)

func test_endless_echo() -> void:
	var frames := RATE * 14
	# Echoes that would take minutes to die away.
	var endless := chain_of([delay(0.2, 0.995, 0.5)])
	var out := render(endless, to(null, RATE / 2), frames, RATE / 4)
	check("a very long echo still sounds after 9 s", peak(out, RATE * 9, RATE * 10) > 0.02, str(peak(out, RATE * 9, RATE * 10)))
	check("and is let go after about 12 s", peak(out, int(RATE * 12.6), frames) == 0.0, str(peak(out, int(RATE * 12.6), frames)))
	var steady := roughness(out, RATE * 5, RATE * 6, 2)
	check("without a cut", roughness(out, RATE * 10, int(RATE * 12.6), 2) <= steady * 1.05
			and peak(out, int(RATE * 12.3), int(RATE * 12.6)) < 0.1 * peak(out, RATE * 9, RATE * 10),
			"%f against %f" % [roughness(out, RATE * 10, int(RATE * 12.6), 2), steady])
	# A loop gain of 1 reports a short tail: the echoes are faded out at its end.
	out = render(chain_of([delay(0.2, 1.0, 0.5)]), to(null, RATE / 2), RATE * 4, RATE / 4)
	check("a frozen echo is faded out too", peak(out, RATE, RATE * 3 / 2) > 0.02 and peak(out, RATE * 3, RATE * 4) == 0.0,
			"%f, %f" % [peak(out, RATE, RATE * 3 / 2), peak(out, RATE * 3, RATE * 4)])

func test_parameters() -> void:
	var frames := 8000
	var dry := render(null, nothing, frames)
	# A value set for the frame of the change, and one set before it.
	var plan := func(m: SynthOfflineMixer) -> void:
		m.schedule_master_effects(0, chain_of([gain(1.0)]), 3000, 2000)
		m.schedule_parameter(0, "master.fx0.output_gain", 0.5, 1000)
		m.schedule_parameter(0, "master.fx0.output_gain", 0.0, 3000)
	var out := render(chain_of([gain(1.0)]), plan, frames)
	var worst := 0.0
	for i in range(1100, frames):
		var t := clampf((i - 3000) / 2000.0, 0.0, 1.0)
		worst = maxf(worst, absf(out[i].x - dry[i].x * 0.5 * (1.0 - t)))
	check("master.fx0 reaches the chain in use on its frame, the outgoing one keeps its value", worst < 1e-6, "off by %f" % worst)

	# A macro goes on moving both.
	var source := SynthMacroModSource.new()
	source.macro = "g"
	var other := SynthMacroModSource.new()
	other.macro = "g"
	var config := patch(chain_of([gain(0.0, source)]))
	var m1 := SynthMacro.new()
	m1.name = "g"
	m1.default_value = 1.0
	m1.smoothing_ms = 0.0
	config.macros = [m1]
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(config, 4)
	mixer.schedule_note(0, 69, 1.0, 0, -1)
	mixer.schedule_master_effects(0, chain_of([gain(0.0, other)]), 2000, 4000)
	mixer.schedule_macro(0, "g", 0.25, 4096)
	out = mixer.render(frames)
	worst = 0.0
	for i in range(4200, frames):
		worst = maxf(worst, absf(out[i].x - dry[i].x * 0.25))
	check("a macro moves the old and the new chain", worst < 1e-6, "off by %f" % worst)

	# A level source in a chain that is faded to, and a delay in beats.
	var level := SynthLevelModSource.new()
	var synced := delay(0.5, 0.0, 1.0)
	synced.delay_beats = 0.25
	mixer = SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(patch(chain_of([gain(1.0)])), 4)
	mixer.schedule_tempo(150.0, 0, 0.0)
	mixer.schedule_note(0, 69, 1.0, 0, 3000)
	mixer.schedule_master_effects(0, chain_of([gain(0.0, level)]), 500)
	mixer.schedule_master_effects(0, chain_of([synced]), 1000)
	out = mixer.render(RATE / 2)
	var echo := int(RATE * 0.1) # A sixteenth at 150 BPM
	check("a delay in beats follows the tempo after a change", peak(out, 3000 + 400, echo + 900) == 0.0 and peak(out, echo + 1500, echo + 2900) > 0.05,
			"%f and %f" % [peak(out, 3400, echo + 900), peak(out, echo + 1500, echo + 2900)])

func test_runaway() -> void:
	var frames := RATE
	var dry := render(null, nothing, frames)
	var bad := chain_of([delay(0.01, 2.0, 0.5)])
	# Changed while it grows, long before it is left out.
	var out := render(bad, to(chain_of([gain(0.5)]), 900, 20000), frames)
	var finite := true
	for v: Vector2 in out:
		finite = finite and is_finite(v.x) and is_finite(v.y)
	var worst := 0.0
	for i in range(RATE / 2, frames):
		worst = maxf(worst, absf(out[i].x - 0.5 * dry[i].x))
	check("an old chain that runs away does not mute the new one", finite and worst < 1e-5 and peak(out, 2000, 20000) > 0.05,
			"finite %s, off by %f" % [finite, worst])

func test_many() -> void:
	var chains: Array[EffectChain] = [chain_of([delay(0.02, 0.4, 0.5)]), chain_of([reverb()]), null, chain_of([low_pass(800.0)])]
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(patch(), 4)
	mixer.schedule_note(0, 69, 1.0, 0, -1)
	var at := 0
	var settled := 0
	for round_number in 6:
		for i in 40:
			mixer.schedule_master_effects(0, chains[i % chains.size()], at + i * 700, 500)
		at += 40 * 700
		mixer.render(40 * 700)
		if round_number == 1:
			settled = OS.get_static_memory_usage()
	var grown := OS.get_static_memory_usage() - settled
	# A reverb alone is several hundred kilobytes.
	check("160 changes later no more memory is held", grown < 1_000_000, "%d bytes" % grown)

# Panned and unison voices reach the chains as two sides.
func stereo_render(master: EffectChain, plan: Callable, frames: int) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	var config := patch(master)
	config.unison = 3
	config.unison_spread = 1.0
	mixer.add_track(config, 8)
	mixer.schedule_note(0, 57, 1.0, 0, -1, {"pan": -0.7})
	mixer.schedule_note(0, 64, 1.0, 0, -1, {"pan": 0.9})
	plan.call(mixer)
	return mixer.render(frames)

func test_sides() -> void:
	var frames := 16000
	var dry := stereo_render(null, nothing, frames)
	var apart := 0.0
	for v: Vector2 in dry:
		apart = maxf(apart, absf(v.x - v.y))
	check("the panned voices differ left and right", apart > 0.05, str(apart))
	var plan := func(m: SynthOfflineMixer) -> void:
		m.schedule_master_effects(0, chain_of([gain(1.0)]), 2000, 3000)
		m.schedule_master_effects(0, null, 8000, 3000)
	var out := stereo_render(chain_of([gain(1.0)]), plan, frames)
	var d := difference(dry, out, 0, frames)
	check("both sides are kept through changes and ring-outs", d < 1e-6, "differs by %f" % d)

# Objects alive after changes: chains that are done with have to be released.
func test_release() -> void:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(patch(), 4)
	mixer.schedule_note(0, 69, 1.0, 0, -1)
	var at := 0
	var settled := 0
	for round_number in 8:
		for i in 40:
			mixer.schedule_master_effects(0, chain_of([delay(0.02, 0.4, 0.5), gain(0.5)]), at + i * 700, 500)
		at += 40 * 700
		mixer.render(40 * 700)
		if round_number == 1:
			settled = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var grown := int(Performance.get_monitor(Performance.OBJECT_COUNT)) - settled
	# A chain of these is about ten objects; 240 changes were made since.
	check("chains that are done with are released", grown < 100, "%d objects more" % grown)

func test_tempo_of_outgoing() -> void:
	var frames := RATE * 3 / 2
	var synced := delay(0.5, 0.6, 1.0)
	synced.delay_beats = 0.5
	var chain := chain_of([synced])
	var slower := func(m: SynthOfflineMixer) -> void: m.schedule_tempo(90.0, 6000, 0.0)
	var both := func(m: SynthOfflineMixer) -> void:
		m.schedule_master_effects(0, null, 4000)
		m.schedule_tempo(90.0, 6000, 0.0)
	# The note is over before the change, so both chains have had all their input.
	var kept := render(chain, slower, frames, 2000)
	var steady := render(chain, nothing, frames, 2000)
	var changed := render(chain, both, frames, 2000)
	check("the tempo moves the echoes", difference(kept, steady, 6000, frames) > 0.02)
	var d := difference(kept, changed, 4000, frames)
	check("the outgoing chain follows the tempo", d < 1e-6, "differs by %f" % d)

func test_silence() -> void:
	var frames := RATE
	var chain := chain_of([delay(0.1, 0.8, 0.5)])
	var plan := func(m: SynthOfflineMixer) -> void:
		m.schedule_master_effects(0, null, 6000)
		m.schedule_silence(0, 12000)
	var out := render(chain, plan, frames, 4000)
	check("the old chain is ringing", peak(out, 8000, 12000) > 0.01)
	check("schedule_silence ends the ring-out", peak(out, 12000, frames) == 0.0, str(peak(out, 12000, frames)))

# The voice has just ended: whether there is a fade must not depend on the blocks.
func test_blocks_after_a_gap() -> void:
	# The note is over at 3221: these lie on both sides of where it stops counting.
	for start: int in [3230, 3350, 3600, 4100, 5200, 5300, 5700, 6500]:
		var outs: Array[PackedVector2Array] = []
		for block: int in [64, 512, 1000]:
			var plan := func(m: SynthOfflineMixer) -> void:
				m.schedule_note(0, 69, 1.0, start, -1)
				m.schedule_master_effects(0, chain_of([gain(0.0)]), start, 8000)
			outs.append(render(null, plan, 12000, 3000, block))
		var d := maxf(difference(outs[0], outs[1], 0, 12000), difference(outs[0], outs[2], 0, 12000))
		check("a change at %d, after a gap, sounds the same in any block size" % start, d == 0.0, "differs by %f" % d)

# A note whose amplitude a square LFO switches off and on. Ends at no frame.
func gated(rate: float, phase := 0.0) -> VASynthConfiguration:
	var config := patch()
	var lfo := LFO.new()
	lfo.wave_type = 1 # Square
	lfo.rate = rate
	lfo.phase_offset = phase
	config.amplitude_modulation.source = lfo
	return config

func render_config(config: VASynthConfiguration, plan: Callable, frames: int, controls := {}) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(config, 4)
	mixer.schedule_note(0, 69, 1.0, 0, -1, controls)
	plan.call(mixer)
	return mixer.render(frames)

func total(s: PackedVector2Array, from: int, upto: int) -> float:
	var sum := 0.0
	for i in range(from, upto):
		sum += absf(s[i].x) + absf(s[i].y)
	return sum

# A fade asked for in a gap of a held note is still a fade.
func test_gated_note() -> void:
	for rate: float in [2.0, 8.0]:
		var config := gated(rate)
		var frames := RATE * 2
		var kept := render_config(config, nothing, frames)
		var lowest := 1.0
		for moment in 9:
			var at := RATE / 2 + moment * RATE / 16
			var out := render_config(config, to(chain_of([gain(0.0)]), at, RATE * 2), frames)
			lowest = minf(lowest, total(out, at, at + RATE / 2) / total(kept, at, at + RATE / 2))
		check("a fade fades at any moment of a note gated at %d Hz" % int(rate), lowest > 0.6, "lowest level %f" % lowest)
	# Silent from the start: the chain asked for is there with the first sound.
	var late := gated(2.0, 0.5)
	var reference := render_config(late, nothing, RATE)
	var first := 0
	while first < RATE - 1 and reference[first] == Vector2.ZERO:
		first += 1
	var out := render_config(late, to(chain_of([gain(0.0)]), 1000, RATE * 2), RATE)
	check("before the first sound a change is made at once", first > 1000 and peak(out, 0, RATE) == 0.0,
			"first sound at %d, peak %f" % [first, peak(out, 0, RATE)])

# Nothing in the middle: the voices are only on the sides.
func test_panned_only() -> void:
	var pan := {"pan": -0.7}
	var kept := render_config(patch(), nothing, 12000, pan)
	var out := render_config(patch(), to(chain_of([gain(0.0)]), 3000, 8000), 12000, pan)
	var worst := 0.0
	for i in 12000:
		var left := 1.0 - clampf((i - 3000) / 8000.0, 0.0, 1.0)
		worst = maxf(worst, maxf(absf(out[i].x - kept[i].x * left), absf(out[i].y - kept[i].y * left)))
	check("voices that are only panned fade too", worst < 1e-6 and peak(kept, 3000, 12000) > 0.05, "off by %f" % worst)

# --- The player -------------------------------------------------------------------

func test_player() -> void:
	var own := chain_of([gain(1.0)])
	var cave := chain_of([reverb(), gain(0.8)])
	var config := patch(own)
	player = AudioSynthPlayer.new()
	root.add_child(player)
	player.configuration = config
	check("the chain in use is the configuration's", player.get_master_effects() == own)
	player.crossfade_master_effects(cave, 0.5)
	check("after a crossfade it is the player's", player.get_master_effects() == cave)
	check("and the configuration is not touched", config.master_effect_chain == own)
	check("its parameters are those of the new chain", player.has_parameter("master.fx1.output_gain") and not player.has_parameter("master.fx0.output_gain"))
	player.set_parameter("master.fx1.output_gain", 0.3)
	check("set_parameter writes the new chain", is_equal_approx(cave.effects[1].get_parameter("output_gain").base_value, 0.3))
	player.restart_stream()
	check("restart_stream() keeps it", player.get_master_effects() == cave and player.has_parameter("master.fx1.output_gain"))
	player.stop()
	player.crossfade_master_effects(null, 1.0)
	check("asked for while stopped", player.get_master_effects() == null)
	player.play()
	player.configuration = config
	check("assigning a configuration brings its chain back", player.get_master_effects() == own)
	player.schedule_note(69, 1.0, 0, 4410)

# While the Dummy audio driver mixes.
func test_player_live() -> void:
	var cave := chain_of([delay(0.05, 0.5, 0.5)])
	for i in 2000:
		player.crossfade_master_effects(cave if i % 2 == 0 else null, 0.01)
		if i % 50 == 0:
			OS.delay_msec(12) # Lets the queue drain
	player.stream_paused = true
	for i in 2000:
		player.crossfade_master_effects(cave if i % 2 == 0 else null)
	check("changes while paused do not fill the queue", player.get_master_effects() == null)
	player.stream_paused = false
	check("scheduled on the player", player.schedule_master_effects(cave, player.get_mixed_frames() + RATE * 2, 1000)
			and player.get_master_effects() == cave)
	check("until its frame the parameters are those of the chain in use", not player.has_parameter("master.fx0.delay_time"))
	player.crossfade_master_effects(chain_of([gain(0.5)]))
	check("a crossfade cancels the scheduled change", player.has_parameter("master.fx0.output_gain") and not player.has_parameter("master.fx0.delay_time"))
	player.stop()
	player.crossfade_master_effects(null)

# Runs while the Dummy driver mixes: frames pass, and the player is heard.
func wait_frames(frames: int) -> void:
	var until := player.get_mixed_frames() + frames
	var started := Time.get_ticks_msec()
	while player.get_mixed_frames() < until and Time.get_ticks_msec() - started < 5000:
		await process_frame

# The level once it has settled.
func level() -> float:
	await wait_frames(RATE / 3)
	return player.get_level()

func stored(chain: EffectChain) -> float:
	return chain.effects[0].get_parameter("output_gain").base_value

func test_player_waiting() -> void:
	var own := chain_of([gain(1.0)])
	var cave := chain_of([gain(0.8), delay(0.01, 0.0, 0.0)])
	player.meter_enabled = true
	player.configuration = patch(own)
	player.restart_stream()
	player.schedule_note(69, 1.0, 0, -1)
	var full := await level()
	check("the held note is heard", full > 0.01, str(full))

	player.schedule_master_effects(cave, player.get_mixed_frames() + RATE * 2)
	player.set_parameter("master.fx0.output_gain", 0.1)
	check("while a change waits set_parameter stores into the chain in use",
			is_equal_approx(stored(own), 0.1) and is_equal_approx(stored(cave), 0.8), "%f, %f" % [stored(own), stored(cave)])
	check("has_parameter answers for the chain in use", not player.has_parameter("master.fx1.mix"))
	var waiting := await level()
	check("and is heard in it", absf(waiting / full - 0.1) < 0.02, str(waiting / full))
	await wait_frames(RATE * 2)
	var after := await level()
	check("after the change the new chain has its own value", absf(after / full - 0.8) < 0.02, str(after / full))
	check("has_parameter follows", player.has_parameter("master.fx1.mix"))
	player.set_parameter("master.fx0.output_gain", 0.5)
	check("set_parameter then stores into the new chain", is_equal_approx(stored(own), 0.1) and is_equal_approx(stored(cave), 0.5),
			"%f, %f" % [stored(own), stored(cave)])
	var changed := await level()
	player.restart_stream()
	player.schedule_note(69, 1.0, 0, -1)
	var restarted := await level()
	check("and a restart sounds the same", absf(changed / full - 0.5) < 0.02 and absf(restarted / changed - 1.0) < 0.02,
			"%f, %f" % [changed / full, restarted / full])

	# A restart before the frame begins with the chain asked for, and set_parameter goes to it.
	player.configuration = patch(own)
	player.schedule_master_effects(cave, player.get_mixed_frames() + RATE * 30)
	player.restart_stream()
	player.set_parameter("master.fx0.output_gain", 0.3)
	check("restarted before the frame, set_parameter goes to the chain that plays", is_equal_approx(stored(cave), 0.3), str(stored(cave)))

	# play() in the same frame: the value is for the new playback and its chain.
	stored_reset(own, cave)
	player.configuration = patch(own)
	player.restart_stream()
	await level()
	player.schedule_master_effects(cave, player.get_mixed_frames() + RATE * 30)
	player.play()
	player.set_parameter("master.fx0.output_gain", 0.3)
	player.schedule_note(69, 1.0, 0, -1)
	var replayed := await level()
	check("set_parameter right after play() reaches the new playback's chain",
			is_equal_approx(stored(cave), 0.3) and is_equal_approx(stored(own), 1.0) and absf(replayed / full - 0.3) < 0.02,
			"%f, %f, %f" % [stored(cave), stored(own), replayed / full])

	# A change without a frame cancels the ones still scheduled.
	stored_reset(own, cave)
	player.configuration = patch(own)
	player.restart_stream()
	player.schedule_note(69, 1.0, 0, -1)
	await level()
	var at := player.get_mixed_frames() + RATE
	player.schedule_master_effects(chain_of([gain(0.0)]), at)
	await wait_frames(4096)
	player.crossfade_master_effects(chain_of([gain(0.5)]), 0.01)
	await wait_frames(RATE)
	var kept := await level()
	check("a change without a frame cancels the scheduled one", absf(kept / full - 0.5) < 0.02, str(kept / full))
	player.set_parameter("master.fx0.output_gain", 0.2)
	var moved := await level()
	check("and its parameters stay the ones addressed", absf(moved / full - 0.2) < 0.02, str(moved / full))
	player.stop()

func run_waiting() -> void:
	await test_player_waiting()
	waiting_done = true
	waited = 0.0

func stored_reset(own: EffectChain, cave: EffectChain) -> void:
	own.effects[0].get_parameter("output_gain").base_value = 1.0
	cave.effects[0].get_parameter("output_gain").base_value = 0.8

func _initialize() -> void:
	test_shares()
	test_tail()
	test_clicks()
	test_blocks()
	test_quick_changes()
	test_idle_and_start()
	test_endless_echo()
	test_parameters()
	test_runaway()
	test_many()
	test_sides()
	test_release()
	test_tempo_of_outgoing()
	test_silence()
	test_blocks_after_a_gap()
	test_gated_note()
	test_panned_only()

func _process(delta: float) -> bool:
	if player == null:
		test_player()
		return false
	waited += delta
	if closing >= 0.0:
		closing += delta
		if closing < 0.3:
			return false
		print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
		quit(0 if failures.is_empty() else 1)
		return true
	if player.get_mixed_frames() == 0 and waited < 10.0:
		return false
	if not checked_live:
		checked_live = true
		test_player_live()
		run_waiting()
		return false
	if not waiting_done:
		return false
	if waited < 0.5: # The mix lets go of the stopped playback
		return false
	player.free()
	closing = 0.0
	return false
