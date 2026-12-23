class_name BabbleCharacter
extends Resource
## How one character babbles: the voice of a [BabbleVoice].
##
## Make your own in the inspector, take a ready one ([method adult],
## [method child], [method giant], [method robot], [method critter]) or derive
## one from a name ([method from_name]). The same character and text always give
## the same syllables, pitches and timing. A [BabbleVoice] reads the settings
## when a line starts.

## The oscillator of the voice.
enum Tone {
	SOFT, ## Triangle: round and muffled.
	WARM, ## Saw: full, the most speech-like.
	HOLLOW, ## Square: reedy, mechanical.
	NASAL, ## Narrow pulse: thin and nasal.
}

## The ready characters, by the names [method preset] takes.
const PRESET_NAMES: Array[String] = ["adult", "child", "giant", "robot", "critter"]

# Tuned by ear: what decides how the hiss, the giant and the vowels sound.
## Seconds of noise at the start of a syllable that begins with s, f, h, z, ...
const HISS_SECONDS := 0.022
## Waveform position during the hiss: 0.5 is the tone alone, 1 noise alone.
const HISS_WAVEFORM := 0.9
## The giant: base_pitch, pitch_variation, speed, brightness, tone, breathiness, voice_seed.
const GIANT: Array = [38.0, 2.0, 4.5, 0.35, Tone.WARM, 0.2, 2]
## [FormantFilter] positions of the vowels a, e, i, o, u.
const VOWELS: Array[float] = [0.0, 1.0, 2.0, 3.0, 4.0]

# The ranges of the settings: in the inspector, and for every line that is spoken.
const MIN_PITCH := 36.0
const MAX_PITCH := 79.0

## Pitch of the voice as a MIDI note: 45 is a deep 110 Hz, 69 a high 440 Hz.
## Outside this range the syllables could not be made equally loud.
@export_range(MIN_PITCH, MAX_PITCH, 0.1) var base_pitch: float = 55.0
## How far the melody strays from [member base_pitch], in semitones. It moves on
## the pentatonic scale above that pitch, mostly a step at a time. 0 is monotone
## apart from the ends of sentences.
@export_range(0.0, 12.0, 0.1) var pitch_variation: float = 3.0
## Syllables per second.
@export_range(2.0, 14.0, 0.1) var speed: float = 7.0
## 0 is dull and covered, 1 is bright. The vowels' formants stay where they are.
@export_range(0.0, 1.0, 0.01) var brightness: float = 0.6
## The oscillator.
@export var tone: Tone = Tone.WARM
## Air in the voice: 0 none, 1 close to a whisper.
@export_range(0.0, 1.0, 0.01) var breathiness: float = 0.1
## Softer than the other characters, in dB. There is no headroom for louder.
@export_range(-24.0, 0.0, 0.1) var volume_db: float = 0.0
## Another seed gives the same voice another melody.
@export var voice_seed: int = 0


## A middle voice.
static func adult() -> BabbleCharacter:
	return _make(55.0, 3.0, 7.0, 0.6, Tone.WARM, 0.1, 0)


## High, quick and lively.
static func child() -> BabbleCharacter:
	return _make(67.0, 4.0, 8.5, 0.8, Tone.WARM, 0.05, 1)


## Low, slow and covered.
static func giant() -> BabbleCharacter:
	return _make.callv(GIANT)


## Flat, even and hollow.
static func robot() -> BabbleCharacter:
	return _make(50.0, 0.0, 8.0, 0.9, Tone.HOLLOW, 0.0, 3)


## High, very fast and jumpy.
static func critter() -> BabbleCharacter:
	return _make(63.0, 6.0, 11.0, 0.9, Tone.NASAL, 0.05, 4)


## The ready character called [param name], one of [constant PRESET_NAMES].
## Any other name gives [method adult] and a warning.
static func preset(name: String) -> BabbleCharacter:
	if name in PRESET_NAMES:
		return BabbleCharacter.new().call(name)
	push_warning("BabbleCharacter: no preset '%s'." % name)
	return adult()


## A voice made up from [param name]: the same name gives the same voice in every
## run, so a game need not store one for each of its people.
static func from_name(name: String) -> BabbleCharacter:
	var rng := RandomNumberGenerator.new()
	rng.seed = name.hash()
	var waves: Array[Tone] = [Tone.WARM, Tone.WARM, Tone.WARM, Tone.SOFT, Tone.HOLLOW, Tone.NASAL]
	# In the order of the arguments: pitch, variation, speed, brightness, tone, breathiness, seed.
	return _make(rng.randf_range(43.0, 70.0), rng.randf_range(1.5, 5.0), rng.randf_range(5.5, 9.5),
			rng.randf_range(0.3, 0.95), waves[rng.randi_range(0, 5)], rng.randf_range(0.0, 0.35), rng.randi())


## [param value] within [param low] and [param high], or [param fallback] if it is
## not a finite number.
static func finite(value: float, fallback: float, low: float, high: float) -> float:
	return clampf(value if is_finite(value) else fallback, low, high)


## A copy with every number finite and in range, which is what a line is spoken with.
func sanitized() -> BabbleCharacter:
	var c: BabbleCharacter = duplicate()
	c.base_pitch = finite(base_pitch, 55.0, MIN_PITCH, MAX_PITCH)
	c.pitch_variation = finite(pitch_variation, 3.0, 0.0, 12.0)
	c.speed = finite(speed, 7.0, 2.0, 14.0)
	c.brightness = finite(brightness, 0.6, 0.0, 1.0)
	c.tone = clampi(tone, 0, Tone.size() - 1) as Tone
	c.breathiness = finite(breathiness, 0.1, 0.0, 1.0)
	c.volume_db = finite(volume_db, 0.0, -24.0, 0.0)
	return c


static func _make(p_pitch: float, p_variation: float, p_speed: float, p_brightness: float, p_tone: Tone,
		p_breathiness: float, p_seed: int) -> BabbleCharacter:
	var c := BabbleCharacter.new()
	var values: Array = [p_pitch, p_variation, p_speed, p_brightness, p_tone, p_breathiness, p_seed]
	var settings := ["base_pitch", "pitch_variation", "speed", "brightness", "tone", "breathiness", "voice_seed"]
	for i in settings.size():
		c.set(settings[i], values[i])
	return c
