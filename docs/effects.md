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

A player follows later changes to both properties (and to `reset_phase_on_note`). They take effect at once, without a ramp, so a large change of `headroom_db` while notes are sounding can click. To fade a player, use `schedule_gain_ramp`. `SynthOfflineMixer` reads both only in `add_track()`, so later changes do not reach a track.

`AudioSynthPlayer.get_clipped_sample_count()` counts the samples the clip stage had to limit. `get_non_finite_sample_count()` counts the bad samples the guards below silenced. A bad voice sample counts once, a bad master chain sample once per channel. Both counters start from 0 with each playback, so `restart_stream()` resets them.

### Broken voices and values

A filter pushed past its stable range, for example the low-pass of the `bass` preset with a cutoff of 16000 Hz, grows without limit. Each voice is checked before it is mixed:

- NaN and infinite samples become silence, and the voice's oscillators and effects are reset.
- A sample above 100,000,000 (+160 dBFS), at the end of the voice's effect chain or between two of its effects, means the voice has run away. The whole block becomes silence and the voice stays muted until its next note. NaN or infinity between two effects silences the block as well. If the climb had already reached the master chain, the master effects are cleared, which also cuts the tails of other notes.
- A new note on a voice whose effect was putting out more than 1,000 times (+60 dB) the loudest input it had been given (a ringing echo does not count against it) starts with that voice's effects cleared, so a stolen voice does not carry a climb into the next note.
- A voice that keeps producing NaN or infinite samples (about 35 ms of blocks, with less than a second of clean output between them) is muted the same way.

A muted note still ends and frees its voice as usual. Stable patches stay far below the limit: a filter with a +24 dB shelf peaks around 250.

**A runaway is only caught once it reaches the limit, and until then it can be at full scale for a long time.** How long depends on how unstable the filter is at that setting. For a `NotchFilter` at 440 Hz it is about 2 seconds. Close to the edge of stability the climb is much slower: at 600 Hz the note is muted after about 30 seconds, and at 300 Hz after about 44 seconds, having been above -1 dBFS for 14 and 31 of them. Other settings can be slower still.

The master chain is checked in the same way. NaN or infinite samples reset it. A runaway, or bad samples that keep coming, also leave the chain out: the voices play without the master effects until nothing is playing, a voice that ran away is muted (which also clears the chain), or a new configuration is applied. `AudioSynthPlayer.is_master_chain_bypassed()` returns `true` meanwhile.

Calls that send a value to the audio thread (`set_parameter`, `schedule_parameter`, `schedule_note` and its controls, `schedule_gain_ramp`, `play_note_on_context`) refuse NaN and infinity with a warning, and the previous value stays.

`SynthOfflineRenderer.render_note_stereo()` applies `headroom_db` and `soft_clip` but never hard clamps, so peaks above 1.0 show you a sound that would clip.

The synth also switches denormal numbers off while it mixes, so that long delay and reverb tails decay to exact silence.

How long a voice stays in the mix to ring out its effects is described under [When a Note Ends](modulation.md#when-a-note-ends).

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

The delays read whole samples while the delay time holds still and interpolate between samples while it is swept, so a sweep doesn't step.

Filtered Delay and Tape Delay send each echo through a low-pass and a high-pass, and their echoes die away at every feedback setting. Filtered Delay's `resonance` boosts and soft clips the echoes you hear but not what is fed back.

Reverse Delay records segments of `delay_time` and plays each one backwards while it records the next, so an echo comes up to two segments after its input. `crossfade` is the share of a segment over which it overlaps the one before (at least 2 ms). A new `delay_time` applies from the next segment.

Multi-Tap Delay keeps at most 5 seconds of signal: a tap set later than that (long base delay, wide spread and many taps together) sounds at 5 seconds. The taps are fed back together. Where `feedback` times the sum of the tap levels passes 0.8, the loop gain is compressed to stay below 0.95, so the echoes always die away.

### Modulation Effects

- Chorus: Two or three slowly swept copies of the signal (rate, depth, delay, mix, voices, stereo phase)
- Flanger: A swept delay of 0.1 to 10 ms with feedback (rate, depth, delay, feedback, mix, stereo phase)
- Phaser: 4 to 12 swept all-pass stages with feedback (rate, depth, center frequency, feedback, mix, stages, stereo phase)

Put the chorus on the `master_effect_chain`. In a per-voice chain every voice runs its own copy, which is costly.

All three are stereo on the master chain, where the stereo phase offsets the sweep of the right channel (in cycles of the LFO), and mono on a voice. Changes of their parameters are smoothed, so they don't click.

Delay, depth and the chorus delay are in seconds; the flanger depth is the share of the range from its delay up to 10 ms that is swept, and a phaser depth of 1 sweeps two octaves either side of the center frequency. High flanger or phaser feedback makes the resonances much louder than the input.

### Distortion

- Clip Distortion: Hard/soft clipping distortion
- Waveshaper Distortion: Custom waveshaping
- Foldback Distortion: Signal folding distortion
- Bitcrush Distortion: Bit depth and sample rate reduction

Overdrive Distortion's `tone` opens a low-pass from 1 kHz (0, dark) to 16 kHz (1, bright).

The bitcrusher's `bit_depth` goes from 1 bit (0) to 16 bits (1). Its `sample_rate` sets the rate the signal is resampled to, `750 * 64^sample_rate` Hz, whatever the mix rate: 750 Hz at 0, 6 kHz at 0.5 (the default), about 32 kHz at 0.9. At 1 nothing is held.

### Spatial

> The reverb effect is currently disabled due to CPU performance.

- ~~Reverb: Room simulation with adjustable parameters~~

Where `Reverb` is used, `pre_delay` (0 to 0.1 s) holds back the late reverb by that long, after the early reflections that feed it. At 0 the dry signal feeds the late reverb directly.

## Using Effects

The effect chain is an array of modulated effects wrapped in a resource.

This is to allow saving and loading of effect chain presets.

![image](./assets/img/effect_chain.png)

The effects in the array are applied in the order that they are.

Beware of very long delay tails as these are very computationally taxing.

If you require a sound with a long delay tail make sure you use the Godot delay audio effects instead of the modulated one.
