extends SceneTree
# What the engine keeps between samples so as not to work it out again has to
# notice every change of its inputs: the effects' parameter lookup, the
# multi-tap delay's taps, the one pole coefficients of the delays and the
# overdrive, and the oscillator's choice of which waveforms to compute. Each is
# compared with an instance that had the settings from the start.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_hot_path.gd

const SR := 44100
const SINE := 0
const SQUARE := 1
const TRIANGLE := 2
const SAW := 3
const PULSE := 6

# Effects and settings for the cached values: "old" is in use first, "new" is
# what it changes to. Feedback is 0 where the line would otherwise remember the
# old settings for good.
const CACHED := {
	"MultiTapDelay base_delay": ["MultiTapDelay", "base_delay", 0.06, 0.1, {"feedback": 0.0}],
	"MultiTapDelay spread": ["MultiTapDelay", "spread", 0.5, 1.0, {"feedback": 0.0, "base_delay": 0.02}],
	"MultiTapDelay taps": ["MultiTapDelay", "taps", 3.0, 6.0, {"feedback": 0.0, "base_delay": 0.02}],
	"MultiTapDelay fewer taps": ["MultiTapDelay", "taps", 6.0, 3.0, {"feedback": 0.0, "base_delay": 0.02}],
	"MultiTapDelay decay": ["MultiTapDelay", "decay", 0.3, 0.8, {"feedback": 0.0, "base_delay": 0.02}],
	"FilteredDelay lp_freq": ["FilteredDelay", "lp_freq", 0.1, 0.9, {"feedback": 0.0, "delay_time": 0.02}],
	"FilteredDelay hp_freq": ["FilteredDelay", "hp_freq", 0.1, 0.7, {"feedback": 0.0, "delay_time": 0.02}],
	"TapeDelay filtering": ["TapeDelay", "filtering", 0.1, 0.9, {"feedback": 0.0, "delay_time": 0.02}],
	"OverdriveDistortion tone": ["OverdriveDistortion", "tone", 0.1, 0.9, {}],
}
# Long enough for filters and read positions to settle after a change.
const SETTLE := 12000
const COMPARE := 2000

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make(cls: String, values: Dictionary, sr := SR) -> SynthAudioEffect:
	var fx: SynthAudioEffect = ClassDB.instantiate(cls)
	for name: String in values:
		fx.get_parameter(name).base_value = values[name]
	fx.set_sample_rate(sr)
	fx.reset()
	return fx

func context() -> SynthNoteContext:
	var ctx := SynthNoteContext.new()
	ctx.note_on(60.0, 1.0)
	return ctx

func noise(count: int, seed_value: int) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var out := PackedFloat32Array()
	out.resize(count)
	for i in count:
		out[i] = rng.randf_range(-0.5, 0.5)
	return out

func run(fx: SynthAudioEffect, input: PackedFloat32Array, ctx: SynthNoteContext = null) -> PackedFloat32Array:
	if ctx == null:
		ctx = context()
	var out := PackedFloat32Array()
	out.resize(input.size())
	for i in input.size():
		out[i] = fx.process_sample(input[i], ctx)
	return out

# The largest difference over the last `count` samples of each.
func difference(a: PackedFloat32Array, b: PackedFloat32Array, count: int) -> float:
	var largest := 0.0
	for i in range(1, count + 1):
		largest = maxf(largest, absf(a[a.size() - i] - b[b.size() - i]))
	return largest

func check_cached(label: String, cls: String, name: String, old: float, new: float, fixed: Dictionary) -> void:
	var at_old := fixed.duplicate()
	at_old[name] = old
	var at_new := fixed.duplicate()
	at_new[name] = new
	var first := noise(3000, 1)
	var rest := noise(SETTLE + COMPARE, 2)
	var both := first.duplicate()
	both.append_array(rest)

	var expected := run(make(cls, at_new), both)
	var unchanged := run(make(cls, at_old), both)
	check(label + " is heard", difference(expected, unchanged, COMPARE) > 1.0e-4, "%.6f between the two settings" % difference(expected, unchanged, COMPARE))

	# Set by a script or a parameter ramp: both write base_value.
	var scripted := make(cls, at_old)
	run(scripted, first)
	scripted.get_parameter(name).base_value = new
	var d := difference(run(scripted, rest), expected, COMPARE)
	check(label + " follows a script", d < 1.0e-5, "off by %.8f" % d)

	# Moved by a modulation source while it runs.
	var modulated := make(cls, at_old)
	var p: ModulatedParameter = modulated.get_parameter(name)
	p.source = ArticulationModSource.new()
	p.mod_amount = 1.0
	p.mod_type = 2 # Absolute: the source's value is the parameter's
	var ctx := context()
	ctx.articulation = old
	var at_start: float = p.get_value(ctx)
	run(modulated, first, ctx)
	ctx.articulation = new
	var moved: float = p.get_value(ctx)
	d = difference(run(modulated, rest, ctx), expected, COMPARE)
	if absf(at_start - old) < 1.0e-6 and absf(moved - new) < 1.0e-6:
		check(label + " follows modulation", d < 1.0e-5, "off by %.8f" % d)
	else:
		check(label + " follows modulation", false, "the source gives %f and %f, not %f and %f" % [at_start, moved, old, new])

	# Sample rate, reset() and duplicate() of an instance that has been in use.
	var used := make(cls, at_new)
	run(used, first)
	used.set_sample_rate(48000)
	used.reset()
	check(label + " follows the sample rate", run(used, rest) == run(make(cls, at_new, 48000), rest), "48 kHz after 44.1 kHz")
	used.set_sample_rate(SR)
	used.reset()
	check(label + " is fresh after reset()", run(used, rest) == run(make(cls, at_new), rest), "")

	check_reused_voice(label, cls, name, old, new, fixed)

# One voice, two notes, the setting changed between them: the second note is what
# it is when the setting was never anything else.
func check_reused_voice(label: String, cls: String, name: String, old: float, new: float, fixed: Dictionary) -> void:
	var out: Array[PackedVector2Array] = []
	for start: float in [new, old]:
		var values := fixed.duplicate()
		values[name] = start
		var config := VASynthConfiguration.new()
		var level := ModulatedParameter.new()
		level.base_value = 0.5
		config.amplitude_modulation = level
		var chain := EffectChain.new()
		chain.add_effect(make(cls, values))
		config.effect_chain = chain
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(config, 1)
		mixer.schedule_note(track, 57.0, 1.0, 0, 2000)
		mixer.schedule_parameter(track, "fx0." + name, new, 3000)
		mixer.schedule_note(track, 64.0, 1.0, 20000, 40000)
		out.append(mixer.render(40000))
	var worst := 0.0
	for i in range(34000, 40000):
		worst = maxf(worst, absf(out[0][i].x - out[1][i].x))
	check(label + " follows in a reused voice", worst < 1.0e-4, "off by %.8f" % worst)

# A parameter object put in place of another one has to be the one that is read.
func check_replaced_parameters(setter: String) -> void:
	var classes := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect"))
	classes.sort()
	var input := noise(3000, 3)
	for cls: String in classes:
		if not ClassDB.can_instantiate(cls):
			continue
		var wrong: Array[String] = []
		for name: String in (ClassDB.instantiate(cls) as SynthAudioEffect).get_parameters():
			var used := make(cls, {})
			run(used, input)
			var replacement: ModulatedParameter = used.get_parameter(name).duplicate()
			# Far from the default, inside the range.
			var middle := 0.5 * (replacement.mod_min + replacement.mod_max)
			replacement.base_value = replacement.mod_max * 0.9 if replacement.base_value <= middle else replacement.mod_min + 0.1 * (replacement.mod_max - replacement.mod_min)
			used.call(setter, name, replacement)
			used.reset()
			var fresh: SynthAudioEffect = ClassDB.instantiate(cls)
			fresh.set_parameter(name, replacement.duplicate())
			fresh.set_sample_rate(SR)
			fresh.reset()
			if run(used, input) != run(fresh, input):
				wrong.append(name)
		check("%s reads a parameter replaced with %s()" % [cls, setter], wrong.is_empty(), "stale: %s" % ", ".join(wrong) if not wrong.is_empty() else "all of them")

func voice(bottom: int, middle: int, top: int, morph: float) -> PackedFloat32Array:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = bottom
	config.middle_waveform = middle
	config.top_waveform = top
	var blend := ModulatedParameter.new()
	blend.base_value = morph
	config.waveform_modulation = blend
	var level := ModulatedParameter.new()
	level.base_value = 1.0
	config.amplitude_modulation = level
	return SynthOfflineRenderer.render_note(config, 57.0, 1.0, 0.1)

func check_blend() -> void:
	# [position, the slots heard there]. Close to a pure waveform its neighbour is still in it.
	for case: Array in [[0.0, [0]], [0.0025, [0, 1]], [0.25, [0, 1]], [0.4975, [0, 1]], [0.5, [1]],
			[0.5025, [1, 2]], [0.75, [1, 2]], [0.9975, [1, 2]], [1.0, [2]]]:
		var morph: float = case[0]
		var heard: Array = case[1]
		var slots := [SINE, SQUARE, SAW]
		var reference := voice(slots[0], slots[1], slots[2], morph)
		for slot in 3:
			var other := slots.duplicate()
			other[slot] = TRIANGLE
			var same := voice(other[0], other[1], other[2], morph) == reference
			if heard.has(slot):
				check("blend %.4f, slot %d is heard" % [morph, slot], not same, "")
			else:
				check("blend %.4f, slot %d is silent" % [morph, slot], same, "")
		# Against the two waveforms rendered on their own.
		var alone: Array[PackedFloat32Array] = []
		for slot: int in heard:
			alone.append(voice(slots[slot], slots[slot], slots[slot], 0.0))
		var weight := fmod(morph, 0.5) * 2.0 # of the upper one of two
		var worst := 0.0
		for i in reference.size():
			var want := alone[0][i] if alone.size() == 1 else lerpf(alone[0][i], alone[1][i], weight)
			worst = maxf(worst, absf(reference[i] - want))
		check("blend %.4f mixes what it should" % morph, worst < 1.0e-6, "off by %.8f" % worst)

# Phases outside 0..1 take the slow path of the wrap; a saw shows the result.
func check_phase_wrap() -> void:
	var lfo := LFO.new()
	lfo.wave_type = SAW
	lfo.rate = 1.0
	var p := ModulatedParameter.new()
	p.mod_min = -10.0
	p.mod_max = 10.0
	p.mod_amount = 1.0
	p.source = lfo
	var ctx := context()
	for offset: float in [0.0, 0.3, -0.3, -0.999]:
		lfo.phase_offset = offset
		for time: float in [0.0, 0.1, 0.5, 0.9, 1.0, 2.25]:
			ctx.note_time = time
			var phase := fposmod(fmod(time + lfo.phase_offset, 1.0), 1.0)
			var got: float = p.get_value(ctx)
			check("saw at time %.2f, offset %.3f" % [time, offset], absf(got - (2.0 * phase - 1.0)) < 1.0e-5, "%.6f, want %.6f" % [got, 2.0 * phase - 1.0])

func _initialize() -> void:
	for label: String in CACHED:
		var c: Array = CACHED[label]
		check_cached(label, c[0], c[1], c[2], c[3], c[4])
	check_replaced_parameters("set_parameter")
	check_replaced_parameters("add_parameter")
	check_blend()
	check_phase_wrap()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
