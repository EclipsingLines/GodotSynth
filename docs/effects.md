---
layout: custom_default
title: Audio Effects
---

# Audio Effects

The Godot Synth Engine includes a variety of audio effects that can be chained together to shape your sound.

These audio effects are less optimized than the default Godot audio effects but these allow for modulation on the parameters.

> Modulation currently is a bit computationally intensive, only use when needed.

## Bus Effect routing

The sound configuration resource specifies an audio bus for the sound.
This allows for different sounds to be routed into distinct audio busses for SFX or music.

> Godot has no limit on the number of audio busses, there's nothing and no one stopping you from creating an audio bus per sound.

The sound effects included with the Godot engine are very versatile and really good quality, also much more performant than the ones I wrote.

It is recommended to use the Godot audio effects when possible and only use the effects chain if a modulated effect is needed.

## Output stage

Each `AudioSynthPlayer` finishes its output in this order: per-voice effects, the sum of the voices, the master effect chain, headroom, the output gain (`schedule_gain_ramp`), and last the clip stage.

By default the clip stage is a hard clamp, so a player's output never passes full scale. Two `SynthConfiguration` properties change it. Both are off by default.

| Property | Default | Effect |
|----------|---------|--------|
| `soft_clip` | `false` | Replaces the hard clamp with a curve that leaves everything below 0.75 (about -2.5 dBFS) untouched, bends what is above it, and never passes full scale. It adds no latency. |
| `headroom_db` | `0.0` | Turns the player down by this many dB (0 to 24) before the clip stage. |

```gdscript
var sound := VASynthConfiguration.new()
sound.set_preset(BassPreset.new())
sound.headroom_db = 6.0
sound.soft_clip = true
```

Changing either property on a playing player applies at once, without a ramp, so a large `headroom_db` change can click: use `schedule_gain_ramp` for fades. `SynthOfflineMixer` reads both only in `add_track()`.

`AudioSynthPlayer.get_clipped_sample_count()` counts the samples the clip stage had to limit. `get_non_finite_sample_count()` counts NaN or infinite samples: these are replaced by silence, and the effect chain that produced them is reset. Values beyond 1000 (+60 dBFS), which only an unstable filter produces, are treated the same way, and a voice that keeps doing that is muted until its next note. A bad voice sample counts once, a bad master chain sample once per channel. Both count from the start of the current playback, so `restart_stream()` sets them back to 0.

`SynthOfflineRenderer.render_note_stereo()` applies `headroom_db` and `soft_clip` but never hard clamps, so peaks above 1.0 show you a sound that would clip.

The synth also switches denormal numbers off while it mixes, so that long delay and reverb tails decay to exact silence.

### A limiter for the sum of your players

The clip stage works on one player at a time. Several players together can still exceed full scale, and Godot's limiter is the tool for that. Route the players to their own bus (`output_bus` on the configuration) and put an `AudioEffectHardLimiter` on it, either in the editor's Audio panel or from a script:

```gdscript
AudioServer.add_bus()
var bus := AudioServer.bus_count - 1
AudioServer.set_bus_name(bus, "Synths")
var limiter := AudioEffectHardLimiter.new()
limiter.ceiling_db = -1.0
AudioServer.add_bus_effect(bus, limiter)
sound.output_bus = "Synths"  # Set this before giving the configuration to a player.
```

The limiter only sees what the players deliver: it cannot undo clipping inside one of them. If `get_clipped_sample_count()` rises, add `headroom_db`.

## Available Effect Types

### Filters

- Low Pass Filter: Attenuates frequencies above the cutoff point
- High Pass Filter: Attenuates frequencies below the cutoff point
- Band Pass Filter: Passes frequencies within a certain range
- Notch Filter: Rejects frequencies within a certain range
- Formant Filter: Simulates vocal formants
- Moog Filter: Classic Moog ladder filter emulation
- MS20 Filter: Korg MS-20 style filter

### Delay Effects

- Simple Delay: Basic delay line
- Ping Pong Delay: Alternating left/right delay
- Filtered Delay: Delay with filtering
- Multi-Tap Delay: Multiple delay taps
- Tape Delay: Tape-style delay with wow and flutter

### Distortion

- Clip Distortion: Hard/soft clipping distortion
- Waveshaper Distortion: Custom waveshaping
- Foldback Distortion: Signal folding distortion
- Bitcrush Distortion: Bit depth and sample rate reduction

### Spatial

> The reverb effect is currently disabled due to CPU performance.

- ~~Reverb: Room simulation with adjustable parameters~~

## Using Effects

The effect chain is an array of modulated effects wrapped in a resource.

This is to allow saving and loading of effect chain presets.

![image](./assets/img/effect_chain.png)

The effects in the array are applied in the order that they are.

Beware of very long delay tails as these are very computationally taxing.

If you require a sound with a long delay tail make sure you use the Godot delay audio effects instead of the modulated one.
