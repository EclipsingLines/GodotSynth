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
| `tone` | `SOFT`, `WARM`, `HOLLOW` or `NASAL` |
| `breathiness` | Air in the voice |
| `volume_db` | Softer, 0 to -24 dB |
| `voice_seed` | Another melody for the same voice |

Ready ones: `adult()`, `child()`, `giant()`, `robot()`, `critter()`. `BabbleCharacter.from_name("Ada")` makes up a voice that is the same in every run.

The melody moves on a pentatonic scale above `base_pitch`, mostly by repeating a note or going one step, now and then by a leap. With `pitch_variation` 0 it stays on the base pitch except at the ends of sentences. A line whose melody would leave the range where syllables can be made equally loud (MIDI 30 to 81) is moved as a whole.

Neither `volume_db` goes above 0: there is no headroom, so for a louder voice turn up its audio bus. Settings outside their range, or not a finite number, are brought back into it.

## How text becomes sound

| In the text | What you hear |
|---|---|
| Latin consonants and vowels | One syllable per consonant and vowel group; a, e, i, o, u colour the sound |
| `m n l r w y v` first | A softer start |
| `p t k b d g c q x` first | A harder start |
| `s f h z j ß` first | A short hiss |
| Digits, CJK, kana, Hangul, emoji, symbols | One syllable each |
| Cyrillic, Greek, Arabic and other alphabets | One syllable per two letters |
| Accented letters | As their base letter |
| Space, comma, full stop, new line | Pauses, from short to long |
| Punctuation and closing quotes | Appear with the syllable before them |
| Joined emoji, skin tones, flags, combining marks | Appear as one |
| `?` | The end of the sentence rises |
| `!` | The sentence is stronger and lifts at the end |
| `.` | The end falls |

The same character and text always give the same syllables, pitches and timing. The hiss is noise, so its samples differ from run to run.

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
