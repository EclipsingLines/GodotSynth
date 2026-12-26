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

## Changing effects while they play

`schedule_parameter` changes an effect's parameter at an exact audio frame, and `schedule_parameter_ramp` glides to the new value, which is what a sweep needs. `fx<i>.<param>` names effect `<i>` of the voice chain and `master.fx<i>.<param>` effect `<i>` of the master chain:

```gdscript
var now := synth.get_mixed_frames()
synth.schedule_parameter_ramp("fx0.cutoff", 6000.0, now, 44100)     # each voice's filter
synth.schedule_parameter_ramp("master.fx0.mix", 0.8, now, 22050)    # the shared reverb
```

A master effect without stereo processing runs as two copies, left and right, which change on the same frame. Changes that are waiting for a master chain are dropped when the chain is replaced (see [Exchanging the master effects](#exchanging-the-master-effects)). A change that makes a master echo longer also lengthens how long the chain is heard after the last note.

## Exchanging the master effects

The master effects can change while the music plays: the hero walks into a cave, dives under water, a menu opens. `crossfade_master_effects(chain, seconds)` moves from the chain in use to another one, `null` meaning none. The voice mix is faded from the old chain to the new one, and the old one then rings out, so a reverb tail or an echo is not cut off.

Put this script on a `Node` and press the accept key (Enter or Space) to walk in and out of the cave:

```gdscript
extends Node

var synth := AudioSynthPlayer.new()
var cave := EffectChain.new()
var inside := false

func _ready() -> void:
	var sound := VASynthConfiguration.new()
	sound.set_preset(BassPreset.new())
	synth.configuration = sound
	add_child(synth)

	var reverb := Reverb.new()
	reverb.get_parameter("room_size").base_value = 0.9
	reverb.get_parameter("mix").base_value = 0.5
	cave.add_effect(reverb)

	var timer := Timer.new()
	timer.wait_time = 0.5
	timer.autostart = true
	timer.timeout.connect(_step)
	add_child(timer)

func _step() -> void:
	var now := synth.get_mixed_frames()
	synth.schedule_note(48, 0.8, now, now + 4410)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		inside = not inside
		synth.crossfade_master_effects(cave if inside else null, 1.5)
```

To change on an exact frame, on a beat for instance, use `schedule_master_effects(chain, frame, fade_frames)`; `SynthOfflineMixer.schedule_master_effects(track, chain, frame, fade_frames)` does the same offline. `get_master_effects()` returns the chain asked for last.

**What the configuration says.** Neither call changes `configuration.master_effect_chain`: the configuration may be shared by several players. The chain you give is this player's until a configuration is assigned to it (the same one again counts), and `restart_stream()` keeps it. `set_parameter("master.fx0.<param>", ...)` then writes into the chain you gave, as it otherwise writes into the configuration's.

**How a change sounds.**

- A change that asks for no time, assigning another configuration included, fades over 8 ms, so that it cannot click.
- A change is made at once before the first note, and once the last voice has been gone for a moment (about 50 ms) and its tail is over. A voice that plays counts even while it is silent, in a gap of a gated note or between echoes, and the change fades.
- The outgoing chain gets no new input once the fade is over, and rings out for its tail, at most 12 seconds. An echo that would take longer fades out over the last 2 seconds of that. One at a feedback of 1.0 or above (only with a raised `mod_max`) never dies away and reports a tail of just 10 delay times, after which it has been faded out: 0.5 s at a delay of 0.05 s, 2 s at 0.2 s.
- Two chains can ring out at a time. A third change fades the oldest out over 5 ms first.
- `master.fx<i>.<param>` names the new chain from the moment the change takes effect; the outgoing one keeps the values it had. Macros and tempo go on moving both.
- With a scheduled change, ask for the change first and then for what you set on the new chain. Until its frame, `set_parameter` and `has_parameter` mean the chain still in use.
- A macro used only by a chain given to these calls is not one of the configuration's: `set_macro` moves it, `schedule_macro` refuses it. Declare it in the configuration's `macros` to schedule it.
- A change without a frame (a crossfade, or assigning a configuration) cancels the changes still scheduled. `restart_stream()` before a scheduled frame starts with that chain at once.
- While a change is under way and until the old chain is silent, the player runs both chains, so two reverbs cost twice as much.

**When a bus effect is better.** A `CuePlayer` has a player of its own for each instrument and state, so a chain exchanged on one of them changes only that instrument. For the sound of a whole room over all the music and the sound effects, put Godot's `AudioEffectReverb` or `AudioEffectLowPassFilter` on an audio bus and fade it there: it is one effect instead of one per player, and much cheaper. To change one instrument of a cue, call `crossfade_master_effects()` on its entry in `CuePlayer.players`, and again when a change of cue makes new players.

## The same sound offline

`SynthOfflineMixer` gives the same samples for the same calls, however the frames are divided over `render()` calls, and `SynthOfflineRenderer` does for every `block_size`. A scheduled event that changes nothing does not change them either. What the mix decides once per block (a modulated pitch, when a master tail is over), it decides on every 512th sample from the first. A change of a note's own pitch settings is read at once.

```gdscript
var sound := load("res://addons/godot_synth/presets/synth/lead_synth.tres") as SynthConfiguration
var takes: Array[PackedVector2Array] = []
for block: int in [44100, 77]:
	var mixer := SynthOfflineMixer.new()
	mixer.init(44100)
	mixer.schedule_note(mixer.add_track(sound), 60.0, 0.8, 100, 20000)
	var out := PackedVector2Array()
	while out.size() < 44100:
		out.append_array(mixer.render(mini(block, 44100 - out.size())))
	takes.append(out)
print(takes[0] == takes[1]) # true
```

What does differ:

- **Noise** comes from one random sequence for the whole program, so no two renders share it. A note with a [`seed`](modulation.html) control repeats its noise.
- **A sound that runs away** or produces NaN is silenced a block at a time.
- **A moved schedule.** The same notes some samples later can differ slightly, as a pitch sweep is read on the 512-sample grid.
- **Live only:** a change of a player's `pitch_scale`, doppler and the [load limit](performance.html#set-a-limit) follow the blocks the audio server asks for.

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

An effect pushed into growth, for example a delay whose `feedback` range was raised past 1, grows without limit. Each voice is checked before it is mixed:

- NaN and infinite samples become silence, and the voice's oscillators and effects are reset.
- A sample above 100,000,000 (+160 dBFS), at the end of the voice's effect chain or between two of its effects, means the voice has run away. The whole block becomes silence and the voice stays muted until its next note. NaN or infinity between two effects silences the block as well. If the climb had already reached the master chain, the master effects are cleared, which also cuts the tails of other notes.
- A new note on a voice whose effect was putting out more than 1,000 times (+60 dB) the loudest input it had been given (a ringing echo does not count against it) starts with that voice's effects cleared, so a stolen voice does not carry a climb into the next note.
- A voice that keeps producing NaN or infinite samples (about 35 ms of blocks, with less than a second of clean output between them) is muted the same way.

A muted note still ends and frees its voice as usual. Stable patches stay far below the limit: a filter with a +24 dB shelf peaks around 16, three in a row around 4,000.

**A runaway is only caught once it reaches the limit, and until then it can be at full scale for a long time.** How long depends on how fast it grows. A `DelayEffect` with a 10 ms delay and a feedback of 1.1 climbs about 80 dB a second and is muted after about 2 seconds. Close to the edge of stability the climb is much slower: at 1.01 it takes about 20 seconds, most of them above full scale. The filters are stable over their whole parameter range.

The master chain is checked in the same way. NaN or infinite samples reset it. A runaway, or bad samples that keep coming, also leave the chain out: the voices play without the master effects until nothing is playing, a voice that ran away is muted (which also clears the chain), or a new configuration is applied. `AudioSynthPlayer.is_master_chain_bypassed()` returns `true` meanwhile.

Calls that send a value to the audio thread (`set_parameter`, `schedule_parameter`, `schedule_parameter_ramp`, `schedule_note` and its controls, `schedule_gain_ramp`, `play_note_on_context`) refuse NaN and infinity with a warning, and the previous value stays.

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
- Steiner-Parker Filter: resonant low-pass with a drive stage
- Shelf Filter: low or high shelf (`set_low_shelf()`, `set_high_shelf()`)

#### Filter parameters

`cutoff` is in Hz, from 20 to 20,000, and never goes above 0.49 of the sample rate. All filters stay stable while their parameters are modulated. A parameter that jumps during a note is followed over about half a millisecond, so it does not click. A new note takes its settings at once, which can step if the filter is still ringing from the note before.

`resonance` runs from 0 to 1. What it sets depends on the filter:

| Filter | Resonance sets | 0 | 0.5 | 1 | Self-oscillation |
|--------|----------------|---|-----|---|------------------|
| Low, high, band pass, Steiner-Parker | Q = 0.707 + 10 r | Q 0.707 (flat) | Q 5.7 | Q 10.7 | never |
| Notch | Q = (1 + 9 r) / (2 bandwidth) | Q 1 | Q 5.5 | Q 10 | never |
| Shelf | Q = 0.707 + 3.293 r | Q 0.707 | Q 2.35 | Q 4 | never |
| MS20 | 1/Q = 1.414 (1 - r / 0.95) | Q 0.707 | Q 1.5 | oscillates | from r = 0.95 |
| Moog | ladder feedback k = 4.2 r | -12 dB at cutoff | +4 dB at cutoff | oscillates | from r = 0.952 |

The Q values in the notch column are for the default `bandwidth` of 0.5.

- For the low, high and band pass, MS20 and Steiner-Parker filters the gain at the cutoff is Q. Low and high pass keep a passband level of 1. The band pass peaks at Q, so it is 3 dB down at its center with no resonance and 20 dB up at full resonance.
- The notch is silent at the cutoff and at level 1 away from it. More `bandwidth` makes it wider, more `resonance` narrower.
- A shelf sits at `gain` dB (-24 to +24) on one side, at 0 dB on the other, and at half of it at the cutoff. Q above 0.707 adds a bump and a dip around the step.
- A self-oscillating MS20 or Moog filter is held by a soft clipper, at about 0.4 (MS20, up to 0.6 at high cutoffs) and 0.2 (Moog) peak at full resonance. It starts from any input, at about the cutoff frequency.
- The Moog filter's passband stays at 1 at every resonance. Its peak sits slightly under the cutoff at medium resonance (4% under at 0.8). `oversampling` (1 to 4) lowers the aliasing of a driven filter and costs some level above about a quarter of the sample rate.
- The formant filter only uses `vowel_position` (0 to 4: A, E, I, O, U).

#### Key tracking

Every filter with a cutoff has `key_tracking` (0 to 1, default 0). At 1 the cutoff moves an octave for every octave from note 60, so a patch is equally bright over the whole keyboard: the `cutoff` you set is the one heard on note 60. It follows the pitch the voice sounds, glide included. In a master chain there is no note, and it does nothing.

### String resonator

`SynthStringResonator` turns the oscillator into the exciter of a string tuned to the note. A short burst makes a pluck or a mallet, a held tone a bowed sound. Put it in the sound's own `effect_chain`; this scene script plays a pluck:

```gdscript
extends Node

func _ready() -> void:
    var burst := ADSR.new()
    burst.attack = 0.001
    burst.decay = 0.004
    burst.sustain_level = 0.0
    var amplitude := ModulatedParameter.new()
    amplitude.mod_max = 0.6
    amplitude.mod_amount = 1.0
    amplitude.mod_type = 2 # Absolute
    amplitude.source = burst

    var sound := VASynthConfiguration.new()
    sound.bottom_waveform = 7 # Noise
    sound.middle_waveform = 7
    sound.top_waveform = 7
    sound.amplitude_modulation = amplitude

    var string := SynthStringResonator.new()
    string.decay = 3.0
    string.damping = 0.3
    string.position = 0.18
    var chain := EffectChain.new()
    chain.add_effect(string)
    sound.effect_chain = chain

    var synth := AudioSynthPlayer.new()
    synth.configuration = sound
    add_child(synth)
    for note in [45, 52, 57, 61]:
        synth.get_context().note_on(note, 0.9)
        await get_tree().create_timer(0.25).timeout
```

| Parameter | Range | Default | What it does |
|-----------|-------|---------|--------------|
| `decay` | 0.05 to 20 s | 2 | Time for the fundamental to fall 60 dB, the same on every note |
| `damping` | 0 to 1 | 0.3 | How much faster the treble dies |
| `transpose` | -24 to 24 | 0 | Semitones from the note |
| `fine` | -100 to 100 | 0 | Cents |
| `position` | 0 to 0.5 | 0 | Pick position: notches harmonics; 0 is off |
| `mix` | 0 to 1 | 1 | Oscillator against string |

- The string follows glide, pitch modulation and `pitch_scale`. A legato note moves the ringing string; any other new note on a voice starts a new one.
- A note off does not damp the string. It rings for `decay`, and the voice is busy that long, so long decays need more polyphony.
- A held input at the resonance is faded out as the string nears full scale, so it cannot run away.
- In a master chain it is a fixed resonator at note 60, tuned with `transpose`.
- The exciter decides the level. A held input can reach a few dB over full scale on a high note with a long decay. With `damping` 0 a loud exciter gets harsh on high notes: for a pure tone, turn the exciter down or the damping up. A burst of fixed length gives high notes more periods, so they come out louder; a low-pass before the string evens that out, as in the `plucked_string` preset.

### Delay Effects

- Simple Delay: Basic delay line
- Ping Pong Delay: Alternating left/right delay
- Filtered Delay: Delay with filtering
- Multi-Tap Delay: Multiple delay taps
- Tape Delay: Tape-style delay with wow and flutter

`DelayEffect`, `PingPongDelay` and `TapeDelay` can echo in beats of the music: set `delay_beats` (0.75 is a dotted eighth), and the echo follows the tempo of the player. See [In Time With the Music](modulation.md#in-time-with-the-music). The other delays keep to their time in seconds.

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

- Reverb: Room simulation with adjustable parameters. It is expensive, so put it on the `master_effect_chain`.

Its `pre_delay` (0 to 0.1 s) holds back the late reverb by that long, after the early reflections that feed it. At 0 the dry signal feeds the late reverb directly.

## Bypass an effect

Every effect has `enabled` (default `true`). An effect that is off is passed over: the sound is the same as without it, and it adds no tail. It keeps its place in the chain, so `fx<i>.<param>` still counts it and your controls do not move to another effect. Setting a parameter of a disabled effect does no harm.

```gdscript
var synth := AudioSynthPlayer.new()
add_child(synth)
var sound := VASynthConfiguration.new()
sound.set_preset(BassPreset.new())
synth.configuration = sound

# Hear the bass without its distortion, the second effect of the preset.
sound.effect_chain.effects[1].enabled = false
synth.configuration = sound  # a player takes the change when it gets the sound
var now := synth.get_mixed_frames()
synth.schedule_note(36, 1.0, now, now + 44100)
```

There is no `schedule_parameter` for `enabled`. To fade an effect in time, ramp its `mix` where it has one.

## The effect rack in the inspector

With the plugin enabled, the `effects` of an `EffectChain` show as a rack: one card for each effect, in the order the signal goes through them.

- The checkbox bypasses the effect.
- Drag a card by `≡`, or use the arrows, to move it. In a narrow inspector the arrows are only in the menu. The menu `⋮` has Move up, Move down, Duplicate, Reset to defaults, Remove and Open in inspector. Click the name to fold a card.
- Each parameter has a slider over its range, logarithmic for wide ones such as `cutoff`, and a number. `~ADSR` (or `~LFO` and so on) marks a parameter with a modulation source. Edit sources, and ranges, under **Open in inspector**.
- **Add effect** lists the effects by kind. Reverb is expensive: put it on `master_effect_chain`.

Every change can be undone, and a drag of a slider or a number is one step. Moving or removing an effect changes the `fx<i>` of the effects behind it, so check the controls in your cues and scripts afterwards. A bypass does not.

A source on an effect's parameter shows on its card as `~LFO`. To see all of them at once, and to add or change one, use the [Modulation section](modulation.md#the-modulation-section) of the sound.

## Using Effects

The effect chain is an array of modulated effects wrapped in a resource.

This is to allow saving and loading of effect chain presets.

![image](./assets/img/effect_chain.png)

The effects in the array are applied in the order that they are.

Beware of very long delay tails as these are very computationally taxing.

If you require a sound with a long delay tail make sure you use the Godot delay audio effects instead of the modulated one.
