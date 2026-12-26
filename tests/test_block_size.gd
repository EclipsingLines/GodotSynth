extends SceneTree
# The same schedule gives the same samples, however the mix is cut into blocks:
# render() in one call or in slices, extra events that change nothing, and
# SynthOfflineRenderer at any block_size.
# The exceptions have checks at the end (see check_exceptions). Not tested, as no
# offline render reaches them: a live player's pitch_scale, doppler and the load
# limit follow the blocks the audio server asks for.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_block_size.gd

const SR := 44100
const PRESETS := "res://addons/godot_synth/presets/"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

# --- Sounds ---------------------------------------------------------------------

func param(base: float, low := 0.0, high := 1.0, source: ModulationSource = null, amount := 0.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = base
	p.source = source
	p.mod_amount = amount
	return p

func lfo(rate: float) -> LFO:
	var source := LFO.new()
	source.rate = rate
	return source

func va(level := 0.25, release := 0.03) -> VASynthConfiguration:
	var envelope := ADSR.new()
	envelope.attack = 0.003
	envelope.decay = 0.02
	envelope.sustain_level = 0.8
	envelope.release = release
	var config := VASynthConfiguration.new()
	config.top_waveform = 2
	config.middle_waveform = 2
	config.bottom_waveform = 2
	config.waveform_modulation = param(0.5, 0.0, 1.0, lfo(7.0), 0.3)
	config.amplitude_modulation = param(0.0, 0.0, level, envelope, 1.0)
	config.amplitude_modulation.mod_type = 2 # Absolute
	config.pitch_modulation = param(0.0, -48.0, 48.0, lfo(5.0), 0.2)
	config.pulse_width_modulation = param(0.4, 0.0, 1.0, lfo(1.7), 0.3)
	return config

func macro_va() -> VASynthConfiguration:
	var config := va()
	var macro := SynthMacro.new()
	macro.name = "wah"
	macro.default_value = 0.2
	var macros: Array[SynthMacro] = [macro]
	config.macros = macros
	var source := SynthMacroModSource.new()
	source.macro = "wah"
	var filter := LowPassFilter.new()
	filter.get_parameter("cutoff").source = source
	filter.get_parameter("cutoff").mod_amount = 0.6
	config.effect_chain = chain_of([filter])
	return config

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	return chain

func echo(seconds := 0.031, feedback := 0.4) -> DelayEffect:
	var d := DelayEffect.new()
	d.delay_time = seconds
	d.feedback = feedback
	d.mix = 0.5
	return d

func preset(file: String) -> SynthConfiguration:
	return load(PRESETS + file + ".tres")

func wav() -> AudioStreamWAV:
	var random := RandomNumberGenerator.new()
	random.seed = 5
	var data := PackedByteArray()
	data.resize(SR / 2 * 2)
	for i in SR / 2:
		data.encode_s16(i * 2, int(5000.0 * sin(TAU * 330.0 * i / SR)) + random.randi_range(-1500, 1500))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = SR
	stream.data = data
	return stream

func sample(granular: bool) -> SynthSampleConfiguration:
	var config := SynthSampleConfiguration.new()
	config.sample = wav()
	config.granular = granular
	return config

func layered() -> SynthLayeredConfiguration:
	var first := SynthLayer.new()
	first.configuration = va(0.2)
	var second := SynthLayer.new()
	second.configuration = preset("struck/marimba")
	var layers: Array[SynthLayer] = [first, second]
	var config := SynthLayeredConfiguration.new()
	config.layers = layers
	config.effect_chain = chain_of([echo()])
	return config

func mono(mode: int) -> VASynthConfiguration:
	var config := va()
	config.voice_mode = mode
	config.glide_time = 0.06
	config.glide_mode = 1 # Always
	return config

# --- Rendering ------------------------------------------------------------------

# Block sizes for one run of `total` frames. 0: one call.
func sizes(kind: int, total: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var random := RandomNumberGenerator.new()
	random.seed = 99
	var done := 0
	while done < total:
		var n := kind
		if kind == 0:
			n = total
		elif kind < 0:
			n = random.randi_range(1, 900)
		n = mini(n, total - done)
		out.append(n)
		done += n
	return out

# build.call(mixer) adds the tracks and schedules everything. With `noise`, gain
# ramps to the gain a stage has are added on every track, which only cut blocks.
func render(build: Callable, total: int, kind: int, noise := false) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	build.call(mixer)
	if noise:
		var random := RandomNumberGenerator.new()
		random.seed = 7
		for track in mixer.get_track_count():
			var at := 0
			while at < total:
				mixer.schedule_gain_ramp(track, 1.0, at, 0, 1)
				at += random.randi_range(1, 700)
	var out := PackedVector2Array()
	for n in sizes(kind, total):
		out.append_array(mixer.render(n))
	return out

func difference(a: PackedVector2Array, b: PackedVector2Array) -> String:
	if a.size() != b.size():
		return "%d frames against %d" % [b.size(), a.size()]
	var first := -1
	var count := 0
	var largest := 0.0
	for i in a.size():
		if a[i] != b[i]:
			if first < 0:
				first = i
			count += 1
			largest = maxf(largest, maxf(absf(a[i].x - b[i].x), absf(a[i].y - b[i].y)))
	if first < 0:
		return ""
	return "%d frames differ from frame %d, at most %s" % [count, first, String.num_scientific(largest)]

func peak(a: PackedVector2Array) -> float:
	var largest := 0.0
	for v in a:
		largest = maxf(largest, maxf(absf(v.x), absf(v.y)))
	return largest

# Every way of cutting the same schedule. Single frames only for `fine` cases:
# they are slow.
func same(name: String, build: Callable, seconds: float, fine := false) -> void:
	var total := int(seconds * SR)
	var whole := render(build, total, 0)
	var bad: Array[String] = []
	var kinds: Array[int] = [512, 64, 7, 521, -1]
	if fine:
		kinds.append(1)
	for kind in kinds:
		var found := difference(whole, render(build, total, kind))
		if found != "":
			bad.append("%s: %s" % ["random sizes" if kind < 0 else "blocks of %d" % kind, found])
			break
	var noisy := difference(whole, render(build, total, 0, true))
	if noisy != "":
		bad.append("with events that change nothing: " + noisy)
	check(name, bad.is_empty() and peak(whole) > 0.001, "; ".join(bad) if not bad.is_empty() else "silent")

func at(seconds: float) -> int:
	return int(seconds * SR)

# One track playing a phrase with gaps longer than the tails, so that voices and
# effects end and start again.
# `controls` go with every note: a "seed" for sounds with noise, which without
# one differs from render to render whatever the blocks.
func phrase(config: SynthConfiguration, polyphony := 3, key := 57.0, controls := {}) -> Callable:
	return func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(config, polyphony, 0)
		m.schedule_note(t, key, 0.9, at(0.001), at(0.08), controls)
		m.schedule_note(t, key + 7.0, 0.6, at(0.0373), at(0.09), controls)
		m.schedule_note(t, key + 3.0, 0.8, at(0.29), at(0.33), controls)
		m.schedule_note(t, key + 12.0, 0.7, at(0.5531), at(0.6), controls)

# --- Cases ----------------------------------------------------------------------

func check_engines() -> void:
	same("virtual analog", phrase(va()), 0.75, true)
	same("virtual analog with a voice effect", phrase(with_voice(va(), [echo()])), 0.9)
	same("resonator", phrase(preset("struck/marimba")), 0.75)
	same("string resonator", phrase(preset("struck/nylon_string")), 0.75)
	same("drum", phrase(preset("drums/kick_drum")), 0.75)
	same("noise drum", phrase(preset("drums/snare_drum"), 3, 57.0, {"seed": 3}), 0.75)
	same("drum kit", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(preset("drums/drum_kit"), 8)
		var keys: Array[int] = [36, 38, 46, 42, 49, 36, 46, 42]
		for i in keys.size():
			m.schedule_note(t, keys[i], 0.8, at(0.001 + 0.0613 * i), at(0.03 + 0.0613 * i), {"seed": i + 1})
	, 0.9, true)
	same("sample", phrase(sample(false)), 0.75)
	same("granular sample", phrase(sample(true)), 0.75)
	same("formant", phrase(preset("voice/choir_aah")), 0.75)
	same("layered", phrase(layered()), 0.9)
	for file: String in ["sfx/wind", "sfx/engine_rumble", "synth/unison_lead", "synth/sync_lead", "synth/bowed_string"]:
		same(file, phrase(preset(file), 3, 57.0, {"seed": 11}), 0.75)

func with_voice(config: SynthConfiguration, effects: Array) -> SynthConfiguration:
	config.effect_chain = chain_of(effects)
	return config

func with_master(config: SynthConfiguration, effects: Array) -> SynthConfiguration:
	config.master_effect_chain = chain_of(effects)
	return config

func check_events() -> void:
	same("parameters, ramps, gain, pan, pitch scale and macros", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(macro_va(), 4)
		for i in 6:
			m.schedule_note(t, 50.0 + i * 3, 0.8, at(0.001 + 0.09 * i), at(0.07 + 0.09 * i), {"pan": -0.6 + 0.25 * i})
		m.schedule_parameter(t, "pulse_width", 0.2, at(0.103))
		m.schedule_parameter_ramp(t, "amplitude", 0.6, at(0.151), 9001)
		m.schedule_parameter_ramp(t, "pan", 0.8, at(0.2), 7003)
		m.schedule_macro(t, "wah", 0.9, at(0.21))
		m.schedule_parameter_ramp(t, "macro.wah", 0.1, at(0.33), 5555)
		m.schedule_gain_ramp(t, 0.4, at(0.247), 4001)
		m.schedule_gain_ramp(t, 1.0, at(0.39), 333)
		m.schedule_pitch_scale_ramp(t, 0.7, at(0.301), 5003)
		m.schedule_pitch_scale_ramp(t, 1.0, at(0.45), 0)
	, 0.7, true)
	same("tempo change with a tempo-synced echo and LFO", func(m: SynthOfflineMixer) -> void:
		var synced := echo()
		synced.delay_beats = 0.125
		var wobble := lfo(1.0)
		wobble.sync = LFO.SYNC_NOTE
		wobble.beats = 0.25
		var config := va()
		config.pitch_modulation = param(0.0, -48.0, 48.0, wobble, 0.3)
		var t := m.add_track(with_master(config, [synced]), 3)
		m.schedule_note(t, 60.0, 0.8, 100, at(0.1))
		m.schedule_note(t, 64.0, 0.8, at(0.45), at(0.5))
		m.schedule_tempo(93.0, at(0.13), 0.5)
		m.schedule_tempo(141.0, at(0.47), 2.0)
	, 1.0)
	same("note bends and expression", func(m: SynthOfflineMixer) -> void:
		var config := va()
		var pressure := SynthExpressionModSource.new()
		config.pulse_width_modulation = param(0.3, 0.0, 1.0, pressure, 0.5)
		var t := m.add_track(config, 4)
		m.schedule_note(t, 55.0, 0.8, 200, at(0.4))
		var note := m.get_last_note()
		m.schedule_note_bend(t, note, 5.0, at(0.05), 3001)
		m.schedule_note_bend(t, note, -2.0, at(0.2), 0)
		m.schedule_note_expression(t, note, 0, 1.0, at(0.1), 4999)
	, 0.6)
	same("mono glide", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(mono(1), 4)
		m.schedule_note(t, 48.0, 0.8, 100, at(0.2))
		m.schedule_note(t, 60.0, 0.8, at(0.0517), at(0.12))
		m.schedule_note(t, 55.0, 0.8, at(0.3), at(0.35))
	, 0.6)
	same("legato glide", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(mono(2), 4)
		m.schedule_note(t, 48.0, 0.8, 100, at(0.2))
		m.schedule_note(t, 60.0, 0.8, at(0.0517), at(0.3))
		m.schedule_note(t, 53.0, 0.8, at(0.2513), at(0.35))
	, 0.6)
	same("voice stealing", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(with_voice(va(0.2, 0.2), [echo()]), 2)
		for i in 12:
			m.schedule_note(t, 48.0 + (i * 5) % 17, 0.5 + 0.04 * i, at(0.001 + 0.0291 * i), at(0.06 + 0.0291 * i))
	, 0.8)
	same("master effects", phrase(with_master(va(), [echo(0.07), reverb(), Chorus.new()])), 1.2, true)
	same("master crossfade", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(with_master(va(0.25, 0.3), [echo(0.05, 0.6)]), 4)
		for i in 8:
			m.schedule_note(t, 52.0 + i, 0.8, at(0.001 + 0.08 * i), at(0.05 + 0.08 * i))
		m.schedule_master_effects(t, chain_of([reverb()]), at(0.1037), 2001)
		m.schedule_master_effects(t, chain_of([Flanger.new()]), at(0.2), 9000)
		m.schedule_master_effects(t, chain_of([Phaser.new()]), at(0.23), 3000)
		m.schedule_master_effects(t, chain_of([Chorus.new()]), at(0.2311), 100)
		m.schedule_master_effects(t, null, at(0.5), 700)
		m.schedule_master_effects(t, chain_of([Chorus.new()]), at(0.6), 0)
	, 1.0)
	for type: String in ["Chorus", "Flanger", "Phaser"]:
		same("master fade of a %s that ends in a rest" % type, func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(va(), 2)
			m.schedule_note(t, 64.0, 0.5, 553, 1775)
			m.schedule_note(t, 47.0, 0.5, 18763, 24605)
			m.schedule_master_effects(t, chain_of([ClassDB.instantiate(type)]), 1664, 6540)
		, 0.7)
	same("silence", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(with_master(with_voice(va(), [echo()]), [reverb()]), 4)
		m.schedule_note(t, 52.0, 0.8, 100, at(0.3))
		m.schedule_note(t, 59.0, 0.8, at(0.2), at(0.3))
		m.schedule_silence(t, at(0.1013))
		m.schedule_note(t, 55.0, 0.8, at(0.15), at(0.2))
	, 0.6)
	same("several tracks", func(m: SynthOfflineMixer) -> void:
		var a := m.add_track(with_master(va(), [echo()]), 3)
		var b := m.add_track(preset("drums/kick_drum"), 3)
		for i in 5:
			m.schedule_note(a, 50.0 + i, 0.7, at(0.002 + 0.11 * i), at(0.05 + 0.11 * i))
			m.schedule_note(b, 36.0, 0.9, at(0.0571 * i), at(0.0571 * i + 0.01))
	, 0.7)

func reverb() -> Reverb:
	var r := Reverb.new()
	r.get_parameter("mix").base_value = 0.5
	r.get_parameter("room_size").base_value = 0.2
	return r

# --- Every effect -----------------------------------------------------------------

# A new effect of a class, set so that it is heard. With `moving`, an LFO on
# every parameter but the levels and times. With `synced`, its time in beats.
func effect(type: String, moving: bool, synced: bool) -> SynthAudioEffect:
	var fx: SynthAudioEffect = ClassDB.instantiate(type)
	var names: Array = fx.get_parameters().keys()
	if "mix" in names:
		fx.get_parameter("mix").base_value = 0.7
	for name: String in ["delay_time", "size"]:
		if name in names:
			fx.get_parameter(name).base_value = minf(fx.get_parameter(name).base_value, 0.037)
	if synced:
		fx.set("delay_beats", 0.125)
	if moving:
		var index := 0
		for name: String in names:
			if name in ["output_gain", "freeze"]:
				continue
			var p: ModulatedParameter = fx.get_parameter(name)
			p.source = lfo(3.0 + index)
			p.mod_amount = 0.2
			index += 1
	return fx

func check_effects() -> void:
	var classes: Array[String] = []
	for type: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if ClassDB.can_instantiate(type):
			classes.append(type)
	classes.sort()
	check("there are effects to check", classes.size() > 20, str(classes.size()))
	for type in classes:
		var variants: Array = [[false, false], [true, false]]
		var probe: Object = ClassDB.instantiate(type)
		if "delay_beats" in probe:
			variants.append([false, true])
		var bad: Array[String] = []
		for variant: Array in variants:
			var label := "modulated" if variant[0] else ("tempo-synced" if variant[1] else "plain")
			for master: bool in [false, true]:
				var config := va()
				var effects := [effect(type, variant[0], variant[1])]
				config = with_master(config, effects) if master else with_voice(config, effects)
				var total := at(0.5)
				var build := phrase_short(config)
				var whole := render(build, total, 0)
				var found := difference(whole, render(build, total, -1))
				if found == "":
					found = difference(whole, render(build, total, 0, true))
				if found != "":
					bad.append("%s %s: %s" % ["master" if master else "voice", label, found])
				elif peak(whole) <= 0.001:
					bad.append("%s %s: silent" % ["master" if master else "voice", label])
		check(type, bad.is_empty(), "; ".join(bad))

func phrase_short(config: SynthConfiguration) -> Callable:
	return func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(config, 2)
		m.schedule_note(t, 45.0, 0.9, 50, at(0.07))
		m.schedule_note(t, 52.0, 0.6, at(0.0373), at(0.09))
		m.schedule_note(t, 48.0, 0.8, at(0.31), at(0.36))
		m.schedule_tempo(100.0, at(0.2), 1.0)

# --- Modulation ------------------------------------------------------------------

# Every engine with an LFO on each of its parameters.
func check_modulated_engines() -> void:
	var sounds: Dictionary = {
		"virtual analog": va(),
		"resonator": preset("struck/marimba"),
		"drum": preset("drums/kick_drum"),
		"formant": preset("voice/choir_aah"),
		"sample": sample(false),
		"granular sample": sample(true),
	}
	for name: String in sounds:
		var config: SynthConfiguration = sounds[name].duplicate(true)
		var index := 0
		var parameters: Dictionary = config.get_parameters()
		for key: String in parameters:
			if key in ["seed", "amplitude"]:
				continue
			var p: ModulatedParameter = parameters[key]
			if p != null:
				p.source = lfo(4.0 + index)
				p.mod_amount = 0.1
				index += 1
		same("modulated " + name, phrase(config, 3, 57.0, {"seed": 5}), 0.75)

# Every modulation source, on the pitch of a note and on a filter's cutoff.
func check_sources() -> void:
	var classes: Array[String] = []
	for type: String in ClassDB.get_inheriters_from_class("ModulationSource"):
		if ClassDB.can_instantiate(type):
			classes.append(type)
	classes.sort()
	for type in classes:
		var build := func(m: SynthOfflineMixer) -> void:
			var config := va()
			var macro := SynthMacro.new()
			macro.name = "wah"
			var macros: Array[SynthMacro] = [macro]
			config.macros = macros
			var filter := LowPassFilter.new()
			var sources: Array[ModulationSource] = []
			for i in 2:
				var source: ModulationSource = ClassDB.instantiate(type)
				if source is SynthMacroModSource:
					source.macro = "wah"
				sources.append(source)
			config.pitch_modulation = param(0.0, -48.0, 48.0, sources[0], 0.7)
			filter.get_parameter("cutoff").source = sources[1]
			filter.get_parameter("cutoff").mod_amount = 0.4
			config.effect_chain = chain_of([filter, echo()])
			var t := m.add_track(config, 3)
			m.schedule_note(t, 57.0, 0.9, 50, at(0.2))
			var note := m.get_last_note()
			m.schedule_note(t, 64.0, 0.6, at(0.0373), at(0.25))
			m.schedule_note(t, 60.0, 0.8, at(0.4), at(0.45))
			m.schedule_note_expression(t, note, 0, 1.0, at(0.05), 3001)
			m.schedule_macro(t, "wah", 0.9, at(0.11))
			m.schedule_parameter_ramp(t, "macro.wah", 0.1, at(0.3), 5555)
		same("source " + type, build, 0.6)

# --- The pitch --------------------------------------------------------------------

# A sine with a steady level and `source` on its pitch.
func sine(source: ModulationSource, amount: float) -> VASynthConfiguration:
	var config := va()
	config.top_waveform = 0
	config.middle_waveform = 0
	config.bottom_waveform = 0
	config.waveform_modulation = param(0.0)
	config.pulse_width_modulation = param(0.5)
	config.amplitude_modulation = param(0.3)
	config.pitch_modulation = param(0.0, -48.0, 48.0, source, amount)
	return config

# The first frame on which a scheduled change is heard, -1 for never.
func heard_at(config: SynthConfiguration, change: Callable) -> int:
	var takes: Array[PackedVector2Array] = []
	for changed: bool in [false, true]:
		takes.append(render(func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(config, 2)
			m.schedule_note(t, 81.0, 0.6, 0, 30000)
			if changed:
				change.call(m, t)
		, 16000, 0))
	for i in takes[0].size():
		if takes[0][i] != takes[1][i]:
			return i
	return -1

# The largest step in semitones between two periods of a sine, from `from` on.
func pitch_step(out: PackedVector2Array, from: int, to: int) -> float:
	var crossings: Array[float] = []
	for i in range(from + 1, to):
		if out[i - 1].x < 0.0 and out[i].x >= 0.0:
			crossings.append(i - 1 + out[i - 1].x / (out[i - 1].x - out[i].x))
	var largest := 0.0
	for i in range(2, crossings.size()):
		var ratio := (crossings[i - 1] - crossings[i - 2]) / (crossings[i] - crossings[i - 1])
		largest = maxf(largest, absf(12.0 * log(ratio) / log(2.0)))
	return largest

func check_heard(name: String, config: SynthConfiguration, change: Callable) -> void:
	var first := heard_at(config, change)
	check(name + " is heard on its frame", first >= 10241 and first <= 10241 + 16, "asked for 10241, heard at %d" % first)

func check_pitch() -> void:
	for key: String in ["pitch", "pitch.amount", "pitch.source.min_value", "pitch.source.max_value"]:
		var config := sine(VelocityModSource.new(), 12.0)
		check_heard(key, config, func(m: SynthOfflineMixer, t: int) -> void:
			m.schedule_parameter(t, key, 0.5, 10241))
		same("scheduled " + key, func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(config, 2)
			m.schedule_note(t, 69.0, 1.0, 100, at(0.4))
			m.schedule_parameter(t, key, 0.3, 10241)
			m.schedule_parameter_ramp(t, key, 0.8, 12007, 3001)
		, 0.45)
	var ramped := render(func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(sine(VelocityModSource.new(), 0.0), 2)
		m.schedule_note(t, 93.0, 1.0, 0, 30000)
		m.schedule_parameter_ramp(t, "pitch.amount", 12.0, 10240, 4410)
	, 16000, 0)
	var step := pitch_step(ramped, 10000, 15000)
	check("a ramp of the pitch amount is not a staircase", step > 0.0 and step < 0.15, "%.2f semitones between two periods" % step)

	# A pitch envelope's release is timed from the note's end, not from the next
	# step: two releases differ one block after it.
	var takes: Array[PackedVector2Array] = []
	for release: float in [0.01, 0.3]:
		var fall := ADSR.new()
		fall.attack = 0.001
		fall.sustain_level = 1.0
		fall.release = release
		var held := ADSR.new()
		held.sustain_level = 1.0
		held.release = 0.5
		var config := sine(fall, 12.0)
		config.amplitude_modulation = param(0.0, 0.0, 0.25, held, 1.0)
		config.amplitude_modulation.mod_type = 2
		takes.append(render(func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(config, 2)
			m.schedule_note(t, 69.0, 1.0, 0, 10241)
		, 16000, 0))
	var first := -1
	for i in takes[0].size():
		if takes[0][i] != takes[1][i]:
			first = i
			break
	check("a pitch envelope is released with the note", first >= 10241 and first <= 10753, "differs from %d" % first)

	# What something outside the note moves is followed as the sound goes.
	var macro := SynthMacroModSource.new()
	macro.macro = "bend"
	var moved := sine(macro, 12.0)
	var knob := SynthMacro.new()
	knob.name = "bend"
	knob.smoothing_ms = 0.0
	var macros: Array[SynthMacro] = [knob]
	moved.macros = macros
	check_heard("a macro on the pitch", moved, func(m: SynthOfflineMixer, t: int) -> void:
		m.schedule_macro(t, "bend", 1.0, 10241))
	for source: ModulationSource in [SynthExpressionModSource.new(), ArticulationModSource.new()]:
		if source is SynthExpressionModSource:
			source.slot = 0
		check_heard(source.get_class() + " on the pitch", sine(source, 12.0), func(m: SynthOfflineMixer, t: int) -> void:
			m.schedule_note_expression(t, m.get_last_note(), 0, 0.3, 10241))

	# A string rings on at the pitch of a note that has decayed to nothing.
	var plucked := va()
	plucked.amplitude_modulation.source.sustain_level = 0.0
	plucked.pitch_modulation = param(0.0, -48.0, 48.0, lfo(5.0), 0.5)
	plucked.effect_chain = chain_of([SynthStringResonator.new()])
	same("a plucked string with vibrato", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(plucked, 3)
		m.schedule_note(t, 57.0, 0.8, 730, 18656)
	, 0.7)

# A block asked for by a script has no stream to count on: vibrato in any sizes.
func check_process_block() -> void:
	for size: int in [441, 735, 1000]:
		var config := sine(lfo(5.0), 12.0)
		var engine: AudioStreamGeneratorEngine = config.create_engine()
		var context := SynthNoteContext.new()
		context.note_on(69.0, 1.0)
		var out := PackedVector2Array()
		while out.size() < SR:
			for x: float in engine.process_block(size, context, true):
				out.append(Vector2(x, x))
		var low := INF
		var high := 0.0
		for part in 20:
			var crossings := 0
			for i in range(part * 2000 + 1, (part + 1) * 2000):
				if out[i - 1].x < 0.0 and out[i].x >= 0.0:
					crossings += 1
			low = minf(low, crossings * SR / 2000.0)
			high = maxf(high, crossings * SR / 2000.0)
		check("process_block(%d) keeps its vibrato" % size, high > 1.5 * low, "%.0f to %.0f Hz" % [low, high])

# A source that reads the time on the master chain: its steps fall on the same
# samples only if the time is counted, not added up block by block.
func check_master_time() -> void:
	var takes: Array[PackedVector2Array] = []
	for block: int in [96000, 64, 7]:
		var steps := SynthStepModSource.new()
		var filter := LowPassFilter.new()
		filter.get_parameter("cutoff").source = steps
		filter.get_parameter("cutoff").mod_amount = 0.5
		var mixer := SynthOfflineMixer.new()
		mixer.init(48000)
		var t := mixer.add_track(with_master(va(), [filter]), 2)
		for i in 8:
			mixer.schedule_note(t, 50.0 + i, 0.8, 100 + i * 12000, 7000 + i * 12000)
		var out := PackedVector2Array()
		while out.size() < 96000:
			out.append_array(mixer.render(mini(block, 96000 - out.size())))
		takes.append(out)
	var found := difference(takes[0], takes[1]) + difference(takes[0], takes[2])
	check("steps on a master effect", found == "", found)

# A layered sound's own effect hears the layers' glide.
func check_layered_glide() -> void:
	for mode: int in [1, 2]:
		var config := layered()
		# Both layers glide.
		config.layers[1].configuration = preset("synth/bass")
		config.voice_mode = mode
		config.glide_time = 0.1
		config.glide_mode = 1
		config.effect_chain = chain_of([SynthStringResonator.new()])
		same("layered sound with a string and a %s glide" % ["mono", "legato"][mode - 1], func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(config, 2)
			m.schedule_note(t, 57.0, 0.8, 730, 18656)
			m.schedule_note(t, 64.0, 0.8, 5001, 22000)
			m.schedule_note(t, 61.0, 0.8, 9001, 26000)
		, 0.7)

# A change that ends a note's own value is one: it is heard on its frame. And an
# event that sets what is already there is none. A rest between notes counts its
# time as a longer block would.
func check_unnoticed() -> void:
	var config := sine(VelocityModSource.new(), 12.0)
	var takes: Array[PackedVector2Array] = []
	for changed: bool in [false, true]:
		takes.append(render(func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(config, 2)
			m.schedule_note(t, 81.0, 1.0, 0, 30000, {"pitch.amount": 3.0})
			if changed:
				m.schedule_parameter(t, "pitch.amount", 12.0, 10241)
		, 16000, 0))
	var first := -1
	for i in takes[0].size():
		if takes[0][i] != takes[1][i]:
			first = i
			break
	check("the end of a note's own value is heard on its frame", first >= 10241 and first <= 10257, "heard at %d" % first)
	var moving := sine(lfo(5.0), 12.0)
	same("a pitch setting set to what it is", func(m: SynthOfflineMixer) -> void:
		var t := m.add_track(moving, 2)
		m.schedule_note(t, 69.0, 1.0, 100, at(0.4))
	, 0.4)
	var runs: Array[PackedVector2Array] = []
	for repeated: bool in [false, true]:
		runs.append(render(func(m: SynthOfflineMixer) -> void:
			var t := m.add_track(moving, 2)
			m.schedule_note(t, 69.0, 1.0, 100, at(0.4))
			if repeated:
				for i in 20:
					m.schedule_parameter(t, "pitch.amount", 12.0, 700 + i * 613)
		, at(0.4), 0))
	check("setting what is there changes nothing", difference(runs[0], runs[1]) == "", difference(runs[0], runs[1]))

# --- The exceptions ----------------------------------------------------------------

# Noise without a "seed" comes from one random sequence for the whole process, so
# no two renders share it, whatever their blocks: only its level is the same.
func check_exceptions() -> void:
	var build := phrase(preset("sfx/wind"))
	var whole := render(build, at(0.75), 0)
	var sliced := render(build, at(0.75), 64)
	var ratio := energy(sliced) / energy(whole)
	check("exception: noise without a seed differs from render to render", difference(whole, sliced) != "",
			"it no longer does: compare it like the other sounds")
	check("exception: its level does not", absf(linear_to_db(ratio) * 0.5) < 1.0, "%.2f dB" % (linear_to_db(ratio) * 0.5))

	# A sound that runs away is cut at the end of the block it did so in: that
	# block is silenced, so the two renders differ there and nowhere else.
	var blows := echo(0.005, 0.5)
	blows.feedback_parameter.mod_max = 100.0
	blows.feedback = 40.0
	var runaway := phrase(with_voice(va(), [blows]), 3)
	var one := render(runaway, at(0.2), 0)
	var cut := render(runaway, at(0.2), 7)
	var first := -1
	var last := -1
	for i in one.size():
		if one[i] != cut[i]:
			first = i if first < 0 else first
			last = i
	check("exception: a runaway sound is cut at a block", first >= 0, "it no longer is: compare it like the other sounds")
	check("exception: only there", last - first < 2048, "frames %d to %d differ" % [first, last])

func energy(a: PackedVector2Array) -> float:
	var sum := 0.0
	for v in a:
		sum += v.length_squared()
	return sum

# --- SynthOfflineRenderer ---------------------------------------------------------

func check_renderer() -> void:
	var sounds: Dictionary = {
		"virtual analog": va(),
		"with voice and master effects": with_master(with_voice(va(), [echo()]), [reverb(), Chorus.new()]),
		"modulated effects": with_master(with_voice(va(), [effect("LowPassFilter", true, false)]), [effect("DelayEffect", true, false)]),
		"drum": preset("drums/kick_drum"),
		"resonator": preset("struck/marimba"),
		"formant": preset("voice/choir_aah"),
		"granular": sample(true),
		"layered": layered(),
	}
	for name: String in sounds:
		var config: SynthConfiguration = sounds[name]
		var whole := SynthOfflineRenderer.render_note_stereo(config, 52.0, 0.9, 0.5, 0.2113, SR, 512)
		var bad := ""
		for block: int in [1, 7, 64, 301]:
			var found := difference(whole, SynthOfflineRenderer.render_note_stereo(config, 52.0, 0.9, 0.5, 0.2113, SR, block))
			if found != "":
				bad = "block_size %d: %s" % [block, found]
				break
		check("renderer, " + name, bad == "" and peak(whole) > 0.001, bad)

# --- A live playback ------------------------------------------------------------

# A playback from a player, mixed in odd blocks without being offline, against
# the same playback in the usual blocks.
func check_live() -> void:
	var takes: Array[PackedVector2Array] = []
	for kind: int in [512, -1, 7]:
		var player := AudioSynthPlayer.new()
		player.configuration = with_master(with_voice(va(), [echo()]), [reverb()])
		root.add_child(player)
		player.play()
		var playback: SynthAudioStreamPlayback = player.get_stream_playback()
		if playback == null:
			check("a live playback", false, "none")
			return
		# The audio server must not mix it while this does.
		player.stream_paused = true
		OS.delay_msec(100)
		var start: int = playback.get_mixed_frames()
		start += 8192 - start % 8192
		if start > playback.get_mixed_frames():
			playback.render_offline(start - playback.get_mixed_frames())
		player.schedule_note(57.0, 0.9, start + 100, start + 3000)
		player.schedule_note(64.0, 0.7, start + 1700, start + 4000)
		player.schedule_note(60.0, 0.8, start + 14000, start + 16000)
		var out := PackedVector2Array()
		for n in sizes(kind, at(0.6)):
			out.append_array(playback.render_offline(n))
		takes.append(out)
		player.free()
	var bad := difference(takes[0], takes[1])
	if bad == "":
		bad = difference(takes[0], takes[2])
	check("a live playback in odd blocks", bad == "" and peak(takes[0]) > 0.001, bad)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	check_engines()
	check_events()
	check_modulated_engines()
	check_sources()
	check_pitch()
	check_process_block()
	check_master_time()
	check_layered_glide()
	check_unnoticed()
	check_exceptions()
	check_effects()
	check_renderer()
	check_live()
	print("%d failed" % failures.size())
	quit(1 if failures.size() > 0 else 0)
