---
layout: custom_default
title: Synthesis Engines
---

# Synthesis Engines

## Virtual Analog Synthesis

Godot Synth has two engines: a Virtual Analog (VA) engine that simulates classic analog synthesizers, and a [physical modelling engine](#physical-modelling-strings-and-struck-objects) for plucked strings and struck objects.

### Features

- Multiple oscillator waveforms
- Waveform blending
- Adjustable pulse width
- Deep modulation capabilities
- Rich harmonic content

### Using the Virtual Analog Engine

Create a new VASynthConfiguration resource

![image](assets/img/va_configuration.png)

The VA engine consists of 3 different wave shapes with a morph parameter.

Bottom waveform is at 0, mid waveform is at 0.5 and top waveform is at 1.

The amplitude parameter is set by default to an ADSR but that can be changed if needed.

Pitch is an offset in semitones from the played note: 0 plays the note as given.

Pulse width controls the length of the pulse or square wave.

### Oscillator Phase

A configuration's `reset_phase_on_note` property (off by default) restarts the oscillators at the same phase on every note, so repeated hits, such as a kick drum, begin the same way. When it is off, a reused voice's oscillators carry on from where they stopped. `KickDrumPreset` turns it on. Noise is random either way, and effects keep their state across notes, unless a note is sent with a `seed` control (see [Sound Effects](sound-effects.html)). A player passes a change on to the voices it already has.

### Unison

`unison` plays 1 to 7 slightly detuned copies of the oscillator, for wide pads, leads and basses.

| Property | Range | Default | |
|---|---|---|---|
| `unison` | 1 to 7 | 1 | Number of copies. 1 is the plain oscillator. |
| `unison_detune` | 0 to 100 cents | 15 | Distance of the outermost copies from the note. The others are evenly between. |
| `unison_spread` | 0 to 1 | 0 | 0: all in the middle. 1: the lowest copy hard left, the highest hard right. |

```gdscript
extends Node

func _ready() -> void:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = 3 # Saw
	config.middle_waveform = 3
	config.top_waveform = 3
	config.unison = 7
	config.unison_detune = 18.0
	config.unison_spread = 0.8
	config.headroom_db = 6.0

	var player := AudioSynthPlayer.new()
	player.configuration = config
	add_child(player)
	var note := player.get_context()
	note.note_on(57, 0.8)

	# Detune and spread can move while a note sounds.
	await get_tree().create_timer(1.0).timeout
	player.set_parameter("unison_detune", 40.0)
	await get_tree().create_timer(1.0).timeout
	note.note_off(note.get_absolute_time())
```

`unison_detune` and `unison_spread` are parameters like `pulse_width`: `set_parameter`, `schedule_parameter`, note controls and cue catalog targets reach them by name, and `unison_detune_modulation` and `unison_spread_modulation` take an LFO or envelope (set `mod_max` to 100 for detune). `unison` is fixed when voices are built.

- **Level.** The loudness stays within about 1 dB of the single oscillator. Peaks are higher, up to the square root of the count (2.6 times, or 8.5 dB, for 7 copies) and more for a narrow pulse: lower `amplitude` or set `headroom_db` if they clip. With `unison_detune` at 0 the copies do not beat: the timbre is a fixed blend of their starting phases, and some waveforms are then louder than one oscillator, by up to about 4 dB (Sync Saw, Sine Fold and Pulse Train at some pulse widths).
- **Repeated notes.** Each note starts the copies at the same phases relative to each other, so short hits are equally loud.
- **Waveforms.** Noise and Super Saw are not copied: there is one of each, in the middle.
- **Stereo and effects.** With `unison` above 1 the voice is stereo and its effect chain processes both sides, so a `PingPongDelay` on the voice bounces. At a spread of 0 the two sides are the same, unless an effect is stereo itself (`PingPongDelay`, `Chorus`, `Flanger`, `Phaser`, `Reverb`) or draws random numbers, such as an `LFO` of the noise wave on an effect parameter, which differs from side to side. `pan` shifts the balance between the two sides. A positional player and `SynthOfflineRenderer.render_note` get the mean of the sides.
- **Cost.** It grows with the count, and the effects of a unison voice run twice. In one measurement, 16 held voices took 2.9 % of real time with 1 copy, 7.8 % with 3 and 13 % with 7 (release build, no effects); a low-pass filter added 1.5, 3.5 and 3 points. The spread makes no difference.

The preset files `synth/wide_pad` and `synth/unison_lead` use it.

### Available Waveforms

- Sine
- Square
- Triangle
- Saw
- Log Saw
- Exp Saw
- Pulse
- Noise
- Super Saw
- Sub Square
- Pulse Train
- Sine Fold
- Additive
- Sync Saw

## Physical Modelling: Strings and Struck Objects

`ResonatorSynthConfiguration` models something that is plucked or hit and then rings. Give it to an `AudioSynthPlayer` like any other configuration.

```gdscript
var sound := ResonatorSynthConfiguration.new()
sound.preset = NylonStringPreset.new()  # or Harp, Marimba, Bell, Glass
synth.configuration = sound

var context := synth.get_context()
context.note_on_deferred(57, 0.8)  # no note-off needed: it rings out and ends
```

### Parameters

Each parameter has a base value (`decay`) and a `ModulatedParameter` (`decay_modulation`), and can be changed with `set_parameter()`, `schedule_parameter()`, `schedule_parameter_ramp()` and note controls. A `ModulatedParameter` you make yourself has a range of 0..1 until you set `mod_min` and `mod_max`.

| Parameter | Range | Meaning |
|---|---|---|
| `mode` | String, Modal | A plucked string, or a struck object. Not modulated; set it before assigning the configuration. |
| `pitch` | -24..24 | Semitones added to the note. |
| `amplitude` | 0..1 | Output level. An ADSR here shapes the note on top of its own decay. |
| `decay` | 0.01..30 s | Time for the note to fall by 60 dB while held, the same at every pitch (see the limit on the highest string notes below). |
| `damping` | 0..1 | How much faster the upper partials die. The fundamental keeps `decay`. |
| `release` | 0.005..2 s | Time to fall by 60 dB after note-off. |
| `brightness` | 0..1 | Hardness of the pick or mallet. Velocity scales it, and also sets length and level: a harder hit is shorter and brighter on every note. |
| `noise` | 0..1 | Pick or mallet: a smooth pulse (0) or a noise burst (1). |
| `pick_position` | 0..0.5 | String: where it is plucked; partials with a node there are missing. 0 is off. |
| `stiffness` | 0..1 | String: sharpens the upper partials, as in a stiff string. |
| `material` | 0..5 | Modal: wood bar, metal bar, glass, bell, membrane, tube. Values between blend the two. |
| `strike_position` | 0..1 | Modal: near the edge (0) to the centre (1). The default is 0.2. |

`brightness`, `noise` and `pick_position` describe the pluck or hit, so they are read when a note starts. The others also act on a ringing note.

### Behaviour

- A note ends by itself once it has fallen to about -94 dB. No ADSR or note-off is needed, so one-shot sounds are just a note-on. A velocity of 0 ends at once.
- Note-off damps the note over `release` instead of cutting it.
- Every note starts from rest with noise seeded by the note number, so the same note and velocity sound the same each time (`reset_phase_on_note` changes nothing here). The noise does not depend on velocity or time.
- The string is in tune within 3 cents from MIDI 24 to 96 with a `decay` of 0.3 s or more, at any damping, and from MIDI 48 also with shorter ones. A very short low note lasts only a few periods and has no exact pitch. Its frequency is held between 8 Hz and a tenth of the sample rate (4410 Hz at 44.1 kHz, about MIDI 108): notes above that sound at that limit. At 192 kHz the delay line limits the low end to 23.5 Hz.
- Modal mode plays 8 Hz up to 0.45 times the sample rate. Modes fade out as they approach Nyquist.
- The highest string notes cannot ring as long as `decay` asks: the string loses a little on every period, and there are thousands of periods a second. At 44.1 kHz with the default damping, note 100 rings for at most about 6 s, note 104 about 2 s and note 108 about 0.6 s, whatever `decay` says.
- Modulation is applied every `mod_update_rate` samples and smoothed over about 2 ms. A large pitch jump on a string (an octave or more) becomes a short glide. The default is 8. A rate of 1 costs several times as much CPU: with a few modulated parameters it is about eight times, and 16 such voices are more than one core can render in real time (debug build).
- A note number below 0 plays as note 0, one above 127 as note 127.
- The mode ratios and their sources are listed in `src/synth/resonator/resonator_materials.h`. The bell's note is its prime; its hum sounds an octave below.

### Collisions

`addons/godot_synth/impact/` turns physics impacts into struck notes. Add a `SynthImpactSounder` as a child of a `RigidBody2D` or `RigidBody3D`, in the editor or from code:

```gdscript
var sounder := SynthImpactSounder.new()
sounder.substance = SynthImpactSounder.Substance.METAL
body.add_child(sounder)
```

The node reads the body's contacts every physics step and leaves the body's own script alone. It turns `contact_monitor` on and raises `max_contacts_reported` to at least 16. A hit is a sudden rise of the contact impulse above what holds the body up against gravity, so a body at rest is silent, however heavy, and contacts that exist in the first 0.1 s are ignored. A rise smaller than one physics step of the body's own weight (a speed change of about 0.16 m/s in 3D, 16 px/s in 2D with default gravity) is ignored too.

- `substance`: wood, metal, glass, bell, membrane or tube.
- `object_size`: 2.0 sounds an octave below `base_note` and rings twice as long.
- `min_impulse` and `full_impulse`: the impulses of the quietest and loudest hit. The defaults are 40 and 800 in 2D, 0.5 and 10 in 3D; tune them to your masses.
- `max_hits_per_second`: keeps rattling objects quiet.
- `player`: share one `AudioSynthPlayer` between many bodies instead of one each.

Impacts play without position for now: there is no panning or distance fading. Under any other parent, call `report()` once per physics step with the sum of the contact impulses.
