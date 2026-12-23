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

## Pitch of the voice as a MIDI note: 45 is a deep 110 Hz, 69 a high 440 Hz.
@export_range(24.0, 96.0, 0.1) var base_pitch: float = 55.0
## How far syllables stray from [member base_pitch], in semitones. 0 is monotone
## apart from questions and exclamations.
@export_range(0.0, 12.0, 0.1) var pitch_variation: float = 3.0
## Syllables per second.
@export_range(2.0, 14.0, 0.1) var speed: float = 7.0
## 0 is dull and covered, 1 is bright. The vowels' formants stay where they are.
@export_range(0.0, 1.0, 0.01) var brightness: float = 0.6
## The oscillator.
@export var tone: Tone = Tone.WARM
## Air in the voice: 0 none, 1 close to a whisper.
@export_range(0.0, 1.0, 0.01) var breathiness: float = 0.1
## Louder or softer than the other characters, in dB.
@export_range(-24.0, 6.0, 0.1) var volume_db: float = 0.0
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
	return _make(38.0, 2.0, 4.5, 0.35, Tone.WARM, 0.2, 2)


## Flat, even and hollow.
static func robot() -> BabbleCharacter:
	return _make(50.0, 0.0, 8.0, 0.9, Tone.HOLLOW, 0.0, 3)


## Very high, very fast and jumpy.
static func critter() -> BabbleCharacter:
	return _make(74.0, 7.0, 11.0, 0.9, Tone.NASAL, 0.05, 4)


## The ready character called [param name], one of [constant PRESET_NAMES].
## Any other name gives [method adult] and a warning.
static func preset(name: String) -> BabbleCharacter:
	match name:
		"adult":
			return adult()
		"child":
			return child()
		"giant":
			return giant()
		"robot":
			return robot()
		"critter":
			return critter()
	push_warning("BabbleCharacter: no preset '%s'." % name)
	return adult()


## A voice made up from [param name]: the same name gives the same voice in every
## run, so a game need not store one for each of its people.
static func from_name(name: String) -> BabbleCharacter:
	var rng := RandomNumberGenerator.new()
	rng.seed = name.hash()
	var pitch := rng.randf_range(43.0, 70.0)
	var variation := rng.randf_range(1.5, 5.0)
	var rate := rng.randf_range(5.5, 9.5)
	var bright := rng.randf_range(0.3, 0.95)
	var wave: Tone = [Tone.WARM, Tone.WARM, Tone.WARM, Tone.SOFT, Tone.HOLLOW, Tone.NASAL][rng.randi_range(0, 5)]
	var air := rng.randf_range(0.0, 0.35)
	return _make(pitch, variation, rate, bright, wave, air, rng.randi())


static func _make(p_pitch: float, p_variation: float, p_speed: float, p_brightness: float, p_tone: Tone,
		p_breathiness: float, p_seed: int) -> BabbleCharacter:
	var c := BabbleCharacter.new()
	c.base_pitch = p_pitch
	c.pitch_variation = p_variation
	c.speed = p_speed
	c.brightness = p_brightness
	c.tone = p_tone
	c.breathiness = p_breathiness
	c.voice_seed = p_seed
	return c
