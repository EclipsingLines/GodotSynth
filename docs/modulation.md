---
layout: custom_default
title: Modulation System
---

# Modulation System

The Godot Synth Engine features a powerful modulation system that allows you to create dynamic and expressive sounds.

## Modulation Sources

- **ADSR Envelopes**: Control how parameters change over time with Attack, Decay, Sustain, and Release stages
![image](assets/img/adsr.png)

- **LFOs**: Low Frequency Oscillators for cyclic modulation
![image](./assets/img/lfo.png)

- **Velocity Tracking**: Modulate parameters based on note velocity (hardcoded to amplitude)
- **Keyboard Tracking**: Modulate parameters based on note position
- **Note Duration**: Modulate parameters based on how long a note has been playing
- **Articulation**: Freely assignable parameter. Articulation 0 to 1 maps to `min_value` to `max_value`, or with `bipolar` 0, 0.5 and 1 give `min_value`, 0 and `max_value`, as for velocity. Values outside 0 to 1 are extrapolated.

## Modulation Types

- **Additive**: Adds the modulation value to the base value
- **Multiplicative**: Multiplies the base value by the modulation value
- **Absolute**: Directly sets the parameter to the modulation value
- **Gate**: On/off control based on modulation threshold

## Using Modulation

![image](assets/img/modulated_parameter.png)

Expanding the modulated parameter allows for control of the modulation source and depth.

The white bar in the visualizer indicates the base value, the blue area represents the modulated region.

## Note Starts

Every note starts its envelopes from the attack stage, including a note that takes over a voice still playing or releasing another one. LFOs and note duration modulation follow the note's own time, so they also begin again with each note. Effect buffers are not cleared, so delay tails keep ringing.

Calling `note_on` again on a context that is already playing retriggers that note; it is not a new note, and a sustaining envelope stays in sustain.
