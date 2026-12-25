@tool
class_name SynthSoundMutator
extends RefCounted
## Makes relatives of a sound: a [SynthConfiguration] with its settings moved a
## little, or a mix of two sounds. For the editor's Variations window, and for games
## that want many sounds out of one.
##
## [codeblock]
## var blade: SynthConfiguration = load("res://addons/godot_synth/presets/struck/glass.tres")
## var relative := SynthSoundMutator.mutate(blade, 0.25, 7)
## $AudioSynthPlayer.configuration = relative
## [/codeblock]
## The same sound, amount, seed, locks and engine give the same result. The sound
## given is never changed, and the result shares no setting with it (a [Curve] in a
## file of its own is shared). Every result is rendered to check it and to bring its
## loudness close to the original's, which takes a moment: make them while loading
## or on a thread, not every frame.
##
## [b]Locks[/b] are groups of settings to leave exactly as they are:
## [code]"pitch"[/code], [code]"tone"[/code] (waveforms and the engine's settings),
## [code]"envelope"[/code], [code]"effects"[/code] and [code]"modulation"[/code].

const LOCKS: Array[String] = ["pitch", "tone", "envelope", "effects", "modulation"]
## The loudness of a result is at most this far from the original's, in dB.
const LEVEL_TOLERANCE_DB: float = 1.5

const _Thumbnail := preload("../thumbnails/sound_thumbnail.gd")
const _Walk := preload("variation_walk.gd")
const _ATTEMPTS := 6
const _RATE := 22050
# A measuring render repeats its noise with this seed.
const _MEASURE_SEED := 1234


## A copy of [param sound] that shares no setting with it, or [code]null[/code].
static func copy(sound: SynthConfiguration) -> SynthConfiguration:
	return _Walk.copy(sound) as SynthConfiguration


## A relative of [param sound]. [param amount] is how different, from 0 (an equal
## copy) over 0.2 (the same character) to 1 (quite something else). The note of a
## tuned sound is kept, except that from 0.7 on it may move by a fifth or an octave.
## If no usable relative is found, the result is a plain copy, with a warning.
## [code]null[/code] for no sound.
static func mutate(sound: SynthConfiguration, amount: float, mutation_seed: int,
		locks: PackedStringArray = []) -> SynthConfiguration:
	if sound == null or sound.create_engine() == null:
		push_warning("SynthSoundMutator: mutate() needs a sound with an engine.")
		return null
	var by := clampf(amount, 0.0, 1.0) if is_finite(amount) else 0.0
	if by == 0.0:
		return copy(sound)
	var reference := measure(sound)
	for attempt in _ATTEMPTS:
		# The last tries stay closer, so that a delicate sound still gets a relative.
		var strength := by * (1.0 if attempt < 3 else 1.0 - 0.25 * (attempt - 2))
		var out := copy(sound)
		_Walk.mutate(out, strength, [mutation_seed, attempt], locks)
		if reference.is_empty() or _level(out, reference):
			out.set_meta("synth_variation", {"seed": mutation_seed, "amount": by})
			return out
	push_warning("SynthSoundMutator: no usable variation at seed %d; this is a copy." % mutation_seed)
	return copy(sound)


## A child of two sounds of the same class: each group of settings from one or the
## other, or halfway. Effects or layers that do not match one for one are taken from
## [param a], as is everything in a locked group. The loudness is that of [param a].
## [code]null[/code] with a warning if the two cannot be mixed.
static func cross(a: SynthConfiguration, b: SynthConfiguration, cross_seed: int,
		locks: PackedStringArray = []) -> SynthConfiguration:
	if a == null or b == null or a.get_class() != b.get_class() or a.create_engine() == null:
		push_warning("SynthSoundMutator: cross() needs two sounds of the same class.")
		return null
	var reference := measure(a)
	var other := copy(b)
	for attempt in _ATTEMPTS:
		var out := copy(a)
		_Walk.cross(out, other, [cross_seed, attempt], locks)
		if reference.is_empty() or _level(out, reference):
			out.set_meta("synth_variation", {"seed": cross_seed, "cross": true})
			return out
	push_warning("SynthSoundMutator: no usable mix at seed %d; this is a copy of the first." % cross_seed)
	return copy(a)


## The loudness of a sound's note, as it is used to even out relatives: a dictionary
## with [code]level[/code] (the loudest 50 ms, dB RMS), [code]peak[/code] (dB) and
## [code]tail[/code] (the last 100 ms of the render, dB under the peak). Empty when
## the sound is silent or renders bad samples.
static func measure(sound: SynthConfiguration) -> Dictionary:
	var probe := copy(sound)
	_seed_noise(probe)
	var span := _Thumbnail.times(probe)
	var frames := SynthOfflineRenderer.render_note_stereo(probe, _Thumbnail.note_of(probe), 1.0,
			span.x + 1.0, span.y, _RATE)
	var window := _RATE / 20
	var powers := PackedFloat32Array()
	powers.resize(frames.size())
	var peak := 0.0
	var sum := 0.0
	var loudest := 0.0
	for i in frames.size():
		var frame := frames[i]
		if not frame.is_finite():
			return {}
		peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
		powers[i] = 0.5 * (frame.x * frame.x + frame.y * frame.y)
		sum += powers[i]
		if i >= window:
			sum -= powers[i - window]
		loudest = maxf(loudest, sum / window)
	if peak < 0.001:
		return {}
	var last := 0.0
	var count := mini(_RATE / 10, frames.size())
	for i in range(frames.size() - count, frames.size()):
		last += powers[i]
	return {
		"level": linear_to_db(maxf(sqrt(loudest), 1.0e-9)),
		"peak": linear_to_db(peak),
		"tail": linear_to_db(maxf(sqrt(last / count), 1.0e-9)) - linear_to_db(peak),
	}


static func _seed_noise(sound: SynthConfiguration) -> void:
	var seed_parameter := sound.get_parameter("seed")
	if seed_parameter == null and not sound is SynthLayeredConfiguration:
		seed_parameter = ModulatedParameter.new()
		seed_parameter.mod_max = 16777215.0
		sound.set_parameter("seed", seed_parameter)
	if seed_parameter != null and seed_parameter.base_value < 1.0:
		seed_parameter.base_value = _MEASURE_SEED
	if sound is SynthLayeredConfiguration:
		for layer: SynthLayer in sound.layers:
			if layer != null and layer.configuration != null:
				_seed_noise(layer.configuration)


# Brings the loudness of sound to the reference's: by headroom_db, which is one
# number in a saved file, and by the amplitude only where that is not enough.
# False if the sound cannot be used.
static func _level(sound: SynthConfiguration, reference: Dictionary) -> bool:
	var ceiling := maxf(reference.peak, -0.2)
	var levels := measure(sound)
	for pass_number in 3:
		if levels.is_empty() or levels.level < reference.level - 30.0:
			return false
		if reference.tail < -30.0 and levels.tail > -18.0:
			return false # It goes on where the original ends.
		var off: float = reference.level - levels.level
		var gain := minf(off, ceiling - levels.peak)
		if absf(off) <= LEVEL_TOLERANCE_DB and levels.peak <= ceiling + 0.05:
			return true
		if pass_number == 2 or absf(off - gain) > LEVEL_TOLERANCE_DB:
			return false
		_apply_gain(sound, gain)
		levels = measure(sound)
	return false


static func _apply_gain(sound: SynthConfiguration, gain_db: float) -> void:
	# Turning up takes back headroom first.
	var headroom := clampf(snappedf(sound.headroom_db - gain_db, 0.1), 0.0, 24.0)
	var rest := gain_db - (sound.headroom_db - headroom)
	sound.headroom_db = headroom
	if absf(rest) < 0.1:
		return
	if sound is SynthLayeredConfiguration:
		for layer: SynthLayer in sound.layers:
			if layer != null:
				layer.volume_db = clampf(layer.volume_db + rest, -60.0, 12.0)
		return
	var amplitude := sound.get_parameter("amplitude")
	if amplitude == null:
		return
	var factor := db_to_linear(rest)
	if amplitude.mod_type != 2: # Absolute: the base value is not heard.
		amplitude.base_value = minf(amplitude.base_value * factor, amplitude.mod_max)
	if amplitude.source != null and amplitude.mod_type != 1: # Multiplicative.
		amplitude.mod_amount = minf(amplitude.mod_amount * factor, amplitude.mod_max)
