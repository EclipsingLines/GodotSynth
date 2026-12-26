---
layout: custom_default
title: Modulation System
---

# Modulation System

The Godot Synth Engine features a powerful modulation system that allows you to create dynamic and expressive sounds.

## Modulation Sources

- **ADSR Envelopes**: Control how parameters change over time with Attack, Decay, Sustain, and Release stages
![image](assets/img/adsr.png)

- **LFOs**: Low Frequency Oscillators for cyclic modulation, in Hz or [in time with the music](#in-time-with-the-music)
![image](./assets/img/lfo.png)

- **Velocity Tracking**: Modulate parameters based on note velocity (hardcoded to amplitude)
- **Keyboard Tracking**: Modulate parameters based on note position
- **Curve, Steps and Random**: a drawn envelope, a step sequence and random values (see [below](#drawn-envelopes-step-sequences-and-random-values))
- **Note Duration**: Modulate parameters based on how long a note has been playing
- **Level**: the loudness of the synth's own sound (see [Following the level](#following-the-level))
- **Macro**: a value the game sets by name, shared by all notes and the master effects (see [Macros](#macros))
- **Articulation**: Freely assignable parameter. Articulation 0 to 1 maps to `min_value` to `max_value`, or with `bipolar` 0, 0.5 and 1 give `min_value`, 0 and `max_value`, as for velocity. Values outside 0 to 1 are extrapolated.
- **Expression**: a value each note is given [while it sounds](#shaping-one-note-while-it-sounds), with the same mapping (`SynthExpressionModSource`)

## Modulation Types

- **Additive**: Adds the modulation value to the base value
- **Multiplicative**: Multiplies the base value by the modulation value
- **Absolute**: Directly sets the parameter to the modulation value
- **Gate**: On/off control based on modulation threshold

## Using Modulation

![image](assets/img/modulated_parameter.png)

Expanding the modulated parameter allows for control of the modulation source and depth.

The white bar in the visualizer indicates the base value, the blue area represents the modulated region.

## The Modulation Section

With the editor plugin enabled, every `SynthConfiguration` in the inspector has a **Modulation** section under the play strip. It answers "what moves in this sound?": one row for each parameter that has a source, grouped as the signal goes (the sound itself, voice effects, master effects).

- A row reads *source* → *parameter*, with the modulation type, an **Invert** switch and the amount. The bar under the slider is the parameter's whole range: the coloured part is what the source moves it over, the white mark is the base value.
- **Add modulation**: pick a source, then a parameter that has none. It starts with settings you can hear.
  - A source that goes both ways, such as an LFO, moves around the base value and stays inside the limits. Where the base value sits at a limit, **Invert** turns the swing to one side.
  - An envelope or velocity on the amplitude shapes it from silence up to the old base value (type Absolute). Level, macro, key tracking and random take from the loudness instead, so the sound never falls silent for good. Level and macro are not offered on an amplitude whose base value is 0.
- Click a source, or use the **⋮** menu, to edit its own settings (times, rate, steps) in the inspector. The menu also opens the parameter, copies the source to another parameter, and removes it.
- Drag a source onto another row, or onto one of the names that appear while you drag, to put an independent copy there. A row that had a source keeps its amount and type, except where that could silence the sound (a level or macro under an Absolute amplitude): then it gets the settings of an added one.
- **shared** means that two parameters use one source object, so an edit changes both. Each voice still has its own copy for each parameter. A row also names a file when the effect or the source is saved in another file and other sounds may use it; the menus say so before the change.
- Every change is one undo step. The section stores nothing in the sound.

So for "make the filter follow an envelope": add a filter to `effect_chain`, then **Add modulation > Envelope > Cutoff**. In a script the same is:

```gdscript
extends Node

func _ready() -> void:
	var envelope := ADSR.new()
	envelope.attack = 0.01
	envelope.decay = 0.25
	envelope.sustain_level = 0.2

	var filter := LowPassFilter.new()
	var cutoff := filter.cutoff_parameter
	cutoff.base_value = 600.0
	cutoff.source = envelope
	cutoff.mod_amount = 1800.0    # up to 2400 Hz at the top of the envelope
	var chain := EffectChain.new()
	chain.add_effect(filter)

	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3     # Saw
	sound.middle_waveform = 3
	sound.top_waveform = 3
	sound.effect_chain = chain

	var synth := AudioSynthPlayer.new()
	synth.configuration = sound
	add_child(synth)
	synth.play_note_on_context(synth.get_context(), 45, 1.0)
```

What the section leaves out:

- The master chain plays no notes, so envelopes, velocity, key tracking, note time, articulation and expression are not offered there.
- Settings that would do nothing are not offered: the gain of a low, high or band pass filter, the settings the resonator's other mode uses, grain settings of a sample that is not granular, and, for sources that change under a note, settings read when it starts. Some settings of a drum are not used by every model.
- **Macro** is offered once the sound has a `SynthMacro` in `macros`. It moves nothing while the macro is 0.
- The volume and pan of layers and drum kit pieces take no source. A layered sound or a kit lists the sounds inside with their number of modulations; click one to open it.
- A virtual analog sound's unison and oscillator B settings appear once they are set to something other than their default.
- The engine's own response of the loudness to velocity is not a modulation and has no row.

## Changing a Modulation While It Plays

`set_parameter`, `schedule_parameter`, `schedule_parameter_ramp`, `has_parameter` and the controls of `schedule_note` (on a player and on `SynthOfflineMixer`) take names that reach inside a parameter:

| Name | What it sets | Example |
|---|---|---|
| `<parameter>` | The base value | `pulse_width`, `fx0.cutoff` |
| `<parameter>.amount` | `mod_amount`, how far the source moves it | `pitch.amount` |
| `<parameter>.source.<field>` | A field of its modulation source | `amplitude.source.release`, `fx0.cutoff.source.rate` |
| `<parameter>.note` | The base value, for one note only when it is a note's control | `decay.note` |
| `pan` | Where the voice is: 0 left, 0.5 centre, 1 right | `pan` |

`master.fx<i>.<param>` takes `.amount` and `.source.<field>` too.

| Source | Fields | When a change is heard |
|---|---|---|
| `ADSR` | `attack`, `decay`, `release` (seconds), `sustain` (0 to 1), `ring` (seconds) | At once. A running stage keeps the part it has covered and takes the new time for the rest, so the level does not jump. The sustain level moves over 5 ms. `ring` is the decay time of a note that finishes attack and decay even if it is released before. |
| `LFO` | `rate` (Hz), `amplitude`, `phase_offset`, `pulse_width` | At once. A new rate keeps the wave where it is. The others move the wave's value at once, so use a ramp to glide. |
| Note duration | `attack_time`, `max_time` (seconds), `min_value`, `max_value` | The times at the next note, the values at once. Not the times on the master chain, which starts no notes. |
| Keyboard tracking | `note_range`, `min_value`, `max_value` | At once |
| Velocity, articulation, expression | `min_value`, `max_value` | At once |
| Curve | `duration` (seconds) | At once. The curve keeps its place and runs on at the new speed. |
| Steps | `rate` (steps per second), `glide` (0 to 1) | At once. A new rate keeps the sequence where it is. |
| Random | `rate` (values per second), `min_value`, `max_value` | At once. A new rate keeps its place. Rate 0 holds the value it is at. |

`set_parameter("<param>.source.ring", seconds)` also turns ring on in the configuration's `ADSR`, which has no property for it: it does not show in the inspector, it is not saved, and a later `...source.decay` does not turn it off.

One `ADSR` shared by two parameters is one resource in the configuration, but each playing voice has a copy per parameter. So `set_parameter("waveform.source.sustain", 1.0)` also changes the amplitude's sustain in the configuration, while playing voices change only the one named, and the two differ until the voices are rebuilt.

An `amount` and a base value change at once. Under a sounding note a large step of the amplitude can click: use `schedule_parameter_ramp`. Without voice effects, a release longer than 5 seconds is cut at 5.

**Whose value it is.** A note's control with `.amount`, `.source.<field>`, `.note` or the name `pan` lasts for that note: the next note on the voice has the shared value again, also when the voice is taken from a note that still sounds. A change for all voices (`set_parameter`, `schedule_parameter` or the start of a ramp) takes over from a note's own value. A control with a plain parameter name keeps what it always did: it stays on the voice until it is set again. None of these changes the configuration, except `set_parameter`, which keeps the value there as it does a base value (not `pan`, which the configuration has no place for).

An unknown name is refused with a warning that says what is missing.

## Following the level

A `SynthLevelModSource` moves a parameter with the loudness of the synth it belongs to: an auto-wah, a drive that opens with the level, a reverb that ducks. Put it on a parameter of the engine, a voice effect or a master effect. An auto-wah, pasted into the script of a `Node`:

```gdscript
extends Node

func _ready() -> void:
	var wah := SynthLevelModSource.new()
	wah.attack_ms = 5.0
	wah.release_ms = 120.0
	wah.sensitivity = 4.0          # a level of 0.25 opens the filter all the way

	var filter := LowPassFilter.new()
	filter.resonance_base_value = 0.7
	var cutoff := filter.cutoff_parameter
	cutoff.base_value = 250.0      # closed, in silence
	cutoff.source = wah
	cutoff.mod_amount = 3000.0     # 3250 Hz at full level
	var chain := EffectChain.new()
	chain.add_effect(filter)

	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3   # Saw
	sound.middle_waveform = 3
	sound.top_waveform = 3
	sound.effect_chain = chain

	var synth := AudioSynthPlayer.new()
	synth.configuration = sound
	add_child(synth)
	for note: int in [40, 43, 45, 47]:
		var context := synth.get_context()
		context.note_on(note, 1.0)
		await get_tree().create_timer(0.4).timeout
		context.note_off(context.get_absolute_time())
		await get_tree().create_timer(0.1).timeout
```

It gives `min_value + (max_value - min_value) * clamp(level * sensitivity, 0, 1)`. `follow` chooses the RMS level, the peak, or the low, mid or high band.

- The level is that of all the voices of this player together, before the master chain and the output stage. Gain ramps, such as a cue's fades, do not change the timbre, and another player is never heard.
- A voice effect that raises the level it follows is a feedback loop; `max_value` bounds it.
- It reads the level of 512 to 543 frames ago: about 12 ms at 44.1 kHz, 5 ms at 96 kHz, 23 ms at 22.05 kHz. That is what makes it sound the same live, in `SynthOfflineMixer` and for every block size. In an inspector preview it reads `min_value`.
- A low note can read above its RMS: the level is averaged over about 10 ms and rises at once, so a 30 Hz sine reads up to a third higher. From 200 Hz up it is close.
- A synth holds 32 different settings of `follow`, `attack_ms` and `release_ms` since its stream started; `play()`, `restart_stream()` or a `configuration` assigned while stopped start over.
- For a reverb that ducks, set `min_value = 1.0` and `max_value = 0.0` on the source of its mix.

## Macros

A game has a value, such as danger, speed or depth, that should open a filter, raise the drive and lengthen the reverb at once. Give each of those parameters a `SynthMacroModSource` with the same macro name, set how far each moves with its `mod_amount`, and call one method:

```gdscript
player.set_macro("danger", 0.7) # 0 to 1; every frame is fine
```

This script is a whole example. Put it on a `Node` in an empty scene and run it: a held pad gets brighter, rougher and more distant as `danger` rises and falls.

```gdscript
extends Node

var player := AudioSynthPlayer.new()
var time := 0.0

func _ready() -> void:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3 # Saw
	sound.middle_waveform = 3
	sound.top_waveform = 3

	var danger := SynthMacro.new()
	danger.name = "danger"
	danger.smoothing_ms = 40.0
	sound.macros = [danger] as Array[SynthMacro]

	var filter := LowPassFilter.new()
	follow(filter.cutoff_parameter, 400.0, 3600.0) # 400 Hz, at 1 4000 Hz
	var drive := OverdriveDistortion.new()
	follow(drive.get_parameter("drive"), 0.1, 0.7)
	var voice_effects := EffectChain.new()
	voice_effects.add_effect(drive)
	voice_effects.add_effect(filter)
	sound.effect_chain = voice_effects

	var reverb := Reverb.new()
	follow(reverb.room_size_parameter, 0.2, 0.7)
	follow(reverb.mix_parameter, 0.1, 0.35)
	var master_effects := EffectChain.new()
	master_effects.add_effect(reverb)
	sound.master_effect_chain = master_effects

	sound.headroom_db = 6.0
	player.configuration = sound
	add_child(player)
	var note := player.get_context()
	player.play_note_on_context(note, 45, 0.8)

# The parameter is `base` at danger 0 and `base + amount` at danger 1.
func follow(parameter: ModulatedParameter, base: float, amount: float) -> void:
	var source := SynthMacroModSource.new()
	source.macro = "danger"
	parameter.base_value = base
	parameter.mod_amount = amount
	parameter.source = source

func _process(delta: float) -> void:
	time += delta
	player.set_macro("danger", 0.5 - 0.5 * cos(time))
```

In the inspector the same is: add a `SynthMacro` to the configuration's `macros`, pick `SynthMacroModSource` as the source of a parameter, type the macro's name, and set `mod_amount`.

- **The source** gives `min_value + (max_value - min_value) * macro ^ curve`. `min_value` above `max_value` turns it round. With modulation type Additive (the default) the parameter is `base_value + source * mod_amount`, within `mod_min` and `mod_max`.
- **The list** on the configuration gives each macro its `default_value` and `smoothing_ms`, at most 16 macros. A source may name a macro that is not listed: it starts at 0 with 20 ms of smoothing.
- **Smoothing.** A change glides to its target in a straight line over `smoothing_ms`, in steps of 16 frames. Sounding notes and master effects follow. When nothing is sounding, the next note starts at the value without a glide. A ramp that was asked for (`schedule_parameter_ramp`, or a cue bind after its first value) is different: it runs its length also in silence and with the first note, and a late one still ends on `frame + ramp_frames`, though it takes the smoothing time at least. A change to the value such a ramp is heading for gets there over the smoothing time, if that is sooner.
- **Per player.** All voices of a player share a value. Two players with one configuration each have their own. The value stays when the stream restarts or the player gets another configuration.
- **On the beat, and offline.** `schedule_macro(name, value, frame)` makes the change at a frame of the audio clock, on `AudioSynthPlayer` and `SynthOfflineMixer` (there with the track first). Of a scheduled and an immediate change the one applied last wins; at the same frame the scheduled one does.
- **As a parameter name.** `macro.<name>` works in `set_parameter`, `schedule_parameter`, `schedule_parameter_ramp` (which glides over `ramp_frames`, or the smoothing time if that is longer), `has_parameter`, note controls (every note shares the macro, so the control sets it for all of them on that note's frame) and [cue catalog targets](cue-language.md#macro-targets).
- **Offline renders without a player** (`SynthOfflineRenderer`) use the defaults.
- **Amplitude.** A macro on the amplitude parameter replaces its envelope, so a released note is faded out in a few milliseconds. To fade a sound that has an envelope, put the macro on an effect's `output_gain`.
- **Some settings are read only when a note starts** (such as the resonator's pick position); a macro on one of them is heard from the next note.
- A source added to a sound reaches a player when the configuration is assigned to it again.

## Drawn Envelopes, Step Sequences and Random Values

| Source | What it gives | Settings |
|---|---|---|
| `SynthCurveModSource` | A `Curve` you draw, played once or in a loop: a "wub", a double hit, a filter that opens in steps | `curve`, `duration` (seconds for the curve's whole x domain), `loop` |
| `SynthStepModSource` | Up to 32 values, one after the other: gated pads, arpeggios on the pitch, power-ups | `steps`, `rate` (steps per second), `glide`, `loop` (on by default) |
| `SynthRandomModSource` | A random value per note, or several per second | `rate` (0: one per note), `smooth`, `min_value`, `max_value`, `seed` |

All three follow the note's own time, so every note starts them again. A source on the master effect chain follows the stream's time: a loop works there, a single pass is over after the first seconds. The value is multiplied by the parameter's `mod_amount` like any other.

**Curve.** The values are the curve's own, also when its x domain or value range is not 0 to 1. After one pass without `loop` the last value stays. Without a curve the source is a line falling from 1 to 0, so a new one is heard. An edit of the curve is heard by the notes that are playing. The curve is read as 1024 straight pieces, so a jump in it takes a 1024th of `duration`.

**Steps.** Without `loop` the last step stays. `glide` is the share at the end of each step that slides to the next value, so the new value is reached on time: 0 jumps, 1 slides all the way. A jump in a volume or a cutoff clicks as much as a square LFO does; a `glide` of 0.05 to 0.2 softens it. A new source has the steps `[1, 0]`. An empty list gives 0, and more than 32 steps are cut with a warning. The pitch of a note without a `seed` control is read every 512 samples, so a step on the pitch starts with the next of those (up to 11.6 ms late at 44.1 kHz).

**Random.** `smooth` draws a soft line through the values instead of holding each one; without it, a jump on a volume clicks. The values come from `seed`, the note and the number of the value, not from a random generator:

- `seed` 0: each note of a player differs from the one before. The same series comes again after a restart, and on another player with the same sound: that is what lets a render (`SynthOfflineMixer`, `SynthOfflineRenderer`) play exactly what the game plays. For different series, give each player its own sound with another `seed` (the next point), or send a `seed` control with the notes (virtual analog and drums). A note sent with a `seed` control repeats by that seed; the resonator takes none.
- `seed` 1 or more: every note has the same values, on every player. Two sources with the same seed and rate move together.

On a mono voice a new note with a new attack has its own values; a legato note that takes over keeps those of the sounding note, so the sound does not jump.

Two sources with `seed` 0 on one note also move together. Give one of them a seed to part them. This source is the repeatable replacement for an LFO with the noise wave.

**After note-off** a curve or a sequence on the amplitude parameter runs on if its own last value is 0 (without `loop`). This looks at the source, not at the resulting volume, so `invert_mod` or a base value do not change the rule: a drum-like hit is played to its end, however short the key press. One that loops or ends above 0 is faded out over 8 ms, and so is a random value. A held note whose one-pass curve or sequence has ended at silence is over, like an ADSR at sustain 0. The 5 second limit below applies. This is the virtual analog engine. The resonator shapes its level with these sources, but ends its notes by its own rules (only an `ADSR` there changes them).

This script uses all three. Put it on a `Node` in an empty scene and run it:

```gdscript
extends Node

var player := AudioSynthPlayer.new()
var wait := 0.0

func _ready() -> void:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3 # Saw
	sound.middle_waveform = 3
	sound.top_waveform = 3

	# A double hit, drawn: it ends at 0, so every note plays it to the end.
	var curve := Curve.new()
	for point: Vector2 in [Vector2(0, 0), Vector2(0.02, 1), Vector2(0.3, 0.1), Vector2(0.4, 0.8), Vector2(1, 0)]:
		curve.add_point(point, 0, 0, Curve.TANGENT_LINEAR, Curve.TANGENT_LINEAR)
	var hit := SynthCurveModSource.new()
	hit.curve = curve
	hit.duration = 0.9
	sound.amplitude_modulation = follow(hit, 0.0, 0.5)

	# An arpeggio in semitones.
	var arpeggio := SynthStepModSource.new()
	arpeggio.steps = PackedFloat32Array([0, 4, 7, 12])
	arpeggio.rate = 12.0
	sound.pitch_modulation = follow(arpeggio, 0.0, 1.0)

	# A filter that opens a different amount on every note.
	var chance := SynthRandomModSource.new()
	chance.min_value = 0.2
	chance.max_value = 1.0
	var filter := LowPassFilter.new()
	filter.cutoff_parameter.base_value = 300.0
	filter.cutoff_parameter.mod_amount = 4000.0
	filter.cutoff_parameter.source = chance
	var effects := EffectChain.new()
	effects.add_effect(filter)
	sound.effect_chain = effects

	player.configuration = sound
	add_child(player)

func follow(source: ModulationSource, base: float, amount: float) -> ModulatedParameter:
	var parameter := ModulatedParameter.new()
	parameter.mod_min = -48.0
	parameter.mod_max = 48.0
	parameter.base_value = base
	parameter.mod_amount = amount
	parameter.source = source
	return parameter

func _process(delta: float) -> void:
	wait -= delta
	if wait <= 0.0:
		wait = 1.0
		var note := player.get_context()
		player.play_note_on_context(note, 45, 0.8)
		note.note_off_deferred()
```

## In Time With the Music

An LFO can last a number of beats in place of a rate in Hz, and a delay can echo after a number of beats. Both follow the tempo of the player, so a wobble bass stays in eighths and an echo stays a dotted eighth when the tempo changes. A beat is a quarter note.

This script is a whole example. Put it on a `Node` in an empty scene and run it: a bass whose filter opens in eighths, with a dotted-eighth echo, speeds up after four seconds.

```gdscript
extends Node

var player := AudioSynthPlayer.new()

func _ready() -> void:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3 # Saw
	sound.middle_waveform = 3
	sound.top_waveform = 3

	var wobble := LFO.new()
	wobble.sync = LFO.SYNC_SONG
	wobble.beats = 0.5 # An eighth
	var filter := LowPassFilter.new()
	filter.cutoff_parameter.base_value = 900.0
	filter.cutoff_parameter.mod_amount = 700.0
	filter.cutoff_parameter.source = wobble

	var echo := DelayEffect.new()
	echo.delay_beats = 0.75 # A dotted eighth
	echo.feedback = 0.35
	echo.mix = 0.3

	var effects := EffectChain.new()
	effects.add_effect(filter)
	effects.add_effect(echo)
	sound.effect_chain = effects
	sound.headroom_db = 6.0

	player.configuration = sound
	player.tempo = 100.0
	add_child(player)
	var note := player.get_context()
	player.play_note_on_context(note, 33, 0.8)
	await get_tree().create_timer(4.0).timeout
	player.tempo = 140.0
```

### LFO

| `sync` | One turn | Phase |
|---|---|---|
| `SYNC_OFF` (default) | `1 / rate` seconds | From the note's start |
| `SYNC_NOTE` | `beats` beats | From the note's start: each note has its own. A legato note goes on from the one before |
| `SYNC_SONG` | `beats` beats | From the position of the music: all notes and the master effects move together |

`beats` goes from 1/32 to 64: 0.5 is an eighth note, 1 a quarter, 4 a bar of 4/4. `phase_offset` still shifts the wave. A tempo change does not make the wave jump. While `sync` is on, `rate` is not used (setting `<param>.source.rate` changes nothing), and `beats` is not a parameter name. Change it on the resource and assign the configuration to the player again: until then the change is not heard, not even by the next note. The same holds for `delay_beats`. Thirds and other whole parts of 1/24 beat are taken as exact, so 0.33333 is a triplet that stays on the grid. In a master chain use `SYNC_SONG`. As for a free LFO, the pitch of a note is read once every 512 samples (about 12 ms), except for a note with a `seed`.

### Delays

`delay_beats` on `DelayEffect`, `PingPongDelay` and `TapeDelay` gives the time in beats; 0 (the default) uses `delay_time`.

- A modulation source on `delay_time` still moves the time: what it adds to the base value is added to the synced time.
- A time over 4 seconds is halved until it fits, so it stays on the grid: 8 beats at 60 BPM echo after 4 beats.
- A tempo change crossfades to the new time over 30 ms.
- The second line of a `PingPongDelay` is longer by its `offset`: set 0 for both echoes on the grid.
- A synced delay keeps a longer line, about 1 MB per delay and voice (2 to 3 MB for ping-pong).

### Tempo and position

`AudioSynthPlayer.tempo` is in BPM, 1 to 1000, 120 by default. A change keeps the position of the music. Beat 0 is the first frame of the stream, so `play()` and `restart_stream()` start the count again. To line it up with something else, say where the music is at a frame of the audio clock:

```gdscript
# From `frame` on the tempo is 128 BPM, and the music is at beat 16 there.
player.schedule_tempo(128.0, frame, 16.0)
```

`SynthOfflineMixer.schedule_tempo(bpm, frame, beat)` does the same for every track, and `SynthOfflineRenderer` takes a tempo as its last argument. `SynthSfxRecipe.bake()` renders at 120 BPM.

A [cue](cue-language.md) needs no code: `CuePlayer` gives its `tempo` and position to its players (also those of `play_quantized`), `set_tempo()` changes it at the next bar, and `cue_render` does the same. An instrument with a synced LFO or delay, saved as `res://wobble.tres` and listed in a [catalog](cue-language.md) as a `config`, plays in time:

```gdscript
extends Node

func _ready() -> void:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3
	sound.middle_waveform = 3
	sound.top_waveform = 3
	var wobble := LFO.new()
	wobble.sync = LFO.SYNC_SONG
	wobble.beats = 0.5
	var filter := LowPassFilter.new()
	filter.cutoff_parameter.base_value = 900.0
	filter.cutoff_parameter.mod_amount = 700.0
	filter.cutoff_parameter.source = wobble
	var effects := EffectChain.new()
	effects.add_effect(filter)
	sound.effect_chain = effects
	ResourceSaver.save(sound, "res://wobble.tres")

	var cue := CuePlayer.new()
	cue.catalog = CueCatalog.from_dict({"version": 1, "instruments": {
		"wobble": {"config": "res://wobble.tres", "polyphony": 2},
	}})
	add_child(cue)
	cue.load_source("tempo 90\nstate a:\n  note(\"a1 a1 e2 g1\").s(\"wobble\")\n")
	cue.play()
	await get_tree().create_timer(5.0).timeout
	cue.set_tempo(130.0) # At the next bar
```

A `SynthTransport` of your own tells its players the tempo too, with `beats_per_cycle` beats to a cycle (4 by default, 0 to leave their tempo alone). A tempo outside 1 to 1000 BPM is not passed on, and a stopped player is not started for it.

## Shaping One Note While It Sounds

`set_parameter()` and its scheduled forms reach every voice of a player. To move **one** note while the others go on, send it to the note:

- **Pitch bend**, in semitones (0 by default, held within -48 to 48).
- **Four expression values.** Slot 0 is the [articulation](#modulation-sources) (1 by default). Slots 1 to 3 are free and 0 by default. A `SynthExpressionModSource` on any parameter reads one of them (`slot`, with `min_value`, `max_value` and `bipolar` as for velocity). With `bipolar` it is a value of 0.5 that gives 0, so a slot at its start gives `min_value`.

```gdscript
# Two held notes. Only the upper one slides up and opens.
var opening := SynthExpressionModSource.new()
opening.slot = 1

var filter := LowPassFilter.new()
var cutoff := filter.cutoff_parameter
cutoff.base_value = 500.0
cutoff.source = opening
cutoff.mod_amount = 6000.0    # up to 6500 Hz when slot 1 is 1
var chain := EffectChain.new()
chain.add_effect(filter)

var sound := VASynthConfiguration.new()
sound.bottom_waveform = 3     # Saw
sound.middle_waveform = 3
sound.top_waveform = 3
sound.effect_chain = chain

var synth := AudioSynthPlayer.new()
synth.configuration = sound
add_child(synth)

var low := synth.get_context()
var high := synth.get_context()
low.note_on_deferred(45, 0.6)
high.note_on_deferred(57, 0.6)

await get_tree().create_timer(1.0).timeout
high.bend(7.0, 0.5)         # a fifth up, over half a second
high.express(1, 1.0, 1.5)   # its filter opens over a second and a half

await get_tree().create_timer(3.0).timeout
low.note_off_deferred()
high.note_off_deferred()
```

`bend(semitones, seconds)` and `express(slot, value, seconds)` move from the value there is, in a straight line, also from the middle of an earlier move. They can be called every frame, with a short time such as 0.05, to follow something in the game. On the audio clock the same is `schedule_note_bend(context, semitones, frame, ramp_frames)` and `schedule_note_expression(context, slot, value, frame, ramp_frames)`, on a player and, with the track first, on `SynthOfflineMixer` (`get_last_note()` gives the note that `schedule_note()` made). A ramp that arrives late still ends on its frame.

```gdscript
var now := synth.get_mixed_frames() + 2048
var rate := int(AudioServer.get_mix_rate())
var note := synth.schedule_note(57, 0.8, now, now + rate * 2)
synth.schedule_note_bend(note, -12.0)                        # starts an octave low
synth.schedule_note_bend(note, 0.0, now, rate / 4)           # and scoops up
synth.schedule_note_expression(note, 1, 1.0, now + rate, rate)
```

- **Which engines.** The bend goes where `pitch_scale` goes: virtual analog (unison and oscillator B too), resonator, formant, sample (in granular playback the grains that start from then on), drum hits and every layer of a layered sound. Effects that follow the pitch (a string resonator, a filter with key tracking) and `KeyboardTrackingModSource` follow it, and a glide starts from the bent pitch.
- **Whose note.** What is sent stays with that note, through its release. A voice taken for another note does not pass it on. A context used again with `note_on()` or `note_on_deferred()` starts at bend 0 and slots 1 to 3 at 0 and gets nothing sent before that call, also not what is still queued or scheduled, so send after it; the articulation stays, as before. What is sent before a context's first `note_on`, or to a note of `schedule_note()` before it starts, is for that note.
- **Mono and legato.** Each note keeps its own values, also while another covers it. You hear those of the note that sounds; a new note starts at the defaults, also in legato.
- **Smoothness.** A ramp moves in steps of at most 16 frames, the same in any block size. A time of 0 is a step, which can click on a level or a filter.
- **Stopped and paused.** A stopped player takes nothing. A paused one keeps the values for when it goes on.

## Note Variation

The same footstep, shot or hat played again and again sounds like a machine, because every note is identical. Every sound has three settings in the inspector, under **Note Variation**. All are off at 0.

| Setting | What each note gets | Range |
|---|---|---|
| `vary_pitch` | up to this many cents sharp or flat | 0 to 100, or more |
| `vary_volume` | up to this many dB quieter | 0 to 12 dB |
| `vary_tone` | the cutoff of the voice filters up to this many octaves higher or lower | 0 to 2 |

A good start for a footstep is 60 cents, 3 dB and 0.3 octaves. Put this script on a node and run the scene:

```gdscript
extends Node

func _ready() -> void:
	var sound: VASynthConfiguration = load("res://addons/godot_synth/presets/sfx/footstep.tres").duplicate(true)
	sound.vary_pitch = 60.0
	sound.vary_volume = 3.0
	sound.vary_tone = 0.3
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	add_child(player)
	player.play()
	for step: int in 12:
		var note := player.get_context()
		player.play_note_on_context(note, 60.0, 0.9)
		await get_tree().create_timer(0.1).timeout
		player.play_note_off_context(note)
		await get_tree().create_timer(0.3).timeout
```

- **One draw per note**, when it starts, kept until it ends. It works with every engine: virtual analog, resonator, sample (granular too), drum, formant, layered sounds and drum kits. A drum's pitch varies although drums have no `tuning`.
- **It repeats.** A draw comes from the note's number in its player or track, so an offline render is the same every time and a cue sounds alike live and rendered. Notes sent with the same `seed` control get the same draws (virtual analog, resonator, sample, drum, formant and layered sounds and kits; the chord engine, a work in progress, has no `seed`), so a `seed` set on the sound itself makes all its notes alike. The draws are not those of a [random source](#drawn-envelopes-step-sequences-and-random-values) on the same note. A context that is started again keeps its draw; take a new one from `get_context()` for each note.
- **Volume only goes down.** On average the sound is half of `vary_volume` quieter; raise the player's `volume_db` by that if it matters. It acts like a softer velocity, ahead of the voice's effects: echoes and tails still ringing from earlier notes keep their level, and a quieter note drives a distortion (or a saturating filter) less, so it also sounds a little different there.
- **Tone needs a filter**: a low-pass, high-pass or another effect with a `cutoff` in the voice `effect_chain` (`FormantFilter` has one it does not use, and does not move). Without one it does nothing. Cutoffs sent with a note or ramped as `fx0.cutoff` still work, with the variation on top.
- **Layers and kits.** The outer sound's settings move all layers or drums together. A layer's or piece's own settings add to them.
- **Mono and legato.** A legato note goes on with the draws of the note it takes over, so nothing jumps. A mono note draws anew, its level moves over 3 ms, and a glide ends on the new varied pitch.
- A change while the game runs applies to the notes started afterwards. For a layer's or a drum kit piece's own settings, assign the player's configuration again, as for [other changes inside a layer](engines.md#layered-sounds).

## Note Starts

Every note starts its envelopes from the attack stage, including a note that takes over a voice still playing or releasing another one. LFOs and note duration modulation follow the note's own time, so they also begin again with each note. Effect buffers are not cleared, so delay tails keep ringing.

Calling `note_on` again on a context that is already playing retriggers that note; it is not a new note, and a sustaining envelope stays in sustain.

## When a Note Ends

The engine decides this from the amplitude it really plays. Envelopes on any other parameter (pitch, filter cutoff, waveform, pulse width) shape the sound but never end a note.

- **After note-off, with an ADSR on the amplitude:** the note ends when the release is over.
- **After note-off, when the amplitude does not fall silent by itself** (no modulation source, an LFO or another source without a release, a drawn curve or steps that do not end at 0, or an envelope that comes to rest above silence because of a base value): the note is faded out over 8 ms, for an envelope after its release.
- **Held at sustain 0:** once attack and decay are over and the amplitude is silent, the note ends and its voice is free. A note with velocity 0 ends at once. A later `note_off()` does nothing, and `note_on()` on the same context does not bring the voice back: take a new context. The end counts as a note-off for the voice's effects too: envelopes on their parameters enter their release, so a feedback envelope that was sustaining falls, and the echoes die sooner than they would under a held key. A note whose amplitude is silent for another reason (a slow attack, a tremolo passing through zero, a base value that a script or cue turned down) is not ended.
- **A release still running after 5 seconds** is faded out over 8 ms just before the 5 second mark when the voice has no effects. With effects the release plays on past that mark, but counts as ring-out from there on, so the limit for effects below applies: a release that is still audible 10 seconds (plus twice the chain's tail length) after note-off is faded out.

A voice with effects then stays in the mix until their output has been silent (below -80 dB) for longer than a sound can take to come back out of them: the time between two echoes of a delay, added up for delays in series, and the whole tail length for other effects. A delay time that is modulated counts with the top of its range (`mod_max`). So the next echo of a slow delay is not lost, and a voice does not wait much longer than its last echo. When modulation can close a level for a while (the `mix` of a delay, `decay` or `taps` of a `MultiTapDelay`, the `output_gain` of a distortion), echoes can come out unheard, so the voice waits for the chain's whole tail length of silence instead. Other parameters that only shape the sound are not looked at: a filter behind a delay with an LFO on its cutoff, for example, can lose very quiet echoes. An effect that keeps itself going, such as a filter or delay that oscillates, is faded out 5 seconds plus twice the tail length after the note ended (the tail lengths of a chain add up too). Turning feedback or a delay time down during the ring-out does not bring that limit closer. `SynthNoteContext.is_note_finished()` becomes `true` when the voice leaves the mix.

Stopping an `AudioSynthPlayer`'s stream (`stop()`) drops the notes it holds, scheduled ones included: their contexts read as finished, and the next playback has every voice.

## Voices and Polyphony

A note gets its voice on the frame it starts, however far ahead it was scheduled, and `AudioSynthPlayer` and `SynthOfflineMixer` choose alike:

1. a free voice, taking them in turn;
2. else one that only rings out its effects, the one that has done so longest (its echoes go on);
3. else a released note, the quietest first, by what its voice has been putting out;
4. else the held note that started longest ago.

`steal_policy` set to `STEAL_OLDEST` replaces steps 3 and 4 with the oldest note, held or not; `STEAL_DROP_NEW` drops the new note instead. `get_stolen_note_count()` counts the notes cut off or dropped. A stolen note reads as finished at once. Its sound fades out over 3 ms under the start of the new note (a resonator voice lets its last sample die away), so there is no click; the voice's effects and their tails are kept. A voice with a runaway or broken effect is reset without a fade.

### Mono, legato and glide

`SynthConfiguration.voice_mode` makes a sound play one note at a time, as basses and leads do:

- `VOICE_MONO`: a new note takes over with a new attack. The one before fades out over 3 ms.
- `VOICE_LEGATO`: a note that starts **while another is held** takes over without a new attack; envelopes, LFOs and the oscillators run on, and the sound keeps its velocity. A note that starts with no key held, also during the release, is a new attack.

`glide_time` (seconds, 0 is off) slides the pitch to each note that overlaps the one before, in a straight line in semitones that takes the same time for any interval. With `glide_mode` `GLIDE_ALWAYS` it slides from the last note also after a gap, and works in `VOICE_POLY` too. A note can set its own time with the `glide` control, and `KeyboardTrackingModSource` follows the pitch as heard.

```gdscript
var sound := VASynthConfiguration.new()
sound.voice_mode = SynthConfiguration.VOICE_LEGATO
sound.glide_time = 0.08
var player := AudioSynthPlayer.new()
player.configuration = sound
add_child(player)

var now := player.get_mixed_frames() + 2048
var rate := int(AudioServer.get_mix_rate())
player.schedule_note(45, 0.9, now, now + rate)
# Starts while the first is held: no new attack, a slide up.
player.schedule_note(57, 0.9, now + rate / 2, now + rate * 2)
# This one takes its own time.
player.schedule_note(52, 0.9, now + rate * 3 / 2, now + rate * 3, {"glide": 0.4})
```

For a tone that follows a game value (an engine, a siren, a charge-up), start a new note whenever the value moves and leave the earlier ones held: each slides from where the pitch is. The voice forgets all but the last 16, and `stop_all_notes()` ends the tone.

```gdscript
# `sound` as above, with glide_time = 0.3.
func set_tone(midi_note: float) -> void:
	player.get_context().note_on(midi_note, 1.0)  # A fraction is fine.

func stop_tone() -> void:
	player.stop_all_notes()
```

Releasing the old note in the same frame as starting the new one would not overlap them, so there would be no slide.

While the sounding note is released and others are held, the voice goes back to the last of them. What a note's context reads as:

| Note | `is_note_finished()` |
|---|---|
| sounding | as in polyphonic playing |
| held under another | `false`, and `is_note_on()` is `true` |
| released while under another, or released with another to go back to | `true` at once |
| more than 16 held: the oldest | `true` |
| velocity 0 (not played, so it does not cut the held note) | `true` |
| a one-shot (sustain 0) that ended by itself | `true`, and so are the notes held under it |

A context that is released while another note is held is finished at once. Do not call `note_on()` on it again, it would not be heard: take a new one with `get_context()`.

`stop_all_notes()` releases the sounding note and finishes the held ones. Mono and legato notes are never counted as stolen. `note_off()` called on such a note's context reads as done at once and is heard from the next mixed block, never from the middle of one. Only the virtual analog engine glides. Resonator voices can not take over without a new attack, since a plucked string or struck object can not be retuned cleanly. Drum voices do not either: each note is a new hit, with its own attack. A note returned to starts from the sound's own settings: per-note controls it had are gone.

### Engines

An engine tells the context when its note is over, with the context's `update_amplitude()` (after note-off, below 0.001 ends the note) and, if it ends a note that was not released, `start_release()` first. Modulation sources do not do this for it. In C++, `NoteEnding` (`core/note_ending.h`) applies the rules above, as the virtual analog engine does.
