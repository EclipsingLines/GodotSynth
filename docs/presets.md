---
layout: custom_default
title: Preset Files
---

# Preset Files

The built-in sounds are resources in `addons/godot_synth/presets/`. Drag one from the FileSystem dock onto the **Configuration** slot of an `AudioSynthPlayer`, or load it in code:

```gdscript
extends Node

func _ready() -> void:
    var synth := AudioSynthPlayer.new()
    synth.configuration = load("res://addons/godot_synth/presets/synth/bass.tres")
    add_child(synth)
    var note := synth.get_context()
    note.note_on(36, 0.8)
    await get_tree().create_timer(0.5).timeout
    note.note_off(note.get_absolute_time())
```

## The Sounds dock

The **Sounds** dock lists every synth sound of the project: the built-in files, your own saved `SynthConfiguration` files and [sound effect recipes](sound-effects.html), each with its waveform and tags. It is a tab beside the FileSystem dock; if the tabs do not all fit, use the arrows next to them.

- **Search** by name, tag or path; every word has to match. **Tags** shows only sounds that have all the checked ones, and **All / Built-in / Mine** divides what comes with the addon from the rest.
- **Click** a sound, or press Enter or Space, to hear it at its `synth_note` (a recipe plays a shot at its own note). One sounds at a time, and a held one is let go by itself.
- **Drag** it onto the **Configuration** slot of an `AudioSynthPlayer`, or anywhere else that takes a file.
- **Edit** (double click or Shift+Enter) opens it in the inspector. For a built-in file it asks first, and offers a copy.
- **Make a copy...** (Ctrl+D) saves your own version outside `addons/`, with the tags and note and nothing shared with the original, and opens it.
- A right click also has **Show in FileSystem** and **Copy path**.

A file changed outside the editor while the sound is in use (open in the inspector, or in the open scene) shows its new tags, but plays as the editor holds it until the editor reloads it.

Files are listed by what they are, so a new or moved sound appears by itself. Give yours tags and a note as in [Contribute a sound](#contribute-a-sound). Sounds saved inside a scene or inside another resource are not listed.

Selecting a file in the FileSystem dock works too: the inspector's play strip starts at the note the sound is made for. The thumbnail of every saved sound, yours too, is the waveform of one note (without the master effect chain). Sounds with noise differ a little from one thumbnail to the next.

To use a sound without the synth at run time, [bake it to WAV files](sound-effects.html#bake-to-files): **Bake to WAV...** is at the top of the inspector.

## See what a sound does

Open **Look** under the play strip of any `SynthConfiguration` in the inspector. It shows one note of the sound, the note and velocity you last played, and draws it again shortly after each edit. While it is closed, nothing is rendered.

- **Wave**: the loudness over the note's life, release included.
- **Spectrum**: which frequencies are there. A dull sound stops early on the right; a rumble shows on the left.
- **Spectrogram**: the same over time, low at the bottom. A filter sweep is a shape that moves.
- **Movement**: the values of the settings that have a modulation source, as they are read while the note plays. Master chain settings do not follow the note: that chain always reads note 60 at full velocity, held. A flat line is a setting that does not move. **Show** chooses which to draw.

**Hold** is how long the key is down in the picture. The dashed line marks where it is let go. Point at the picture to read the time, frequency or level there.

The orange picture behind is the sound before your last edit. Press **Keep** to compare with the version you see now instead, however much you change after it, and **Hear kept** to hear it. **Play** and **Once** always play the sound as it is.

The picture includes the effects and the master chain. A macro is at its default. A source that follows the sound's level (`SynthLevelModSource`) has no curve, nor does a random source in the second or a later layer, nor a layer the note does not reach. A long note or a heavy patch is cut after a few seconds.

In code, [SynthAnalyzer](https://github.com/EclipsingLines/GodotSynth/blob/main/doc_classes/SynthAnalyzer.xml) reads samples the same way. A bar display of a rendered note:

```gdscript
var config: SynthConfiguration = load("res://addons/godot_synth/presets/synth/bass.tres")
var samples := SynthOfflineRenderer.render_note(config, 48.0, 0.8, 0.5)
# 1 column (the middle of the note) of 16 bars, lowest first.
var bars := SynthAnalyzer.get_spectrogram(samples, 44100.0, 1, 16)
for level in bars:
	print("#".repeat(int(maxf(level + 60.0, 0.0) / 3.0)))
```

## Tune it in the game

Run the game from the editor and change a saved sound in the inspector: the running game has the change at once. Base values reach the held notes; other changes release them. See [Editing while the game runs](adaptive-music.md#editing-while-the-game-runs).

## Make your own copy

The quickest way is **Make a copy...** in the Sounds dock. A file is shared by everything that uses it. Change a preset in the inspector and save, or just save the scene, and the file inside `addons/` changes: every player that uses it sounds different, and updating the addon overwrites your work. So copy it first. By hand:

- in the FileSystem dock, right-click the file, choose **Duplicate**, save the copy outside `addons/` and use that; or
- on a player that already has the preset, open the menu of the **Configuration** slot, choose **Make Unique (Recursive)**, then **Save As**. Plain *Make Unique* is not enough: the envelopes and effects would still be the preset's.

In code, `load(path).duplicate(true)` gives a copy to change while the game runs.

## The sounds

All of them follow the note you play. The note below is the one each file is levelled and drawn at.

| File | Note | Sound |
|---|---|---|
| `ui/ui_accept` | 60 | Bright chirp that rises an octave |
| `ui/ui_confirm` | 60 | Two steps upwards |
| `ui/ui_decline` | 60 | Dark tone that falls an octave |
| `ui/ui_error` | 60 | Harsh two-pitch buzz |
| `ui/ui_hover` | 60 | Very short soft tick |
| `ui/ui_notification` | 60 | Two-pitch chime |
| `sfx/explosion` | 60 | Noise blast with a low body and a long tail |
| `sfx/footstep` | 60 | Short noisy step with a low thud |
| `sfx/gun_shot` | 60 | Sharp noise crack |
| `sfx/laser_beam` | 60 | Falling zap |
| `sfx/water_drop` | 60 | Upward blip with an echo |
| `sfx/wind` | 60 | Slow gusting noise, held |
| `sfx/engine_rumble` | 33 | Saw and brown noise, shaken by [oscillator B](engines.html#oscillator-b), held |
| `drums/kick_drum` | 36 | Low punch with a fast pitch drop |
| `drums/snare_drum` | 48 | Noise and square snare |
| `drums/hi_hat` | 84 | Closed hi-hat |
| `drums/kick_deep` | 36 | [Drum engine](engines.html#drum-engine): long, soft kick |
| `drums/kick_punch` | 36 | Drum engine: short kick with a click and drive |
| `drums/snare_tight` | 48 | Drum engine: short snare |
| `drums/closed_hat` | 60 | Drum engine: closed hi-hat |
| `drums/open_hat` | 60 | Drum engine: open hi-hat |
| `drums/clap` | 60 | Drum engine: hand clap |
| `drums/tom` | 45 | Drum engine: tom |
| `drums/rimshot` | 60 | Drum engine: rimshot |
| `drums/cowbell` | 60 | Drum engine: cowbell |
| `drums/cymbal` | 60 | Drum engine: cymbal |
| `voice/choir_aah` | 60 | [Formant engine](engines.html#formant-engine): choir on "a" |
| `voice/choir_ooh` | 60 | Formant engine: soft choir on "u" |
| `voice/monster_roar` | 40 | Formant engine: falling roar, ends by itself |
| `voice/creature_growl` | 38 | Formant engine: held growl |
| `voice/ghost_ooh` | 64 | Formant engine: breathy, wavering "u" |
| `voice/robot_voice` | 48 | Formant engine: flat, tense "e" |
| `voice/critter_chirp` | 81 | Formant engine: short chirp |
| `synth/bass` | 36 | Warm low bass with light overdrive |
| `synth/lead_synth` | 72 | Bright lead with vibrato and delay |
| `synth/pad_synth` | 60 | Slow soft pad |
| `synth/arpeggiator` | 72 | Plucky voice with delay |
| `drums/click_kick` | 36 | [Layered](engines.html#layered-sounds): kick body, noise click, a knock on a hard hit |
| `synth/sub_pad` | 60 | [Layered](engines.html#layered-sounds): soft pad with a sine an octave below |
| `struck/bell_string` | 60 | [Layered](engines.html#layered-sounds): plucked string with a bell above it |
| `synth/wide_pad` | 60 | Slow pad of seven saws, spread wide |
| `synth/unison_lead` | 69 | Lead of five detuned voices with a filter sweep |
| `struck/nylon_string` | 52 | Plucked nylon string |
| `struck/harp` | 60 | Harp string |
| `struck/marimba` | 60 | Marimba bar |
| `struck/bell` | 72 | Long ringing bell |
| `struck/glass` | 72 | Struck glass |
| `synth/plucked_string` | 52 | Noise burst into a [string resonator](effects.html#string-resonator) |
| `synth/sync_lead` | 60 | [Hard sync](engines.html#oscillator-b) lead whose tone falls after the attack |
| `struck/fm_bell` | 72 | Two-operator FM bell |
| `struck/metal_hit` | 60 | Clang of ring and frequency modulation |
| `struck/mallet` | 60 | Short soft knock on a tuned bar (string resonator) |
| `synth/bowed_string` | 60 | Held saw with vibrato bowing a string |

`wide_pad`, `unison_lead`, `plucked_string`, `mallet`, `bowed_string`, `sync_lead`, `fm_bell`, `metal_hit` and `engine_rumble` have no class. Each of the others is the same sound as a preset class named after it (`synth/bass` is `BassPreset`; the drum engine's start with `Synth`, so `drums/clap` is `SynthClapPreset`; the formant engine's too), turned down with `headroom_db` to a common level: held sounds (those tagged `sustained`, such as `pad`, `bass`, `lead`, `wind`, `sync_lead` and `engine_rumble`) to -19 LUFS, all others to a peak of -10 dBFS. `ui_error`, `laser_beam` and `wind` are a little below that already and are left as they are. The classes are not turned down, so `preset = BassPreset.new()` is louder than the file. How loud a sound is in your game is up to you.

A project that exports all resources includes these files (about 110 KB). One that exports only selected scenes or resources includes the ones you refer to; add any that you load by a path built in code to the include filter.

## Variations

For a sound that is nearly right: press **Variations...** on top of it in the inspector. A window opens with your sound in the middle and eight relatives around it, each with its waveform.

- Click a cell to hear it. Arrows move, Enter or Space hears.
- **How different** sets how far the next eight go, and **Keep** leaves a group of settings alone:
  - **Pitch**: the note, pitch movement, tuned effects (the string resonator's `transpose` and `fine`) and layer tuning.
  - **Tone**: waveforms and the engine's settings.
  - **Envelope**: every envelope's attack, decay, sustain and release, on pitch and effects too.
  - **Effects**: filters, echoes and the other effects.
  - **Modulation**: every LFO, ramp and other source that is no envelope, and how strongly it moves things, wherever it is.
- A cell marked **(same)** is the middle again: no usable relative was found there.
- **New eight** makes eight others. **Make this the middle** (or a double click) makes eight relatives of the chosen one. **Mix the last two** puts a child of the two sounds you heard last into the middle. **Back** returns to the grid before.
- **Use** turns the sound you opened into the chosen one, and Undo turns it back. Scenes and files that refer to it keep working. **Save as...** writes it to a new file. The sounds that come with the addon can only be saved under a new name.

It works for every saved or built-in sound and for sound-effect recipes. Recipes have no **Keep** boxes and no mix.

A relative is about as loud as the original (within 2 dB at 44.1 and 48 kHz). It is set with `headroom_db`, and with the amplitude only where that is not enough; a recipe's relatives with its `volume_db`. A sound whose noise is not seeded can still vary in loudness from one note to the next, as the original does.

A tuned sound stays in tune. Tuned settings never move by themselves, and a pitch envelope ends where it ended before. From far to the right on, the whole sound may move by a fifth or an octave. The last step is kept in the result's `synth_variation` metadata. Sounds with a noise-wave `LFO` do not repeat: the same seed gives another result each time.

**Use** keeps a link to a part in a file of its own (an effect chain, say) if the part did not change. A changed one is built into the sound, and the file is left as it was.

The same works in a running game, for example for a shop where each weapon sounds a little different:

```gdscript
var swing: SynthConfiguration = load("res://addons/godot_synth/presets/struck/glass.tres")
var weapons: Array[SynthConfiguration] = []
for i in 5:
	weapons.append(SynthSoundMutator.mutate(swing, 0.3, i, ["pitch"]))
$AudioSynthPlayer.configuration = weapons[2]
```

`SynthSoundMutator.cross(a, b, seed)` mixes two sounds of the same class: each parameter comes with its modulation from one or the other, and the note stays that of `a`. Each call renders the sound to check it, so make variations while loading or on a thread.

## Contribute a sound

A new sound needs no C++.

1. Make a `VASynthConfiguration`, `ResonatorSynthConfiguration`, `SynthDrumConfiguration`, `SynthFormantConfiguration` or `SynthSampleConfiguration` in the inspector and shape it.
2. In the inspector, **Add Metadata**: `synth_note` (int, the note it sounds best at) and `synth_tags` (PackedStringArray; include `sustained` if it is meant to be held).
3. Save it from the editor as `addons/godot_synth/presets/<ui|sfx|drums|synth|struck|voice>/<name>.tres`. Keep everything inside the file: no references to other files.
4. Run `bash tests/verify.sh --no-build tests/test_preset_files.gd` (it needs a built library). If the level is off, it prints the `headroom_db` to set.
5. Open a pull request with the file and a line in the table above.

The files of the classes are written by `tools/write_preset_files.sh`. Run it after changing a preset class.
