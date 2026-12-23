extends RefCounted
## How loud a [BabbleVoice] syllable comes out, so that all can be made equally
## loud. The formants of the [FormantFilter] do not move, so the level of a note
## depends on how close its harmonics fall to them: by 12 dB and more from one
## pitch or vowel to the next.

# The FormantFilter's frequencies and bandwidths for A, E, I, O, U, and the
# gains of its three bands (src/synth/effects/filter/formant_filter.cpp).
const _FREQUENCIES: Array[Vector3] = [
	Vector3(800, 1150, 2900), Vector3(350, 2000, 2800), Vector3(270, 2140, 2950),
	Vector3(450, 800, 2830), Vector3(325, 700, 2700),
]
const _BANDWIDTHS: Array[Vector3] = [
	Vector3(80, 90, 120), Vector3(60, 100, 120), Vector3(60, 90, 100),
	Vector3(70, 80, 100), Vector3(50, 60, 170),
]
const _BAND_GAINS: Vector3 = Vector3(1.0, 0.8, 0.6)
const _MAX_HARMONICS := 64


## The expected RMS of a full velocity note at [param frequency] Hz, before any
## volume. [param tone] is a [enum BabbleCharacter.Tone].
static func rms(frequency: float, vowel: float, tone: int, cutoff: float, sample_rate: float) -> float:
	var index := clampi(int(vowel), 0, 3)
	var blend := clampf(vowel - index, 0.0, 1.0)
	var centres: Vector3 = _FREQUENCIES[index].lerp(_FREQUENCIES[index + 1], blend)
	var widths: Vector3 = _BANDWIDTHS[index].lerp(_BANDWIDTHS[index + 1], blend)
	var g := Vector3.ZERO
	var k := Vector3.ZERO
	for band in 3:
		var w0 := TAU * minf(centres[band], 0.45 * sample_rate) / sample_rate
		g[band] = tan(0.5 * w0)
		k[band] = 2.0 * sinh(log(2.0) / 2.0 * widths[band] / centres[band] * w0 / sin(w0))
	var sum := 0.0
	for n in range(1, _MAX_HARMONICS + 1):
		var f := frequency * n
		if f > minf(2.0 * cutoff, 0.45 * sample_rate):
			break
		var amplitude := _harmonic(tone, n)
		if amplitude == 0.0:
			continue
		var x := tan(PI * f / sample_rate)
		var response := Vector2.ZERO # complex: the bands add with their phases
		for band in 3:
			var w := x / g[band]
			var re := 1.0 - w * w
			var im := k[band] * w
			# i k w / (1 - w^2 + i k w)
			response += Vector2(im * im, im * re) / (re * re + im * im) * _BAND_GAINS[band]
		var lowpass := 1.0 / (1.0 + pow(f / cutoff, 4.0))
		sum += 0.5 * amplitude * amplitude * (0.25 * response.length_squared()) * lowpass
	return sqrt(sum)


# Amplitude of the n-th harmonic of the oscillator.
static func _harmonic(tone: int, n: int) -> float:
	match tone:
		BabbleCharacter.Tone.SOFT:
			return 0.0 if n % 2 == 0 else 8.0 / (PI * PI * n * n)
		BabbleCharacter.Tone.HOLLOW:
			return 0.0 if n % 2 == 0 else 4.0 / (PI * n)
		BabbleCharacter.Tone.NASAL:
			return 4.0 / (PI * n) * absf(sin(PI * n * 0.2))
	return 2.0 / (PI * n)
