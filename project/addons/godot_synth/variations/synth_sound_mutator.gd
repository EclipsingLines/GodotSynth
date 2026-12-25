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
## The same sound, amount, seed, locks and engine give the same result (an [LFO] with
## the noise wave is random each time, so sounds with one may not repeat). The sound
## given is never changed, and the result shares no setting with it (a [Curve] in a
## file of its own is shared). Every result is rendered to check it and to bring its
## loudness close to the original's, which takes a moment: make them while loading
## or on a thread, not every frame.
##
## [b]Locks[/b] are groups of settings to leave exactly as they are:
## [code]"pitch"[/code], [code]"tone"[/code] (waveforms and the engine's settings),
## [code]"envelope"[/code] (every envelope, on pitch and effects too),
## [code]"effects"[/code] and [code]"modulation"[/code] (every LFO, ramp and other source
## that is no envelope, and how strongly it moves things, wherever it is).

const LOCKS: Array[String] = ["pitch", "tone", "envelope", "effects", "modulation"]
## The loudness of a result is at most this far from the original's, in dB.
const LEVEL_TOLERANCE_DB: float = 2.0

const _Thumbnail := preload("../thumbnails/sound_thumbnail.gd")
const _Walk := preload("variation_walk.gd")
const _ATTEMPTS := 6
# The range of SynthDrumKitPiece.volume_db.
const _PIECE_MIN_DB := -80.0
const _PIECE_MAX_DB := 24.0
# Loudness is set at the first rate and checked at the second: the two a game plays
# at, so that a resonance high up is heard by the check too.
const _RATE := 44100
const _HIGH_RATE := 48000
# Tighter than the tolerance, to leave room for the second rate.
const _AIM_DB := 1.5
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
	var reference := _reference(sound)
	for attempt in _ATTEMPTS:
		# The last tries stay closer, so that a delicate sound still gets a relative.
		var strength := by * (1.0 if attempt < 3 else 1.0 - 0.25 * (attempt - 2))
		var out := copy(sound)
		_Walk.mutate(out, strength, [mutation_seed, attempt], locks)
		_level_pieces(out, sound)
		if reference.is_empty() or _level(out, reference, locks):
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
	var reference := _reference(a)
	var other := copy(b)
	for attempt in _ATTEMPTS:
		var out := copy(a)
		_Walk.cross(out, other, [cross_seed, attempt], locks)
		_level_pieces(out, a)
		if reference.is_empty() or _level(out, reference, locks):
			out.set_meta("synth_variation", {"seed": cross_seed, "cross": true})
			return out
	push_warning("SynthSoundMutator: no usable mix at seed %d; this is a copy of the first." % cross_seed)
	return copy(a)


## The loudness of a sound's note, as it is used to even out relatives: a dictionary
## with [code]level[/code] (the loudest 50 ms, dB RMS), [code]peak[/code] (dB) and
## [code]tail[/code] (the last 100 ms of the render, dB under the peak). Empty when
## the sound is silent or renders bad samples.
static func measure(sound: SynthConfiguration, sample_rate: int = _RATE) -> Dictionary:
	var probe := copy(sound)
	_seed_noise(probe)
	var span := _Thumbnail.times(probe)
	var frames := SynthOfflineRenderer.render_note_stereo(probe, _Thumbnail.note_of(probe), 1.0,
			span.x + 1.0, span.y, sample_rate)
	var window := sample_rate / 20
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
	var count := mini(sample_rate / 10, frames.size())
	for i in range(frames.size() - count, frames.size()):
		last += powers[i]
	return {
		"level": linear_to_db(maxf(sqrt(loudest), 1.0e-9)),
		"peak": linear_to_db(peak),
		"tail": linear_to_db(maxf(sqrt(last / count), 1.0e-9)) - linear_to_db(peak),
	}


static func _seed_noise(sound: SynthConfiguration) -> void:
	var seed_parameter := sound.get_parameter("seed")
	var parted := sound is SynthLayeredConfiguration or sound is SynthDrumKitConfiguration
	if seed_parameter == null and not parted:
		seed_parameter = ModulatedParameter.new()
		seed_parameter.mod_max = 16777215.0
		sound.set_parameter("seed", seed_parameter)
	if seed_parameter != null and seed_parameter.base_value < 1.0:
		seed_parameter.base_value = _MEASURE_SEED
	for part: Resource in _parts(sound):
		if part != null and part.get("configuration") != null:
			_seed_noise(part.get("configuration"))


# The layers of a layered sound, or the pieces of a drum kit.
static func _parts(sound: SynthConfiguration) -> Array:
	if sound is SynthLayeredConfiguration:
		return (sound as SynthLayeredConfiguration).layers
	if sound is SynthDrumKitConfiguration:
		return (sound as SynthDrumKitConfiguration).pieces
	return []


# The loudness at both rates.
static func _reference(sound: SynthConfiguration) -> Dictionary:
	var out := measure(sound)
	if not out.is_empty():
		out.high = measure(sound, _HIGH_RATE)
	return out


# Never above full scale, also if the original is.
static func _ceiling(levels: Dictionary) -> float:
	return clampf(levels.peak, -0.2, -0.1)


# Brings the loudness of sound to the reference's: by headroom_db, which is one
# number in a saved file, and by the amplitude only where that is not enough.
# False if the sound cannot be used.
static func _level(sound: SynthConfiguration, reference: Dictionary, locks: PackedStringArray = []) -> bool:
	var ceiling := _ceiling(reference)
	var levels := measure(sound)
	for pass_number in 3:
		if levels.is_empty() or levels.level < reference.level - 30.0:
			return false
		if reference.tail < -30.0 and levels.tail > -18.0:
			return false # It goes on where the original ends.
		var off: float = reference.level - levels.level
		var gain := minf(off, ceiling - levels.peak)
		if absf(off) <= _AIM_DB and levels.peak <= ceiling:
			var high := measure(sound, _HIGH_RATE)
			return not high.is_empty() and not reference.high.is_empty() \
					and absf(high.level - reference.high.level) <= LEVEL_TOLERANCE_DB \
					and high.peak <= _ceiling(reference.high)
		if pass_number == 2 or absf(off - gain) > _AIM_DB:
			return false
		_apply_gain(sound, gain, locks)
		levels = measure(sound)
	return false


# Brings every piece of a drum kit to the loudness it had: the kit's one note
# would even out only the drum on it.
static func _level_pieces(sound: SynthConfiguration, original: SynthConfiguration) -> void:
	if not sound is SynthDrumKitConfiguration:
		return
	var pieces := _parts(sound)
	var before := _parts(original)
	for i in mini(pieces.size(), before.size()):
		var wanted := _piece_level(before[i])
		var got := _piece_level(pieces[i])
		if not is_nan(wanted) and not is_nan(got):
			var piece: SynthDrumKitPiece = pieces[i]
			piece.volume_db = clampf(piece.volume_db + wanted - got, _PIECE_MIN_DB, _PIECE_MAX_DB)


# A piece's loudness alone, or NAN when it cannot be heard.
static func _piece_level(piece: SynthDrumKitPiece) -> float:
	if piece == null or piece.configuration == null or not piece.enabled:
		return NAN
	var alone := SynthDrumKitConfiguration.new()
	alone.pieces = [piece] as Array[SynthDrumKitPiece]
	return measure(alone).get("level", NAN)


static func _apply_gain(sound: SynthConfiguration, gain_db: float, locks: PackedStringArray) -> void:
	# Turning up takes back headroom first.
	var headroom := clampf(snappedf(sound.headroom_db - gain_db, 0.1), 0.0, 24.0)
	var rest := gain_db - (sound.headroom_db - headroom)
	sound.headroom_db = headroom
	if absf(rest) < 0.1:
		return
	if sound is SynthLayeredConfiguration or sound is SynthDrumKitConfiguration:
		var kit := sound is SynthDrumKitConfiguration
		for part: Resource in _parts(sound):
			if part != null:
				part.set("volume_db", clampf(part.get("volume_db") + rest,
						_PIECE_MIN_DB if kit else -60.0, _PIECE_MAX_DB if kit else 12.0))
		return
	var amplitude := sound.get_parameter("amplitude")
	if amplitude == null:
		return
	var factor := db_to_linear(rest)
	if amplitude.mod_type != 2: # Absolute: the base value is not heard.
		amplitude.base_value = minf(amplitude.base_value * factor, amplitude.mod_max)
	var kept := "modulation" in locks and not (amplitude.source is ADSR or amplitude.source is SynthCurveModSource)
	if amplitude.source != null and not kept and amplitude.mod_type != 1: # Multiplicative.
		amplitude.mod_amount = minf(amplitude.mod_amount * factor, amplitude.mod_max)
