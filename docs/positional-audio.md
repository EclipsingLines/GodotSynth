---
layout: custom_default
title: Positional Audio
---

# Sound from a place in the world

An `AudioSynthPlayer` can be heard through an `AudioStreamPlayer2D` or `AudioStreamPlayer3D`, so that an engine hum comes from a car, footsteps from under a character, or one instrument of the music from a radio.

The synth keeps playing as it always does: its notes, scheduling, parameters, presets and effects. The positional node, its **host**, is only the speaker.

## In the editor

1. Add an `AudioStreamPlayer3D` (or `2D`) to the thing that makes the sound. Leave its `stream` empty.
2. Select your `AudioSynthPlayer` and set **Host Path** to that node.
3. Play notes on the `AudioSynthPlayer` as before.

The scene tree shows a warning on the synth when the host is missing or of the wrong kind.

## In 3D

```gdscript
extends Node3D   # the car

@export var engine_sound: VASynthConfiguration

func _ready() -> void:
    var speaker := AudioStreamPlayer3D.new()
    speaker.unit_size = 6.0
    speaker.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP
    add_child(speaker)

    var synth := AudioSynthPlayer.new()
    synth.configuration = engine_sound
    add_child(synth)
    synth.set_host(speaker)

    synth.get_context().note_on(38, 0.8)
```

Doppler also needs a listener: the current `Camera3D`, or an `AudioListener3D`. A moving camera needs its own `doppler_tracking` set too.

## In 2D

```gdscript
extends CharacterBody2D

@export var footstep_sound: VASynthConfiguration

var synth := AudioSynthPlayer.new()
var speaker := AudioStreamPlayer2D.new()

func _ready() -> void:
    speaker.max_distance = 800.0
    add_child(speaker)
    synth.configuration = footstep_sound
    add_child(synth)
    synth.set_host(speaker)

func step() -> void:
    var now := synth.get_mixed_frames()
    synth.schedule_note(48, 0.7, now, now + 2000)
```

## One instrument of the music from a place

```gdscript
music.load_cue("res://music/town.cue")
music.set_track_emitter("lead", $Radio/Speaker)   # an AudioStreamPlayer3D
music.play()
```

The instrument stays in time with the rest of the cue. It can be set while the music plays, and `set_track_emitter("lead", null)` puts it back. [`set_track_volume()`](adaptive-music.md#one-instrument-louder-softer-or-on-its-own-bus) counts on top of the emitter's volume.

## Rules

| Setting | What happens with a host |
| --- | --- |
| Bus, distance, attenuation, area overrides | The host's |
| Volume | The host's, with the synth's `volume_db` on top |
| The synth's `bus` (and a cue's `bus`) | Not used: set the bus on the host |
| `pitch_scale`, Doppler | Change the pitch of the voices. A sounding note glides there over a few tens of milliseconds; a note asked for after the change starts there. Envelopes, LFOs, effect times and scheduled frames keep their timing |
| Pause | The sound is heard only while neither the synth nor the host is paused. A paused host does not stop the synth's clock |
| Out of range, out of the tree | Silent. The clock and the notes go on |
| Host missing or freed | Silent, never non-positional. Set the host to `null` to hear the synth again |
| Host's own `stream` | Replaced while the synth is attached, given back (not playing) afterwards |
| `stop()` | Call it on the synth. A host stopped on its own starts again |
| A host given another `stream` | Left alone, and the synth is silent until you set the host again |
| Several synths on one host | Up to 16. One more is silent until a place is free |

**Stereo effects.** The positional players pan the left and right channels each for itself, so an echo that ping-pongs to the left would vanish when the source is to your right. The synth therefore hands its host a **mono** mix: ping-pong, wide reverb and chorus keep their echoes and movement but not their width. Parts that are exactly opposite on the two sides cancel.

**Pitch without a host.** The synth's own `pitch_scale` changes the pitch of its voices, with or without a host.

**No clicks.** Attaching, swapping and clearing a host, pausing and resuming, stopping, `play()` on either node and freeing either one fade the sound over one mix block (about 12 ms). Two things are the engine's own and sound as they do with any player: moving the host to another bus while it sounds can click, and a synth that leaves the tree (also for `reparent()`) is stopped, so its notes end.

**When a host is attached**, the host player starts on the next physics frame, so the first few tens of milliseconds are not heard through it. Attach hosts while loading rather than together with a short sound.

**Copies and saved scenes.** `duplicate()` of a node with a synth and its host gives a copy that sounds through its own host. A scene packed while it runs keeps the host's own stream. A host set with `set_host()` is not saved: use `host_path` for that.

The addon has a demo: `addons/godot_synth/positional/positional_demo.tscn`, a hum that drives around the listener, with a slider for its speed.
