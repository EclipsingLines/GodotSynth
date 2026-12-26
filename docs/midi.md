---
layout: custom_default
title: MIDI
---

# MIDI

What a cue played can be written to a MIDI file for a DAW, a MIDI file can be imported as a cue, and a MIDI keyboard can play a synth.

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

## Import a MIDI file as a cue

A song or a loop from a DAW becomes a `.cue` that plays the same notes with the synth's instruments, ready to be edited by hand. In the editor, press **Import MIDI...** in the **Cue** dock: pick the file, choose an instrument for each track and, if needed, the grid, read the preview and the notes on what was changed, then **Save as...**. The saved cue opens in the dock. A cue with unsaved changes in the dock is not written over.

On the command line, with the `song.mid` of the export example above, from the repository root:

```
godot --headless --path project -s ../tools/cue_import_midi.gd -- res://song.mid --out res://imported.cue
```

It prints one JSON line with `out`, `warnings` and `tracks` (or `error`). It exits with 1 when the music cannot be written as a cue, and with 2 on bad usage (an unknown option, grid, track or instrument, a folder as `--out`), with the reason on stderr. It does not overwrite a file unless given `--force`.

| Option | Meaning |
|---|---|
| `--map "Track=bass"` | The instrument for a track, by the track's name. `Track=drums` reads it by drum key, `Track=none` leaves it out. Repeat for more tracks. |
| `--even-velocities` | One velocity per line, for played parts whose lists of values would be long. In the dialog: **Even out velocities**. |
| `--grid` | `auto` (default), `straight`, `triplet`, or a number of steps per bar, such as `16`. |
| `--catalog file.json` | Instruments of your own catalog. |

From a script:

```gdscript
var result := CueMidiImport.convert_file("res://song.mid", {"map": {"bass": "bass"}})
if result.ok:
	print(result.source)
	for warning: String in result.warnings:
		print(warning)
else:
	print(result.error)
```

`SynthMidiReader` is the reader underneath, for a file's notes as data:

```gdscript
var midi := SynthMidiReader.read_file("res://song.mid")
if midi.ok:
	for track: Dictionary in midi.tracks:
		print(track.name, ": ", track.notes.size(), " notes")
```

### What the cue looks like

- One bar is one cycle. The tempo and the meter come from the file.
- Each marker starts a state, named after its text, and the states get `transition ... on bar` in the order of the file. Without markers there is one state, `main`. A state loops and is as long as its section, so it goes to the next one only when the game asks.
- A state with another tempo has it in its header.
- Each track is one line or more: a line for each voice where notes overlap, and for drums a line for each drum. Bars that repeat are written once, different bars as `<...>`, or as `cat(...)` with a bar to a line. A note that sounds over a bar line makes the line one sequence over its bars, `[...]/4`.
- Notes are put on the coarsest grid that holds them, bar by bar. Note names use flats when the file's key signature does.
- Velocity is written as `velocity()`, one value per line where the file's velocities are within 4 of each other. Notes that end half or a quarter of the way to the next are written with `legato()`.

### Which instrument

A track called like an instrument gets it, and so does one with one drum's name among its words ("Kick 2", "Snare Drum", "Bass Drum" for the kick, "HiHat"). Otherwise a word of its name (bass, pad, chord, string, arp, arpeggio, pluck, lead, melody; "SynthBass" is two words, "Bassoon" is not "bass"), then its General MIDI program, then its register decide: low notes are a bass, chords a pad, anything else a lead. A file of format 0 is split by channel, and its title then does not decide.

Channel 10 is drums, and so is a track with drum, drums, drumkit, percussion or perc in its name, unless it names one drum or is "Steel Drums", whatever its channel (a DAW clip often leaves on channel 1). Any other track can be given `drums`. The notes are read by General MIDI key: kick (35, 36), snare (38, 40), closed hat (42, 44) and open hat (46, with `decay(0.4)`). A drum instrument of your own catalog that is named for a key (`clap`, `rim`, `ride` and so on) gets it. Other keys go to the nearest of kick, snare and hat, and the warnings say which.

### Limits

- **Grid.** The import is for music on a grid. A note further than 1/192 of a bar from every grid is moved and reported; past 5 % of the notes the file is refused, with the worst bars. Quantize in the DAW and export again. Swing is not written: a light swing (54 % on 16ths) is within the tolerance and comes out straight, more is refused, and quantizing removes it. The finest grids in 4/4 are 32nd notes and triplet 32nds; tuplets such as quintuplets do not fit.
- **One meter.** A file that changes meter is refused. Where the tempo changes inside a section, the state plays at the tempo that holds longest there, and the warnings say so. Put a marker where the tempo changes.
- **Length.** The piece ends with the bar of its last note. A note that sounds no more than a 16th note into the next bar is cut there, without a warning, and the length of a drum note does not count. A track that ends later than every note, or on a bar line past every drum hit and pitched note, makes the piece that long, and the warnings name the empty bars.
- **Sections.** A marker away from a bar line counts from the nearest one. A note that sounds past the end of its section is cut there.
- **Left out.** Pitch bend, controllers (also the sustain pedal, so bake it into the note lengths first), program changes after the first, volume and pan.
- **Drums** keep their place and velocity, not their length. A drum track mapped to a pitched instrument plays its key numbers as notes.
- **Voices.** An instrument plays a few notes at once (4 on `pad` and `bass`, 6 on `lead`): past that the warnings say so.
- **Size.** A cue has [limits](cue-language.html#10-safety-limits) on its length and on what it costs to play, and six or so busy lines in a state can reach them. A heavy file is first written with note lengths as `legato()` and fewer lines, which keeps the music, then with one velocity per line. Where the first form is far too long, the second is skipped. If that is still too much, the import says so: add markers to make shorter sections, or import fewer tracks.
- **Files.** Formats 0 and 1 with ticks per quarter note, up to 8 MB and 200000 events. A cue holds at most 512 bars and 20000 notes, and in practice far fewer.

## Record from a keyboard

In the **Cue** dock, **Record** (in the toolbar) opens a strip above the text. What you play there is written into the cue as pattern lines.

1. Open a `.cue` file and put the caret in the state that should get the notes.
2. Choose the **Instrument**, the number of **Bars** (1, 2, 4 or 8) and the **Grid**.
3. Press **Record** in the strip. After a count-in (to the end of the bar, then one whole bar) play for the chosen bars. It stops by itself, or with **Stop** or Esc.
4. Read the lines. Change the **Grid** to rewrite the same take, **Listen** to hear them with the cue, then **Insert** or **Discard**. One undo takes an insert out again.

Play on a MIDI keyboard, on the drawn keys with the mouse, or on the computer keyboard: A S D F G H J K L ; are the white keys from C, W E T Y U O P the black ones, Z and X change the octave. During a take the computer keyboard does not type into the text (shortcuts with Ctrl, Alt or Cmd still work).

If the cue is playing from the dock, you play along with it and the take follows its tempo and bars. If nothing plays, a click keeps the meter and the tempo of the state with the caret (else of the only state, else the file's tempo) (**Click** turns the sound off; the count is also written in the strip).

A take in a cue looks like this:

```
tempo 100

state main:
  s("kick ~ snare ~")
  note("c3 ~ eb3 [g3,bb3]").s("bass")
```

- **Grid.** `8th`, `16th`, `8th triplet` and `16th triplet` move every start to that note value, whatever the meter (in 3/4 a bar has 6 8ths and 12 16ths). `auto` reads the whole take: how loosely and how late you played, and which divisions of a quarter note (1, 2, 4 or 8 straight, 3 or 6 in triplets) explain it best. It takes a finer one only where a coarser one fits worse than loose playing would explain, and reads one quarter note unlike the rest only on clear evidence. Loose playing of fast notes stays ambiguous: pick a fixed grid then. Swung 8ths come out as triplets.
- A note struck just before the first beat counts as that beat. A note held over the end of the loop is cut there.
- A key held for most of the way to the next note is written up to it. Velocities that are close are written as one.
- **Drums.** One drum per take: every key plays the chosen one.
- The lines are added after the last line of the state with the caret, else of the state that plays, else of the only state. A cue with a syntax error must be fixed before recording.
- **Listen** plays the cue with the take through the dock's playback: **Stop**, **Update** and closing the tab work as after **Play**.
- While a take runs, the inspector's MIDI button does not sound the keys a second time.
- Sustain pedal, pitch bend and the mod wheel are not recorded.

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
