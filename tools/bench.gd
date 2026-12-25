extends SceneTree
# Sound engine benchmark: offline renders, best of several runs, in milliseconds
# per second of audio. It reports numbers and never fails a slow machine.
#
# Build first (see AGENTS.md), then from the repository root:
#   bash tools/bench.sh debug            # the debug library
#   bash tools/bench.sh release          # the release library, which games ship
#   bash tools/bench.sh release --only "moog" --runs 9 --seconds 4
# GODOT_BIN names the Godot 4.7 editor binary. bench.sh runs every row in its own
# processes (in one process, a row's time depends on what ran before it) and
# reports the lowest. To compare two builds, run them alternately, not one after
# the other, so that a change in the machine's speed reaches both.
#
# The demo cue row includes the cue scheduler (GDScript) as well as the engine.
# The chord engine is left out: its classes are not registered.

const SR := 44100
const SINE := 0
const TRIANGLE := 2
const SAW := 3
const PULSE := 6

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const DEMO_CUE := "res://addons/godot_synth/cue/demo/forest_demo.cue"

const FILTERS: Array[String] = ["LowPassFilter", "HighPassFilter", "BandPassFilter",
		"ShelfFilter", "NotchFilter", "MoogFilter", "SteinerParkerFilter", "MS20Filter", "FormantFilter"]
# These run once on the master chain, the others in every voice.
const MASTER_ONLY: Array[String] = ["Reverb", "PingPongDelay"]

var runs := 5
var seconds := 2.0
var only := ""
var exact := "" # One row, by its full name
var listing := false

func tone(stereo: bool) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(44100 * 2)
	for i in 44100:
		bytes.encode_s16(i * 2, roundi(12000.0 * sin(TAU * 261.0 * i / 44100.0)))
	var out := AudioStreamWAV.new()
	out.format = AudioStreamWAV.FORMAT_16_BITS
	out.stereo = stereo
	out.data = bytes
	return out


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
	adsr.attack = 0.01
	adsr.decay = 0.3
	adsr.sustain_level = sustain
	adsr.release = 0.3
	return adsr

func lfo(rate: float) -> LFO:
	var source := LFO.new()
	source.rate = rate
	return source

func va_config(effects: Array[SynthAudioEffect] = [], modulated := false) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = SINE
	config.middle_waveform = TRIANGLE
	config.top_waveform = SAW
	config.amplitude_modulation = param(0.0, envelope(), 0.3, 0.0, 1.0)
	config.waveform_modulation = param(0.75, lfo(0.7) if modulated else null, 0.2, 0.0, 1.0)
	config.pitch_modulation = param(0.0, lfo(5.0) if modulated else null, 0.2)
	config.pulse_width_modulation = param(0.5, lfo(1.3) if modulated else null, 0.3, 0.0, 1.0)
	if not effects.is_empty():
		var chain := EffectChain.new()
		for effect in effects:
			chain.add_effect(effect)
		config.effect_chain = chain
	return config

func effect(cls: String) -> SynthAudioEffect:
	var fx: SynthAudioEffect = ClassDB.instantiate(cls)
	if FILTERS.has(cls):
		var cutoff: ModulatedParameter = fx.get_parameter("cutoff")
		cutoff.base_value = 1500.0
		fx.get_parameter("resonance").base_value = 0.4
		if cls == "ShelfFilter":
			fx.get_parameter("gain").base_value = -9.0
	return fx

# Milliseconds per second of audio for `voices` held notes, best of `runs`.
func time_voices(config: SynthConfiguration, voices: int) -> float:
	var best := INF
	var frames := int(seconds * SR)
	for run in runs:
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(config, voices)
		for i in voices:
			mixer.schedule_note(track, 36 + (i * 7) % 48, 0.8, 0, frames * 2)
		var start := Time.get_ticks_usec()
		mixer.render(frames)
		best = minf(best, float(Time.get_ticks_usec() - start))
	return best / 1000.0 / seconds

func time_cue() -> float:
	var source := FileAccess.get_file_as_string(DEMO_CUE)
	var catalog = CatalogScript.load_default()
	var scenario: Dictionary = RendererScript.default_scenario()
	var best := INF
	var audio_seconds := 1.0
	for run in runs:
		var start := Time.get_ticks_usec()
		var result: Dictionary = RendererScript.render(source, scenario, catalog)
		best = minf(best, float(Time.get_ticks_usec() - start))
		audio_seconds = float(result.frames.size()) / float(SR)
	return best / 1000.0 / audio_seconds

func wanted(name: String) -> bool:
	if exact != "":
		return name == exact
	if listing:
		if only == "" or name.to_lower().contains(only.to_lower()):
			print("CASE " + name)
		return false
	return only == "" or name.to_lower().contains(only.to_lower())

func row(name: String, ms: float) -> void:
	print("BENCH %-36s %9.3f ms/s" % [name, ms])

func case(name: String, config: SynthConfiguration, voices: int) -> void:
	if wanted(name):
		row(name, time_voices(config, voices))

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	listing = args.has("--list")
	for i in args.size() - 1:
		match args[i]:
			"--runs":
				runs = maxi(1, int(args[i + 1]))
			"--seconds":
				seconds = maxf(0.1, float(args[i + 1]))
			"--only":
				only = args[i + 1]
			"--case":
				exact = args[i + 1]

	for voices: int in [16, 32]:
		case("va plain %d voices" % voices, va_config(), voices)
		for cls in FILTERS:
			case("va + %s %d voices" % [cls, voices], va_config([effect(cls)] as Array[SynthAudioEffect]), voices)
		var low_pass := effect("LowPassFilter")
		low_pass.get_parameter("cutoff").source = lfo(2.0)
		low_pass.get_parameter("cutoff").mod_amount = 900.0
		low_pass.get_parameter("resonance").source = envelope()
		low_pass.get_parameter("resonance").mod_amount = 0.3
		case("va lfo+envelope %d voices" % voices, va_config([low_pass] as Array[SynthAudioEffect], true), voices)

	# Unison: the copies in the middle and spread out, without and with a filter,
	# which runs on both sides.
	for count: int in [1, 3, 7]:
		for spread: float in [0.0, 1.0]:
			for filtered: bool in [false, true]:
				var filters: Array[SynthAudioEffect] = []
				if filtered:
					filters.append(effect("LowPassFilter"))
				var config := va_config(filters)
				config.unison = count
				config.unison_spread = spread
				case("unison %d spread %d%s 16 voices" % [count, int(spread), " + lowpass" if filtered else ""], config, 16)

	var resonator := ResonatorSynthConfiguration.new()
	resonator.set_preset(NylonStringPreset.new())
	case("resonator nylon string 16 voices", resonator, 16)

	var kick := VASynthConfiguration.new()
	kick.set_preset(KickDrumPreset.new())
	(kick.amplitude_modulation.source as ADSR).sustain_level = 1.0 # Held, as the others.
	case("va kick drum 16 voices", kick, 16)
	for preset: SynthDrumPreset in [SynthKickDeepPreset.new(), SynthClosedHatPreset.new(), SynthCymbalPreset.new()]:
		var drum := SynthDrumConfiguration.new()
		drum.set_preset(preset)
		drum.decay = 6.0 # Sounding for the whole measurement.
		case("drum %s 16 voices" % preset.get_class().trim_prefix("Synth").trim_suffix("Preset").to_snake_case(), drum, 16)
	# One formant voice against a plain voice with a low-pass filter.
	case("va low-pass 16 voices", va_config([effect("LowPassFilter")]), 16)
	for singers: int in [1, 5]:
		var formant := SynthFormantConfiguration.new()
		formant.singers = singers
		case("formant %d singer%s 16 voices" % [singers, "" if singers == 1 else "s"], formant, 16)
	# A recording, looping, at its own speed and at another.
	for note_offset: float in [0.0, 3.3]:
		var sampled := SynthSampleConfiguration.new()
		sampled.sample = tone(false)
		sampled.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
		sampled.pitch = note_offset
		case("sample pitch %.1f 16 voices" % note_offset, sampled, 16)
	# The same recording in grains: in step, and scattered.
	for overlap: float in [4.0, 8.0]:
		for spray: float in [0.0, 0.01]:
			var grains := SynthSampleConfiguration.new()
			grains.sample = tone(false)
			grains.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
			grains.granular = true
			grains.speed = 0.5
			grains.overlap = overlap
			grains.spray = spray
			case("sample grains overlap %d spray %.2f 16 voices" % [int(overlap), spray], grains, 16)
	# Each effect in the voice chain of four voices (or once on the master).
	case("effect baseline, no effect 4 voices", va_config(), 4)
	var classes := Array(ClassDB.get_inheriters_from_class("SynthAudioEffect"))
	classes.sort()
	for cls: String in classes:
		if not ClassDB.can_instantiate(cls):
			continue
		var config := va_config()
		var chain := EffectChain.new()
		chain.add_effect(effect(cls))
		if MASTER_ONLY.has(cls):
			config.master_effect_chain = chain
			case("effect %s master" % cls, config, 4)
		else:
			config.effect_chain = chain
			case("effect %s 4 voices" % cls, config, 4)
		var off := effect(cls)
		if off.get_parameters().has("mix"):
			off.get_parameter("mix").base_value = 0.0
			var off_chain := EffectChain.new()
			off_chain.add_effect(off)
			var off_config := va_config()
			off_config.effect_chain = off_chain
			case("effect %s mix 0, 4 voices" % cls, off_config, 4)

	if wanted("demo cue"):
		row("demo cue", time_cue())
	quit(0)
