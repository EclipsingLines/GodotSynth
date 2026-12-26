# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- Music with several notes in one synth and a modulated pitch (vibrato, a pitch sweep) sounds slightly different from before: the modulation now moves in steps of 512 samples from the start of the stream, where each event of another note used to add a step of its own. A single note is unchanged. Measured on test renders: the level is within 0.9 dB in any 46 ms, the loudest third-octave bands within 0.3 dB (median), and single bands of a drum hit differ by up to 6 dB, about as much as a changed attack. Nobody has compared them by ear. A macro, expression or articulation source on the pitch is now followed as the sound goes. A change of `pitch`, `pitch.amount` or a `pitch.source.*` setting is heard at once, as before.
- The glide of a layered sound now moves in steps of 16 samples from its start, so it is smoother than before; in steps of a block, an effect on the whole sound that follows the pitch (a string resonator, key tracking) depended on the block size.
- A master effect tail ends on the 512-sample grid, as it did when nothing cut a block.

### Fixed

- The same music sounds the same, sample for sample, whatever the block size: offline in one `render()` call or many, with `SynthOfflineRenderer` at any `block_size`, live, and with unrelated events scheduled in between. Before, a modulated pitch, chorus and flanger phases after a pause and the ends of echo tails depended on where the blocks fell. See [The same sound offline](docs/effects.md#the-same-sound-offline), which also lists what still differs, such as unseeded noise (`tests/test_block_size.gd`).

### Added

- One instrument of a cue louder, softer, muted or on an audio bus of its own: `CuePlayer.set_track_volume(instrument, db, fade_sec)`, `set_track_muted()` and `set_track_bus()`, with their getters. Like `set_track_emitter()` they hold for every group, for `play_quantized()` notes and for cues loaded later. See [One instrument louder, softer or on its own bus](docs/adaptive-music.md#one-instrument-louder-softer-or-on-its-own-bus) (`tests/test_track_mix.gd`).
- Chord colours in cues: `chords "<0:7 5:maj7 3:sus2 4:dom7>"`, and the same in `chord()` and `voiced()`: sevenths, ninths, sixths, suspended and power chords from the key, and major, minor, diminished and augmented shapes borrowed from outside it. `n()`, `get_chord()` and `"snap": "chord"` follow. A chord without a colour is as before. See [Chord colours](docs/cue-language.md#chord-colours) (`tests/test_cue_chords.gd`).
- Baked cues for weak devices: `tools/cue_bake.gd`, **Bake...** in the **Cue** dock and the `CueBake` class render a cue's states, layers, intros, outros, fills and stingers once and write a new `.cue` that plays them through the sample engine, with the same states, rules, transitions and game code. `bind`, `game()` and random choices are frozen, and the bake lists what differs. See [Baked cues](docs/adaptive-music.md#baked-cues-the-same-music-on-a-weak-device).
- **Note Variation** on every sound: `vary_pitch`, `vary_volume` and `vary_tone` give each note its own small offset in pitch, level (only quieter) and filter cutoff, so that repeated footsteps, shots and hats no longer sound like copies. All off by default; the draws repeat, as those of a random source. Resonator notes now take a `seed` control, as other sounds do. See [Note Variation](docs/modulation.md#note-variation) (`tests/test_note_variation.gd`).
- **Cue** dock, **Record**: play on a MIDI keyboard, the computer keyboard or drawn keys, along with the playing cue or a click, and insert what you played as pattern lines in a state, on the grid and in one undo step. See [Record from a keyboard](docs/midi.md#record-from-a-keyboard) (`tests/test_cue_note_recording.gd`).
- Consonants for the formant engine: `SynthFormantConfiguration` has `mouth` (closed lips to open), `nasal` (hums), `hiss` and `hiss_tone` (from "f" to "s"), all modulated parameters. At their defaults every sound is as before. See [Formant Engine](docs/engines.md#formant-engine) (`tests/test_formant_engine.gd`).
- Talking characters: the `BabbleCharacter` tone `THROAT` speaks with the formant engine, with `size`, `tension` and `growl`, so that "mama", "sasa", "baba" and "lala" sound different. New characters `storyteller`, `monster`, `sprite` and `ghost` (also in `PRESET_NAMES`), and `from_name(name, true)` for made-up voices. Existing characters and names are unchanged. A soft limit keeps a low, small or growling throat under full scale. See [Babbling Characters](docs/babble-voices.md#a-throat) (`tests/test_babble_voice.gd`).
- **Cue** dock, **Map**: the cue's states as boxes and the ways between them as arrows, beside the text. Each arrow says what makes the switch happen (`set_state`, `when`, `after` with its shares) and how (beat or bar, fade, `sync`, fill, `stop`, `stutter`); hover gives the sentence, a click goes to the line. The state that plays and the switch that waits are lit, from the dock's playback or the running game. See [The map](docs/adaptive-music.md#the-map-the-states-and-the-ways-between-them) (`tests/test_cue_state_map.gd`).
- Tunings: `SynthTuning` (just, Pythagorean, meantone, Werckmeister III, any number of equal steps, your own tables, Scala `.scl` files) on `AudioSynthPlayer.tuning`, a `tuning just C` statement in cues, and `CuePlayer.tuning` with `tuning_amount` to drift from the game. Drums are not tuned. See [Tunings](docs/tuning.md) (`tests/test_tuning.gd`).
- `AudioSynthPlayer.crossfade_master_effects(chain, seconds)` moves from one master effect chain to another while music plays, the old one ringing out; `schedule_master_effects(chain, frame, fade_frames)` does it on an exact frame, on `SynthOfflineMixer` too, and `get_master_effects()` returns the chain in use. See [Exchanging the master effects](docs/effects.md#exchanging-the-master-effects) (`tests/test_master_crossfade.gd`).
- **Cue** dock: notes light up in the text as they play. Each word of a pattern glows at the moment its note is heard; **Light notes** turns it off. A double click on a note in the timeline puts the caret on the word that made it. See [Playing a cue in the editor](docs/adaptive-music.md#playing-a-cue-in-the-editor) (`tests/test_playing_tokens.gd`).
- A load limit for weak devices: `SynthStats.set_load_limit(0.6)` makes the synths fade out voices, those missed least first, before rendering takes too long and the sound crackles, and take them back when there is room. Off by default. `AudioSynthPlayer.load_shedding = false` exempts a player; new statistics `shed_notes`, `voice_limit` and `limited_playbacks`. See [Set a limit](docs/performance.md#set-a-limit).
- Timed switches in cues: `after 8: calm -> variation | bridge@2` leaves a state by itself once it has played that many bars, so music develops with no game code. The switch is the pair's `transition`, a `stop` or `stutter` is complete before it, weighted alternatives follow the cue's seed, and a saved position keeps both. See [Timed switches](docs/cue-language.md#timed-switches-after) (`tests/test_cue_after.gd`).
- A **Modulation** section in the inspector of every sound: each modulated parameter as one row with its source, amount, type and invert switch, **Add modulation** with settings you can hear, copy a source by menu or drag and drop, and every change one undo step.
- MIDI import: **Import MIDI...** in the **Cue** dock and `tools/cue_import_midi.gd` turn a `.mid` from a DAW into a readable `.cue` with the same notes: a state per marker, a line per voice and drum, instruments chosen by track, and a clear refusal for music that is not on a grid. `CueMidiImport` and `SynthMidiReader` do it from a script. See [Import a MIDI file](docs/midi.md#import-a-midi-file-as-a-cue) (`tests/test_midi_import.gd`).
- An effect rack in the inspector: the effects of an `EffectChain` show as cards in signal order, with sliders for their parameters, a bypass switch, drag or arrows to reorder, a menu (duplicate, reset, remove, open) and **Add effect** by kind. Every change can be undone. See [The effect rack](docs/effects.md#the-effect-rack-in-the-inspector) (`tests/test_effect_rack.gd`).
- `SynthAudioEffect.enabled`: bypass an effect without removing it. `fx<i>.<param>` still counts it. Saved sounds load and sound as before.
- Libraries for more platforms: Linux arm64 (Raspberry Pi with a 64-bit system), Windows arm64, Android x86_64 (the emulator on a PC) and web exports with **Thread Support** on. See [Platforms](README.md#platforms) for what has been run. The web libraries are built with Emscripten 4.0.20, as Godot 4.7's web templates are.
- `CuePlayer.stutter(bars, into)`: the beat repeat. The whole cue plays one slice over and over for `bars` bars, then goes on where it would have been. Also a `"stutter"` event in a `cue_render` scenario, and part of a session saved from the **Cue** dock. See [Stutter](docs/adaptive-music.md#stutter) (`tests/test_cue_stutter.gd`).
- `stutter B [into N]` on a cue `transition`: over the last `B` bars before the switch the old state repeats a slice of its notes. See [Stutter](docs/cue-language.md#stutter).
- Drum kits: `SynthDrumKitConfiguration` plays a whole kit as one sound, the note picking the drum. Each `SynthDrumKitPiece` has its key, level and pan, and choke groups let a closed hat cut the open one, on the exact sample. `presets/drums/drum_kit.tres` is a kit on the General MIDI keys.
- `CuePlayer.tape_stop(seconds)`: the music winds down like a record that is switched off, then the player stops and emits `tape_stopped`.
- `stop B` on a cue `transition`: the old state winds down over the last `B` bars before the switch, and the new one starts at full speed.
- `AudioSynthPlayer.schedule_pitch_scale_ramp()` and `SynthOfflineMixer.schedule_pitch_scale_ramp()`: a sample-timed ramp of the pitch of the voices, on top of `pitch_scale`. `schedule_silence()` on both ends all sound on an exact frame, effect echoes too.
- Shape one note while it sounds: a pitch bend and four expression values per note, with sample-timed ramps. `SynthNoteContext.bend()` and `express()`, `schedule_note_bend()` and `schedule_note_expression()` on `AudioSynthPlayer` and `SynthOfflineMixer`, and the modulation source `SynthExpressionModSource` to put a value on any parameter. See [Shaping One Note While It Sounds](docs/modulation.md#shaping-one-note-while-it-sounds) (`tests/test_note_expression.gd`).
- Granular playback in the sample engine: `SynthSampleConfiguration.granular` plays a recording in short overlapping grains, so that `speed` (also 0, frozen, and backwards) changes without the pitch and the pitch without the length. Also `position`, `grain_size`, `overlap`, `spray`, `pitch_spray` and `grain_spread`, all modulated parameters. See [Grains](docs/engines.md#grains-stretch-freeze-scatter) (`tests/test_granular.gd`).
- A sample engine: `SynthSampleConfiguration` plays an `AudioStreamWAV` as an instrument, pitched by the note from `root_note`, with forward and ping-pong loops (or the file's own), `reverse`, `one_shot` and the parameters `amplitude`, `pitch` and `start`. See [Sample Engine](docs/engines.md#sample-engine) (`tests/test_sample_engine.gd`).
- Stems and loops from a cue: `cue_render --stems <folder>` and **Export stems...** in the timeline write one WAV per instrument that add up to the mix; `cue_render --loop <state>` and **Export loop...** write a state as a WAV that repeats without a gap, its tail folded onto its start, and that Godot imports as a loop. `CueRenderer.render_loop()` and `SynthOfflineMixer.render_stems()` do the same in code. See [Stems](docs/adaptive-music.md#stems-one-file-per-instrument) and [Loops](docs/adaptive-music.md#loops-a-state-as-a-wav-that-repeats) (`tests/test_stems_loops.gd`).
- **Check mix** in the **Cue** dock and `tools/cue_mix_check.gd`: renders every state of a cue and says what clips (and what to turn down), which state is silent, where notes are cut off, how loud the states are and what each instrument costs, without listening. It says what it could not check. `CueMixCheck.run()` does the same in code. See [Check the mix](docs/adaptive-music.md#check-the-mix) (`tests/test_cue_mix_check.gd`).
- **Cue** dock, **Game**: see the music of the game run from the editor (state, section, the switch that waits, bar and beat, tempo, key, params) and steer it with its states, stingers and param sliders. **Save session...** writes what was played as a scenario that `tools/cue_render.gd` renders again. A game that nobody watches does nothing extra.
- Edit while the game runs: in a game run from the editor, a change to a saved sound in the inspector is heard at once, and a saved `.cue` takes over on the next bar at the same place in its progression, or after a switch that is under way. Nothing to set up, nothing in release builds, and **Editor Settings > Godot Synth > Live Editing** turns it off. `CuePlayer.reload_source()` does the cue part from code; See [Editing while the game runs](docs/adaptive-music.md#editing-while-the-game-runs) (`tests/test_live_editing.gd`).
- Cues: patterns play the chords. `chord()` reads the numbers of `n()` as notes of the chord playing (`0` root, `1` third, `2` fifth, `3` the root an octave up), the same chord `get_chord()` names, so `chords "<0 5 2 6>"` drives pads, arpeggios and basses in every state. `voiced()` is the same with smooth chord changes, and both take a progression of their own. See [Playing the chords](docs/cue-language.md#playing-the-chords) (`tests/test_cue_chords.gd`).
- Save and resume the music of a cue: `CuePlayer.get_position_data()` describes what is heard (state, bar, params, layers, seed, waiting switch), and `play_from()` goes on from there, or from a hand-written `{"state": "combat", "bar": 8}`, with long notes that still sound and an optional fade-in. The offline renderer takes it as `"from"` in a scenario. `SynthTransport.start()` can start at any cycle. See [Saving and resuming the music](docs/adaptive-music.md#saving-and-resuming-the-music) (`tests/test_cue_resume.gd`).
- A timeline in the **Cue** dock: a piano roll of what the open cue will play, with its states, intros, fades and scripted events (state changes, stingers, params), playback with a playhead, and WAV export with a loudness summary, all without running the game. See [The timeline](docs/adaptive-music.md#the-timeline-see-hear-and-export-a-cue) (`tests/test_cue_timeline.gd`).
- A second oscillator for the virtual analog engine: `VASynthConfiguration.osc_b` with its own waveform, `osc_b_pitch`, `osc_b_mix`, hard sync (`osc_b_sync`), ring modulation (`osc_b_ring`) and phase modulation of the first oscillator (`osc_b_fm`), the four amounts movable by name and by modulation. Off by default; other sounds are unchanged. See [Oscillator B](docs/engines.md#oscillator-b) (`tests/test_second_oscillator.gd`).
- Three waveforms: Pink Noise, Brown Noise and Pitched Noise (a sample and hold that follows the note), repeatable with a note's `seed`.
- Four preset files: `synth/sync_lead`, `struck/fm_bell`, `struck/metal_hit` and `sfx/engine_rumble`.
- A formant engine for voices: `SynthFormantConfiguration` sings, roars and growls with the knobs `vowel`, `size`, `tension`, `breath`, `growl`, `vibrato`, `pitch` and `amplitude`, and up to six `singers` for choirs. Seven presets under `presets/voice/`, and a `.vowel()` control for cues that play a saved formant sound. See `docs/engines.md`.
- **Variations...** on a sound or a sound-effect recipe in the inspector: a grid of eight relatives to hear, breed, mix, use (with undo) or save. `SynthSoundMutator.mutate()` and `cross()` do the same in a game. See [Variations](docs/presets.md#variations) (`tests/test_sound_variations.gd`).
- A **Look** section under the inspector's play strip shows a note of the sound: waveform, spectrum, spectrogram and the curves of its modulated settings, over an earlier or a kept version that can be heard again. `SynthAnalyzer` gives the spectrum, spectrogram and peak frequency of samples in code. See [See what a sound does](docs/presets.md#see-what-a-sound-does) (`tests/test_sound_view.gd`).
- Cues: `duck pad by kick to 0.4 over 0.25` dips an instrument on every hit of another and lets it swell back, with no compressor or side-chain bus. The dips are on the exact frame and the same live and rendered offline. `AudioSynthPlayer.schedule_gain_ramp` has a fourth stage (3) for it.
- A **Sounds** dock in the editor: every synth sound and sound effect recipe of the project with its waveform and tags, to search, filter, hear with one click, drag onto a player and copy out of the addon in one step. The ready-made recipes have tags now. See [The Sounds dock](docs/presets.md#the-sounds-dock) (`tests/test_sound_browser.gd`).
- Layered sounds: a `SynthLayeredConfiguration` plays up to four sounds (`SynthLayer`: virtual analog or resonator, with key and velocity ranges, `transpose`, `detune`, `volume_db`) as one instrument, with an effect chain on their sum and their parameters as `layer<i>.<name>`. Three preset files: `drums/click_kick`, `synth/sub_pad` and `struck/bell_string`. See [Layered Sounds](docs/engines.md#layered-sounds) `AudioStreamGeneratorEngine` gained `resolve_parameter()` and `duplicate_engine()` (`tests/test_layers.gd`).
- Bake sounds to WAV files from the editor: a `SynthBake` resource writes a `SynthConfiguration` or a `SynthSfxRecipe` to WAVs, with several takes in an `AudioStreamRandomizer`. **Bake to WAV...** on a sound, **Project > Tools > Bake synth sounds**, and `bake/bake_all.gd` (with `--check`) for the command line. See [Bake to files](docs/sound-effects.md#bake-to-files) (`tests/test_bake.gd`).
- `SynthSfxRecipe.render_shot()` and `SynthSfxRecipe.to_wav()`.
- Tempo in cues: a state may have its own (`state combat tempo 140:`), a transition may glide to it (`transition explore -> combat on bar tempo 2`), and `bind tempo <- danger 90..140` lets a param drive it. The same live and in `cue_render`, with beat signals, `judge()` and LFOs and delays in beats following. `SynthTransport.set_cps_at()`, `get_cps_at()`, `get_segments()`, `manual_tempo_send` and `send_tempo()` are what they are built on. Cues without these play as before. See [Tempo](docs/cue-language.md#tempo) (`tests/test_cue_tempo.gd`).
- Unison for the virtual analog engine: `VASynthConfiguration.unison` (1 to 7 copies of the oscillator), `unison_detune` (cents) and `unison_spread` (mono to hard left and right), the last two movable by name and by modulation like `pulse_width`. A voice with more than one copy is stereo, its effects included. Off by default; other sounds are unchanged. Two preset files show it: `synth/wide_pad` and `synth/unison_lead`. See [Unison](docs/engines.md#unison) (`tests/test_unison.gd`).
- Positional sound: `AudioSynthPlayer.host_path` (or `set_host()`) plays the synth through an `AudioStreamPlayer2D` or `AudioStreamPlayer3D`, with notes, scheduling and the frame clock unchanged. The host's `pitch_scale` and Doppler change the pitch of the voices; the host gets a mono mix. See [Positional Audio](docs/positional-audio.md) (`tests/test_positional.gd`).
- `CuePlayer.set_track_emitter(instrument, node)` lets one instrument of a cue be heard from a 2D or 3D player, in time with the rest.
- A demo, `positional/positional_demo.tscn`.
- Times in beats that stay on the grid of the music: `LFO.sync` (from the note's start or from the position of the music) with `LFO.beats`, and `delay_beats` on `DelayEffect`, `PingPongDelay` and `TapeDelay`. `AudioSynthPlayer.tempo` and `schedule_tempo()` set the tempo, as do `SynthOfflineMixer.schedule_tempo()` and a new last argument of `SynthOfflineRenderer`; a `CuePlayer`, a `SynthTransport` and `cue_render` give theirs to their sounds. See [In Time With the Music](docs/modulation.md#in-time-with-the-music) (`tests/test_tempo_sync.gd`).
- Three new modulation sources: `SynthCurveModSource` (a drawn `Curve`, once or looped), `SynthStepModSource` (up to 32 values with glide) and `SynthRandomModSource` (a new value per note or several per second, repeatable). `SynthOfflineRenderer` and notes queued straight on a playback now have voice ids, as a player's notes do.
- `SynthStringResonator`, an effect that makes the oscillator the exciter of a string tuned to the note (Karplus-Strong), with `decay`, `damping`, `transpose`, `fine`, `position` and `mix`. It follows glide, pitch modulation and `pitch_scale`. See [String resonator](docs/effects.md#string-resonator) (`tests/test_string_resonator.gd`).
- `key_tracking` on the filters with a cutoff (all but `FormantFilter`): the cutoff follows the keyboard, at 1 in octaves. Off by default.
- `SynthNoteContext.get_sounding_note()`: the pitch a note is sounding.
- Three preset files for the resonator: `synth/plucked_string`, `struck/mallet` and `synth/bowed_string`.
- Intros and outros of cue states: `intro 2:` plays once when the state is entered, before its lines and layers, and `outro 1:` when it is left, before the next state comes in. `skip outro` on a transition leaves at once. An outro that has begun is finished, then the state asked for last is entered, which may be the one just left. `sync` entry skips the intro (`tests/test_cue_sections.gd`, `tests/test_cue_sections_model.gd`).
- `CuePlayer.change_cue()` and `change_source()`: change to another cue on the next bar (or beat, or "4 bars") of the running one without stopping the music, as a cut or an equal-power fade, with a start state and params for the new cue. The signal `cue_changed` fires when the change is heard, and `get_pending_cue()` tells what is waiting.
- `AudioSynthPlayer.schedule_release_all(frame)`: `stop_all_notes()` at a frame of the audio clock, also while the player has a host.
- Rules in cues: `when danger > 0.6 for 1: explore -> combat` switches state by itself as the game's params change, `state combat hold 4:` keeps a state for at least 4 bars, and `CuePlayer.rules_enabled` turns the rules off. The switch is that of `set_state()`, which still wins over a rule. A demo, `cue/demo/rules_demo.cue` (`tests/test_cue_rules.gd`).
- `CuePlayer.get_section()` and the signal `section_changed(state, section)`: which part is playing, `"intro"`, `"body"` or `"outro"`.
- The cue demo's `combat` state has an intro and an outro.
- The built-in presets are also files, under `addons/godot_synth/presets/`: drag one onto a player, duplicate and change it, or contribute one without C++ ([Preset Files](docs/presets.md)). Each sounds like its class, turned down with `headroom_db` to a common level, and carries a suggested note and tags as metadata. The classes are unchanged
- A drum engine: `SynthDrumConfiguration` with nine models (kick, snare, closed and open hat, clap, tom, rimshot, cowbell, cymbal) and the parameters `amplitude`, `decay`, `tone`, `snap`, `sweep`, `pitch` and `drive`. Hits are one-shots that ignore note-off and free their voice by themselves; in mono and legato a hit that rings out ends the notes held under it, and a `seed` control repeats a hit sample for sample. Ten preset classes and files under `presets/drums/`. See [Drum Engine](docs/engines.md#drum-engine) (`tests/test_drum_engine.gd`).
- Level meters: `AudioSynthPlayer.meter_enabled`, `get_level()`, `get_peak()`, `get_band_level()` (low, mid, high; no FFT) and `meter_release_ms`, and on `CuePlayer` `meter_enabled`, `get_level(instrument)` and `get_band_level(band, instrument)`. Off by default; the sound is the same either way. See [Make things move with the music](docs/adaptive-music.md) (`tests/test_level_meter.gd`).
- `SynthLevelModSource`: any parameter can follow the loudness of its own synth, such as an auto-wah or a ducking reverb. It sounds the same live, offline and for every block size. Echoes of `ReverseDelay` and `MultiTapDelay` that it raises ring out. See [Following the level](docs/modulation.md).
- Saved sounds (every `SynthConfiguration`) show the waveform of one note as their thumbnail
- The inspector's play strip starts at a sound's `synth_note` metadata, if it has one
- Named layers in cue states: `layer drums when danger > 0.5 fade 2:` with its own lines. A layer plays in phase with its state all the time and fades in and out with a param, with hysteresis (`margin`), also for notes that are already sounding. A state's crossfade and a layer's fade multiply. A silent layer does not play instruments of the role `drums`, and is left out of `note_played` and `get_upcoming_notes()` (`tests/test_cue_layers.gd`).
- `sync` on a transition: the new state enters in phase with the one it replaces instead of starting over.
- `bind inst.gain <- param` now changes the volume of the instrument's players, also of sounding notes.
- A `stage` argument on `schedule_gain_ramp` of `AudioSynthPlayer` and `SynthOfflineMixer`: three output gains that ramp on their own and multiply.
- The cue demo's `explore` state has a drum layer that joins with the danger slider, and goes to `tense` in phase.
- Code completion in the **Cue** dock, as you type and on Ctrl+Space: statements, functions, methods, instruments (project catalog and saved patches included), scales, notes, the states and params of the file and an instrument's controls, with a hint of the arguments inside a call (`tests/test_cue_completion.gd`, `tests/test_cue_typing.gd`)
- Help on hover in the **Cue** dock, with signatures and examples, and wavy underlines under the words that errors and warnings are about
- Statistics, to answer "is it the synth?": `AudioSynthPlayer.get_stats()` (DSP load and its peak, voices and the counters) with `get_dsp_load()`, `get_dsp_load_peak()` and `get_active_voice_count()`, `SynthStats.get_totals()` for all synths, `SynthMonitors.add()` for graphs in Debugger > Monitors and a `SynthStatsOverlay` control for the screen. See [What does it cost?](docs/performance.md) (`tests/test_synth_stats.gd`).
- The cue language reference has a table of keywords, and its function table says what each function does.
- An **Instruments** dock for the project's cue catalog: add a saved patch by dragging it in, name it, hear it, pick which of its settings cues may move, set its level with **Measure** and save. No JSON by hand; a file written by hand keeps everything that is not changed in the panel (`tests/test_instrument_rack.gd`).
- `schedule_parameter_ramp(name, value, frame, ramp_frames)` on `AudioSynthPlayer` and `SynthOfflineMixer`: a sample-timed glide without stepping noise. A straight line, or equal ratios for a `cutoff`. A player runs 64 ramps at once; `get_ramp_overflow_count()` counts the ones that had to jump.
- Master chain effects can be changed while they play, as `master.fx<i>.<param>` in `set_parameter`, `schedule_parameter`, `schedule_parameter_ramp`, `has_parameter`, note controls and cue catalog targets.
- The music's time as a game can use it, on `CuePlayer`: the signals `beat`, `bar` and `note_played`, emitted when the thing is heard; `get_heard_cycle()`, `get_beat_phase()`, `get_bar_phase()` and `get_time_to_next()`; `judge()` for how early or late a press was, with `input_offset_ms` for the delay of the input; `get_upcoming_notes()` with the signal `upcoming_notes_changed`, for showing notes before they sound; and `calibration_offset_ms` (`tests/test_music_clock.gd`, `tests/test_music_clock_drivers.gd`). The clock stays even on drivers whose block is not the mixer's, and follows a change of the output latency.
- Silent instruments: the built-in `marker`, and `"silent": true` in a catalog, for gameplay events written as a pattern.
- A demo of the above, `cue/demo/music_clock_demo.tscn`.
- Mono and legato voices with glide: `SynthConfiguration.voice_mode` (poly, mono, legato), `glide_time` and `glide_mode`, a per-note `glide` control, and `glide(seconds)` in cues for saved patches with such a voice. Legato takes over without a new attack, releasing the sounding note goes back to the last one held, and glides are the same live and offline at any block size. Off by default; polyphonic sounds are unchanged. See [Mono, legato and glide](docs/modulation.md#mono-legato-and-glide) (`tests/test_mono_glide.gd`).
- `BabbleVoice` and `BabbleCharacter`: characters that babble their dialogue, one short voiced sound per syllable, with the text revealed in step in a `RichTextLabel` or `Label`. Five ready characters, voices derived from a name, and a demo scene.
- The cue controls `attack`, `decay`, `sustain` and `release` work on every built-in instrument where they make sense, in seconds (sustain 0 to 1), and `pan` (0 left, 0.5 centre, 1 right) on every instrument that makes a sound. A longer `decay` opens the hi-hat. Saved patches with an ADSR, and resonator patches, have them without any mapping. A cue that already wrote one of these controls on a built-in instrument now sounds different: before, it did nothing.
- Parameter names that reach inside a modulation, in `set_parameter`, `schedule_parameter`, `schedule_parameter_ramp`, `has_parameter`, note controls and catalog targets: `<param>.amount`, `<param>.source.<field>` and `<param>.note`, such as `amplitude.source.decay` or `fx0.cutoff.source.rate`. A note's own value lasts for that note (`tests/test_envelope_controls.gd`).
- `pan` as a parameter of `AudioSynthPlayer` and `SynthOfflineMixer`: equal power per voice.
- The warning `W_UNKNOWN_CONTROL` when a cue pattern sets a control that its instrument does not have, also in intros and outros.
- Cue catalog entries can name a saved patch (`config`: a saved `VASynthConfiguration` or `ResonatorSynthConfiguration`) instead of a built-in `preset`.
- Project setting `godot_synth/cue/project_catalog`: your own catalog, merged over the default one. Exports with selected scenes or resources include it and its patches.
- `detune` control (cents) on the `arp`, `bass`, `lead` and `pad` instruments.
- Macros: one game value that moves many settings of a sound. `SynthMacro` entries in `SynthConfiguration.macros`, a modulation source `SynthMacroModSource` for any parameter (engine, voice and master effects), `set_macro`, `get_macro`, `has_macro`, `get_macro_names` and `schedule_macro` on `AudioSynthPlayer`, `schedule_macro` on `SynthOfflineMixer`, and `macro.<name>` as a parameter name, also as a cue catalog target. Changes glide, for notes that are already sounding too (`tests/test_macros.gd`).
- `CuePlayer.play_quantized(instrument, note, quant, options)`: single sound effects on the music's beat grid (`"now"`, `"beat"`, `"bar"`, `"beat/N"`), each instrument on its own player, with a longest wait, and `prepare_one_shots()`, `one_shot_bus` and `get_dropped_one_shot_count()`.
- `CuePlayer.key` with `snap_note()` and `scale_note()`, to keep those effects in the key of the music.
- `CuePlayer.get_upcoming_notes("")` returns the notes of every instrument at once, and each note says its `"instrument"`.
- `CueReactive`: a node that makes a property or a shader uniform follow the notes of a cue's instruments (a light that flashes with the kick), timed by the music as it is heard, with a rise that can start before the hit. Set up in the inspector, no code and no FFT. See [Visuals that follow the music](docs/adaptive-music.md#visuals-that-follow-the-music) (`tests/test_cue_reactive.gd`).
- The cue demo has a "Pick up coin" button.
- Sound effects from recipes: `SynthSfxPlayer.play("coin")` plays one of 13 ready-made sounds, a little different every time, with a seed to hear a shot again, limits on simultaneous shots, and your own `SynthSfxRecipe` resources with variations and an optional second layer. `SynthSfxGenerator.make()` and `mutate()` make new ones, `SynthSfxRecipe.bake()` renders one to an `AudioStreamWAV`, and there is a demo scene (`tests/test_sfx.gd`).
- A `seed` control on `VASynthConfiguration` voices: a note sent with a seed of 1 or more repeats sample for sample, noise included. Without one, nothing changes.
- A cue editor in the **Cue** bottom dock: double-click a `.cue` file to edit it with highlighting, comment toggling and find. Errors and warnings from the same check as `cue_check` mark their lines while you type and are listed below the text. It handles several open files, files changed, moved or deleted by other programs, and read-only files; text left unsaved is offered again the next time (`tests/test_cue_editor.gd`)
- MIDI export: `cue_render ... --midi song.mid` writes what a cue played as a standard MIDI file, one track per instrument with its tempo changes, for a DAW. `SynthMidiFile` and `CueMidiExport` do it from a script. See [MIDI](docs/midi.md) (`tests/test_midi_file.gd`).
- MIDI keyboards: a `SynthMidiInput` node plays an `AudioSynthPlayer`, with velocity, sustain pedal, pitch bend and mod wheel. The keyboard test scene has one. See [MIDI](docs/midi.md) (`tests/test_midi_input.gd`).
- A key and chords in cues: `key D:minor` and `chords "<0 5 3 4>"`, for the file and per state, and `scale()` without an argument, which uses the key of the state that plays it. `CuePlayer` follows them: `get_key()`, `get_chord()`, `snap_note()`, `scale_note()` and `play_quantized`, which also takes `"snap": "chord"`. `CuePlayer.key` still wins when it is set. A cue with a key makes `play_quantized` snap its notes although the game set no key. The cue demo has both (`tests/test_cue_key.gd`).
- The **Cue** dock plays the open cue, saved or not, without running a scene: play and stop (Alt+Enter, Alt+Period), buttons for states and stingers, sliders for params, volume, tempo and bar:beat position, and **Update** to hear an edit from the same state and param values (`tests/test_cue_audition.gd`)
- Without the native library the editor now shows a **Cue** dock that says so.
- `steal_policy` on `AudioSynthPlayer` (quietest released note, oldest note, or drop the new one) and as a third argument of `SynthOfflineMixer.add_track`.
- `get_stolen_note_count()` on `AudioSynthPlayer` and `SynthOfflineMixer`.
- The **Instruments** dock works with every kind of control target: macros are offered for a patch that has them, targets such as `fx0.cutoff.amount` or `decay.note` are no longer shown as "not in this sound", the sliders under **Hear it** are heard for all of them (`pan`, a resonator's decay and release, a hi-hat's ring), and a preset file added to the catalog keeps its `synth_note` as the default note.

### Changed

- `AudioSynthPlayer.schedule_note()` takes a fractional note; before, the fraction was cut off.
- `KeyboardTrackingModSource` uses the note with its fraction instead of cutting it off, so that it follows a tuning. Whole keys give the same value as before; fractional notes now track between the keys.
- `SynthTransport` now sets `tempo` on its players, at the start and at each tempo change, with `beats_per_cycle` (4) beats to a cycle. Only LFOs and delays in beats can hear it; `beats_per_cycle = 0` turns it off.
- `pitch_scale` on `AudioSynthPlayer` (including a `CuePlayer`'s players) now changes the pitch of the voices; before, it was ignored.
- A cue with `bind x.gain <- p`, which loaded but did nothing, now changes that instrument's volume.
- `bind` on `velocity` or `legato`, which did nothing, is refused (`E_BIND_CONTROL`).
- A gain ramp (`schedule_gain_ramp`) that arrives late, after a long frame, still ends on its frame, over 256 frames at least, instead of taking its whole length from then on.
- A faster sound engine with the same output, sample for sample. On x86_64 Linux, plain virtual analog voices take less than half the time they took before, and voices with a filter about a third (`tools/bench.sh`).
- A control bound to a param in a cue glides over the scheduling window instead of stepping, live and offline. The first value is still set at once.
- A scheduled parameter change takes one place in a player's event queue instead of one per voice.
- `CuePlayer.state_changed` is emitted when the switch is heard (the audio clock corrected by the output latency) instead of when it is mixed, together with the `bar` and `beat` of that moment. After `stop()` a switch that was not yet heard is not reported.
- `E_UNKNOWN_CONTROL` now says which controls the instrument has.
- `schedule_parameter` and `schedule_parameter_ramp` warn about a name no voice has, instead of doing nothing silently.
- `CueRenderer`, without a `tail_sec` of its own, renders on for as long as a cue lengthens a release or a ringing decay.
- `LFO`: a `rate` that changes while the source runs keeps the wave where it is instead of jumping. So `get_value()`, called from a script after `rate` was set, goes on from the phase it had instead of giving the value of the new rate.
- A catalog reports instrument names a cue cannot write, and leaves those entries out.
- A catalog reports unknown keys and control names. A control named `gain`, `velocity` or `legato` is left out.
- A control whose target the sound does not have is reported once when a cue loads (`W_CATALOG`) and then ignored.
- The cue language reference gives the include filter for exports of selected scenes or resources, which "selected scenes" mode cannot do without.
- A note gets its voice on the frame it starts instead of when it is scheduled, so a full pool cuts fewer notes: released notes, the quietest first, before any held one.
- `SynthOfflineMixer` chooses voices exactly as `AudioSynthPlayer` does. It now takes free voices in turn rather than the lowest, so renders can differ from earlier versions in oscillator phase.

### Fixed

- Exchanging a player's master effects (assigning a configuration with another `master_effect_chain`) no longer cuts off the old reverb or echo tail or clicks: the two chains crossfade over 8 ms and the old one rings out, for at most 12 seconds. Assigning the same configuration again does the same, where it used to empty the effects.
- Web exports: an `AudioSynthPlayer`, and the player it is heard through (`host_path`), now have `playback_type` **Stream**, so Godot no longer warns "trying to play a sample from a stream that cannot be sampled" each time a synth starts. The host gets its own `playback_type` back when the synth leaves it or it is given another stream.
- Fewer chances for a rare crackle: the audio thread took a lock in the engine each time it looked at a voice, moved a voice or a queued note along, or swapped the master chain. It no longer does. Contributors can check the mix with `bash tools/rt_check.sh`.
- Quitting while a synth was sounding, or just after, could still crash Godot now and then (about 1 or 2 of 100 times): its audio thread mixed the last bit of sound after the extension had shut down. The extension now waits for that mix first, 0.3 seconds at most.
- The `unison` property of `VASynthConfiguration` had no label in the inspector.
- In mono and legato, a resonator note that rang out with a voice effect on it made the notes held under it sound again.
- Loading or changing the cue of a `CuePlayer` no longer deletes nodes that you put under it, only its own.
- `stop()` or `play()` on an `AudioSynthPlayer` no longer clicks when the audio thread is held up for more than 100 ms (a second `play()`, or a note after `stop()`, before it goes on still can), and `restart_stream()` with a host no longer can while the audio thread mixes in the middle of it.
- `play()` on an `AudioSynthPlayer` that was already playing left every later note unheard.
- A state that is switched back to while it still fades out goes on from the gain it has instead of dropping to silence, and a state left while it fades in goes down from where it got to.
- Loading a cue whose saved patch cannot be loaded no longer leaks an `AudioSynthPlayer`.
- A player freed by other code no longer leaves the audio locked, and so silent, when `CuePlayer` or `SynthTransport` stops.
- Parameter changes are applied on the audio thread without emitting the `changed` signal there.
- `set_parameter()` on a paused or stopped player is no longer undone by a change that was queued before it.
- A note taken from its voice fades out over 3 ms instead of stopping from one sample to the next, which clicked.

Planned:

- Chord Engine Implementation
- FM Engine Implementation
- Wavetable Engine Implementation
- SIMD optimizations
- Sound preloading
- Step sequencer
- Gold braided cable emulation

## [v0.97] - 2026-12-22

### Added

- An in-editor class reference: press F1 or Ctrl+click a class in the script editor to read about it, its properties and methods, with units, ranges and defaults. It covers the extension's classes, resonator engine included, and `CuePlayer`, `CueFile` and `SynthImpactSounder`. The extension's reference is built into the editor and `template_debug` libraries. Current defects are marked "Known issue".
- Editor icons for the extension's classes and for `CuePlayer`, `CueFile` and `SynthImpactSounder`
- When the native library is missing, the editor plugin now shows one dialog with links to the releases and build instructions, instead of failing while loading its inspector scripts
- `Chorus`, `Flanger` and `Phaser` effects with modulated parameters, true stereo on `master_effect_chain` and mono processing on a voice. Chorus is meant for the master chain, as a copy per voice is costly (`tests/test_modulation_effects.gd`)
- `SynthOfflineRenderer.render_note(config, note, velocity, duration, release_at, sample_rate, block_size)` renders one note to a `PackedFloat32Array` without an audio device, and `tests/offline_render.gd` uses it as a headless regression test
- `SynthAudioEffect.set_sample_rate()` / `EffectChain.set_sample_rate()`
- `SynthConfiguration.master_effect_chain`: an optional effect chain processed once on the stereo mix of all voices, after the per-voice `effect_chain`. It's off (empty) by default, so existing presets sound the same. `PingPongDelay` and `Reverb` run in true stereo there; other effects run on left and right separately.
- `Reverb` is registered again, meant for `master_effect_chain` (one instance for the whole mix instead of one per voice)
- `SynthConfiguration.soft_clip` and `headroom_db`, both off by default: a zero-latency soft clip that leaves low levels untouched and never passes full scale, and an attenuation before the clip stage
- `AudioSynthPlayer.get_clipped_sample_count()` and `get_non_finite_sample_count()`, also on `SynthAudioStreamPlayback` and `SynthOfflineMixer`
- `AudioSynthPlayer.is_master_chain_bypassed()` (and the same on `SynthAudioStreamPlayback`) reports that a master effect chain which ran away is being left out
- An optional `trim_db` per instrument in the cue catalog, set from measured levels, and `tests/test_preset_levels.gd`, which checks every preset and catalog instrument for NaN, clipping and silence
- A documentation section on the output stage and on limiting the synth bus
- `SynthOfflineRenderer.render_note_stereo(...)` renders a note through the master chain to a `PackedVector2Array` (x = left, y = right)
- A physical modelling engine for plucked strings and struck objects: `ResonatorSynthConfiguration` with a string mode (extended Karplus-Strong) and a modal mode (ten resonators with tables for wood, metal, glass, bell, membrane and tube), the presets `NylonStringPreset`, `HarpPreset`, `MarimbaPreset`, `BellPreset` and `GlassPreset`, and notes that end by themselves once they have rung out. `SynthImpactSounder`, added as a child of a `RigidBody2D` or `RigidBody3D`, turns its collisions into notes (`tests/test_resonator_engine.gd`)
- The ADSR graph in the inspector has drag handles for attack, decay, sustain and release. One drag is one undo step, a right click or Escape cancels it, and the handles don't edit read-only resources
- `SynthAudioStreamPlayback.get_mixed_frames()` counts every frame a playback has mixed, silent or not, so a transport can use it as a sample-exact clock. `render_offline(frames)` mixes a playback on the calling thread without the audio server, and `queue_note()` / `queue_note_off()` feed it notes headlessly (see `tests/test_transport_clock.gd`)
- An audition strip at the top of every `SynthConfiguration` in the inspector: Play, Once, Loop, Stop, velocity, octave and two octaves of keys, played by mouse, by the computer keyboard while the keys have focus, or by MIDI (off by default). Base value edits reach held notes at once; other edits restart the held or last note. It never changes the resource (`tests/test_audition.gd`)
- Events in `SynthAudioStreamPlayback` now honour their `frame`: a `SynthNoteEvent` stamped mid-block takes effect on exactly that frame, `queue_note_at()` schedules note-on and note-off frames, and `get_late_event_count()` reports events that arrived after their frame (see `tests/test_transport_schedule.gd`)
- `AudioSynthPlayer.get_mixed_frames()` reads its playback's audio clock, `schedule_note()` queues a note-on, note-off and per-voice controls at exact frames, `schedule_parameter()` queues a parameter change at a frame, and `restart_stream()` restarts the player and re-acquires its playback so several players can start together inside one `AudioServer.lock()` (see `tests/test_player_schedule.gd`)
- `SynthOfflineMixer` renders several tracks of frame-scheduled notes and parameter changes to a `PackedVector2Array` without an audio device. Each track goes through its own `SynthAudioStreamPlayback`, so offline output uses the same voice, effect and master-chain path as live play. Two mixers given the same calls produce bit-identical output; splitting one long `render()` into several calls is not guaranteed bit-identical, because the engine's modulation update phase restarts per chunk. Frames are samples at `init()`'s rate, and per-note controls persist on the voice like in `AudioSynthPlayer` (`tests/test_offline_mixer.gd`)
- `AudioSynthPlayer.schedule_gain_ramp()` and `SynthOfflineMixer.schedule_gain_ramp()` queue a sample-accurate gain ramp (a step when `ramp_frames` is 0) that fades the stereo output after the master bus, so effect tails fade with it. The initial gain is 1 and the target is clamped to [0, 4] (`tests/test_gain_ramp.gd`)
- Parameter and control names of the form `fx<i>.<param>` (for example `fx0.cutoff`) address parameter `<param>` of effect `i` (0-based, in chain order) in a voice's effect chain, in `AudioSynthPlayer.set_parameter()`, `schedule_parameter()`, `schedule_note()` controls and the same calls on `SynthOfflineMixer`. `AudioSynthPlayer.has_parameter(name)` reports whether a name resolves (`tests/test_fx_params.gd`)
- An adaptive cue runtime: `CuePlayer` loads a `.cue`, creates one player per (group, instrument), and drives the conductor from the transport's audio clock (`tests/test_cue_player.gd`)
- `CuePlayer.keep_playing_when_paused` keeps the cue running while the tree is paused (off by default)
- `CuePlayer.bus` and `CuePlayer.volume_db`, applied to every player of the cue and live when changed
- `CuePlayer.set_tempo(bpm)` (up to 1000 bpm) and `get_tempo()`; the change starts on a bar line. `SynthTransport` drops tempo segments the audio clock has passed, so changing tempo often does not grow its map
- `CuePlayer.override_seed` and `seed_override` give a cue another seed than its file's `seed` line, from the next load
- `CuePlayer` exposes a loaded cue as properties, `state` and `params/<name>`, so `AnimationPlayer`, `Tween` and the remote inspector can drive it; `CueConductor.start()` takes an optional starting state
- `CuePlayer.prebuffer(seconds)` schedules further ahead once, before a blocking load, and returns how far it got (also `get_scheduled_ahead()`); `CuePlayer.lookahead` is exported; `get_late_event_count()` (late or refused events) on `AudioSynthPlayer` and, summed over its players, on `CuePlayer`; `AudioSynthPlayer.get_free_event_slots()`
- `docs/adaptive-music.md`, a quickstart for `CuePlayer`
- `tools/cue_render.gd`, a headless cue-plus-scenario to WAV renderer; `--analysis <json>` also writes a JSON report that combines the audio and event analysis per section with plain-English summary lines
- `tools/cue_fuzz.gd`, a grammar-driven fuzzer for the cue language that runs cases in child processes and minimises failures, and `CueGbnf.generate()`, which draws random sentences from a GBNF grammar (`tests/test_cue_fuzz.gd`)
- Safety limits for cues: source length, nesting depth, repeat counts, events per cycle, query work per cycle and per second, time resolution and the number of players. A cue past one is rejected with an `E_LIMIT_*` error when it is loaded (section 10 of `docs/cue-language.md`). `CuePlayer.set_tempo()` refuses a tempo at which the loaded cue would pass the work limit
- `docs/cue-language.md`, the cue language reference, with its function table generated from `CueLib.FUNCTIONS` and its instrument table generated from the catalog. `tools/cue_reference.gd` regenerates both tables, and `--check` fails when the page is out of date
- `.cue` files are resources (`CueFile`): they show in the FileSystem dock, load with `load()`, and are part of an export without an include filter. `CuePlayer` has a new `cue` property, which wins over `cue_path`, and `load_assigned()`. With the plugin enabled, the editor warns about errors in a new or saved cue with file, line and column (`tests/test_cue_resource.gd`)
- A provider-neutral cue prompt pack under `prompts/cue/`: a system prompt, six request/cue examples and `pack.json`, assembled by `CuePrompt` and printed as one text block by `tools/cue_prompt.gd`
- A playable adaptive cue demo: the scene `addons/godot_synth/cue/demo/cue_demo.tscn` and `forest_demo.cue` (`tests/test_cue_demo.gd`)
- `SynthConfiguration.reset_phase_on_note` restarts the oscillators at the same phase on every note. It is off by default and on in `KickDrumPreset`, so kicks start the same way every time (`tests/test_note_start.gd`)

### Changed

- The delay effects share one interpolating delay line. A constant delay time sounds as before, also on a pooled voice that last played another delay time and after the time has been changed, and a swept delay time now glides instead of stepping through whole samples. A reverse delay picks up a new delay time at the start of its next segment.
- Delay buffers are sized from each parameter's `mod_max`, so delays that used to be cut short now play at their full length: a second ping-pong line longer than 2 s, multi-tap taps between 3 and 5 s (the multi-tap line stops at 5 s, and later taps sound there), and a delay of exactly 2 s (was one sample short). A tape delay at or just under 2 s now gets its full wow, which used to be cut off at 2 s, so it sounds different there (up to about 0.1 per sample on a test signal). This changes memory use per instance; at 48 kHz with default ranges a multi-tap delay grows from about 0.6 MB to 1 MB and a comb filter delay shrinks from 0.6 MB to 16 KB. If you raise `mod_max` on a parameter that is already assigned, assign the parameter again (or set the sample rate) to resize the buffer.
- Saw, square, pulse, sub square and super saw are band-limited (PolyBLEP), so high notes no longer alias. Aliasing at A7 dropped from about −26 dB to below −80 dB. High notes sound slightly cleaner than before.
- `AudioSynthPlayer` no longer resets `volume_db` to 0 dB when it starts or restarts its stream, and a `bus` you set on the player is no longer overwritten by the configuration's `output_bus`. A player whose `bus` is still `Master` (or the one it took from its previous configuration) follows the configuration as before. A bus saved in a scene now counts as yours; to force `Master` on a player whose configuration names another bus, set `bus` after `configuration`
- Faster audio path. The mixer no longer allocates per block, voices render straight into a fixed buffer, engines and effects cache their parameter pointers instead of looking them up by name every sample, and effect chains dispatch through raw pointers. In a debug build, a C4 saw renders at about 309× realtime instead of 84×, and with a low-pass filter and ping-pong delay at about 26× instead of 6×.
- The ADSR and LFO inspectors use the stock property editors below their graphs, so every LFO waveform is offered and the `ModulationSource` resource fields are editable
- Catalog instruments (`bass`, `lead`, `pad`, `kick`, `snare`, `arp`) are quieter and level matched through their new `trim_db`. The preset classes themselves are unchanged.
- The clip stage now comes after the output gain, so a gain above 1 can no longer push the output past full scale. At a gain of 1 or less the output is as before.
- Denormals are flushed to zero while mixing, so long tails end in exact silence. This changes samples only far below audibility.
- After note-off, a patch whose amplitude does not fall by itself (no modulation source, or an LFO) fades out over 8 ms instead of sounding on for 5 seconds
- `WindPreset`'s amplitude follows its envelope (it had been replaced by a gust LFO), so the wind dies away over its 3 second release
- A release still running after 5 seconds is faded out on a voice without effects, not cut
- When all voices are busy, `AudioSynthPlayer` and `SynthOfflineMixer` take a voice whose note is over before one that still sounds
- Stopping an `AudioSynthPlayer`'s stream drops its notes, scheduled ones included: their contexts read as finished
- A held note at sustain 0 ends once its decay is over: `is_note_on()` turns false, `is_note_finished()` true and the voice is free. `note_on()` on that context no longer sounds
- Modulation sources no longer call `SynthNoteContext.update_amplitude()`. A custom engine that relied on an ADSR to end its notes has to report its own level
- Envelopes and LFOs ran one sample late for every block mixed. They now keep exact time, and `SynthOfflineRenderer`, `SynthOfflineMixer` and the live player give the same samples whatever the block size, for patches without pitch modulation
- `SynthOfflineRenderer` releases on the first sample at `release_at`, not at the next block boundary
- The oscillators stop where their note ends, so without `reset_phase_on_note` the next note on that voice can start at another phase than before
- `SynthOfflineRenderer.render_note_stereo()` silences NaN and infinite samples, as the live mix does
- A change of `SynthConfiguration.reset_phase_on_note` reaches the voices a player already has
- The cue pattern engine is several times faster, with the same results. A state layer, stinger or fill computes a small part of a cycle at a time and answers the windows inside it from that, unless it reads a game param, uses a continuous signal as its structure, takes a time factor from a pattern or cuts a cycle very finely

### Fixed

- Quitting while an `AudioSynthPlayer` was in the scene could crash Godot during its cleanup
- Renaming an audio bus logged an error for every `SynthConfiguration` and `AudioSynthPlayer`, and the bus list of a configuration in the inspector kept the old name
- A reused or stolen voice could start a note with the previous note's envelope still in sustain or decay, so the new note skipped its attack or was silent. Envelopes on the voice and its effects now restart with every note; delay tails are kept.
- `AudioSynthPlayer.stop_all_notes()` reset note contexts before releasing them: modulation driven by note time jumped back to the start, and stopping while a note was ringing out its effect tail could leave the voice stuck as busy
- An envelope on pitch, filter cutoff or another parameter could end a note that was still sounding. Only the amplitude the engine plays decides now (`tests/test_note_endings.gd`)
- A note without an envelope on its amplitude kept sounding for 5 seconds after note-off, a note with sustain 0 or velocity 0 and no note-off kept its voice busy for ever, and an amplitude envelope resting above silence was cut off while audible
- Effect tails were estimated from the note-off time. A voice now stays until its effects have been heard out, so filter ring-outs and slow echoes are no longer cut, and leaves as soon as that is done
- Echoes of delays in series, or of a delay whose time is modulated upwards, could be lost, in a voice and on the master chain
- Echoes that came after a modulation had closed a delay's `mix`, a multi-tap's `decay` or `taps`, or a distortion's `output_gain` for a while could be lost
- `AudioSynthPlayer.restart_stream()` could reset voices while the audio thread was still fading the old playback out
- The musical presets (`BassPreset`, `LeadSynthPreset`, `PadSynthPreset`, `KickDrumPreset`, `SnareDrumPreset`, `HiHatPreset`, `ArpeggiatorPreset`) had a filter cutoff in the old 0..1 unit, which pinned the filter at its 20 Hz floor, and a `pitch` that was an absolute MIDI number, which the engine clamped to +24 semitones. Their cutoff is now in Hz (20..20000) and their `pitch` is a 0 semitone offset, so they play at the pitch of the note you give them and sound different (as intended).
- The sound effect presets play as their names say. `UIHoverPreset`, `UIConfirmPreset`, `UIErrorPreset`, `UINotificationPreset`, `WaterDropPreset`, `LaserBeamPreset`, `ExplosionPreset`, `GunShotPreset`, `WindPreset` and `FootstepPreset` had a `pitch` pinned at its limit and now use a semitone offset from the note; those with a filter had its cutoff at 20 Hz where it was in the old 0..1 unit. `LaserBeamPreset` now falls, `WaterDropPreset` chirps upwards, `UIConfirmPreset`, `UIErrorPreset` and `UINotificationPreset` step between two pitches, `UIAcceptPreset` and `UIDeclinePreset` no longer jump back to the note after their sweep, `WindPreset` gusts without repeating and is brighter for higher notes, `FootstepPreset` has a low thud, `ExplosionPreset` has a body and a tail that dies away, `GunShotPreset` is a crack that decays also on a short tap, and a tap of `UIErrorPreset` or `UIAcceptPreset` is long enough to hear its second pitch. Levels changed too, and `BassPreset` no longer goes over full scale (the catalog `bass` trim went from −13.3 to −2.8 dB to keep its level). Resources saved with these presets keep their old values: assign the preset again to get the new ones
- Engines are created through the configuration's own `create_engine()`, so a custom `SynthConfiguration` gets its own engine instead of the built-in one picked by type (#3)
- Notes played at the wrong pitch when the mix rate was not 44100 Hz (48 kHz played about 1.5 semitones sharp). Oscillators, LFOs and every delay, filter and distortion effect now use the real mix rate.
- The fast pitch path (`PitchHelper.fast_pitch`, `midi_to_freq`) was badly out of tune (a fifth came out as 1.034 instead of 1.498), and `SynthVoice` switched between fast and exact pitch on every block. Fast pitch is now accurate to a fraction of a cent and stays on.
- `AudioSynthPlayer.stop_all_notes()` (and stopping the player) did nothing; it now releases every playing voice
- `AudioSynthPlayer.set_parameter()` only changed notes started afterwards; it now also reaches voices that are already playing, applied on the audio thread
- `SUB_SQUARE` output a constant DC level instead of a square an octave below the note
- `BitcrushDistortion` held a value for up to half a second (one tone at -70 dB at the defaults), and one sample too long. `sample_rate` now sets a resampling rate of 750 Hz to 48 kHz on an exponential scale, with 1 leaving the signal alone. `HiHatPreset` and the `hat` instrument, silent as single hits and thumping in a cue, now sound like a closed hi-hat
- `FilteredDelay` and `TapeDelay` cut highs where their echo high-pass should cut lows, so echoes were much duller than asked. `FilteredDelay` echoes did not die away with resonance, which now stays out of the feedback path, and both report a tail that covers the last echo
- `ReverseDelay` only recorded anew every 2 s, so input arriving in between was never echoed. It now plays each segment of `delay_time` backwards while recording the next, crossfades between them, and applies a new `delay_time` at the next segment
- `OverdriveDistortion`'s `tone` had a second low-pass for a high-pass, at 20 Hz when bright (1 kHz at -29 dB at tone 1). `tone` now goes from dark to bright at a steady level. `BassPreset` sounds slightly brighter
- `MultiTapDelay` ran away from a `feedback` of about 0.4 at the default taps. The loop gain now stays below 0.95 (settings that had it at 0.8 or less sound as before), and the reported tail covers the echoes
- `MultiTapDelay` allocated on the audio thread when `taps` was modulated or raised above its starting value
- An `LFO` with the super saw wave swung to about twice its `amplitude`
- `Reverb`'s `pre_delay` only switched between two feeds of the late reverb. It is now a delay of that length, so sounds with the 20 ms default (`PadSynthPreset`, `SnareDrumPreset` and others) have their late reverb 20 ms later
- `ArticulationModSource` ignored `min_value`, `max_value` and `bipolar`. They now mean what they do on `VelocityModSource`
- `SUPER_SAW` did not detune: its saws now run at 0, ±8, ±16 and ±24 cents, which gives the usual moving, chorused sound. Presets using it sound different (as intended).
- `LowPassFilter`, `HighPassFilter` and `BandPassFilter` blew up from a cutoff of about 7.6 kHz (44.1 kHz). They are now trapezoidal state variable filters, stable up to 20 kHz. Resonance maps to Q as before (0.707 + 10 × resonance). High cutoffs sound different: the peak at the cutoff is now Q there too, where it used to grow with the cutoff, the low and band pass fall off faster towards the top of the spectrum, and the high pass no longer boosts it (under 1 dB of difference at a 2 kHz cutoff, 4 dB and more at 5 kHz). Jumps of cutoff or resonance no longer click. The catalog `snare` trim went from −6.4 to −6.2 dB to keep its level
- `MoogFilter` was 16 dB quieter than its input, latched or grew without limit from a resonance of 0.25, and its cutoff did not act in Hz. It is now a zero-delay ladder with a passband of 1, a cutoff in Hz and self-oscillation from resonance 0.95. It sounds much brighter and louder than before
- `MS20Filter` produced NaN or grew without limit at almost any setting. Resonance now runs from a flat response to self-oscillation at 0.95
- `SteinerParkerFilter` grew without limit at high cutoffs and used resonance as damping, so none meant endless ringing. Resonance now maps to Q as in `LowPassFilter`, and `drive` no longer thins out low cutoffs
- `NotchFilter` was unstable for many cutoffs, passed everything through at most whole numbers, and ignored resonance. It now notches at the cutoff in Hz; resonance narrows the notch
- `ShelfFilter` applied twice the gain asked for (−24 dB for −12) and ignored resonance, which now sets the steepness. To keep an old level, double `gain` and raise its `mod_max` to match
- `FormantFilter` ignored changes and modulation of `vowel_position` while playing, and position 4 sounded as O instead of U
- The `NOISE` waveform repeated a cached 4096-sample cycle instead of being random
- The inspector can edit a `ModulatedParameter`'s base value again, within `mod_min`..`mod_max`
- The Amount control in the inspector is signed and sized by the modulation type, so amounts such as -1000 are shown instead of being cut to 0..1
- The inspector graphs follow edits, undo and redo
- The modulation graph's shaded range follows the output range of velocity, keyboard tracking, note duration and LFO sources
- The inspector graphs follow the editor scale
- `VASynthConfiguration.pitch` is edited in semitones (-24..24, further values allowed) instead of 0..1
- The per-voice copies of the filtered, multi-tap, ping-pong and tape delays and of the bitcrush, clip, foldback, overdrive and wave-shaper distortions lost each parameter's modulation amount, type and invert setting, so modulation set on those effects was not heard. They now copy parameters in full.
- The formant filter's per-voice copy kept the default vowel's coefficients instead of the configured vowel
- Reverse and tape delays could read outside their buffers at very short or rounded delay times
- Cue language: `sometimesBy` and `someCyclesBy` accept a patterned probability, as documented; they validated and then failed to compile
- Cue language: `s`, `n` and `note` can follow a transform, as in `rev().note(48)`; this validated and then failed to compile
- Cue language: a sound pattern where a number is expected no longer raises a script error: it reads as 0, and `range` passes the sound through unchanged
- Cue language: integers past 64 bits raised a script error while being read
- Cue validator: a chain of lets that each use the one before twice no longer takes exponential time
- `VAOscillatorEngine.duplicate()` dropped the modulation update rate, and a rate of 0 crashed
- `Reverb` could build up instead of decaying (its feedback loop gain was above 1 at the default settings), and its `reset()` printed to the console
- `CuePlayer`: after a frame stall longer than the lookahead, the missed notes no longer all fire at once. State switches, binds and gain ramps still apply; notes whose start has passed are skipped, including held notes (they return at their next onset). A hitch between `play()` and the first frame no longer costs the first beat. `get_skipped_note_count()` reports the skips
- `CuePlayer` under a paused `SceneTree`: its players are now paused and resumed together under one audio lock (one at a time they could drift a mix block apart and stay there), and `play()` while paused no longer starts the music. The transport is not shifted: its clock stops with the players
- Scheduling on a paused `AudioSynthPlayer` started a second, running playback and reset its `get_mixed_frames()` clock; `restart_stream()` now also replaces a paused playback. Notes played on a paused player (`get_context()`, `schedule_note()`) now wait until it resumes; give a player that should sound during a pause `PROCESS_MODE_ALWAYS`
- The cue conductor's log grew without limit when a param was set every frame. It now keeps the newest entries, 1024 at most (`CueConductor.log_limit`; offline rendering keeps everything)
- A note that did not fit in a full event queue could be queued without its note-off and sound for good. `AudioSynthPlayer.schedule_note()` (and `SynthAudioStreamPlayback.queue_note_at()`) now queue a whole note or none of it, and `schedule_parameter()` reaches every voice or none. 128 slots of a player's queue are kept for note-offs
- A player now holds at most 2048 events that have not been applied yet, and refuses new ones once 1920 are waiting (note-offs may use the rest): `schedule_note()` and `get_context()` return null with a warning. Before, they were accepted and what did not fit was dropped later
- A dense cue no longer loses notes when a player's queue is full: `CuePlayer` holds them back and sends them on later frames. Of held params and gain ramps only the newest are kept
- A player whose configuration's bus had been removed stopped following later configurations
- A NaN or infinite sample from a voice or the master effect chain no longer reaches the output or leaves the chain stuck: it becomes silence and the state that produced it is cleared
- A voice whose filter runs away no longer stays at full-scale noise, also behind a distortion or another effect that keeps the output in range: it is muted until its next note, and master effects it had already reached are cleared. A master chain that runs away is left out until nothing is playing or a runaway voice is muted. A slow runaway is still loud until it reaches the limit, which can take tens of seconds (see the effects documentation).
- `CueConductor.set_param()` refuses NaN and infinity and returns `false`
- `SynthOfflineRenderer.render_note_stereo()` renders in blocks of at most 512 frames, like the live mix, so a larger `block_size` no longer changes when a voice is muted
- Square, pulse and sub square voices no longer stay silent for good after a NaN pitch, and `FormantFilter` no longer stays silent after a NaN vowel position
- `set_parameter`, `schedule_parameter`, note controls, `schedule_gain_ramp` and note pitch and velocity refuse NaN and infinity with a warning. A NaN `delay_time`, `offset` or `wow_amount` sent this way could crash the engine.
- Inspector sliders of effect settings span the same range as their parameter instead of stopping at 1 (delay times, feedback, output levels, spread, taps and others), with units on times and frequencies. `FuzzDistortion.fuzz_type`, `RectifierDistortion.mode` and `CombFilterDelay.polarity` are lists to choose from
- The inspector's `mod_update_rate` list stores the number shown, not its position. A resource saved with a position (0 to 4) keeps it until you choose again
- `VASynthConfiguration.new()` in a running game starts with the default parameters instead of none. They are filled in when first read or played; a loaded resource has only what its file holds. `preset` reads back the preset assigned last (it is still not saved)
- A `BPMManager` tempo change while running applies from that moment, instead of emitting every event since `start()` again
- `ShelfFilter` saves whether it is a low or a high shelf (`shelf_type`), and `SteinerParkerFilter` has a saved `filter_type`
- `WaveHelperCache.get_sample()` no longer reads out of bounds after the resolution changes
- `SynthNoteContext.NOTE_STATE_*` constants are available to scripts
- A parameter an effect stores under a name of your own is saved with the resource
- `SynthOfflineMixer` no longer takes the same voice again and again for held notes in a full pool; of equally suitable voices it takes the one used longest ago

## [v0.96] - 2026-11-09

### Added

- `AudioSynthPlayer.play_note_on_context(context, note, velocity)` and `play_note_off_context(context)`, plus `SynthNoteContext.note_on_deferred(note, velocity)` and `note_off_deferred()`: queue note events for the audio thread so several notes start on the same audio block (#23)

### Changed

- Note start-up is handed to the audio thread through a lock-free, preallocated event queue instead of the main thread editing the mixer's voice list directly
- Windows binaries are now built with MSVC on `windows-latest` instead of MinGW cross-compiled on Ubuntu, and CI pins SCons 4.11.1
- Upgraded godot-cpp from `godot-4.4-stable` to `10.0.0-stable` and set the build to target the Godot 4.7 API (`api_version` 4.7). Builds now require Godot 4.7 or later.
- The minimum supported Godot version is now 4.7: `godot_synth.gdextension` declares `compatibility_minimum = "4.7"`, and the example project was upgraded to Godot 4.7.
- `godot_synth.gdextension` `[libraries]` now matches what the build produces: added Android arm32 and Web (no-threads) entries, and removed Linux arm64/rv64 and Android x86_64 entries that were never built.

### Fixed

- Only the last of several notes started in the same frame was heard (#1)
- `docs/multiple_notes.md` documented APIs that did not exist (#23)
- Clearer basic-usage snippets in the README and the docs site (thanks to @JordanKlooster, #4, #5)
- Fixed the macOS library paths in `godot_synth.gdextension`, which now point to `bin/macos.framework/` where the build puts them (thanks to @speelbarrow, #6).
- `VASynthConfiguration` created outside the editor (in a running game, or loaded from a scene saved with the default waveforms) no longer starts with uninitialized bottom, middle and top waveforms. They now default to sine, triangle and noise, the same as the editor's default preset.
- Build: sources are now collected recursively from `src/synth/`, and the build stops with an error if none are found, instead of linking an empty library. CI now fails any job whose library is under 200 KB or lacks the `synth_library_init` entry symbol, and only publishes a GitHub release for tag pushes (#20)
- Removed per-block debug prints (VA engine timing, ADSR level changes, chord engine silence) from the audio thread

## [v0.95] - 2025-03-16

### Added

- Add articulation modulation source
- Added missing modulated parameters on filter effects

### Fixed

- Fixed modulated parameters on effects

## [v0.94] - 2025-03-14

### Added

- Initial release.
