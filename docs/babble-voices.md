---
layout: custom_default
title: Babbling Characters
---

# Babbling Characters

`BabbleVoice` makes a character "speak" in cheerful gibberish while its text appears: one short voiced sound per syllable. It does not try to be intelligible speech.

Add the addon to your project and use the node from a script. Nothing else needs setting up.

```gdscript
extends RichTextLabel

var voice := BabbleVoice.new()

func _ready() -> void:
    voice.character = BabbleCharacter.child()
    add_child(voice)
    voice.say_into(self, "Hello there! Ready?")
    await voice.finished
    print("done")
```

`say_into()` takes a `RichTextLabel` (BBCode included) or a `Label`, and shows the text syllable by syllable. To drive something else, such as a mouth animation, use `say()` and the `syllable(index, char_from, char_to)` signal, which fires when the syllable reaches the speakers. `stop()` fades the line out, and another `say()` replaces it, both without `finished`. `finished` fires when a line has been spoken to its end.

A label whose text is a translation key can be spoken too: `say_into(label, "GREET")` speaks the translation the label shows, and `char_from`/`char_to` count in that translation.

Several voices can share one text box. It belongs to the last voice that called `say_into()` on it: an earlier one goes on speaking, but no longer writes to the label, and stopping it leaves the label alone.

Try `addons/godot_synth/babble/demo/babble_demo.tscn`.

## Characters

A `BabbleCharacter` is a small resource:

| Setting | Meaning |
|---|---|
| `base_pitch` | Pitch as a MIDI note, 36 to 79 |
| `pitch_variation` | How far the melody strays from the base pitch, in semitones |
| `speed` | Syllables per second |
| `brightness` | Covered to bright |
| `tone` | `SOFT`, `WARM`, `HOLLOW`, `NASAL` or `THROAT` |
| `breathiness` | Air in the voice |
| `size` | `THROAT` only: length of the throat, 0.4 (tiny) to 2.5 (huge), 1 an adult |
| `tension` | `THROAT` only: 0 soft and dark, 1 pressed and sharp |
| `growl` | `THROAT` only: rasp |
| `volume_db` | Softer, 0 to -24 dB |
| `voice_seed` | Another melody for the same voice |

Ready ones: `adult()`, `child()`, `giant()`, `robot()`, `critter()`, and with a throat `storyteller()`, `monster()`, `sprite()`, `ghost()`. `BabbleCharacter.from_name("Ada")` makes up a voice that is the same in every run; `from_name("Ada", true)` gives it a throat, with the same pitch, speed and melody.

## A throat

With `tone = BabbleCharacter.Tone.THROAT` the voice is the [formant engine](engines.html#formant-engine) instead of an oscillator and a filter. The first consonant of each syllable is then made with the mouth, the nose and the teeth:

```gdscript
extends Node

var voice := BabbleVoice.new()

func _ready() -> void:
	voice.character = BabbleCharacter.storyteller()
	add_child(voice)
	voice.say("Mama saw a baboon. Lullaby, hush!")
```

| First letters | What you hear |
|---|---|
| `m n` | A hum, then the lips open |
| `l r w y v` | A glide: the mouth opens slowly |
| `b d g` | Closed lips that open: a pop |
| `p t k c q x` | The pop, with a short burst of air |
| `s z` | A sharp hiss (`z` with the voice under it) |
| `sh ch j` | A darker hiss |
| `f h th ph` | A flat, soft hiss |

`brightness` sets how much of the top is let through (2.5 to 20 kHz), `breathiness` is the breath of the throat, and a throat's hisses are the same in every run.

A throat's peaks grow as it gets lower, smaller or rougher. A soft limit in the voice rounds off the ones that would pass full scale, so no setting clips. The most extreme ones (a tiny or very low throat with full `growl`) sound a little more pressed and are less than 1 dB quieter.

The melody moves on a pentatonic scale above `base_pitch`, mostly by repeating a note or going one step, now and then by a leap. With `pitch_variation` 0 it stays on the base pitch except at the ends of sentences. A line whose melody would leave the range where syllables can be made equally loud (MIDI 30 to 81) is moved as a whole.

Neither `volume_db` goes above 0: there is no headroom, so for a louder voice turn up its audio bus. Settings outside their range, or not a finite number, are brought back into it.

## How text becomes sound

| In the text | What you hear |
|---|---|
| Latin consonants and vowels | One syllable per consonant and vowel group; a, e, i, o, u colour the sound |
| `m n l r w y v` first | A softer start |
| `p t k b d g c q x` first | A harder start |
| `s f h z j ß` first | A short hiss (the table above is for `THROAT`) |
| Digits, CJK, kana, Hangul, emoji, symbols | One syllable each |
| Cyrillic, Greek, Arabic and other alphabets | One syllable per two letters |
| Accented letters | As their base letter |
| Space, comma, full stop, new line | Pauses, from short to long |
| Punctuation and closing quotes | Appear with the syllable before them |
| Joined emoji, skin tones, flags, combining marks | Appear as one |
| `?` | The end of the sentence rises |
| `!` | The sentence is stronger and lifts at the end |
| `.` | The end falls |

The same character and text always give the same syllables, pitches and timing. The oscillator voices' hiss is noise, so its samples differ from run to run; a throat's are repeated.

## While it speaks

- `volume_db` of the node changes at once.
- `speed_scale` applies to the syllables not yet queued, at most half a second later.
- `character` and `bus` apply with the next line.
- A voice that leaves the tree while speaking is cut off. If it is added again (as by reparenting it), `finished` fires then, so that `await voice.finished` returns. A voice that is freed, or stays outside the tree, emits nothing.
- Pausing the scene tree pauses voice and signals together. For a pause menu that talks, set the node's process mode to Always.
- Notes are queued half a second ahead on the audio clock. A game frame longer than that makes the voice pause, then go on.

## Limits

- No position: the voice does not pan or fade with distance.
- Each `BabbleVoice` owns two `AudioSynthPlayer`s, built when it first speaks.
- In a `RichTextLabel`, custom effect tags are voiced as text, and a `[dropcap]` can reveal one character early or late.
