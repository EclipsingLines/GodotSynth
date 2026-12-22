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

Pitch controls the relative pitch, at 1 is the root note and at 0 is a 12 cent below.

Pulse width controls the length of the pulse or square wave.

### Oscillator Phase

A configuration's `reset_phase_on_note` property (off by default) restarts the oscillators at the same phase on every note, so repeated hits, such as a kick drum, begin the same way. When it is off, a reused voice's oscillators carry on from where they stopped. `KickDrumPreset` turns it on. Noise is random either way, and effects keep their state across notes. Set it before assigning the configuration to a player: voices that already exist don't pick up a change.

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

Each parameter has a base value (`decay`) and a `ModulatedParameter` (`decay_modulation`), and can be changed with `set_parameter()`, `schedule_parameter()` and note controls. A `ModulatedParameter` you make yourself has a range of 0..1 until you set `mod_min` and `mod_max`.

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
- Note-off damps the note over `release` instead of cutting it. An ADSR somewhere else in the sound can still cut it, see below.
- Every note starts from rest with noise seeded by the note number, so the same note and velocity sound the same each time (`reset_phase_on_note` changes nothing here). The noise does not depend on velocity or time.
- The string is in tune within 3 cents from MIDI 24 to 96 with a `decay` of 0.3 s or more, at any damping, and from MIDI 48 also with shorter ones. A very short low note lasts only a few periods and has no exact pitch. Its frequency is held between 8 Hz and a tenth of the sample rate (4410 Hz at 44.1 kHz, about MIDI 108): notes above that sound at that limit. At 192 kHz the delay line limits the low end to 23.5 Hz.
- Modal mode plays 8 Hz up to 0.45 times the sample rate. Modes fade out as they approach Nyquist.
- The highest string notes cannot ring as long as `decay` asks: the string loses a little on every period, and there are thousands of periods a second. At 44.1 kHz with the default damping, note 100 rings for at most about 6 s, note 104 about 2 s and note 108 about 0.6 s, whatever `decay` says.
- Modulation is applied every `mod_update_rate` samples and smoothed over about 2 ms. A large pitch jump on a string (an octave or more) becomes a short glide. The default is 8. A rate of 1 costs several times as much CPU: with a few modulated parameters it is about eight times, and 16 such voices are more than one core can render in real time (debug build).
- Any ADSR in the sound can end a released note, not only one on `amplitude`: an envelope that reaches zero after note-off (on `pitch`, or on a filter cutoff in `effect_chain`) marks the note as released. With a sustain of 0 it is already at zero, so note-off cuts the note at once instead of damping it over `release`. Give such an envelope a sustain above 0 and a release at least as long as you want the note to be heard. The virtual analog engine behaves the same way.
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
