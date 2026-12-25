@tool
class_name SynthSfxGenerator
extends RefCounted
## Makes random sound effect recipes by category, and variants of a recipe.
##
## [codeblock]
## var laser := SynthSfxGenerator.make("laser", 1234)
## $SynthSfxPlayer.play(laser)
## var cousin := SynthSfxGenerator.mutate(laser, 0.3, 1)
## [/codeblock]
## The same category and seed give the same recipe. Each result is rendered to set
## its level and to check it, so that none is silent, clipping or endless; that
## costs some milliseconds, more for long sounds. Save a result you like with
## [method ResourceSaver.save].

const CATEGORIES: Array[String] = [
	"coin", "jump", "laser", "hit", "explosion", "footstep", "blip", "powerup", "switch",
]
## A generated sound peaks between these, in dB. The room above is for the
## variations and the noise of single shots.
const MIN_PEAK_DB: float = -24.0
const MAX_PEAK_DB: float = -4.0
## The level a generated sound is set to: its loudest 50 ms, in dB RMS, unless
## that takes its peak past [constant MAX_PEAK_DB].
const TARGET_LEVEL_DB: float = -16.0
## A generated sound has died away after this many seconds.
const MAX_SOUND_SECONDS: float = 3.0

const _ATTEMPTS := 8
const _CHECK_RATE := 16000
# WaveHelper.WaveType, which scripts cannot see.
const _SINE := 0
const _SQUARE := 1
const _TRIANGLE := 2
const _SAW := 3
const _NOISE := 7


static func get_categories() -> PackedStringArray:
	return PackedStringArray(CATEGORIES)


## A random recipe of [param category] (see [method get_categories]), or
## [code]null[/code] with a warning for another word.
static func make(category: String, recipe_seed: int) -> SynthSfxRecipe:
	if category not in CATEGORIES:
		push_warning("SynthSfxGenerator: there is no category '%s'. Categories: %s." % [category, ", ".join(CATEGORIES)])
		return null
	var rng := RandomNumberGenerator.new()
	for attempt in _ATTEMPTS:
		rng.seed = hash([category, recipe_seed, attempt])
		var recipe := _random(category, rng)
		# These sounds have no distortion, so the level predicts the peak.
		if _level(recipe):
			recipe.resource_name = "%s %d" % [category, recipe_seed]
			return recipe
	push_warning("SynthSfxGenerator: no usable '%s' from seed %d; this is the ready-made one." % [category, recipe_seed])
	var ready: String = {"footstep": "footstep_stone", "blip": "menu_move"}.get(category, category)
	return (load("res://addons/godot_synth/sfx/recipes/%s.tres" % ready) as SynthSfxRecipe).duplicate(true)


## A neighbour of [param recipe]: its note, length, envelope, pitch movement and
## filters moved by up to [param amount] (0..1). The recipe given is not changed.
## If no usable neighbour is found, the result is a plain copy.
static func mutate(recipe: SynthSfxRecipe, amount: float, recipe_seed: int) -> SynthSfxRecipe:
	if recipe == null:
		push_warning("SynthSfxGenerator: mutate() needs a recipe.")
		return null
	var by := clampf(amount, 0.0, 1.0) if is_finite(amount) else 0.0
	if by == 0.0:
		return copy(recipe) # Levelling it again would be a change.
	var rng := RandomNumberGenerator.new()
	for attempt in _ATTEMPTS:
		rng.seed = hash([recipe_seed, attempt])
		var out := copy(recipe)
		for part: SynthSfxRecipe in out.parts():
			_mutate_part(part, by, rng)
		if _level(out) and is_usable(out):
			return out
	push_warning("SynthSfxGenerator: no usable variant at seed %d; this is a copy." % recipe_seed)
	return copy(recipe)


## Whether a recipe's plain shot is neither silent, clipping nor endless.
static func is_usable(recipe: SynthSfxRecipe) -> bool:
	var levels := _measure(recipe)
	return not levels.is_empty() and levels.peak >= MIN_PEAK_DB and levels.peak <= MAX_PEAK_DB + 0.1


# {peak, loudest 50 ms} of the plain shot in dB, or {} if it cannot be used at all.
static func _measure(recipe: SynthSfxRecipe) -> Dictionary:
	var frames := recipe.render(1, {"variation": 0.0}, _CHECK_RATE)
	if frames.is_empty() or frames.size() > MAX_SOUND_SECONDS * _CHECK_RATE:
		return {}
	var window := _CHECK_RATE / 20
	var peak := 0.0
	var sum := 0.0
	var loudest := 0.0
	for i in frames.size():
		if not frames[i].is_finite():
			return {}
		peak = maxf(peak, maxf(absf(frames[i].x), absf(frames[i].y)))
		sum += frames[i].x * frames[i].x
		if i >= window:
			sum -= frames[i - window].x * frames[i - window].x
		loudest = maxf(loudest, sum / window)
	return {"peak": linear_to_db(maxf(peak, 1.0e-9)), "level": linear_to_db(maxf(sqrt(loudest), 1.0e-9))}


# Turns all parts up or down together, so that a set of generated sounds is even.
# True if the peak this gives, taking the level to act linearly, is in range.
static func _level(recipe: SynthSfxRecipe) -> bool:
	var levels := _measure(recipe)
	if levels.is_empty() or levels.peak < -60.0:
		return false
	var gain := minf(TARGET_LEVEL_DB - levels.level, MAX_PEAK_DB - levels.peak)
	var exact := true
	for part: SynthSfxRecipe in recipe.parts():
		var wanted := snappedf(part.volume_db + gain, 0.1)
		part.volume_db = clampf(wanted, -60.0, 0.0)
		exact = exact and part.volume_db == wanted
	if not exact:
		return is_usable(recipe)
	var peak: float = levels.peak + gain
	return peak >= MIN_PEAK_DB and peak <= MAX_PEAK_DB + 0.1


## A copy of a recipe that shares nothing with it.
static func copy(recipe: SynthSfxRecipe) -> SynthSfxRecipe:
	var out := _copy_part(recipe)
	if recipe.layer != null and recipe.layer != recipe:
		# One level only: a layer's own layer is ignored anyway.
		out.layer = _copy_part(recipe.layer)
	return out


static func _copy_part(recipe: SynthSfxRecipe) -> SynthSfxRecipe:
	var out := SynthSfxRecipe.new()
	for property: String in ["note", "length", "volume_db", "delay", "max_shots", "min_interval"]:
		out.set(property, recipe.get(property))
	if recipe.configuration != null:
		out.configuration = _copy_configuration(recipe.configuration)
	var variations: Array[SynthSfxVariation] = []
	for v: SynthSfxVariation in recipe.variations:
		if v != null:
			variations.append(SynthSfxVariation.make(v.parameter, v.low, v.high, v.spread))
	out.variations = variations
	return out


# Resource.duplicate() cannot set a configuration's parameters, and would share
# what was loaded from other files, so each piece is copied by hand.
static func _copy_configuration(source: SynthConfiguration) -> SynthConfiguration:
	var out: SynthConfiguration = ClassDB.instantiate(source.get_class())
	# A configuration nothing has read yet gets its default parameters only now.
	source.get_parameters()
	for info: Dictionary in source.get_property_list():
		var name: String = info.name
		if not (info.usage & PROPERTY_USAGE_STORAGE) or name in ["script", "parameters", "preset"] \
				or name.begins_with("resource_"):
			continue
		var value: Variant = source.get(name)
		if value is ModulatedParameter:
			value = value.duplicate()
		elif value is EffectChain:
			value = value.duplicate(true)
		if value != null:
			out.set(name, value)
	return out


static func _mutate_part(part: SynthSfxRecipe, by: float, rng: RandomNumberGenerator) -> void:
	# An octave-wide step would leave the family, so up to 5 semitones.
	part.note = snappedf(clampf(part.note + rng.randf_range(-5.0, 5.0) * by, 0.0, 127.0), 0.01)
	part.length = snappedf(clampf(part.length * _ratio(rng, 0.7 * by), 0.01, SynthSfxRecipe.MAX_LENGTH), 0.001)
	var configuration := part.configuration
	if configuration == null:
		return
	if configuration is VASynthConfiguration:
		var amplitude: ModulatedParameter = configuration.amplitude_modulation
		var envelope := amplitude.source as ADSR
		if envelope != null:
			envelope.attack = envelope.attack * _ratio(rng, by)
			envelope.decay = envelope.decay * _ratio(rng, 0.7 * by)
		var pitch: ModulatedParameter = configuration.pitch_modulation
		pitch.mod_amount = clampf(pitch.mod_amount * _ratio(rng, by), pitch.mod_min, pitch.mod_max)
		var movement := pitch.source as NoteDurationModSource
		if movement != null:
			var time := movement.max_time * _ratio(rng, by)
			movement.attack_time = time
			movement.max_time = time
		var pulse: ModulatedParameter = configuration.pulse_width_modulation
		pulse.base_value = clampf(pulse.base_value + rng.randf_range(-0.2, 0.2) * by, 0.1, 0.9)
	elif configuration is ResonatorSynthConfiguration:
		configuration.decay = clampf(configuration.decay * _ratio(rng, by), 0.01, 3.0)
		configuration.brightness = clampf(configuration.brightness + rng.randf_range(-0.3, 0.3) * by, 0.0, 1.0)
		configuration.material = clampf(configuration.material + rng.randf_range(-1.0, 1.0) * by, 0.0, 5.0)
	elif configuration is SynthFormantConfiguration:
		configuration.vowel = clampf(configuration.vowel + rng.randf_range(-1.0, 1.0) * by, 0.0, 4.0)
		configuration.size = clampf(configuration.size * _ratio(rng, 0.4 * by), 0.4, 2.5)
		configuration.tension = clampf(configuration.tension + rng.randf_range(-0.3, 0.3) * by, 0.0, 1.0)
		configuration.breath = clampf(configuration.breath + rng.randf_range(-0.2, 0.2) * by, 0.0, 1.0)
		# A smooth voice stays smooth.
		if configuration.growl > 0.0:
			configuration.growl = clampf(configuration.growl + rng.randf_range(-0.2, 0.2) * by, 0.0, 1.0)
	var chain: EffectChain = configuration.get("effect_chain")
	if chain != null:
		for effect: SynthAudioEffect in chain.get_effects():
			var cutoff := effect.get_parameter("cutoff")
			if cutoff != null:
				cutoff.base_value = clampf(cutoff.base_value * _ratio(rng, by), cutoff.mod_min, cutoff.mod_max)


# A factor between 1 / (1 + by) and 1 + by.
static func _ratio(rng: RandomNumberGenerator, by: float) -> float:
	return pow(1.0 + by, rng.randf_range(-1.0, 1.0))


# --- Building blocks ---------------------------------------------------------

static func _parameter(base: float, low: float = 0.0, high: float = 1.0, source: ModulationSource = null,
		amount: float = 0.0, type: int = 0) -> ModulatedParameter:
	var out := ModulatedParameter.new()
	out.mod_min = low
	out.mod_max = high
	out.base_value = base
	out.source = source
	out.mod_amount = amount
	out.mod_type = type
	return out


static func _envelope(attack: float, decay: float, sustain: float, release: float, curve: int = 0) -> ADSR:
	var out := ADSR.new()
	out.attack = attack
	out.decay = decay
	out.sustain_level = sustain
	out.release = release
	out.decay_type = curve
	return out


## A straight ramp from 0 to 1 over [param time] seconds, then held.
static func _ramp(time: float) -> NoteDurationModSource:
	var out := NoteDurationModSource.new()
	out.attack_time = time
	out.max_time = time
	return out


# p: waves [bottom, middle, top], morph, pulse, attack, decay, sustain, release,
# curve, move ("slide", "jump", "wobble" or ""), semitones, time, effects.
static func _va(p: Dictionary) -> VASynthConfiguration:
	var out := VASynthConfiguration.new()
	var waves: Array = p.get("waves", [_SINE, _SINE, _SINE])
	out.bottom_waveform = waves[0]
	out.middle_waveform = waves[1]
	out.top_waveform = waves[2]
	out.reset_phase_on_note = true
	out.waveform_modulation = _parameter(p.get("morph", 0.0))
	out.pulse_width_modulation = _parameter(p.get("pulse", 0.5))
	var envelope := _envelope(p.get("attack", 0.002), p.get("decay", 0.2), p.get("sustain", 0.0),
			p.get("release", 0.03), p.get("curve", 0))
	# 2 is absolute: the envelope is the amplitude.
	out.amplitude_modulation = _parameter(0.0, 0.0, 1.0, envelope, p.get("gain", 1.0), 2)
	var move: String = p.get("move", "")
	var pitch := _parameter(0.0, -48.0, 48.0)
	if move == "slide":
		pitch = _parameter(0.0, -48.0, 48.0, _ramp(p.time), p.semitones)
	elif move == "jump":
		# 3 is gate: the step comes halfway up the ramp.
		pitch = _parameter(0.0, -48.0, 48.0, _ramp(2.0 * p.time), p.semitones, 3)
	elif move == "wobble":
		var lfo := LFO.new()
		lfo.rate = p.rate
		lfo.wave_type = p.get("shape", _SAW)
		pitch = _parameter(0.0, -48.0, 48.0, lfo, p.semitones)
	out.pitch_modulation = pitch
	var effects: Array = p.get("effects", [])
	if not effects.is_empty():
		var chain := EffectChain.new()
		for effect: SynthAudioEffect in effects:
			chain.add_effect(effect)
		out.effect_chain = chain
	return out


# A filter whose cutoff goes from [param cutoff] by [param sweep] Hz in [param time] s.
static func _filter(type: String, cutoff: float, resonance: float = 0.1, sweep: float = 0.0, time: float = 0.1) -> SynthAudioEffect:
	var out: SynthAudioEffect = ClassDB.instantiate(type)
	var source: ModulationSource = _ramp(time) if sweep != 0.0 else null
	out.set_parameter("cutoff", _parameter(cutoff, 20.0, 20000.0, source, sweep))
	out.set_parameter("resonance", _parameter(resonance))
	return out


static func _recipe(configuration: SynthConfiguration, note: float, length: float, volume_db: float,
		variations: Array = [], delay: float = 0.0) -> SynthSfxRecipe:
	var out := SynthSfxRecipe.new()
	out.configuration = configuration
	# Rounded, so that a saved recipe loads with the very same numbers.
	out.note = snappedf(note, 0.01)
	out.length = snappedf(length, 0.001)
	out.volume_db = snappedf(volume_db, 0.1)
	out.delay = snappedf(delay, 0.001)
	var typed: Array[SynthSfxVariation] = []
	for v: Array in variations:
		typed.append(SynthSfxVariation.make(v[0], v[1], v[2], SynthSfxVariation.Spread.MIDDLE))
	out.variations = typed
	return out


# --- Categories --------------------------------------------------------------

static func _random(category: String, rng: RandomNumberGenerator) -> SynthSfxRecipe:
	var r := rng.randf_range
	var vary := [["pitch", -0.7, 0.7], ["volume_db", -1.5, 1.0]]
	var out: SynthSfxRecipe
	match category:
		"coin":
			var step: float = [3, 4, 5, 7, 12][rng.randi() % 5]
			out = _recipe(_va({"waves": [_SQUARE, _SQUARE, _SQUARE], "pulse": r.call(0.25, 0.5),
					"decay": r.call(0.2, 0.55), "move": "jump", "semitones": step, "time": r.call(0.05, 0.1),
					"effects": [_filter("LowPassFilter", r.call(4000.0, 9000.0))]}),
					r.call(72.0, 86.0), 0.6, -13.0, vary)
		"jump":
			var time: float = r.call(0.12, 0.3)
			out = _recipe(_va({"waves": [_SQUARE, _SQUARE, _SQUARE], "pulse": r.call(0.2, 0.5), "attack": 0.004,
					"decay": time * 1.2, "move": "slide", "semitones": r.call(7.0, 24.0), "time": time,
					"effects": [_filter("LowPassFilter", r.call(2000.0, 6000.0))]}),
					r.call(48.0, 64.0), time, -10.0, vary)
		"laser":
			var time: float = r.call(0.1, 0.35)
			var wave: int = [_SQUARE, _SAW, _TRIANGLE][rng.randi() % 3]
			out = _recipe(_va({"waves": [wave, wave, wave], "pulse": r.call(0.2, 0.5), "attack": 0.001,
					"decay": time, "move": "slide", "semitones": -r.call(18.0, 36.0), "time": time,
					"effects": [_filter("HighPassFilter", r.call(150.0, 700.0))]}),
					r.call(80.0, 96.0), time, -10.0, vary)
		"hit":
			out = _recipe(_va({"waves": [_NOISE, _NOISE, _NOISE], "attack": 0.001, "decay": r.call(0.03, 0.1),
					"effects": [_filter("LowPassFilter", r.call(1500.0, 6000.0))]}), 60.0, 0.15, -9.0, vary)
			out.layer = _recipe(_va({"waves": [_SINE, _TRIANGLE, _SQUARE], "morph": r.call(0.0, 0.7),
					"attack": 0.001, "decay": r.call(0.08, 0.2), "move": "slide", "semitones": -r.call(8.0, 20.0),
					"time": 0.1}), r.call(46.0, 60.0), 0.2, -6.0, vary)
		"explosion":
			var time: float = r.call(0.6, 1.6)
			var top: float = r.call(1200.0, 4000.0)
			out = _recipe(_va({"waves": [_NOISE, _NOISE, _NOISE], "attack": 0.003, "decay": time, "curve": 2,
					"effects": [_filter("LowPassFilter", top, 0.1, -top + r.call(100.0, 300.0), time)]}),
					60.0, time, -7.0, [["length", -0.05, 0.05], ["volume_db", -1.5, 1.0]])
			out.layer = _recipe(_va({"attack": 0.002, "decay": time * 0.6, "move": "slide",
					"semitones": -r.call(10.0, 24.0), "time": time * 0.5}), r.call(34.0, 45.0), time, -8.0, vary)
		"footstep":
			var tone: float = r.call(400.0, 4500.0)
			out = _recipe(_va({"waves": [_NOISE, _NOISE, _NOISE], "attack": r.call(0.002, 0.015),
					"decay": r.call(0.04, 0.12), "effects": [_filter("BandPassFilter", tone, r.call(0.1, 0.4))]}),
					60.0, 0.16, -5.0, [["volume_db", -2.0, 1.0], ["fx0.cutoff", -0.2 * tone, 0.2 * tone]])
			out.layer = _recipe(_va({"attack": 0.002, "decay": r.call(0.03, 0.08), "move": "slide",
					"semitones": -r.call(5.0, 14.0), "time": 0.05}), r.call(38.0, 52.0), 0.1, -12.0, vary)
		"blip":
			var wave: int = [_SINE, _TRIANGLE, _SQUARE][rng.randi() % 3]
			var move: String = ["", "jump"][rng.randi() % 2]
			out = _recipe(_va({"waves": [wave, wave, wave], "decay": r.call(0.05, 0.18), "move": move,
					"semitones": [-7.0, -5.0, 5.0, 7.0, 12.0][rng.randi() % 5], "time": 0.05,
					"effects": [_filter("LowPassFilter", r.call(2500.0, 8000.0))]}),
					r.call(67.0, 88.0), 0.2, -12.0, [["pitch", -0.3, 0.3], ["volume_db", -1.0, 0.5]])
		"powerup":
			var time: float = r.call(0.4, 0.8)
			var rising := {"waves": [_SQUARE, _SQUARE, _SQUARE], "pulse": r.call(0.25, 0.5), "attack": 0.01,
					"decay": time, "sustain": 0.0, "move": "slide", "semitones": r.call(12.0, 31.0), "time": time,
					"effects": [_filter("LowPassFilter", r.call(2500.0, 7000.0))]}
			out = _recipe(_va(rising), r.call(55.0, 70.0), time, -12.0, vary)
			out.layer = _recipe(_va(rising), out.note + [7.0, 12.0][rng.randi() % 2], time, -18.0, vary, r.call(0.05, 0.12))
		"switch":
			var note: float = r.call(72.0, 96.0)
			var click := {"waves": [_SQUARE, _SQUARE, _SQUARE], "pulse": r.call(0.2, 0.5), "attack": 0.001,
					"decay": r.call(0.02, 0.06), "move": "slide", "semitones": -r.call(5.0, 18.0), "time": r.call(0.01, 0.04),
					"effects": [_filter("LowPassFilter", r.call(2500.0, 9000.0))]}
			out = _recipe(_va(click), note, 0.07, -8.0, vary)
			out.layer = _recipe(_va(click), note - r.call(5.0, 14.0), 0.07, -8.0, vary, r.call(0.04, 0.12))
	return out
