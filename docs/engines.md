---
layout: custom_default
title: Synthesis Engines
---

# Synthesis Engines

Any pitched sound can play in [another tuning](tuning.html) than equal temperament.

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

A configuration's `reset_phase_on_note` property (off by default) restarts the oscillators at the same phase on every note, so repeated hits, such as a kick drum, begin the same way. When it is off, a reused voice's oscillators carry on from where they stopped. `KickDrumPreset` turns it on. Noise is random either way, and effects keep their state across notes, unless a note is sent with a `seed` control (virtual analog and [drums](#drum-engine); see [Sound Effects](sound-effects.html)). A player passes a change on to the voices it already has.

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

### Oscillator B

`osc_b` adds a second oscillator with its own waveform, `osc_b_waveform`. The three waveforms above are then oscillator A. It is for sync leads, bells, metallic hits, FM tones and growls. Off by default.

| Property | Range | Default | Effect |
|---|---|---|---|
| `osc_b_pitch` | -48 to 48 semitones | 0 | Pitch of B above A. |
| `osc_b_mix` | 0 to 1 | 0.5 | Crossfade: 0 is A alone, 1 is B alone. |
| `osc_b_sync` | on or off | off | Hard sync: B starts its cycle again whenever A does. The note keeps A's pitch, and `osc_b_pitch` changes the tone. |
| `osc_b_ring` | 0 to 1 | 0 | Crossfade from that mix to A times B (ring modulation). |
| `osc_b_fm` | 0 to 12 radians | 0 | B phase modulates A: the modulation index. |

```gdscript
extends Node

func _ready() -> void:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = 3 # Saw
	config.middle_waveform = 3
	config.top_waveform = 3
	config.osc_b = true
	config.osc_b_waveform = 3
	config.osc_b_sync = true
	config.osc_b_mix = 1.0 # Only B is heard
	var sweep := LFO.new()
	sweep.rate = 0.5
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -48.0
	pitch.mod_max = 48.0
	pitch.base_value = 14.0
	pitch.mod_amount = 10.0
	pitch.source = sweep
	config.osc_b_pitch_modulation = pitch

	var player := AudioSynthPlayer.new()
	player.configuration = config
	add_child(player)
	var note := player.get_context()
	note.note_on(48, 0.8)
	await get_tree().create_timer(2.0).timeout
	note.note_off(note.get_absolute_time())
```

`osc_b_pitch`, `osc_b_mix`, `osc_b_ring` and `osc_b_fm` are parameters like `pulse_width`: `set_parameter`, `schedule_parameter`, ramps, note controls and cue catalog targets reach them by name, and each has a `..._modulation` property for an LFO or envelope. `osc_b`, `osc_b_sync` and `osc_b_waveform` are fixed when voices are built.

- **FM.** Sines, `osc_b_mix` 0 and `osc_b_fm` above 0 make a two-operator FM voice; `osc_b_pitch` sets the ratio (12 is 2:1, 19.02 is 3:1). B is the modulator as it sounds, whatever the mix. The smoothing of A's saw and square steps follows the speed of the modulated phase; the FM spectrum itself can still alias at high indexes and notes. Super Saw with unison is not modulated.
- **Sync.** The restart is smoothed, which lowers aliasing by 12 to 18 dB against a plain reset in measurements at notes near 1 and 2 kHz. A high B on a high note still aliases.
- **Waveforms.** `pulse_width` shapes B as well. Super Saw on B is one saw, Sub Square is a square an octave below B, and noise has no phase to sync. With sync and B at A's pitch or below, B does not get through its cycle: much of what is left is a constant offset, and a Sub Square never falls, which leaves only the offset.
- **Unison.** Each copy has its own A and B, so a synced or FM sound can be stacked. Noise (of A or B) is not copied. In unison, ring at a whole ratio of the pitches (0, 12, 19 semitones) can have a constant offset that adds up over the copies; a `HighPassFilter` in the effect chain removes it.
- **Cost.** B is computed for every unison copy, so the cost grows with the count.

The preset files `synth/sync_lead`, `struck/fm_bell`, `struck/metal_hit` and `sfx/engine_rumble` use it.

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
- Pink Noise (14)
- Brown Noise (15)
- Pitched Noise (16)

`Noise` is white and comes from one generator that all voices share. The other three are each voice's own, so a note with a `seed` control repeats them sample for sample:

- **Pink** falls 3 dB per octave: wind, rain, surf, softer hats.
- **Brown** falls 6 dB per octave from 20 Hz up: rumble, thunder, engines.
- **Pitched** holds a random value and draws a new one 16 times per cycle of the note, so it follows the pitch like the noise of early game consoles: low notes crackle, high notes hiss. On oscillator B it follows B's pitch.

Pink and brown are about 3 to 4 dB quieter than `Noise` by RMS, and their peaks can pass 1: lower `amplitude` if they clip. An `LFO` can use the three too, as 16 random steps that are the same in every cycle.

## Layered Sounds

`SynthLayeredConfiguration` is one instrument made of up to four sounds that play each note together (for one drum per key see [Drum Kits](#drum-kits)): a kick from a sine body and a noise click, strings with a sub under them, a bell over a plucked string. Each `SynthLayer` holds a virtual analog, resonator, formant, drum or sample sound and says which notes it plays. Use it like any other sound: on an `AudioSynthPlayer`, in the inspector's play strip, in a cue catalog, a `SynthBake`.

This script is a split keyboard with a layer that only hard hits add:

```gdscript
extends Node

func _ready() -> void:
	var bass := SynthLayer.new()
	bass.configuration = load("res://addons/godot_synth/presets/synth/bass.tres")
	bass.key_high = 59

	var lead := SynthLayer.new()
	lead.configuration = load("res://addons/godot_synth/presets/synth/unison_lead.tres")
	lead.key_low = 60
	lead.volume_db = -3.0

	var string := ResonatorSynthConfiguration.new()
	string.preset = NylonStringPreset.new()
	var accent := SynthLayer.new()
	accent.configuration = string
	accent.velocity_low = 0.9
	accent.transpose = 12.0

	var sound := SynthLayeredConfiguration.new()
	sound.layers = [bass, lead, accent]
	sound.headroom_db = 6.0

	var player := AudioSynthPlayer.new()
	player.configuration = sound
	add_child(player)
	for note: Array in [[36, 0.7], [72, 0.7], [72, 1.0]]:
		var context := player.get_context()
		context.note_on(note[0], note[1])
		await get_tree().create_timer(0.6).timeout
		context.note_off(context.get_absolute_time())
		await get_tree().create_timer(0.4).timeout

	# A layer's parameters, by name, while notes sound or for the next ones.
	player.set_parameter("layer1.volume", 0.5) # Linear: 1 is 0 dB
```

| `SynthLayer` | Default | |
|---|---|---|
| `configuration` | none | The sound. A layered sound and a drum kit are refused here. |
| `key_low`, `key_high` | 0, 127 | Notes it plays, borders included. A border left at 0 or 127 does not limit, so a note above 127 plays as on a plain sound. |
| `velocity_low`, `velocity_high` | 0, 1 | Velocities it plays, borders included. |
| `transpose`, `detune` | 0, 0 | Semitones and cents added to the note. |
| `volume_db` | 0 | Level of the layer, -80 (silent) to 24. |
| `enabled` | true | Off: plays nothing. |

- **Ranges** are looked at when a note starts. A note that no layer plays is over at once and holds no voice. A layer that does not play costs nothing. In legato, a note that takes over keeps the layers of the note before, also across a split.
- **What counts from where.** Each layer's own `effect_chain` runs on its voices, then the layered sound's `effect_chain` on their sum. `master_effect_chain`, `headroom_db`, `soft_clip`, `voice_mode`, `glide_time`, `glide_mode` and `output_bus` are read from the layered sound only: those of the layers' sounds are **ignored**. `mod_update_rate` and `reset_phase_on_note` are each layer's own.
- **Names.** `layer0.pitch`, `layer1.fx0.cutoff`, `layer0.amplitude.source.release`, `layer1.decay.note` and so on; `layer<i>.volume` is `volume_db` as a linear gain: one value, so what `set_parameter()` sets is what `volume_db` reads and what is saved. `fx0.cutoff` is the outer chain. `pitch` bends all layers by semitones (it is not saved in the resource; a `SynthSfxRecipe` uses it). `seed` repeats the whole note, each layer with its own noise (virtual analog and drum layers; a resonator layer sounds the same without it). `pan`, `glide`, `macro.<name>` and tempo work as for a plain sound. `set_parameter()` writes into the layer's resource, which a preset file shares with everyone who loads it.
- **A sounding note.** Changes of its `velocity` and `articulation` reach the layers as in a plain sound; which layers play was decided by the velocity it started with.
- **Voices.** A voice holds all layers: polyphony counts notes, not layers, and CPU grows with the layers that play. A stolen voice fades every layer. A voice with a unison layer is stereo.
- **Limits.** Glide needs every layer to be virtual analog, and with a resonator layer `VOICE_LEGATO` starts a new attack. Changes to a layer (ranges, transpose, `volume_db`, its sound) reach voices made afterwards: assign the configuration again. The inspector's play strip does that by itself.
- **Cues.** A catalog `config` entry may be a layered sound. Name the targets yourself (`"target": "layer0.fx0.cutoff"`): the envelope controls that a plain patch gets on its own (`attack`, `release`, ...) are not added.

The preset files `drums/click_kick`, `synth/sub_pad` and `struck/bell_string` are layered sounds.

## Sample Engine

`SynthSampleConfiguration` plays a recording as an instrument: a voice, an instrument note, a machine loop, a hit. The note sets the pitch, and it has everything other sounds have: envelope, modulation, voice effects, mono and legato with glide, layers, cues, baking.

Put a WAV file in the project, create a `SynthSampleConfiguration`, drag the file from the FileSystem dock onto `sample`, and use the configuration on an `AudioSynthPlayer`.

| Setting | Meaning |
|---|---|
| `sample` | An `AudioStreamWAV`: 8 or 16 bit, IMA ADPCM or QOA, mono or stereo. A stereo file gives a stereo voice. |
| `root_note` | The MIDI note at which the file plays at its own speed. Default 60. |
| `loop_mode` | From File (the loop saved with the file), Off, Forward or Ping-Pong. |
| `loop_begin`, `loop_end` | In frames, unless From File. `loop_end` 0 is the end of the file. |
| `reverse` | Plays the file backwards. |
| `one_shot` | Note-offs are ignored: the file plays to its end, once, without its loop. |
| `granular` | Plays the file in [grains](#grains-stretch-freeze-scatter), with their own parameters. Default off. |

| Parameter | Range | Meaning |
|---|---|---|
| `pitch` | semitones | Added to the note. |
| `amplitude` | 0..1 | The envelope: a new sound has an `ADSR` on `amplitude_modulation` with a very short attack, full sustain and a short release. |
| `start` | 0..1 | Where in the file a note begins. Read when the note starts, so velocity or a random source can vary it. |

As with the other engines, parameters can be changed by name while notes sound. The settings in the first table take effect when the configuration is assigned to the player again.

### Behaviour

- A note ends, and frees its voice, at the end of the file, unless it loops. Voice effects ring out.
- A file that does not end at zero is faded out over its last millisecond, and over no more than its last quarter. A note that starts inside the file fades in over a millisecond.
- A loop is as long as Godot's own for the same file, `loop_end - loop_begin` frames. After frame `loop_end` comes frame `loop_begin + 1`.
- With `one_shot` the envelope never releases, so a long release cannot cut the recording. An envelope with no sustain still ends the note when it has decayed.
- `stop_all_notes()` releases notes, so it does not stop a `one_shot`. The player's `stop()` cuts everything it plays, a recording of minutes included.
- In mono, releasing the second of two held notes goes back to the first. With `one_shot` that starts the recording again, as on the drums.
- `seed` on a note repeats what random modulation sources draw.
- The data of a sample is read once. After writing new `data` into the same `AudioStreamWAV`, assign `sample` again (or call `emit_changed()` on the stream). A new `mix_rate` or new loop points count from the next time the configuration is assigned to the player.

### Limits

- Pitched up, the recording is not band limited: a bright file aliases on high notes. Record high, or use a key range for each register.
- One recording per configuration. For several along the keyboard, or by velocity, use one configuration each in a [layered sound](#layered-sounds) (up to four).
- Without `granular`, speed and pitch are tied. With it, the stretching is made of grains: it suits textures, beds and moderate changes of speed; a hard attack played slowly is smeared or heard twice, and chords or noise slowed a lot sound grainy.
- Ogg and MP3 files are not read.

### Grains: stretch, freeze, scatter

With `granular` on, a note is a stream of short overlapping pieces ("grains") of the recording, read around a playhead. The note still sets the pitch, but how fast the playhead moves is up to `speed`: a voice line in slow motion at its own pitch, a choir frozen into a pad, a door creak stretched into a drone, a cloud of sparkles from one glass hit. With the other settings at their defaults a granular note sounds like a plain one, so turn it on and change one thing.

| Parameter | Range | Meaning |
|---|---|---|
| `speed` | -4..4, default 1 | Of the playhead: 1 as recorded, 0.5 half speed, 0 frozen, negative backwards. The pitch stays. |
| `position` | -1..1, default 0 | Added to the playhead, in lengths of the file. Read as each grain starts, so an LFO or your game can scan the file while `speed` is 0. |
| `grain_size` | 0.005..1 s, default 0.08 | Short: grainy and buzzing. Long: smooth, with more echo of the original movement. |
| `overlap` | 1..8, default 4 | Grains sounding at once. More is denser and costs more; the level stays about the same. |
| `spray` | 0..1 s, default 0 | Random offset of each grain's place in the file. |
| `pitch_spray` | 0..24 semitones, default 0 | Random pitch of each grain. |
| `grain_spread` | 0..1, default 0 | Random place of each grain between left and right. |

Each is a modulated parameter like the others (`speed`, `speed_modulation`): set it by name, ramp it, give it an LFO, or send it with a note.

Recipes:

| For | Settings |
|---|---|
| Slow motion at the same pitch | `speed` 0.5, `grain_size` 0.08 |
| Freeze a tone or a choir into a pad | `speed` 0, `start` at the place, `grain_size` 0.15, a slow attack and release; a slow LFO on `position` with a `mod_amount` of 0.02 keeps it alive |
| Wind or crowd bed that does not repeat | `loop_mode` Forward, `speed` 0.3, `spray` 0.5, `grain_size` 0.2, `grain_spread` 0.8 |
| Cloud of sparkles from one hit | `speed` 0, `spray` 0.1, `pitch_spray` 12, `grain_size` 0.04, `overlap` 6, `grain_spread` 1 |

This script needs no file. It renders a short chord from a ready-made sound, freezes it into a pad and lets the mouse move through it: left to right is `position`. Space switches between frozen and half speed.

```gdscript
extends Node

var player := AudioSynthPlayer.new()
var frozen := true

func _ready() -> void:
	# The recording: one second of a choir, rendered to a WAV in memory.
	var choir: SynthConfiguration = load("res://addons/godot_synth/presets/voice/choir_aah.tres")
	var take := SynthOfflineRenderer.render_note_stereo(choir, 60.0, 0.9, 1.5, 1.2)

	var sound := SynthSampleConfiguration.new()
	sound.sample = SynthSfxRecipe.to_wav(take, true)
	sound.granular = true
	sound.speed = 0.0
	sound.start = 0.4
	sound.grain_size = 0.15
	sound.grain_spread = 0.6
	sound.loop_mode = SynthSampleConfiguration.LOOP_FORWARD
	var envelope: ADSR = sound.amplitude_modulation.source
	envelope.attack = 0.8
	envelope.release = 1.5
	player.configuration = sound
	add_child(player)
	for note: int in [48, 60]:
		player.get_context().note_on_deferred(note, 0.6)

func _process(_delta: float) -> void:
	var viewport := get_viewport()
	var across := viewport.get_mouse_position().x / maxf(viewport.get_visible_rect().size.x, 1.0)
	player.set_parameter("position", clampf(across, 0.0, 1.0) * 0.5 - 0.3)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		frozen = not frozen
		player.set_parameter("speed", 0.0 if frozen else 0.5)
```

Any game value can drive them the same way: `set_parameter("speed", health)` for a world that slows down, `set_parameter("position", progress)` to scrub through a recording.

How grains behave:

- **Lined up.** With `spray` and `pitch_spray` at 0, each new grain is moved by up to 13 ms (never more than half its length) to where its wave goes on as the one before does, so a tone or a voice keeps its pitch. Both sides of a stereo file count. How low a tone this reaches depends on `grain_size` (measured with sines, within 1 dB at speeds from -1 to 2, frozen included): from 40 Hz with the default 0.08 s, from 50 Hz at 0.02 s, from 110 Hz at 0.01 s, from 200 Hz at 0.005 s. Below that it can nearly vanish at some speeds, so use long grains for low material. A grain frozen within half its length of the file's start (or of its end, without a loop) can only move one way: there the limits are about twice as high. Any spray turns lining up off: grains then land where chance puts them, which blurs tones (the point of a cloud) and their level varies more.
- **Level.** At speed 1 with no spray the output is the recording itself. Grains that differ add up in power, and are corrected for it, so `overlap` does not change the loudness by more than about 1.5 dB.
- **Ends.** Without a loop a note ends when the playhead leaves the file (with a fade of 3 ms, also when a change of `speed` puts it outside all at once), so speed 0.5 lasts twice as long and speed 2 half as long. Frozen it goes on until released. A modulated `speed` waits at the ends instead of ending the note. In a loop it never ends.
- **Backwards.** With a negative `speed` the grains themselves still run forwards, and `start` counts from the end. `reverse` mirrors the file, grains included.
- **One-shot.** `one_shot` ignores note-off only while the playhead is sure to reach an end: with `speed` 0 or a modulated speed, note-off counts. A note whose note-off was ignored and whose `speed` is then set to 0 fades out. A speed source with a `mod_amount` of 0 is no modulation.
- **Short files.** Without a loop a grain is no longer than half of what the file lasts at the note's pitch.
- **Per grain.** `grain_size`, `overlap`, `position` and the three random settings are read as a grain starts; a sounding grain finishes as it began, but follows the note's pitch, so glides are smooth.
- **Voices.** A mono file makes stereo voices only if `grain_spread` is above 0 or modulated when the voices are made. To move it from 0 later, set a small value such as 0.01 to begin with.
- **Repeats.** A `seed` note control repeats a note sample for sample. Offline renders of the same sound are the same every time.
- **Cost.** More `overlap` and shorter `grain_size` cost more, and so does lining up, most with short grains. 16 voices of a mono file at `speed` 0.5, as a share of real time on average over blocks of 512 frames (debug build, one 4-core machine): a plain voice about 2 %; lined up at `overlap` 4, 6 to 7 %; at `overlap` 8, 9 % with the default grains and 12 to 17 % with grains of 0.005 s, where single blocks reached 50 % on a busy machine. With spray and default grains, about 9 % at `overlap` 8. A stereo file costs about the same.

### An instrument from a sound effect

This needs no file: it renders a ready-made sound effect to a WAV in memory and plays it on five notes.

```gdscript
extends Node

var player := AudioSynthPlayer.new()

func _ready() -> void:
	var recipe: SynthSfxRecipe = load("res://addons/godot_synth/sfx/recipes/coin.tres")
	var sound := SynthSampleConfiguration.new()
	sound.sample = SynthSfxRecipe.to_wav(recipe.render(), false)
	sound.one_shot = true
	player.configuration = sound
	add_child(player)
	for note: int in [48, 55, 60, 64, 67]:
		player.get_context().note_on_deferred(note, 0.8)
		await get_tree().create_timer(0.4).timeout
```

### A recording from the FileSystem dock

Replace the path with one of your own files. Space plays it, one octave around `root_note`.

```gdscript
extends Node

@export var recording: AudioStreamWAV = preload("res://voice.wav")

var player := AudioSynthPlayer.new()

func _ready() -> void:
	var sound := SynthSampleConfiguration.new()
	sound.sample = recording
	sound.root_note = 60
	player.configuration = sound
	add_child(player)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		var note := player.get_context()
		note.note_on_deferred(randi_range(54, 66), 1.0)
		await get_tree().create_timer(1.0).timeout
		note.note_off_deferred()
```

To use it in a cue, save the configuration and name the file in [your project's catalog](cue-language.html#project-catalog). The sound gets the controls `attack`, `decay`, `sustain`, `release` and `detune` (and `glide` if it is mono or legato, or always glides).

## Drum Engine

`SynthDrumConfiguration` is a drum synth: pick a `model`, turn a few knobs, and give it to an `AudioSynthPlayer`, a layer or a [bake](sound-effects.html#bake-to-files).

```gdscript
var kick := SynthDrumConfiguration.new()
kick.model = SynthDrumEngine.MODEL_KICK
kick.decay = 0.5
kick.drive = 0.3
synth.configuration = kick
synth.get_context().note_on_deferred(36, 0.9)  # no note-off needed
```

Or start from a preset (`kick.preset = SynthKickPunchPreset.new()`), or drop a file of `addons/godot_synth/presets/drums/` on a player.

For a whole kit on one player, with a closed hat that cuts the open one, see [Drum Kits](#drum-kits).

### In a cue

The built-in cue catalog keeps its own `kick`, `snare` and `hat`. Add the drum engine's sounds to [your project's catalog](cue-language.html), which also gets their files into an export:

```json
{
	"version": 1,
	"instruments": {
		"clap": {
			"config": "res://addons/godot_synth/presets/drums/clap.tres",
			"role": "drums",
			"default_note": 60,
			"controls": {
				"decay": {"target": "decay.note", "lo": 0.005, "hi": 6, "curve": "linear", "out_lo": 0.005, "out_hi": 6}
			}
		}
	}
}
```

### Parameters

All models have the same names, each with a base value (`decay`) and a `ModulatedParameter` (`decay_modulation`), so `set_parameter()`, ramps, note controls, LFOs and macros reach them.

| Parameter | Range | Meaning |
|---|---|---|
| `amplitude` | 0..1 | Output level. |
| `decay` | 0.005..6 s | Time to fall by 60 dB. The hit ends at 1.5 times this, very short ones later (see below). |
| `tone` | 0..1 | Darker to brighter. A soft hit is a little darker. |
| `snap` | 0..1 | Share of click or noise. |
| `sweep` | 0..1 | How far above its pitch a hit starts (kick, tom, snare). |
| `pitch` | -24..24 | Semitones added to the note: the tuning knob. |
| `drive` | 0..1 | Soft saturation; the decay time stays. |

| Model | Natural note | `decay` | `tone` | `snap` | `sweep` | `pitch` |
|---|---|---|---|---|---|---|
| Kick | 36 (50 Hz) | body | click and overtone | click level | start of the drop, up to 7x | the drum |
| Snare | 48 (180 Hz) | noise; the body is 0.6 times | noise band | noise against body | small drop | body modes |
| Closed, open hat | 60 | ring | filters | noise against metal | - | metal |
| Clap | 60 | tail after the bursts | noise band | bursts against tail | - | - |
| Tom | 45 (110 Hz) | body | overtone and click | click level | gentle drop | the drum |
| Rimshot | 60 | both modes | balance of the modes | click level | - | modes |
| Cowbell | 60 (540, 800 Hz) | ring | band | attack accent | - | oscillators |
| Cymbal | 60 | low band; the high band is 0.35 times | filters | noise against metal | - | metal |

The kick follows the note from 50 Hz at 36, which is 4.7 semitones under the same note on a bass (65.4 Hz): to put a kick in the bass's tuning, set `pitch` to 4.65. The tom is at concert pitch.

Changing `model` keeps the values; the presets hold values that suit each.

### Behaviour

- **One-shot.** A hit rings to its own end. Note-off does not cut it, so a short sequencer step cannot shorten a kick. The voice is free after 1.5 times `decay`, where the sound is 90 dB down. A very short hit takes about 0.1 s, however short its `decay`, while the filter that removes DC settles; `SynthOfflineRenderer` and baking hear the whole of it.
- The note sets the pitch: an octave up from the natural note doubles it.
- Kick and tom start at the same phase every time. Noise differs from hit to hit on one voice, and an offline render of the same sound is the same every time.
- A `seed` control (1 to 16777215) picks the noise, and a [random source](modulation.html) with `seed` 0 follows it: the same seed repeats a hit sample for sample, on whatever voice: a seeded hit starts with empty voice effects. The exception is one that takes the voice of a hit still sounding, which keeps the effects as they are so that nothing clicks. Like any control it stays on its voice until set again; 0 turns it off. A `SynthSfxRecipe` and a bake with `takes` send one with every shot. The cowbell has no noise for a seed to change.
- In mono and legato a hit that rings out ends the notes held under it too. A note-off while another note is held goes back to that note and strikes it, as with any sound.
- A stolen voice fades what it played over a few milliseconds.
- `amplitude`, `tone`, `snap` and `drive` can change while a hit rings: they move to the new value over a few milliseconds, without a click. A new hit starts at its values at once, and an `ADSR` on one of them is followed as it is.
- An `ADSR` on `amplitude` can gate a hit. Once it has released to 0 the hit ends and the voice is free (with `mod_type` Absolute, `mod_min` 0 and not inverted).
- The hats' peak level depends on the sample rate: against 44.1 kHz it is up to 6 dB lower at 22.05 kHz and up to 4.5 dB higher at 96 kHz.
- Hats, cymbal and cowbell use band-limited (polyBLEP) squares. At 44.1 kHz the aliases of the closed hat are 37 dB or more under its strongest harmonic, those of the cowbell 66 dB.
- A hit does not stop another one. In a [drum kit](#drum-kits), pieces of one choke group do.

## Drum Kits

`SynthDrumKitConfiguration` is a whole kit as one sound: the note picks the drum. One `AudioSynthPlayer`, one cue instrument or one MIDI keyboard plays it. Each `SynthDrumKitPiece` has a key, a sound, its own level and pan, and can share a choke group with others, so that a closed hat cuts the open one.

The preset `drums/drum_kit` is a kit on the General MIDI keys:

| Key | Piece | Key | Piece |
|---|---|---|---|
| 36 | kick | 45, 47, 50 | low, middle and high tom |
| 37 | rimshot | 46 | open hat (choke group 1) |
| 38 | snare | 49 | cymbal |
| 39 | clap | 56 | cowbell |
| 42 | closed hat (choke group 1) | | |

### A beat

The open hat on the "and" of four is cut by the closed hat on the next downbeat. Attach to a `Node` and run.

```gdscript
extends Node

const BPM := 110.0
# Key on the kit: one bar of sixteenths.
const BEAT := {
	36: "x.....x.x.......",
	38: "....x.......x...",
	42: "x.x.x.x.x.x.x...",
	46: "..............x.",
}

var player := AudioSynthPlayer.new()
var next_bar := 0

func _ready() -> void:
	player.configuration = load("res://addons/godot_synth/presets/drums/drum_kit.tres")
	add_child(player)

func _process(_delta: float) -> void:
	var rate := AudioServer.get_mix_rate()
	var sixteenth := int(rate * 60.0 / BPM / 4.0)
	var now := player.get_mixed_frames()
	if next_bar < now:
		next_bar = now + int(0.1 * rate)
	# Each bar is scheduled a moment before it starts.
	while next_bar < now + int(0.2 * rate):
		for key: int in BEAT:
			for step in 16:
				if BEAT[key][step] == "x":
					player.schedule_note(key, 0.9, next_bar + step * sixteenth, -1)
		next_bar += 16 * sixteenth
```

A kit of your own is built the same way, in the inspector or from code:

```gdscript
var kick := SynthDrumKitPiece.new()
kick.key = 36
kick.configuration = load("res://addons/godot_synth/presets/drums/kick_deep.tres")

var hat := SynthDrumKitPiece.new()
hat.key = 42
hat.configuration = load("res://addons/godot_synth/presets/drums/closed_hat.tres")
hat.volume_db = -8.0
hat.pan = 0.65
hat.choke_group = 1

var kit := SynthDrumKitConfiguration.new()
kit.pieces = [kick, hat] as Array[SynthDrumKitPiece]
kit.headroom_db = 6.0
player.configuration = kit
```

### In a cue

A catalog entry in [your project's catalog](cue-language.html) makes the kit an instrument:

```json
{
	"version": 1,
	"instruments": {
		"kit": {
			"config": "res://addons/godot_synth/presets/drums/drum_kit.tres",
			"role": "drums",
			"default_note": 36
		}
	}
}
```

```
tempo 110
state play:
  note("36 [42 42] 38 46").s("kit")
```

A piece's parameter can be a control of the instrument: `"hat_level": {"target": "piece4.volume", "lo": 0, "hi": 2}`.

### Pieces

| `SynthDrumKitPiece` | Default | |
|---|---|---|
| `key` | 36 | The MIDI note that plays it, 0 to 127. |
| `configuration` | none | The sound: drum, sample, virtual analog, resonator or formant. A layered sound and a kit are refused. |
| `play_note` | -1 | The note the sound is played at. -1: its `synth_note` metadata if it has one, else the natural note of its drum model, else `key`. |
| `volume_db` | 0 | Level, -80 (silent) to 24. The sound's own `headroom_db` does not count here. |
| `pan` | 0.5 | 0 left, 0.5 centre, 1 right, equal power. In the centre the piece is as loud as its sound alone. |
| `choke_group` | 0 | 0: none. 1 to 16: see below. |
| `enabled` | true | Off: plays nothing. |

A kit holds up to 32 pieces. Several may share a key, and then play together, such as a click over a body. Pieces may also share a sound, as the three toms of the preset do: `set_parameter("piece5.decay", ...)` then changes pieces 7 and 9 too, for voices made later. Give a piece its own copy of the sound to change it alone.

- **Names.** `piece0.volume` (a linear gain), `piece0.pan`, `piece3.decay`, `piece3.fx0.cutoff` and so on, by the piece's place in `pieces`, for `set_parameter()`, `schedule_parameter()`, ramps, note controls and macros. `pitch` bends every piece, `seed` repeats a hit. `set_parameter()` writes into the piece, which the preset file shares with everyone who loads it.
- **What counts from where.** Each piece's own `effect_chain` runs on its voices, then the kit's `effect_chain` on their sum. A kit with an `effect_chain` of its own is a stereo voice, so that effect runs on two sides. `master_effect_chain`, `headroom_db`, `soft_clip`, `voice_mode` and `output_bus` are read from the kit only.
- **Voices.** One note is one voice, whatever number of pieces it plays, and a piece that does not play costs next to nothing. A key without a piece is silent and its voice is free at once, but with every voice busy it takes one over like any note.
- **Mono and legato** play one hit at a time, and every note strikes its drum anew. Poly is what a kit is meant for. There is no glide.
- **Changes to a piece** (key, level, sound, group) reach voices made afterwards: assign the configuration again.

### Choke groups

- A hit that plays a piece of group *g* fades out every other hit's pieces of group *g*, over 5 ms from the sample the new hit starts on. That includes the same piece: a new open hat cuts the last one.
- The other pieces of the chopped note go on. A note with nothing left ends, and its voice is free.
- The choked piece's own `effect_chain`, and the kit's, get nothing more from it and ring out.
- Pieces of one hit do not choke each other.
- Of two notes of one group on the same frame, the one scheduled later wins: the other does not strike that group.
- A note of velocity 0, or one that was refused for lack of a voice, chokes nothing.
- Each player, and each cue instrument, has its own kit: one does not choke another.

## Formant Engine

`SynthFormantConfiguration` is a voice with a throat: a choir "aah" under the music, a monster's roar, a growl, a ghost's "ooh", a robot, a small creature's chirp. A glottal pulse and breath noise go through five formant filters, and a few knobs say who is singing.

| Parameter | Range | Meaning |
|---|---|---|
| `vowel` | 0..4 | 0 "a", 1 "e", 2 "i", 3 "o", 4 "u", and every blend between. Move it and the voice "talks". |
| `size` | 0.4..2.5 | Length of the throat: 1 an adult, below a child or critter, above a giant. The pitch stays. |
| `tension` | 0..1 | Soft and dull to pressed and buzzing. |
| `breath` | 0..1 | Air. At 1 it is a whisper, and the vowel stays clear. |
| `growl` | 0..1 | Roughness: every other period weaker and longer, none alike. |
| `vibrato` | 0..2 semitones | About 5.5 Hz, coming in after 0.3 s. Default 0.15. |
| `mouth` | 0..1 | How open the mouth is. Default 1, the vowel as it is. Towards 0 the first formant falls and the sound gets darker and quieter; closed lips leave a murmur 20 dB down ("b", "w"). |
| `nasal` | 0..1 | The nose. Default 0. With the mouth closed it is a hum ("m", "n"), on an open vowel a nasal twang. |
| `hiss` | 0..1 | Noise at the teeth, past the throat. Default 0. At 1 an "s" or "sh" is as loud as full breath, "f" about half. The voice goes on under it, so with an open mouth it is a "z". |
| `hiss_tone` | 0..1 | The colour of the hiss: 0 flat ("f", "h"), 0.5 "sh", 1 "s". A smaller `size` raises it a little. |
| `pitch` | semitones | Added to the note. |
| `amplitude` | 0..1 | The envelope: a new sound has an `ADSR` on `amplitude_modulation`. |

`mouth`, `nasal` and `hiss` are what consonants are made of: a jump is followed in about 12 ms, fast enough for a "b" and without a click. A closed mouth is quieter and stays so.

A note above the first formant of its vowel takes the formant up with it, as a soprano opens the mouth: vowels are less distinct up there, and the level stays even. A jump of `vowel` or `size` is reached within a few hundredths of a second.

`singers` (1 to 6) puts several sources with their own small differences through one throat, for choirs. It costs little, as the filters run once.

All knobs but `singers` have a base value (`vowel`) and a `ModulatedParameter` (`vowel_modulation`), so `set_parameter()`, ramps, note controls, LFOs, curves and macros reach them. The envelope is `amplitude_modulation.source`; the number `amplitude` is used only without one. Note-offs release it, and mono and legato voices glide. A `seed` note control repeats a note sample for sample.

The preset files under `addons/godot_synth/presets/voice/` are `choir_aah`, `choir_ooh`, `monster_roar`, `creature_growl`, `ghost_ooh`, `robot_voice` and `critter_chirp`; each has a class too (`SynthMonsterRoarPreset`). The roar and the chirp end by themselves, the others sound until their note-off.

### A roar from a script

Put this on a creature (any `Node`). Space makes it roar, each time a little differently.

```gdscript
extends Node

var voice := AudioSynthPlayer.new()

func _ready() -> void:
	var roar: SynthFormantConfiguration = load("res://addons/godot_synth/presets/voice/monster_roar.tres").duplicate(true)
	roar.size = 2.2 # A bigger beast than the preset.
	voice.configuration = roar
	add_child(voice)
	roar_once()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		roar_once()

func roar_once() -> void:
	voice.set_parameter("growl", randf_range(0.6, 0.9))
	# The roar dies away by itself: it needs no note-off.
	voice.get_context().note_on_deferred(randi_range(38, 43), 1.0)
```

To have it come from a place in the world, see [positional sound](positional-audio.html).

### A talking creature

[Babbling characters](babble-voices.html) with the tone `THROAT` speak with this engine: dialogue becomes gibberish with hums, hisses, lip pops and glides. Put this on any `Node`.

```gdscript
extends Node

var voice := BabbleVoice.new()

func _ready() -> void:
	var toad := BabbleCharacter.new()
	toad.tone = BabbleCharacter.Tone.THROAT
	toad.base_pitch = 43.0
	toad.speed = 5.0
	toad.size = 1.7
	toad.growl = 0.35
	voice.character = toad
	add_child(voice)
	voice.say("Mmm, who woke me? Shoo, baby bats!")
```

To move a mouth yourself, ramp the parameters of a held note. This one says "ma-sa":

```gdscript
extends Node

var player := AudioSynthPlayer.new()

func _ready() -> void:
	var sound := SynthFormantConfiguration.new()
	sound.mouth = 0.0 # Lips closed,
	sound.nasal = 1.0 # humming through the nose.
	player.configuration = sound
	add_child(player)
	var rate := int(AudioServer.get_mix_rate())
	var on: int = player.get_mixed_frames() + rate / 10
	player.schedule_note(48, 0.8, on, on + rate)
	# "a": the lips open and the nose closes.
	player.schedule_parameter("mouth", 1.0, on + rate / 6)
	player.schedule_parameter("nasal", 0.0, on + rate / 6)
	# "s": teeth almost shut.
	player.schedule_parameter("mouth", 0.0, on + rate / 2)
	player.schedule_parameter("hiss_tone", 1.0, on + rate / 2)
	player.schedule_parameter("hiss", 0.8, on + rate / 2)
	# "a" again.
	player.schedule_parameter("mouth", 1.0, on + rate * 2 / 3)
	player.schedule_parameter("hiss", 0.0, on + rate * 2 / 3)
```

`schedule_parameter()` reaches every sounding note of the player. To shape one note of several, put a `SynthExpressionModSource` on the parameter and use [`schedule_note_expression()`](modulation.html#shaping-one-note-while-it-sounds) (slots 1 to 3; slot 0 is the articulation, which a voice keeps from note to note).

### A choir in a cue

Name the preset file in [your project's catalog](cue-language.html#project-catalog), `res://cue_instruments.json`:

```json
{
	"version": 1,
	"instruments": {
		"choir": {"config": "res://addons/godot_synth/presets/voice/choir_aah.tres", "role": "pad", "polyphony": 8}
	}
}
```

A saved formant sound has a `vowel` control, which a pattern writes as `.vowel()`. This choir sings a new vowel on each chord:

```cue
tempo 72
state calm:
  note("<[a2,e3,c4] [f2,c3,a3] [c3,g3,e4] [g2,d3,b3]>").s("choir").vowel("<0 3 4 1>")
```

A pattern sets the vowel where a note starts. To move it from the game, also under held notes, bind it to a parameter: drop `.vowel(...)` and add the lines `param mood 0..1 = 0` and `bind choir.vowel <- mood 0..4` to the file.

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
