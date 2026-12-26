class_name BabbleCharacter
extends Resource
## How one character babbles: the voice of a [BabbleVoice].
##
## Make your own in the inspector, take a ready one ([method adult],
## [method child], [method giant], [method robot], [method critter], and with
## consonants [method storyteller], [method monster], [method sprite],
## [method ghost]) or derive
## one from a name ([method from_name]). The same character and text always give
## the same syllables, pitches and timing. A [BabbleVoice] reads the settings
## when a line starts.

## What the voice is made of.
enum Tone {
	SOFT, ## Triangle: round and muffled.
	WARM, ## Saw: full, the most speech-like.
	HOLLOW, ## Square: reedy, mechanical.
	NASAL, ## Narrow pulse: thin and nasal.
	## A throat ([SynthFormantConfiguration]) with a mouth and a nose: hums,
	## hisses, lip pops and glides, shaped by [member size], [member tension] and
	## [member growl].
	THROAT,
}

## The ready characters, by the names [method preset] takes.
const PRESET_NAMES: Array[String] = ["adult", "child", "giant", "robot", "critter",
		"storyteller", "monster", "sprite", "ghost"]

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
## For [constant THROAT] the range is higher, so that an "s" stays an "s".
@export_range(0.0, 1.0, 0.01) var brightness: float = 0.6
## The oscillator, or [constant THROAT].
@export var tone: Tone = Tone.WARM
## Air in the voice: 0 none, 1 close to a whisper.
@export_range(0.0, 1.0, 0.01) var breathiness: float = 0.1
## Softer than the other characters, in dB. There is no headroom for louder.
@export_range(-24.0, 0.0, 0.1) var volume_db: float = 0.0
## Another seed gives the same voice another melody.
@export var voice_seed: int = 0
@export_group("Throat", "")
## Only for [constant THROAT]: the length of the throat, 1 being an adult's.
## Below is a small creature, above a giant.
@export_range(0.4, 2.5, 0.01, "exp") var size: float = 1.0
## Only for [constant THROAT]: 0 is soft and dark, 1 pressed and sharp.
@export_range(0.0, 1.0, 0.01) var tension: float = 0.5
## Only for [constant THROAT]: rasp, from 0 to a growl.
@export_range(0.0, 1.0, 0.01) var growl: float = 0.0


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


## Warm and unhurried, with consonants.
static func storyteller() -> BabbleCharacter:
	return _throat(_make(47.0, 4.0, 6.0, 0.6, Tone.THROAT, 0.12, 5), 1.12, 0.4, 0.0)


## Huge, slow and growling.
static func monster() -> BabbleCharacter:
	return _throat(_make(39.0, 2.5, 4.5, 0.4, Tone.THROAT, 0.2, 6), 1.7, 0.45, 0.45)


## A tiny creature: high, quick and jumpy.
static func sprite() -> BabbleCharacter:
	return _throat(_make(70.0, 6.0, 10.0, 0.9, Tone.THROAT, 0.08, 7), 0.6, 0.6, 0.0)


## Breathy and drawn out.
static func ghost() -> BabbleCharacter:
	return _throat(_make(58.0, 5.0, 3.5, 0.35, Tone.THROAT, 0.8, 8), 1.3, 0.2, 0.0)


## The ready character called [param name], one of [constant PRESET_NAMES].
## Any other name gives [method adult] and a warning.
static func preset(name: String) -> BabbleCharacter:
	if name in PRESET_NAMES:
		return BabbleCharacter.new().call(name)
	push_warning("BabbleCharacter: no preset '%s'." % name)
	return adult()


## A voice made up from [param name]: the same name gives the same voice in every
## run, so a game need not store one for each of its people.
## With [param throat] it is a [constant THROAT] voice: the same pitch, speed and
## melody as without, and a throat of its own.
static func from_name(name: String, throat: bool = false) -> BabbleCharacter:
	var rng := RandomNumberGenerator.new()
	rng.seed = name.hash()
	var waves: Array[Tone] = [Tone.WARM, Tone.WARM, Tone.WARM, Tone.SOFT, Tone.HOLLOW, Tone.NASAL]
	# In the order of the arguments: pitch, variation, speed, brightness, tone, breathiness, seed.
	var made := _make(rng.randf_range(43.0, 70.0), rng.randf_range(1.5, 5.0), rng.randf_range(5.5, 9.5),
			rng.randf_range(0.3, 0.95), waves[rng.randi_range(0, 5)], rng.randf_range(0.0, 0.35), rng.randi())
	if throat:
		# Drawn after the others, which stay as they are. A low voice tends to be big.
		made.tone = Tone.THROAT
		var big := pow(2.0, (56.0 - made.base_pitch) / 28.0)
		var length := snappedf(big * rng.randf_range(0.85, 1.15), 0.01)
		_throat(made, length, rng.randf_range(0.25, 0.75), maxf(0.0, rng.randf_range(-1.2, 0.5)))
	return made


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
	c.size = finite(size, 1.0, 0.4, 2.5)
	c.tension = finite(tension, 0.5, 0.0, 1.0)
	c.growl = finite(growl, 0.0, 0.0, 1.0)
	return c


static func _throat(c: BabbleCharacter, p_size: float, p_tension: float, p_growl: float) -> BabbleCharacter:
	c.size = p_size
	c.tension = p_tension
	c.growl = p_growl
	return c


static func _make(p_pitch: float, p_variation: float, p_speed: float, p_brightness: float, p_tone: Tone,
		p_breathiness: float, p_seed: int) -> BabbleCharacter:
	var c := BabbleCharacter.new()
	var values: Array = [p_pitch, p_variation, p_speed, p_brightness, p_tone, p_breathiness, p_seed]
	var settings := ["base_pitch", "pitch_variation", "speed", "brightness", "tone", "breathiness", "voice_seed"]
	for i in settings.size():
		c.set(settings[i], values[i])
	return c
