@tool
extends RefCounted
## Draws the waveform of one note of a SynthConfiguration: the thumbnail of a saved
## sound. No editor classes, so that it can be tested in a headless run.

## Half the usual rate: the outline looks the same and costs half.
const SAMPLE_RATE := 22050
## The longest note rendered, in seconds.
const MAX_SECONDS := 3.5
const MIN_SECONDS := 0.05
const DEFAULT_NOTE := 60
## The image ends where the sound has fallen this far below its peak (about -36 dB).
const END_LEVEL := 0.015
## A render that never gets above this counts as silence.
const SILENCE := 0.0001
const BACKGROUND := Color(0.11, 0.13, 0.17)
const AXIS := Color(0.29, 0.34, 0.43)
const WAVE := Color(0.36, 0.83, 0.96)


## Whether a resource of this class gets a thumbnail.
static func handles(type: String) -> bool:
	return ClassDB.class_exists(type) and ClassDB.is_parent_class(type, "SynthConfiguration")


## A copy to render, with envelopes and effects of its own, or null when resource
## is no sound. The copying itself reads the resource.
static func copy_of(resource: Resource) -> SynthConfiguration:
	var config := resource as SynthConfiguration
	return config.duplicate(true) as SynthConfiguration if config != null else null


## The file as it is on disk, loaded apart from the one the editor holds.
static func fresh(path: String) -> SynthConfiguration:
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as SynthConfiguration


## The thumbnail of config, or null when it has no engine to play it.
static func make(config: SynthConfiguration, size: Vector2i) -> Image:
	if config == null or config.create_engine() == null:
		return null
	return draw(render(config), size)


## The note to show and to audition: the "synth_note" metadata, or middle C.
static func note_of(config: SynthConfiguration) -> int:
	# A recording is shown at its own speed.
	var sampled := config as SynthSampleConfiguration
	var fallback := DEFAULT_NOTE if sampled == null else sampled.root_note
	# A drum kit is silent on a key without a piece.
	if config is SynthDrumKitConfiguration:
		for piece: SynthDrumKitPiece in (config as SynthDrumKitConfiguration).pieces:
			if piece != null and piece.enabled and piece.configuration != null:
				fallback = piece.key
				break
	var note: Variant = config.get_meta("synth_note", fallback)
	if not (note is int or note is float):
		return fallback
	return clampi(int(note), 0, 127)


## x: seconds to render. y: when the note is released.
static func times(config: SynthConfiguration) -> Vector2:
	var hold := 2.0
	var release := 0.0
	var amplitude: ModulatedParameter = config.get_parameter("amplitude")
	var envelope: ADSR = amplitude.source as ADSR if amplitude != null else null
	if envelope != null:
		# Long enough for a slow pad to reach its level, short enough for a click.
		hold = clampf(envelope.attack + envelope.decay + 0.1, 0.15, 2.5)
		release = clampf(envelope.release, 0.05, 1.0)
	elif amplitude != null and amplitude.source is SynthCurveModSource:
		hold = clampf((amplitude.source as SynthCurveModSource).duration, 0.15, 2.5)
	# Each effect adds to the time a render takes: show less of a heavy patch.
	var chain: EffectChain = config.get("effect_chain") as EffectChain
	var effects := chain.get_effects().size() if chain != null else 0
	var share := 1.0 / (1.0 + 0.5 * maxi(effects - 2, 0))
	var seconds := minf((hold + release) * share, MAX_SECONDS)
	return Vector2(seconds, minf(hold * share, seconds))


## The note's samples, cut where the sound ends. The master effect chain is left out.
static func render(config: SynthConfiguration) -> PackedFloat32Array:
	var span := times(config)
	var samples := SynthOfflineRenderer.render_note(config, note_of(config), 1.0, span.x, span.y,
			SAMPLE_RATE)
	var peak := 0.0
	for i in samples.size():
		if not is_finite(samples[i]):
			samples[i] = 0.0
		peak = maxf(peak, absf(samples[i]))
	if peak < SILENCE:
		return samples
	var end := samples.size()
	while end > 0 and absf(samples[end - 1]) < peak * END_LEVEL:
		end -= 1
	return samples.slice(0, maxi(end, int(MIN_SECONDS * SAMPLE_RATE)))


## Lowest to highest sample of each column, scaled so that the peak fills the height.
## Silence is a flat line.
static func draw(samples: PackedFloat32Array, size: Vector2i) -> Image:
	var width := maxi(size.x, 1)
	var height := maxi(size.y, 1)
	var image := Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	image.fill(BACKGROUND)
	var middle := (height - 1) * 0.5
	var line := maxi(height / 40, 1)
	image.fill_rect(Rect2i(0, int(middle), width, line), AXIS)
	var peak := 0.0
	for value in samples:
		if is_finite(value):
			peak = maxf(peak, absf(value))
	if peak < SILENCE:
		return image
	var reach := middle * 0.92
	var count := samples.size()
	var previous := 0.0
	for x in width:
		var from := x * count / width
		var to := maxi((x + 1) * count / width, from + 1)
		# The last sample of the column before joins the two.
		var low := previous
		var high := previous
		for i in range(from, mini(to, count)):
			var value := samples[i] if is_finite(samples[i]) else 0.0
			low = minf(low, value)
			high = maxf(high, value)
			previous = value
		var top := roundi(middle - _shape(high / peak) * reach)
		var bottom := roundi(middle - _shape(low / peak) * reach)
		image.fill_rect(Rect2i(x, top, 1, maxi(bottom - top + 1, line)), WAVE)
	return image


# Lifts quiet parts a little, so that a tail can still be seen at 64 pixels.
static func _shape(value: float) -> float:
	return signf(value) * pow(absf(value), 0.7)
