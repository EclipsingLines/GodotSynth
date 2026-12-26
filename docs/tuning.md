---
layout: custom_default
title: Tunings
---

# Tunings

A `SynthTuning` gives every key another pitch than the piano's twelve equal steps: pure chords that do not beat, medieval fifths, scales of 19 or 31 notes, or a score that goes sour as the game gets darker.

```gdscript
extends Node

func _ready() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = VASynthConfiguration.new()
	add_child(player)
	player.tuning = SynthTuning.just("C")

	var now := player.get_mixed_frames()
	var rate := int(AudioServer.get_mix_rate())
	for key: int in [60, 64, 67]: # C major, with a pure third and fifth
		player.schedule_note(key, 0.5, now, now + rate * 2)
```

A tuning is applied once, when a note is sent: a MIDI key goes in, a fractional MIDI note comes out. It costs nothing while the note sounds. A note that already sounds keeps its pitch, new notes get the new tuning, and glide goes from one tuned pitch to the next. It applies to `schedule_note()`, `play_note_on_context()`, a context's `note_on()` and `note_on_deferred()`, and the playback's `queue_note()`. The `note` of a context is the pitch that sounds; setting it (a bend) is not tuned. Pass the key to `note_on()`, not `context.note`, which would tune it twice.

## The tunings

| | |
|---|---|
| `SynthTuning.equal(19)` | Equal steps: any number per octave. |
| `SynthTuning.just("C")` | Ratios to the root: 1/1 16/15 9/8 6/5 5/4 4/3 45/32 3/2 8/5 5/3 9/5 15/8. The chords of the root's key are pure; some others are far off. |
| `SynthTuning.pythagorean("C")` | Pure fifths, from three below the root to eight above. Wide, tense thirds. |
| `SynthTuning.meantone("C")` | Quarter-comma meantone: pure major thirds, narrow fifths, one bad "wolf" fifth. |
| `SynthTuning.werckmeister("C")` | Werckmeister III: every key usable, each with its own colour. |

The root is a note name (`"D"`, `"F#"`, `"Bb3"`; C is middle C). The root keeps its equal-tempered pitch, so switching from equal temperament to `just("C")` leaves C where it was. To pin another key, set `reference_note` and `reference_hertz` (for example 69 and 432).

Make your own with `cents`, one entry for each step of a period from the root (the first is normally 0), and `period_cents` (1200 is an octave). Key `root_note + k` plays step `k`, also when a period has other than 12 steps: with 19 steps the octave is 19 keys up. Save it as a `.tres` like any resource.

```gdscript
# One approximate slendro. Real gamelans each have their own tuning.
var slendro := SynthTuning.new()
slendro.cents = PackedFloat64Array([0, 231, 474, 717, 955])
```

## Scala files

`SynthTuning.from_scala()` reads the text of a `.scl` file, such as those of the Scala archive. It returns null, with a warning that names the line, for a broken one. Lines after the last pitch are ignored, and a file of 0 notes is equal temperament. Keyboard maps (`.kbm`) are not read: the root is key 60 unless you set `root_note`.

```gdscript
var tuning := SynthTuning.from_scala(FileAccess.get_file_as_string("res://tunings/my.scl"))
```

A `.scl` file is no Godot resource: add `*.scl` to the export preset's include filter. (A file that a cue names is added to the export by itself.)

## In a cue

One line, at the top of the file:

```text
tuning just C
tempo 80

state calm:
  note("<[c3,e4,g4] [f3,a4,c5]>").s("pad")
```

`tuning just`, `pythagorean`, `meantone` or `werckmeister`, each with an optional root; `tuning equal 19`; or a file, `tuning "res://music/slendro.tres"` (a `SynthTuning`, or `.scl` text). Without a root, the root of the cue's `key` is used, else C. Instruments with the catalog role `drums` are not tuned. Cue notes are still whole MIDI keys, in signals, `get_upcoming_notes()` and MIDI export. See the [cue language](cue-language.md#tuning).

## Let the game bend it

`CuePlayer.tuning` replaces the cue's tuning (null leaves it), and `tuning_amount` moves between equal temperament (0) and the tuning (1). It is cheap to change every frame:

```gdscript
extends Node

@onready var music: CuePlayer = $CuePlayer

var corruption := 0.0 # 0 is clean, 1 is lost

func _ready() -> void:
	var sour := SynthTuning.equal(12)
	sour.cents = PackedFloat64Array([0, 60, 230, 270, 440, 540, 560, 760, 750, 940, 950, 1140])
	music.tuning = sour
	music.tuning_amount = 0.0

func _process(_delta: float) -> void:
	music.tuning_amount = corruption
```

## What is not tuned

- Drum sounds and drum kits (`SynthDrumConfiguration`, `SynthDrumKitConfiguration`, layered sounds of drums only): their note picks the drum.
- The intervals the chord engine builds on a note, a layer's `transpose`, unison and oscillator offsets: they are added to the tuned note in equal-tempered semitones.
- Key ranges of layers are judged on the note that sounds. The named 12-step tunings (just, Pythagorean, meantone, Werckmeister) with no reference pitch set never move a key across a range. Other tables (such as `sour` above), other step counts and a reference pitch can: check your splits.

## Offline

`SynthOfflineMixer.set_track_tuning(track, tuning)` tunes a track; for `SynthOfflineRenderer`, pass `tuning.tune(key)` as the note. `cue_render`, stems, loops, the timeline and **Check mix** use the cue's `tuning`. `CuePlayer.tuning` and `tuning_amount` belong to the running game: offline renders and saved positions do not have them.
