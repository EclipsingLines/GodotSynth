[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/O5O21BTCOZ) [![GitHub Release](https://img.shields.io/github/v/release/eclipsinglines/godotsynth?style=for-the-badge&logo=godotengine&logoColor=white)
](https://github.com/EclipsingLines/GodotSynth/releases)
 [![Website](https://img.shields.io/website?url=https%3A%2F%2Feclipsinglines.github.io%2FGodotSynth%2F&style=for-the-badge)](https://eclipsinglines.github.io/GodotSynth/) ![GitHub Downloads (all assets, all releases)](https://img.shields.io/github/downloads/eclipsinglines/godotsynth/total?style=for-the-badge) ![GitHub Sponsors](https://img.shields.io/github/sponsors/eclipsinglines?style=for-the-badge&color=red)


# Godot Synth Engine

A powerful and flexible synthesizer engine for Godot 4, providing virtual analog synthesis with extensive modulation capabilities and audio effects.

## Requirements

- **Godot 4.7 or later.** Earlier Godot versions are not supported (v0.95 and older targeted Godot 4.4).

## Platforms

A release holds a debug and a release library for each of these. "Built only" means that CI compiles it, but nobody has run it: please report how it goes.

| Platform | Architectures | How it is checked |
|---|---|---|
| Windows | x86_64 | test suite in CI |
| Windows on ARM | arm64 | built only |
| Linux | x86_64 | test suite and an exported game in CI |
| Linux on ARM (Raspberry Pi with a 64-bit system) | arm64 | built in CI; a short run by hand under emulation, never on real hardware |
| macOS | universal (Intel and Apple silicon) | built only |
| iOS | universal | built only |
| Android | arm64, arm32 | built only |
| Android emulator on a PC | x86_64 | built only |
| Web, "Thread Support" off | wasm32 | run by hand in Chromium |
| Web, "Thread Support" on | wasm32 | run by hand in Chromium |

A web export needs **Extensions Support** turned on in its export preset. **Thread Support** can be on or off; with it on, the web server has to send the headers for cross-origin isolation (`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`). See Godot's [Exporting for the Web](https://docs.godotengine.org/en/stable/tutorials/export/exporting_for_web.html).

## Installation

Download [latest zip](https://github.com/EclipsingLines/GodotSynth/releases) or directly from the [asset library](https://godotengine.org/asset-library/asset/3839).

> ![image](https://github.com/user-attachments/assets/b28105ab-799c-41a4-8743-ff2c4f625541)


Enable the plugin custom inspectors by navigating to:
> Project / Project Settings... / Plugins
and enable the plugin
> ![image](https://github.com/user-attachments/assets/be7a46a8-eaeb-481f-9568-6e2f215265ae)


## Hearing a sound in the inspector

With the plugin enabled, every `SynthConfiguration` has a play strip at the top of its inspector, also when it is unfolded inside an `AudioSynthPlayer`.

- **Play** sounds the last note while held, **Once** plays it once, **Loop** repeats it and **Stop** silences everything, long releases and effect tails included.
- Click or drag on the two octaves of keys. While the keys have focus (click them), the A and W rows of the computer keyboard play them too, by key position, and Z and X change the octave.
- **MIDI** is off until you tick it, and then plays the sound you are inspecting.
- Base values, including effect base values, change the playing notes at once. Any other edit, and anything in `master_effect_chain`, restarts the held or last note.

The sound plays on the configuration's own bus (Master if that bus doesn't exist). Playing it changes nothing in the resource or the scene.

On Linux, MIDI needs an ALSA sound device (`/dev/snd`).

## Features

- **Virtual Analog Synthesis**: High-quality oscillators with multiple waveform types, white, pink, brown and pitched noise, unison, and a [second oscillator](docs/engines.md#oscillator-b) with hard sync, ring modulation and FM
- **Drum Engine**: kick, snare, hats, clap, tom, rimshot, cowbell and cymbal from a few knobs. See [the engine guide](docs/engines.md#drum-engine)
- **Drum Kits**: a whole kit as one sound, the note picking the drum, with choke groups. See [the engine guide](docs/engines.md#drum-kits)
- **Sample Engine**: a recording played as an instrument, pitched by the note, with loops, envelopes and effects. See [the engine guide](docs/engines.md#sample-engine)
- **Formant Engine**: choirs, roars, growls, ghosts, robots and chirps from a few knobs. See [the engine guide](docs/engines.md#formant-engine)
- **Physical Modelling**: Plucked strings and struck objects (guitar, harp, marimba, bell, glass), with a helper that sounds rigid body collisions. See [the engine guide](docs/engines.md#physical-modelling-strings-and-struck-objects)
- **Extensive Modulation System**: ADSR envelopes, LFOs, velocity tracking, keyboard tracking, and note duration modulation
- **Rich Effects Processing**: Filters, delays, chorus, flanger, phaser, distortion, reverb and more
- **String resonator**: one effect turns the oscillator into a plucked, struck or bowed string in tune with the note, and filters can follow the keyboard. See [String resonator](docs/effects.md#string-resonator)
- **Fully Scriptable**: Complete control from GDScript
- **Polyphonic Playback**: Support for multiple simultaneous voices
- **Preset System**: Create and save your own sound presets
- **Sounds dock**: search every sound of the project, hear it with a click, drag it onto a player or make your own copy. See [The Sounds dock](docs/presets.md#the-sounds-dock)
- **Record into a cue**: play on a MIDI or computer keyboard in the Cue dock and get the pattern line, on the grid. See [Record from a keyboard](docs/midi.md#record-from-a-keyboard)
- **MIDI**: play a synth from a MIDI keyboard, and export what a cue played as a MIDI file for a DAW. See [MIDI](docs/midi.md)
- **Live editing**: change a saved sound in the inspector, or save a `.cue`, and hear it in the game that is running, without the music stopping. See [Editing while the game runs](docs/adaptive-music.md#editing-while-the-game-runs)
- **Positional Audio**: hear a synth, or one instrument of the music, through an `AudioStreamPlayer2D` or `3D`: an engine hum on a car, a radio in a room. See [Positional Audio](docs/positional-audio.md)
- **Babbling Characters**: `BabbleVoice` gives dialogue cheerful gibberish, one sound per syllable, while the text appears. Characters with a throat hum, hiss and pop their consonants. See [Babbling Characters](docs/babble-voices.md)
- **Sound Effects**: `SynthSfxPlayer` plays coins, footsteps, lasers and more from one line, never quite the same twice, from recipes you can edit, generate or bake. See [Sound Effects](docs/sound-effects.md)
- **Note Variation**: three settings on any sound (pitch, volume, tone) so that repeated notes are never quite alike. See [Note Variation](docs/modulation.md#note-variation)
- **Statistics**: what the synth costs, from code, as graphs in Debugger > Monitors and in an overlay on the device. See [What does it cost?](docs/performance.md)
- **Bake to WAV**: write any sound to WAV files and randomizers from the editor, and bake again after a change. See [Bake to files](docs/sound-effects.md#bake-to-files)

## Adaptive Music

`CuePlayer` plays a text cue whose states, stingers and parameters your game changes while it runs. Start with the [Adaptive Music Quickstart](docs/adaptive-music.md). With the plugin enabled, double-click a `.cue` file to [edit it in Godot](docs/adaptive-music.md#editing-cues-in-godot), with highlighting and errors shown while you type. Its [timeline](docs/adaptive-music.md#the-timeline-see-hear-and-export-a-cue) shows what a cue will play, plays it and exports a WAV, and [**Check mix**](docs/adaptive-music.md#check-the-mix) says what clips, what is silent and where notes are cut off. The game can follow [the music's time](docs/adaptive-music.md#10-the-musics-time-in-your-game): signals on the beat and on notes, judging a press, and showing notes before they sound. A save game can [bring the music back where it was](docs/adaptive-music.md#saving-and-resuming-the-music). To play your own patches in a cue, drop them into the [**Instruments** dock](docs/adaptive-music.md#3-play-your-own-patches). Where a phone or a web export is too slow to synthesize the music, [bake the cue](docs/adaptive-music.md#baked-cues-the-same-music-on-a-weak-device) into loops that play with the same game code.

## Core Components

### AudioSynthPlayer

The main player node that handles audio playback and voice allocation.

```gdscript
@export var sound:SynthConfiguration
#SOUND SETUP INSTRUCTIONS: either in the file system or inspector create a new VASynthConfiguration resource

var synth : AudioSynthPlayer
func initialize_synth() -> void:
 synth = AudioSynthPlayer.new()
 synth.configuration = sound
```

### SynthNoteContext

Represents a playing note and provides control over its lifecycle.

```gdscript
var context : SynthNoteContext = synth.get_context()
context.note_on(note, velocity)  # Start a note
context.note_off(time)           # Release a note
context = null                   # Release the context object from memory
```

Always use a new context for each note, this allows you to do "articulation" on the played notes, you can use tweens, lerps and curves to drive the values in the context.

A released note ends with the release of its amplitude envelope, and a note with sustain 0 ends by itself. See [When a Note Ends](docs/modulation.md#when-a-note-ends).

To start several notes together (for example a chord), queue them so they all start on the same audio block:

```gdscript
var context = synth.get_context()
synth.play_note_on_context(context, note, velocity)  # or context.note_on_deferred(note, velocity)
synth.play_note_off_context(context)                 # or context.note_off_deferred()
```

See [Playing Multiple Notes in the Same Frame](docs/multiple_notes.md).

> [!TIP]
> Use curves to drive the velocity for a more natural sounding voice.

### Scheduling

`get_mixed_frames()` returns the player's audio clock: the number of frames its playback has mixed since it started. Schedule notes and parameter changes at exact frames on that scale. A frame is one sample at `AudioServer.get_mix_rate()` (44100 frames per second at 44.1 kHz).

```gdscript
var now := synth.get_mixed_frames()
var rate := AudioServer.get_mix_rate()
synth.schedule_note(60, 0.8, now + int(0.1 * rate), now + int(0.2 * rate), {"pulse_width": 0.3})
synth.schedule_parameter("pulse_width", 0.5, now + int(0.15 * rate))
```

`schedule_note(note, velocity, on_frame, off_frame, controls)` queues note-on at `on_frame`, an optional note-off at `off_frame` (pass -1 for none), and each entry of `controls`, which is set on the note's voice at `on_frame`. `schedule_parameter(name, value, frame)` changes the parameter on every pooled voice without changing the configuration's base value.

`schedule_parameter_ramp(name, value, frame, ramp_frames)` glides instead of stepping: from the value the parameter has at `frame` to `value`, `ramp_frames` later. A step makes a click or a stepping noise when it is used to sweep a filter or a level; a ramp does not. A filter sweep from a game:

```gdscript
func open_filter(seconds: float) -> void:
	var now := synth.get_mixed_frames()
	var frames := int(seconds * AudioServer.get_mix_rate())
	synth.schedule_parameter_ramp("fx0.cutoff", 6000.0, now, frames)
```

A ramp is a straight line, except that a parameter called `cutoff` moves in equal ratios (every octave takes the same time), unless it starts or ends at 0 or below. Its value changes every 16 frames and is exact from the last frame on. A later ramp or step takes over from where it is. The rules for notes, `stop()`, pause and the limit of 64 ramps per player are in the `schedule_parameter_ramp` class reference.

These calls also take `fx<i>.<param>` names, which address parameter `<param>` of effect `<i>` (0-based, in chain order) in each voice's effect chain: `synth.schedule_parameter("fx0.cutoff", 800.0, frame)` moves the first effect's filter cutoff, and `{"fx0.cutoff": 800.0}` does the same for one note's controls. `master.fx<i>.<param>` addresses effect `<i>` of the master chain the same way, for example `master.fx0.mix`; in `controls` it sets the master chain, which all notes share, on the note's frame. `AudioSynthPlayer.has_parameter(name)` reports whether a name resolves. Names also reach inside a parameter's modulation, such as `amplitude.source.release` or `fx0.cutoff.source.rate`, and `pan` places a voice: see [Changing a Modulation While It Plays](docs/modulation.md#changing-a-modulation-while-it-plays).

### Macros

One game value can move many settings of a sound at once: filter, drive, reverb, for sounding notes and master effects. A parameter follows a macro through a `SynthMacroModSource`, and the game calls `set_macro`, every frame if it likes. The change glides, so it makes no steps.

```gdscript
synth.set_macro("danger", 0.7)
synth.schedule_macro("danger", 1.0, synth.get_mixed_frames() + 22050) # At a frame of the audio clock.
```

`get_macro(name)`, `has_macro(name)` and `get_macro_names()` read them, and `macro.<name>` works wherever a parameter name does. [Macros](https://eclipsinglines.github.io/GodotSynth/modulation.html#macros) has a whole example.

A note gets its voice on the frame it starts, not when you schedule it: a free voice, else one that is only ringing out its effects, else a released note (the quietest first), else the oldest held one. `steal_policy` changes the last two steps (`STEAL_OLDEST`, or `STEAL_DROP_NEW` to drop the new note instead), and `get_stolen_note_count()` counts the notes that lost. A stolen note fades out over 3 ms (the resonator engine lets its last sample die away) while the new one starts on time. A control with a plain parameter name is written to the voice's engine, so it stays on that voice for later notes until it is overwritten: send it with every note that needs it. Controls that reach inside a modulation, and `pan`, last for their note only.

`restart_stream()` stops and restarts the player and re-acquires its new playback. Call it for several players inside one `AudioServer.lock()`/`AudioServer.unlock()` pair so their clocks start together:

```gdscript
AudioServer.lock()
player_a.restart_stream()
player_b.restart_stream()
AudioServer.unlock()
```

### VASynthConfiguration

Configures the virtual analog synthesizer with oscillators, parameters, and effects.

> ![image](https://github.com/user-attachments/assets/b2bb414f-5989-41b1-ac91-c19fddbe95d8)

> [!TIP]
> You can save your own variations of any of the included resources
> Build yourself a library of sounds, modulators, effect chains and effects using Godot's built in resource management.

## Modulated Parameters

These are parameters that change automatically over time.

> ![image](https://github.com/user-attachments/assets/c622c5d6-a32d-417c-be3c-180641391a6c)

- Multiple modulation sources
- Visual approximation of the modulation range
- Real time visualization of the modulation source shape

### Modulation Sources

#### LFO

Low Frecuency Oscillator

> ![image](https://github.com/user-attachments/assets/305be2c9-f1a3-487c-8317-294ce77f690c)

- Sine wave
- Triangle wave
- Saw Wave
- Square wave
- Random

#### ADSR Envelope

Attack-Delay-Sustain-Release Envelope

> ![image](https://github.com/user-attachments/assets/d964e48c-e3d6-4541-9976-4066ef8938d0)

- Multiple attack, decay and release shapes
 	- Linear
 	- Logarithmic
 	- Exponential

#### Velocity

Velocity is controlled from the note context, this allows for controlling modulation parameters from GDScript.

Velocity is hardcoded to amplitude on all patches.

#### Articulation

Articulation is a freely assignable parameter that allows controlling any modulated parameter directly from GDScript.

#### Expression

Each note also has a pitch bend and expression values that can be changed while it sounds, each note on its own (`note.bend(7.0, 0.5)`, `note.express(1, 1.0, 1.5)`). See [Shaping One Note While It Sounds](docs/modulation.md#shaping-one-note-while-it-sounds).

#### Keyboard Tracking

Uses the midi note for modulation, useful for filters and other effects.

#### Note duration

Uses the total duration of the note for modulation.

#### Macro
`SynthMacroModSource` follows a value the game sets by name (see [Macros](#macros)).

## Effects

> [!IMPORTANT]
> These effects all accept modulation parameters, which also makes them more CPU intensive than the Godot counterparts.
> If you don't need modulation on the effects please consider using the Godot audio effects in your audio bus instead.

The synth engine includes a variety of audio effects.

A configuration has two chains. `effect_chain` runs separately on every voice, so effects there can follow each note's modulation (a filter envelope, for example). `master_effect_chain` is optional and runs once on the stereo mix of all voices, which is cheaper and the right place for delays and reverb. `PingPongDelay` and `Reverb` are true stereo in the master chain.

```gdscript
var master := EffectChain.new()
master.add_effect(Reverb.new())
config.master_effect_chain = master
```

A game can change the master effects while they play, under `master.fx<i>.<param>` names (see [Scheduling](#scheduling)): `synth.schedule_parameter_ramp("master.fx0.mix", 0.8, synth.get_mixed_frames(), 44100)`.

### Filters

- LowPassFilter, HighPassFilter, BandPassFilter, NotchFilter
- FormantFilter, MoogFilter, MS20Filter, SteinerParkerFilter, ShelfFilter

### Delay Effects

- DelayEffect, PingPongDelay, FilteredDelay, MultiTapDelay
- TapeDelay, ReverseDelay, CombFilterDelay, SynthStringResonator

### Modulation Effects

- Chorus, Flanger, Phaser

### Distortion

- ClipDistortion, WaveShaperDistortion, FoldbackDistortion
- BitcrushDistortion, OverdriveDistortion, FuzzDistortion, RectifierDistortion

### Spatial

- Reverb (use it in `master_effect_chain`; one reverb per voice is expensive)

## Presets

Small collection of predefined set of parameters, can be used directly or as a starting point for more complex sounds.

- UI: `UIAcceptPreset`, `UIDeclinePreset`, `UIHoverPreset`, `UIConfirmPreset`, `UIErrorPreset`, `UINotificationPreset`
- Sound effects: `WindPreset`, `FootstepPreset`, `WaterDropPreset`, `LaserBeamPreset`, `ExplosionPreset`, `GunShotPreset`
- Music: `BassPreset`, `LeadSynthPreset`, `PadSynthPreset`, `KickDrumPreset`, `SnareDrumPreset`, `HiHatPreset`, `ArpeggiatorPreset`

Each is also a file in `addons/godot_synth/presets/`, at a common level, with a waveform thumbnail. Drag one onto the **Configuration** slot of an `AudioSynthPlayer`, or load it:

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

Duplicate a file before you change it. [Preset Files](docs/presets.md) lists the sounds and says how to contribute one.

All of them take their pitch from the note you play; many sound effects sit some octaves above or below it. A resource saved with a preset keeps the values it was saved with, so assign the preset again to pick up changes.

The preset levels are set for one note at a time. Several notes at once add up and can reach the clip stage: turn the configuration down with `headroom_db`, or set `soft_clip` (see [the output stage](docs/effects.md#output-stage)).

> [!WARNING]
> The current presets are part of the public beta and will most likely change.
> Do not rely on these for production sounds and always save your own sound resources

## Basic Usage Example

Check the piano_keyboard scene inside the addons folder, this scene allows your to test sound configurations.
Check the synth_player node for more information on a how to play notes.

## Planned Features

- [x] Virtual Analog Engine
- [ ] Chord Engine
- [ ] 4 OP FM Engine
- [ ] Formant Engine
- [ ] Wavetable Engine

- [ ] Custom editor window for testing sounds in editor
- [ ] Single track step sequencer module

- [ ] LFO lookup table caching
- [ ] SIMD optimizations
- [ ] Sound caching and async preloading

- [ ] Gold braided cable end simulation
- [ ] Warmer tone slider

## Building from source

GodotSynth is built with SCons. CI and local builds use the same pinned version, **SCons 4.11.1**:

```sh
git submodule update --init
python -m pip install scons==4.11.1
python -m SCons target=template_debug   # or target=template_release
```

On Windows, SCons finds MSVC (Visual Studio 2022 or its Build Tools) on its own; run it from PowerShell or cmd, not Git Bash. CI builds Windows with MSVC on `windows-latest`. The library is installed into `project/addons/godot_synth/bin/`.

A web build needs Emscripten 4.0.20. `platform=web` builds the library for **Thread Support** on; add `threads=no` for the other one.

## Contributing

This project is open for contributions, if you are knowledgable in sound design, audio processing, SIMD operations or any other related field please consider contributing to the project.

I am looking for people to help create presets, optimize the code and implement new engines.

I would also kindly take a donation.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
