---
layout: custom_default
title: MIDI
---

# MIDI

Two things go over MIDI: what a cue played can be written to a file for a DAW, and a MIDI keyboard can play a synth. Importing MIDI files is not supported.

## Export a cue to a MIDI file

`cue_render` takes `--midi`, with or without `--out`. Save this as `project/song.cue`:

```
tempo 120
transition calm -> tense on bar tempo 2
state calm:
  s("kick*4")
  note("40 43").s("bass")
state tense tempo 140:
  s("kick*4")
  s("hat*8").gain(0.6)
  note("40*4 43*4").s("bass")
```

and this as `project/song.json`:

```json
{"duration_cycles": 8, "events": [{"at": 2, "set_state": "tense"}]}
```

then, from the repository root:

```
godot --headless --path project -s ../tools/cue_render.gd -- res://song.cue --scenario res://song.json --midi res://song.mid --out res://song.wav
```

Relative paths resolve against `project/`, as for `--out`. The JSON line it prints names the file in `midi` and gives the number of notes in it in `midi_notes` (and in `midi_skipped` those left out because they lie outside 0 to 127, if any).

From a script:

```gdscript
var catalog := CueCatalog.load_project()
var source := FileAccess.get_file_as_string("res://song.cue")
var result := CueRenderer.render(source, CueRenderer.default_scenario(), catalog)
if result.ok:
	var midi: Dictionary = CueMidiExport.build(result, catalog, "song")
	midi.file.save("user://song.mid")
```

`SynthMidiFile` is the writer underneath, for a file of your own notes:

```gdscript
var midi := SynthMidiFile.new()
midi.add_tempo(0, 500000)  # microseconds per quarter note: 120 BPM
var track := midi.add_track("lead")
midi.add_note(track, 0, 69, 100, 0, midi.ticks_per_quarter)  # channel, key, velocity, from, to
midi.save("user://note.mid")
```

### What is in the file

- A format 1 Standard MIDI File with 960 ticks per quarter note. A cycle is one bar.
- A first track with the cue's name, the time signature, the tempo, and a marker with the state's name where each state (and each intro or outro) begins.
- One track per instrument, whichever states and layers play it.
- **Tempo.** State tempos, glides and `bind tempo` are written as tempo events, so the notes are where you heard them: within a tick at a constant tempo, within 2 ms through tempo changes.
- **Channels.** Instruments with the role `drums` are on channel 10. The others take channels 1 to 16 without 10, in the order of their names; past fifteen instruments they share.
- **Drum keys** go by the instrument's name: kick 36, snare 38, hat 42, open hat 46 (`open_hat`, `oh`), rim 37, clap 39, tom 45, crash or cymbal 49, ride 51, cowbell 56. Another drum keeps its note if that is from 35 to 81, else it gets 37. The pitch a cue gives a named drum is not written.
- **Velocity** is the note's velocity times its `gain`, from 1 to 127. A note at 0 is left out.
- **Pitch.** Notes that are not whole numbers are rounded, as the render rounds them.
- Where one key sounds twice on a channel at once, the earlier note ends where the later begins. Two that begin together become one.

### What is not

- Fades, crossfades, ducks and bound `gain`: notes of a state that is fading are written at their own velocity.
- Notes of a layer that is off. Notes of a silent instrument such as `marker`.
- `detune`, `pan`, filters and every other control, and the sounds themselves: a DAW plays the file with its own instruments.

## Play with a MIDI keyboard

Add a `SynthMidiInput` as a child of an `AudioSynthPlayer`, run the scene and play. This script does it in code; attach it to a `Node` and run the scene:

```gdscript
extends Node

func _ready() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = load("res://addons/godot_synth/presets/synth/lead_synth.tres")
	add_child(player)

	var keyboard := SynthMidiInput.new()
	keyboard.note_started.connect(func(note: int, velocity: float) -> void: print(note, " ", velocity))
	player.add_child(keyboard)
```

The keyboard test scene, `keyboard/piano_keyboard.tscn`, listens to a MIDI keyboard too.

| Property | Default | Meaning |
|---|---|---|
| `player_path` | empty | The player to play. Empty: the parent. |
| `channel` | 0 | 1 to 16, or 0 for all. |
| `transpose` | 0 | Semitones added to each key. |
| `velocity_scale` | 1.0 | Multiplies the velocity; the result stops at 1. |
| `enabled` | on | Off releases what is held and ignores the keyboard. |
| `bend_range` | 2 | Semitones at the end of the pitch wheel; 0 ignores it. |
| `mod_wheel_target` | empty | A [macro](modulation.md), or a parameter that takes 0 to 1, for the mod wheel. |

- The signals are `note_started(note, velocity)` and `note_stopped(note)`.
- The sustain pedal (CC 64) holds released keys. All notes off (CC 123) and all sound off (CC 120) release this node's notes of that channel; their release tails still ring. Reset all controllers (CC 121) lifts that channel's pedal and puts the pitch wheel and the mod wheel back to rest.
- The pitch wheel adds to the sound's `pitch` parameter, for every note of the player, and the sound's own value comes back when the node lets go of the player. The player's `pitch_scale` is not touched.
- All notes are released when the node leaves the tree, is disabled, paused, or loses its player, and when the player gets another configuration. After a pause or a disabled `process_mode` the pitch wheel counts as at rest until it moves again, since its return may have been missed.
- The computer's MIDI inputs (`OS.open_midi_inputs()`) are open while at least one such node is enabled and in the tree. The node does this on Windows, macOS, Linux and the web; elsewhere it does nothing. A browser asks the player for permission and not every browser has Web MIDI. On Linux it needs an audio device. On macOS they stay open, as Godot cannot open them a second time.
- Do not also call `OS.open_midi_inputs()` in a game that uses the node. Godot only tells which keyboards were found, so with none connected the node cannot see that the game opened the inputs: it opens them again (an error on Linux and macOS, every event twice on the web) and closes them when its last node goes. With a keyboard found, the game's inputs are left to the game.
- In the editor, the preview strips of the inspector have their own **MIDI** button.
