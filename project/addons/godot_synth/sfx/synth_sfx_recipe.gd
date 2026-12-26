@tool
class_name SynthSfxRecipe
extends Resource
## A sound effect as a recipe: a synth sound, a note, and how each shot differs.
##
## Play it with [method SynthSfxPlayer.play], or render it with [method bake]. Every
## shot has a seed, and the same recipe, seed and options give the same samples.
## That holds for a [VASynthConfiguration] (noise oscillators included), a
## [SynthDrumConfiguration] and a [SynthFormantConfiguration], and for other configurations that have no voice
## effects. A random modulation source, an [LFO] with the noise wave, never
## repeats on any configuration. A [SynthRandomModSource] can: on virtual analog,
## resonator, drum and formant sounds its [code]seed[/code] 0 follows the shot's seed. Other
## configurations take no seed from a shot, so give the source a [code]seed[/code]
## of 1 or more there; it is then the same in every shot.
## A [code]master_effect_chain[/code] is shared by all shots and keeps what it
## heard, so put a recipe's effects in the voice [code]effect_chain[/code].

## Parameter names that are not the configuration's but the recipe's own.
const OWN_PARAMETERS: Array[String] = ["pitch", "volume_db", "length"]
## The rate [method bake] renders at unless told otherwise.
const DEFAULT_RATE: int = 44100
## The longest render, in seconds. A sound still heard then is cut with a fade.
const MAX_SECONDS: float = 6.0
## The longest note, in seconds.
const MAX_LENGTH: float = 5.0

const _OPTIONS: Array[String] = ["volume_db", "pitch", "variation", "seed"]
# A sample below this is silence, for trimming the end of a render.
const _SILENCE := 0.0005
const _FADE_SECONDS := 0.004

## The sound: a configuration for any engine.
@export var configuration: SynthConfiguration:
	set(value):
		configuration = value
		emit_changed()
## The MIDI note (69 is 440 Hz). Fractions are allowed.
@export_range(0.0, 127.0, 0.01) var note: float = 60.0:
	set(value):
		note = value
		emit_changed()
## Seconds from note-on to note-off. An envelope with sustain 0 can end the sound
## sooner; its release can carry it on.
@export_range(0.005, 5.0, 0.001, "suffix:s") var length: float = 0.2:
	set(value):
		length = value
		emit_changed()
## Level in dB. 0 is the synth's full velocity, and no shot goes above it.
@export_range(-60.0, 0.0, 0.1, "suffix:dB") var volume_db: float = -6.0:
	set(value):
		volume_db = value
		emit_changed()
## Seconds this part starts after the shot, for a [member layer] that follows.
@export_range(0.0, 2.0, 0.001, "suffix:s") var delay: float = 0.0:
	set(value):
		delay = value
		emit_changed()
## What differs from shot to shot.
@export var variations: Array[SynthSfxVariation] = []:
	set(value):
		variations = value
		emit_changed()
## A second sound played with this one, such as a click on top of a body. It has
## no layer of its own.
@export var layer: SynthSfxRecipe:
	set(value):
		layer = value
		emit_changed()

@export_group("Player limits")
## Most shots of this recipe that sound at once in one [SynthSfxPlayer]. One more
## releases the oldest, which is the furthest into its decay.
@export_range(1, 12) var max_shots: int = 4
## A shot sooner than this after the last one of the same recipe is not played,
## so that ten coins in one frame are one sound and not a tenfold loud one.
@export_range(0.0, 1.0, 0.001, "suffix:s") var min_interval: float = 0.03


## The recipe and its layer, if it has one.
func parts() -> Array[SynthSfxRecipe]:
	var out: Array[SynthSfxRecipe] = [self]
	if layer != null and layer != self:
		out.append(layer)
	return out


## What is wrong with the recipe, one line each. Empty when nothing is.
func get_problems() -> PackedStringArray:
	var out := PackedStringArray()
	if layer == self:
		out.append("The layer is the recipe itself and is ignored.")
	elif layer != null and layer.layer != null:
		out.append("The layer has a layer of its own, which is ignored.")
	for i in parts().size():
		var part := parts()[i]
		var who := "" if i == 0 else "Layer: "
		if part.configuration == null:
			out.append(who + "No configuration, so it is silent.")
			continue
		var engine: Object = part.configuration.create_engine()
		if _has_random_source(engine):
			out.append(who + "An LFO with the noise wave never repeats, so the same seed does not give the same sound. A SynthRandomModSource can be repeated.")
		if _find_parameter(engine, "seed") == null and _has_unseeded_random(engine):
			out.append(who + ("The configuration (%s) takes no seed from a shot, so a SynthRandomModSource with seed 0 "
					+ "does not follow it: baked shots do not vary and a played one is not the baked one. "
					+ "Give the source a seed of 1 or more.") % part.configuration.get_class())
		for variation: SynthSfxVariation in part.variations:
			if variation == null:
				continue
			if variation.parameter in OWN_PARAMETERS:
				continue
			var parameter := _find_parameter(engine, variation.parameter)
			if parameter == null or variation.parameter == "seed":
				out.append(who + "The configuration (%s) has no parameter '%s', so that variation does nothing."
						% [part.configuration.get_class(), variation.parameter])
			# 2 is absolute: the source is the value, whatever the base value.
			elif parameter.mod_type == 2 and parameter.source != null:
				out.append(who + "'%s' is set by its modulation source alone, so that variation does nothing."
						% variation.parameter)
	return out


## The settings of one shot, one [Dictionary] per part: [code]configuration[/code],
## [code]note[/code] (int), [code]velocity[/code], [code]length[/code],
## [code]delay[/code] and [code]controls[/code] as
## [method AudioSynthPlayer.schedule_note] takes them. [param amount] (0..1)
## scales the variations; [param pitch] is in semitones and [param gain_db] in dB.
## [param engines], if given, holds an engine of each part that has a
## configuration, in order: they are only read, and save building them again.
func roll(shot_seed: int, amount: float = 1.0, pitch: float = 0.0, gain_db: float = 0.0, engines: Array = []) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var scale := clampf(amount, 0.0, 1.0) if is_finite(amount) else 1.0
	var list := parts()
	for i in list.size():
		var part := list[i]
		if part.configuration == null:
			continue
		var rng := RandomNumberGenerator.new()
		rng.seed = hash([shot_seed, i])
		# Every name gets a value on every shot: a control stays on its voice.
		var offsets: Dictionary = {}
		for variation: SynthSfxVariation in part.variations:
			if variation != null:
				offsets[variation.parameter] = offsets.get(variation.parameter, 0.0) + variation.draw(rng) * scale
		var noise_seed := rng.randi_range(1, 16777214) if scale > 0.0 else i + 1

		var engine: Object = engines[out.size()] if out.size() < engines.size() else part.configuration.create_engine()
		var controls: Dictionary = {}
		var total := _finite(part.note) + _finite(pitch) + float(offsets.get("pitch", 0.0))
		var whole := clampi(roundi(total), 0, 127)
		var bend := _find_parameter(engine, "pitch")
		if bend != null:
			controls["pitch"] = bend.base_value + (total - whole)
		if _find_parameter(engine, "seed") != null:
			controls["seed"] = noise_seed
		for name: String in offsets:
			if name in OWN_PARAMETERS or name == "seed":
				continue
			var parameter := _find_parameter(engine, name)
			if parameter != null:
				controls[name] = clampf(parameter.base_value + offsets[name], parameter.mod_min, parameter.mod_max)
		var db := _finite(part.volume_db) + _finite(gain_db) + float(offsets.get("volume_db", 0.0))
		out.append({
			"configuration": part.configuration,
			"note": whole,
			"velocity": clampf(db_to_linear(db), 0.0, 1.0),
			"length": clampf(_finite(part.length) + float(offsets.get("length", 0.0)), 0.005, MAX_LENGTH),
			"delay": clampf(_finite(part.delay), 0.0, 2.0),
			"controls": controls,
		})
	return out


## Renders a shot to stereo samples (x left, y right), through the same path as
## live playback, trimmed where it has died away. Empty if there is nothing to
## play. [param options] are those of [method SynthSfxPlayer.play], [param info] that of
## [method render_shot].
func render(shot_seed: int = 0, options: Dictionary = {}, sample_rate: int = DEFAULT_RATE, info: Dictionary = {}) -> PackedVector2Array:
	var chosen := read_options(options)
	var shot := roll(shot_seed, chosen.get("variation", 1.0), chosen.get("pitch", 0.0), chosen.get("volume_db", 0.0))
	return render_shot(shot, sample_rate, MAX_SECONDS, 0.25, info)


## What [method render] does with a shot as [method roll] gives it, with other limits:
## the longest render in seconds, and how long a silence after the last note-off ends it.
## [param info], if given, gets [code]cut[/code]: whether the limit cut the sound.
static func render_shot(shot: Array[Dictionary], sample_rate: int = DEFAULT_RATE, max_seconds: float = MAX_SECONDS, quiet_seconds: float = 0.25, info: Dictionary = {}) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	if shot.is_empty() or not mixer.init(sample_rate):
		return PackedVector2Array()
	var earliest_end := 0
	for part: Dictionary in shot:
		var track := mixer.add_track(part.configuration, 1)
		if track < 0:
			return PackedVector2Array()
		var on := roundi(part.delay * sample_rate)
		var off := on + roundi(part.length * sample_rate)
		mixer.schedule_note(track, part.note, part.velocity, on, off, part.controls)
		earliest_end = maxi(earliest_end, off)
	var out := PackedVector2Array()
	var limit := int(max_seconds * sample_rate)
	var quiet := 0
	var enough := int(quiet_seconds * sample_rate)
	while out.size() < limit:
		var block := mixer.render(4096)
		out.append_array(block)
		var loud := false
		for frame: Vector2 in block:
			if absf(frame.x) >= _SILENCE or absf(frame.y) >= _SILENCE:
				loud = true
				break
		quiet = 0 if loud else quiet + block.size()
		# Silence for long enough after the note-off: nothing more is coming.
		if out.size() > earliest_end and quiet >= enough:
			break
	var cut := quiet < enough
	info["cut"] = cut
	var end := mini(out.size(), limit)
	while end > 0 and absf(out[end - 1].x) < _SILENCE and absf(out[end - 1].y) < _SILENCE:
		end -= 1
	out.resize(mini(end + 16, out.size()))
	# A sound cut at the limit must still end without a step. One that died away
	# is left as live playback has it.
	var fade := mini(int(_FADE_SECONDS * sample_rate), out.size()) if cut else 0
	for i in fade:
		out[out.size() - 1 - i] *= float(i) / fade
	return out


## Renders a shot into a sample that any audio player can play, for weak devices
## or for use elsewhere. Without [param stereo] the two sides are averaged.
## Returns [code]null[/code] if there is nothing to play.
func bake(shot_seed: int = 0, stereo: bool = false, options: Dictionary = {}, sample_rate: int = DEFAULT_RATE) -> AudioStreamWAV:
	var frames := render(shot_seed, options, sample_rate)
	if frames.is_empty():
		return null
	return to_wav(frames, stereo, sample_rate)


## Frames as a 16 bit sample. Without [param stereo] the two sides are averaged.
static func to_wav(frames: PackedVector2Array, stereo: bool, sample_rate: int = DEFAULT_RATE) -> AudioStreamWAV:
	var channels := 2 if stereo else 1
	var data := PackedByteArray()
	data.resize(frames.size() * channels * 2)
	for i in frames.size():
		var frame := frames[i]
		if stereo:
			data.encode_s16(i * 4, clampi(roundi(frame.x * 32767.0), -32767, 32767))
			data.encode_s16(i * 4 + 2, clampi(roundi(frame.y * 32767.0), -32767, 32767))
		else:
			data.encode_s16(i * 2, clampi(roundi(0.5 * (frame.x + frame.y) * 32767.0), -32767, 32767))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = stereo
	wav.data = data
	return wav


## The usable entries of [param options], as [method SynthSfxPlayer.play] takes them.
## Warns about the others and leaves them out.
static func read_options(options: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key: Variant in options:
		var value: Variant = options[key]
		var name := str(key)
		if name not in _OPTIONS:
			push_warning("Sfx: unknown option '%s'. The options are %s." % [name, ", ".join(_OPTIONS)])
		elif not (value is int or value is float) or not is_finite(value):
			push_warning("Sfx: option '%s' needs a finite number." % name)
		else:
			# A seed is never negative: -1 means that nothing was played.
			out[name] = int(value) & 0x7fffffff if name == "seed" else float(value)
	return out


# Whether a modulation source of the engine or its effects draws from rand().
static func _has_random_source(engine: Object) -> bool:
	# 7 is WaveHelper's noise wave, which scripts cannot name.
	return _sources(engine).any(func(source: ModulationSource) -> bool: return source is LFO and source.wave_type == 7)


static func _has_unseeded_random(engine: Object) -> bool:
	return _sources(engine).any(func(source: ModulationSource) -> bool: return source is SynthRandomModSource and source.seed == 0)


# The modulation sources of an engine and its voice effects.
static func _sources(engine: Object) -> Array[ModulationSource]:
	var out: Array[ModulationSource] = []
	if engine == null:
		return out
	var holders: Array = [engine]
	var chain: EffectChain = engine.effect_chain
	if chain != null:
		holders.append_array(chain.get_effects())
	for holder: Object in holders:
		if holder == null or not holder.has_method("get_parameters"):
			continue
		for parameter: Variant in holder.get_parameters().values():
			if parameter is ModulatedParameter and parameter.source != null:
				out.append(parameter.source)
	return out


static func _finite(value: float) -> float:
	return value if is_finite(value) else 0.0


# The ModulatedParameter a control name stands for on an engine, or null.
static func _find_parameter(engine: Object, name: String) -> ModulatedParameter:
	if engine == null:
		return null
	if name.begins_with("layer") or name.begins_with("piece"):
		return engine.resolve_parameter(name)
	if not name.begins_with("fx"):
		return engine.get_parameter(name)
	var dot := name.find(".")
	var index := name.substr(2, dot - 2)
	var chain: EffectChain = engine.effect_chain
	if dot < 0 or chain == null or not index.is_valid_int():
		return null
	var effects := chain.get_effects()
	if index.to_int() < 0 or index.to_int() >= effects.size() or effects[index.to_int()] == null:
		return null
	return effects[index.to_int()].get_parameter(name.substr(dot + 1))
