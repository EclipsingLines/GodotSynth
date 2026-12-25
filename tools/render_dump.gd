extends SceneTree
# Writes raw float32 renders of the engine into a folder, so that two builds can
# be compared sample by sample with tools/render_compare.py. It covers every
# VA and resonator preset, every cue catalog instrument, every waveform and blend
# position, every effect with moving and with jumping parameters, voice reuse and
# stealing, and the demo cue, each at 44.1 and 48 kHz.
# Run: godot --headless --audio-driver Dummy --path project -s ../tools/render_dump.gd -- <folder>

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const DEMO_CUE := "res://addons/godot_synth/cue/demo/forest_demo.cue"
const RATES: Array[int] = [44100, 48000]

var folder := ""
var written := 0

func store(name: String, bytes: PackedByteArray) -> void:
	var file := FileAccess.open(folder.path_join(name + ".f32"), FileAccess.WRITE)
	file.store_buffer(bytes)
	file.close()
	written += 1

func param(base: float, source: ModulationSource = null, amount := 0.0, low := -100000.0, high := 100000.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = base
	p.source = source
	p.mod_amount = amount
	return p

func envelope(sustain := 0.7) -> ADSR:
	var adsr := ADSR.new()
	adsr.attack = 0.02
	adsr.decay = 0.1
	adsr.sustain_level = sustain
	adsr.release = 0.15
	return adsr

func lfo(rate: float, wave := 0) -> LFO:
	var source := LFO.new()
	source.rate = rate
	source.wave_type = wave
	return source

func va(bottom: int, middle: int, top: int, morph := 0.5, morph_lfo: LFO = null) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = bottom
	config.middle_waveform = middle
	config.top_waveform = top
	config.amplitude_modulation = param(0.0, envelope(), 0.4, 0.0, 1.0)
	config.waveform_modulation = param(morph, morph_lfo, 0.7, 0.0, 1.0)
	config.pitch_modulation = param(0.0, lfo(5.0), 0.2)
	config.pulse_width_modulation = param(0.4, lfo(1.7), 0.3, 0.0, 1.0)
	return config

func with_effect(config: SynthConfiguration, fx: SynthAudioEffect, master := false) -> SynthConfiguration:
	var chain := EffectChain.new()
	chain.add_effect(fx)
	if master:
		config.master_effect_chain = chain
	else:
		config.effect_chain = chain
	return config

# Moves a parameter around its base value by a share of its range.
func move(p: ModulatedParameter, source: ModulationSource) -> void:
	p.source = source
	p.mod_amount = 0.3 * minf(p.mod_max - p.mod_min, maxf(absf(p.base_value) * 4.0, 1.0))

func render(name: String, config: SynthConfiguration, note: float, rate: int, seconds := 1.0, release := 0.6) -> void:
	store("%s_%d" % [name, rate], SynthOfflineRenderer.render_note_stereo(config, note, 0.9, seconds, release, rate).to_byte_array())

# Six notes on two voices: voices are reused and stolen. With `changes`, the
# named parameters jump and glide while the notes play.
func play(name: String, config: SynthConfiguration, rate: int, changes := {}) -> void:
	var mixer := SynthOfflineMixer.new()
	mixer.init(rate)
	var track := mixer.add_track(config, 2)
	for i in 6:
		var on := i * rate / 8
		mixer.schedule_note(track, 40 + i * 7, 0.4 + 0.1 * i, on, on + rate / 5)
	var step := 0
	for key: String in changes:
		for value: float in changes[key]:
			step += 1
			mixer.schedule_parameter(track, key, value, step * rate / 23)
	store("%s_%d" % [name, rate], mixer.render(rate * 3 / 2).to_byte_array())

func presets(rate: int) -> void:
	for base: String in ["VASynthPreset", "ResonatorSynthPreset", "SynthDrumPreset", "SynthFormantPreset"]:
		var classes := Array(ClassDB.get_inheriters_from_class(base))
		classes.sort()
		for cls: String in classes:
			var config: SynthConfiguration = VASynthConfiguration.new() if base == "VASynthPreset" else ResonatorSynthConfiguration.new()
			if base == "SynthDrumPreset":
				config = SynthDrumConfiguration.new()
			elif base == "SynthFormantPreset":
				config = SynthFormantConfiguration.new()
			config.set_preset(ClassDB.instantiate(cls))
			render("preset_%s" % cls, config, 60, rate, 2.0, 1.0)
			play("preset_play_%s" % cls, config, rate)
	var catalog = CatalogScript.load_default()
	for instrument: String in catalog.instrument_names():
		if not catalog.is_silent(instrument):
			var config: SynthConfiguration = catalog.create_configuration(instrument)
			render("catalog_%s" % instrument, config, catalog.default_note(instrument), rate, 2.0, 1.0)

# The sample engine has no presets: a recording made here, in the ways it can be played.
func samples(rate: int) -> void:
	var bytes := PackedByteArray()
	bytes.resize(22050 * 2)
	for i in 22050:
		bytes.encode_s16(i * 2, (i * 367) % 40000 - 20000)
	var recording := AudioStreamWAV.new()
	recording.format = AudioStreamWAV.FORMAT_16_BITS
	recording.data = bytes
	for mode: int in [SynthSampleConfiguration.LOOP_OFF, SynthSampleConfiguration.LOOP_FORWARD, SynthSampleConfiguration.LOOP_PINGPONG]:
		var config := SynthSampleConfiguration.new()
		config.sample = recording
		config.loop_mode = mode
		config.loop_begin = 3000
		config.loop_end = 9000
		render("sample_loop_%d" % mode, config, 64, rate, 1.0, 0.8)
		play("sample_loop_%d_play" % mode, config, rate)

func waveforms(rate: int) -> void:
	for wave in 14:
		var other := (wave + 3) % 14
		var third := (wave + 8) % 14
		for morph: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
			var config := va(wave, other, third, morph)
			config.waveform_modulation.source = null
			render("wave_%d_at_%d" % [wave, int(morph * 100)], config, 45, rate, 0.3, 0.2)
		# Blends that move, including ones that rest on 0, 0.5 and 1 for a while.
		render("wave_%d_sweep" % wave, va(wave, other, third, 0.3, lfo(3.0)), 70, rate)
		render("wave_%d_steps" % wave, va(wave, other, third, 0.5, lfo(6.0, 1)), 52, rate)
		play("wave_%d_play" % wave, va(wave, other, third, 0.5, lfo(4.0, 2)), rate)

func effects(rate: int) -> void:
	var classes := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect"))
	classes.sort()
	for cls: String in classes:
		if not ClassDB.can_instantiate(cls):
			continue
		var names: Array = (ClassDB.instantiate(cls) as SynthAudioEffect).get_parameters().keys()
		render("fx_%s_still" % cls, with_effect(va(3, 6, 3), ClassDB.instantiate(cls)), 48, rate)
		for master: bool in [false, true]:
			var all: SynthAudioEffect = ClassDB.instantiate(cls)
			var rate_hz := 1.0
			for name: String in names:
				rate_hz += 0.9
				move(all.get_parameter(name), lfo(rate_hz))
			render("fx_%s_all_%s" % [cls, "master" if master else "voice"], with_effect(va(3, 6, 3), all, master), 48, rate)
		var envelopes: SynthAudioEffect = ClassDB.instantiate(cls)
		for name: String in names:
			move(envelopes.get_parameter(name), envelope(0.4))
		play("fx_%s_envelopes" % cls, with_effect(va(3, 6, 3), envelopes), rate)
		var changes := {}
		for name: String in names:
			var fx: SynthAudioEffect = ClassDB.instantiate(cls)
			var p := fx.get_parameter(name)
			var low := maxf(p.mod_min, -100.0)
			var high := minf(p.mod_max, 8000.0)
			var one: SynthAudioEffect = ClassDB.instantiate(cls)
			move(one.get_parameter(name), lfo(7.0, 1))
			render("fx_%s_%s" % [cls, name], with_effect(va(3, 6, 3), one), 55, rate)
			changes["fx0." + name] = [low + 0.7 * (high - low), low + 0.2 * (high - low), p.base_value]
		play("fx_%s_changes" % cls, with_effect(va(3, 6, 3), ClassDB.instantiate(cls)), rate, changes)

func cue(rate: int) -> void:
	var source := FileAccess.get_file_as_string(DEMO_CUE)
	var catalog = CatalogScript.load_default()
	var scenario: Dictionary = RendererScript.default_scenario()
	scenario.sample_rate = rate
	var result: Dictionary = RendererScript.render(source, scenario, catalog)
	store("demo_cue_%d" % rate, (result.frames as PackedVector2Array).to_byte_array())

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1:
		printerr("usage: ... -s ../tools/render_dump.gd -- <folder>")
		quit(2)
		return
	folder = args[0]
	DirAccess.make_dir_recursive_absolute(folder)
	for rate in RATES:
		presets(rate)
		waveforms(rate)
		samples(rate)
		effects(rate)
		cue(rate)
	print("wrote %d renders to %s" % [written, folder])
	quit(0)
