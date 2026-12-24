---
layout: custom_default
title: What does it cost?
---

# What does it cost?

"My game crackles on a phone: is it the synth?" The synth can tell you: in code, as graphs in the editor, or on the screen of the device.

## In code and on screen

Attach this script to a `Node` in an empty scene and run it:

```gdscript
extends Node

var synth := AudioSynthPlayer.new()

func _ready() -> void:
	synth.configuration = VASynthConfiguration.new()
	synth.configuration.headroom_db = 12.0 # room for a chord
	add_child(synth)
	SynthMonitors.add() # graphs in Debugger > Monitors, under "Synth"
	add_child(SynthStatsOverlay.new()) # the numbers on screen
	for note in [48, 55, 60, 64]:
		synth.get_context().note_on(note, 0.6)
	await get_tree().create_timer(1.0).timeout
	print("this player: ", synth.get_stats())
	print("all synths:  ", SynthStats.get_totals())
```

- `synth.get_stats()` is one player: its load, voices and polyphony, and the counters of its current stream playback.
- `SynthStats.get_totals()` is every synth in the game, players of cues and one-shot sounds included. Its counters run since the game started and do not fall when a player is freed. Offline renders and bakes are not counted.
- `SynthMonitors.add()` puts the totals into the editor's **Debugger > Monitors** for a game run from the editor, also on a device with remote debugging. `SynthMonitors.remove()` takes them away.
- `SynthStatsOverlay` is a `Control`: move it, or put it in a `CanvasLayer` to keep it above the game. It takes no input. Set `warning_load` to choose when its text changes colour, `font_size` to make it larger, and `visible = false` to turn it off.

Asking is cheap and creates nothing: a player that never played reads zeros.

## Reading the numbers

**`dsp_load`** is the time the synth takes to render a piece of sound, divided by the time that sound lasts. At 1 (100 % in the monitor and overlay) rendering takes all of the time there is, and the sound must break up. It is smoothed over about 0.3 s.

**`dsp_load_peak`** is the worst single block of the last 0.5 to 1 s. A crackle comes from a block that was late, so watch the peak. In the totals the players' peaks are added, which is an upper bound.

What to keep in mind:

- It is **the synth only**, not the whole audio thread. Samples, music files, bus effects and Godot's own mixing come on top. A low load does not prove that the sound is fine.
- **A debug build is several times slower than a release build.** Games run from the editor use the debug library. Judge a phone by an exported release build, with the overlay.
- A phone that gets hot or saves power slows its processor down, so test for some minutes.
- The time is wall-clock time: if the system interrupts the audio thread, that counts too, and shows as a single high peak.
- In a web export the browser's clock can be coarse, so single peaks are rough there.
- A player that is stopped or paused reads 0 for load and voices at once. The totals follow half a second after it was last rendered.

If the load is high:

- Lower `polyphony`, or release notes sooner: every voice that still rings costs as much as a held one.
- Use less per voice: fewer `unison` copies, fewer effects in `effect_chain`. Put a reverb in `master_effect_chain`, where it runs once.
- Raise the sound's `mod_update_rate` (8 by default; 16 updates modulation half as often).
- [Bake](sound-effects.html#bake-to-files) sounds that do not need to be played live to WAV files.
- Give the audio driver a larger buffer: the project setting `audio/driver/output_latency` (milliseconds; `.web` has its own). This rides out short peaks at the price of a later sound. It does not help when the load stays near 1. `AudioServer.get_output_latency()` shows what you got.

**`voices`** is the number of voices being rendered, those in their release included.

**`stolen_notes`** counts notes that were cut off, or with the steal policy `STEAL_DROP_NEW` not played, because all voices were busy. If you hear notes disappear, raise `polyphony` (it costs load) or shorten releases.

**`late_events`** counts notes and changes that reached the audio thread after the frame they were meant for, or that were refused because too many were waiting. It is about timing, not load: most often a frame of the game took longer than the time the music is scheduled ahead. For cues, raise `CuePlayer.lookahead` (0.15 s by default; state changes then react later). With `schedule_note()`, schedule further ahead. Avoid long frames, such as loading a level on the main thread.

**`clipped_samples`** counts output samples that had to be limited: the sound is too loud. Lower the sound's level or give it `headroom_db`.

**`non_finite_samples`** should stay 0. It counts broken samples that were silenced, usually from extreme parameter values. **`ramp_overflows`** counts parameter ramps that jumped to their value because too many ran at once. **`pending_events`** is what is waiting for a later frame.

Some clipped or stolen notes are normal in a loud, busy game. A number that keeps climbing is the one to look at.
