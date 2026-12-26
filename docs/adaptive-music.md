---
layout: custom_default
title: Adaptive Music Quickstart
---

# Adaptive Music Quickstart

`CuePlayer` plays a cue: a text file of patterns grouped into states, which your game switches between while the music runs. This page gets one playing; the [cue language reference](cue-language.html) covers everything a cue can say.

## 1. Write and load a cue

Save this as `res://music/forest.cue`:

```cue
tempo 96
param danger 0..1 = 0

state calm:
  s("pad")
  s("hat*4").gain(0.4)

state fight:
  s("kick*4")
  s("~ snare")
  s("bass*8")

transition calm -> fight on bar fade 0.5
transition fight -> calm on 2 bars fade 2
stinger found on beat: s("lead")
bind pad.lpf <- danger 400..4000
```

Then load and play it from a script. `CuePlayer` is a node, and it has to be in the tree to play:

```gdscript
extends Node

var music: CuePlayer

func _ready() -> void:
    music = CuePlayer.new()
    add_child(music)
    for problem: Dictionary in music.load_cue("res://music/forest.cue"):
        push_warning("%d: %s" % [problem.line, problem.message])
    if music.is_loaded():
        music.play()
```

You can also add a `CuePlayer` node in the editor, set its `cue_path` and turn on `autoplay`. When exporting the game, add `*.cue` to the export preset's non-resource include filter.

### Editing cues in Godot

With the Godot Synth plugin enabled, double-click a `.cue` file in the FileSystem dock to open it in the **Cue** bottom dock. The dock's **New** button creates a small working cue.

- Errors and warnings appear shortly after you stop typing: the line is marked, and the list below the text gives line, column and code. Click a message to jump there. A syntax error is reported one at a time.
- Ctrl+S saves the cue you are typing in, and saving the scene saves every changed cue. Undo and redo belong to the text. Ctrl+K (or Ctrl+/) comments lines out and Ctrl+F finds (Cmd on macOS).
- A file changed by another program is reloaded if you have no unsaved text (undo brings the old text back). Otherwise the dock asks whether to reload or keep yours.
- A moved file keeps its tab. A deleted one keeps its text; saving the scene does not bring the file back, only Ctrl+S in the dock or **Save it again** does.
- Text left unsaved when the editor closes or the plugin is disabled (also after **Don't save**) is offered again the next time, with the time it was kept. The Output panel says so. The copy is kept until you save or discard the text.
- A file that is not plain UTF-8, or that has a lone carriage return, is shown read-only.

**Completion** opens as you type and on **Ctrl+Space**. It offers what fits the place: statements at the start of a line, functions where an expression starts (a state's layers are indented two spaces), methods after a dot, instruments in `s("...")`, scales and note names in `scale()` and `note()`, the states and params of the file, and after `bind name.` the controls of that instrument, your project catalog and saved patches included. **Enter** or **Tab** takes the marked entry; with **Shift** it also replaces the rest of the word the caret is in, as in Godot's script editor. A list that opened right after a dot or a quote leaves Enter and Tab alone until you pick with the arrow keys, so they still start a line or indent. No list opens in a comment or for a word that is already complete. While you type inside a call, a hint shows its arguments.

**Hover** over a function, keyword, instrument, scale, note, param, state, stinger or `let` to see what it is, with an example. Over an underlined word the message comes first.

**Errors and warnings** are underlined under the word they are about (red and yellow). A message about the whole file, such as a missing state, has no underline. The lines are hidden while the completion list is open.

### Playing a cue in the editor

The **Cue** dock plays the open tab, so you can hear a cue without running a scene. It plays the text as it is in the editor, saved or not, with your project's instrument catalog and saved patches. A text with errors does not play; the dock says what is wrong.

- **Play** (**Alt+Enter**) starts from the beginning. **Stop** (**Alt+Period**) stops. The keys work while the keyboard focus is in the dock. On a layout where the period needs Shift (French AZERTY), press Alt+Shift with that key to stop, or use the **Stop** button.
- There is a button for each state and stinger and a slider for each param. The playing state is marked, and a state that waits for its beat or bar says "(waiting)".
- The dock shows the tempo and the position as bar and beat. The volume slider affects only this playback; the editor remembers it for the project.
- After an edit, or when the catalog or a saved patch changes, **Update** (**Alt+Enter** again) plays the new version. It starts again at bar 1, at once, in the same state (with the same pending switch) and with the same param values. It is not a seamless swap: notes and effect tails that are sounding are cut. If the new version has errors, the old one plays on.
- While it plays, each word of the text lights up at the moment its note is heard, and fades. So you see which part of `<c4 e4>*2 g4?` makes which sound. Where a pattern argument is in effect, as in `n("0 2 4").s("<piano bell>")`, its word lights up too. Notes of layers that are off do not light up. **Light notes** turns it off, and the editor remembers that for the project.
- You can go on typing while it plays. A line goes dark until **Update** (or the next **Play**) when you change it, move it with **Alt+Up** or **Alt+Down**, delete it and bring it back with undo, or add or remove a line that reads the same as it: a word lights on the right line or not at all. Other lines keep lighting up, also when you add or remove lines above them.
- Playback stops when you run the project or a scene, close the tab that plays, hide the dock (for example by opening another bottom panel), disable the plugin or close the editor. A floating dock, or one in a side slot, keeps playing while you work elsewhere.

**Record** in the dock's toolbar writes what you play on a MIDI or computer keyboard into the cue, in time with it: see [Record from a keyboard](midi.html#record-from-a-keyboard).

### The timeline: see, hear and export a cue

**Timeline** in the Cue dock's toolbar swaps the text for a picture of what the open tab plays, without running a scene. **Preview** renders the text as it is, saved or not.

- There is one row per instrument with its notes at their pitch (drums, and anything that plays one pitch only, get a low row), bar numbers, and the states as coloured bands with their intros and outros. An orange line in the **Events** row leads from where a change was asked for to where it happens, a rising line under a state's name is a fade, a dashed line is a stinger or a layer going in or out, and a note drawn as an outline belongs to a layer that is off. Silent markers have a row but no notes: they make no sound and are not part of a render.
- The wheel zooms around the pointer, Shift+wheel or a drag scrolls, and hovering a note gives its instrument, pitch, velocity, bar.beat and length. A double click on a note goes back to the text and puts the caret on the word that made it (while the line it is on is as it was previewed).
- What happens is scripted in the **Events** row. Click in it (or use **+ Event**, which adds at the playhead) to go to a state, play a stinger or set a param at a beat. Drag an event to move it, double-click to change it, and remove it with a right click or **Delete**. A new preview of a cue with several states visits each in turn; **Reset events** brings that back. **Bars** sets the length, 1 to 128.
- After an edit the picture says that it is out of date until you press **Preview** again. Events that name something the cue no longer has are struck through and left out.
- **Play** plays the preview from the playhead and a click in the picture moves it. Showing the timeline stops the live playback, whose controls it hides; starting either stops the other. The preview also stops when the dock is hidden or the game is run.
- **Export WAV...** writes the preview and lists its loudness, peak and clipping per state, as `--analysis` of `tools/cue_render.gd` does.

**Copy scenario** puts the length and events on the clipboard as the JSON that `tools/cue_render.gd` takes, so a preview can be rendered again from the command line:

```json
{
    "duration_cycles": 16,
    "events": [
        {"at": 4, "set_param": "danger", "value": 0.9},
        {"at": 5, "set_state": "tense"},
        {"at": 7, "stinger": "found"},
        {"at": 11, "set_state": "combat"}
    ]
}
```

```
godot --headless --path project -s ../tools/cue_render.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue --scenario scenario.json --out forest.wav
```

### The map: the states and the ways between them

**Map** in the Cue dock's toolbar draws the open cue's states as boxes, beside the text, and the ways between them as arrows. It answers "how do I get from calm to boss, and what happens on the way?". Paste this cue into a new tab and press **Map**:

```cue
tempo 120
param danger 0..1 = 0
param health 0..1 = 1

state calm:
  s("kick ~ ~ ~")
  n("0 2 4 2").scale("D:minor").s("pad")
state fight hold 4:
  intro 1:
    s("snare*8")
  s("kick*4")
state boss tempo 140:
  s("kick*8")
state down:
  s("kick ~ ~ ~")

transition calm -> fight on bar fade 1
transition fight -> calm on bar fade 2
transition fight -> boss on 4 bars fill s("snare*16")
transition * -> down on beat

when danger > 0.7 for 2: calm -> fight
when danger < 0.3 for 4: fight -> calm
when health < 0.2: * -> down
after 8: boss -> calm | fight@3
```

- A box has the state's name and what is its own: tempo, key, intro, outro, `hold` and layers. The dot with an arrow marks the state `play()` starts in.
- An arrow says what makes it happen (a `when` condition, `after` with the share of each choice, or `set_state` where only a `transition` names the pair) and how the switch goes: on the beat or bar, fade, `sync`, fill, `stop`, `stutter`, tempo glide.
- What a `*` leads to is shown once, as a badge above that state ("any: health < 0.2"), not as an arrow from every state. A state with its own `transition` there has an arrow, which lists the `*` rules too. Pairs that no `transition` names are not drawn; a line under the map says how those switch.
- Hover a box or an arrow for the whole sentence, such as "calm to fight: when danger > 0.7 for 2 bars, on the next bar, fading over 1 bar, through the intro of 1 bar". A click puts the caret on its line in the text (on a label, on the line of the row you click).
- While the dock plays the tab, the state that is heard is lit, and the one a switch waits for has a dashed frame and counts the bars until it is heard, an outro included. A double click on a state calls `set_state()`, like its button. With no playback here, the same lights come from the running game, if the shown `CuePlayer` (see [Game](#see-and-steer-the-games-music)) has loaded this file.
- The map follows your typing. While the text has errors, the last good map stays, dimmed.
- A large map scrolls; **Ctrl** and the wheel zoom. A cue with more than 100 states or 200 arrows is not drawn. Drag the divider to give it more room; in a narrow dock it sits below the text. It is for reading: you change the cue in the text.

### Stems: one file per instrument

**Export stems...** in the timeline (or `--stems <folder>` on the command line) writes one WAV per instrument, `<cue>_<instrument>.wav`, to mix in a DAW. All files have the same length and start together. An instrument that plays in several states has one file.

Stems add up to the mix **of the same render**. Noise and other free-running parts of a sound differ from one render to the next, so compare them with the right file:

- **Export stems...** renders the preview's text and events again and writes that render's mix beside the stems, as `<cue>_mix.wav`. The stems do not add up to the WAV that **Export WAV...** writes.
- On the command line, give `--out` together with `--stems`.

```
godot --headless --path project -s ../tools/cue_render.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue --stems res://forest_stems
```

- Each stem holds its instrument's effects, level, fades and ducking. The files are 16-bit, so the sum differs from the mix file by rounding.
- Files of the same name are replaced without asking. Files of an earlier export under other names stay in the folder.
- A file is clipped on its own. A stem above full scale is listed with its peak under `clipped`; turn that instrument down and export again.
- An instrument that never sounds gets no file and is listed under `silent`. Silent markers have no sound and no stem.

To fade instruments in a game, put the stems into an `AudioStreamSynchronized`, which keeps them together:

```gdscript
var stream := AudioStreamSynchronized.new()
var files := DirAccess.get_files_at("res://forest_stems")
var names: Array[String] = []
for file: String in files:
	# The dock writes the mix beside the stems: with it, everything would play twice.
	if file.ends_with(".wav") and not file.ends_with("_mix.wav"):
		names.append(file)
stream.stream_count = names.size()
for i: int in names.size():
	stream.set_sync_stream(i, AudioStreamWAV.load_from_file("res://forest_stems/" + names[i]))
var music := AudioStreamPlayer.new()
music.stream = stream
add_child(music)
music.play()
stream.set_sync_stream_volume(0, -12.0)
```

`load_from_file` reads the files as they are on disk, which suits a tool or a test. In an exported game, `load()` the imported streams instead.

### Loops: a state as a WAV that repeats

Where a platform is too slow to synthesize live, export a state as a loop: **Export loop...** in the timeline (state, bars and params), or:

```
godot --headless --path project -s ../tools/cue_render.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue --loop explore --bars 8 --out res://forest_explore.wav
```

A path without `.wav` gets it added. The loop is `--bars` bars (default 4) of the state's body, without intro, outro or `when` rules. `--param danger=0.8` sets a param, which also decides the layers. What still rings after the last bar (releases, delays, reverb) is added onto the start, so the end leads into the beginning. With `--stems` you get one loop per instrument, `<cue>_<state>_<instrument>.wav`, all of one length.

The file carries its loop (a `smpl` chunk), and Godot's importer reads it with **Loop Mode: Detect From WAV**, the default. Play it like any stream:

```gdscript
var music := AudioStreamPlayer.new()
music.stream = load("res://forest_explore.wav")
add_child(music)
music.play()
```

- The file has one frame more than the loop: a copy of the first, on which Godot's loop end sits. Cut it off if you lay the file end to end in a DAW.
- Godot's import may compress the sound. For an exact seam set **Compress > Mode** to **PCM (Uncompressed)** in the Import dock.
- The result line says `repeats: false` when the notes of the next pass differ (a `<a b c>` longer than the loop, `degradeBy`, a slow signal), and `repeat_bars` gives the shortest length that does repeat, up to 64 bars. Only the notes are checked: a free-running LFO or noise inside a sound is not.
- Effects add up exactly. A compressor, ducking, the soft clip and voice stealing do not, so with them the start of the loop is close to a later pass of the music, but not the same.
- If the tempo gives the bars no whole number of frames, the length is rounded to the nearest frame once, and the output says so.
- The tail is rendered until the sound has been quiet for longer than the longest gap the delays can leave. A sound that has not died 30 s after the last bar is cut off there, and the output says so.
- A folded loop can be louder than the cue. If it goes over full scale, the output says so.

### Baked cues: the same music on a weak device

Where an old phone or a web export cannot play a cue live, bake it: every state, layer, intro, outro, fill and stinger is rendered once, and a new `.cue` with the same states, rules and transitions plays the recordings. **Bake...** in the timeline does it, or:

```
godot --headless --path project -s ../tools/cue_bake.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue --out res://forest_baked
```

In your own project, copy `tools/cue_bake.gd` next to your project files and run it with `-s res://cue_bake.gd`. Without `--out` the folder is `<cue>_baked` beside the cue. `--bars <n>` sets the longest loop (8), `--sample-rate 22050` halves the size, `--param danger=0.5` bakes at another value of a param and `--catalog <file>` names the instruments.

The game code stays as it is: only the path of the cue differs.

```gdscript
extends Node

func _ready() -> void:
    var music := CuePlayer.new()
    add_child(music)
    var weak := OS.has_feature("web") or OS.has_feature("mobile")
    var path := "res://forest_baked/forest_demo.cue" if weak \
            else "res://addons/godot_synth/cue/demo/forest_demo.cue"
    for problem: Dictionary in music.load_cue(path):
        push_warning("%d: %s" % [problem.line, problem.message])
    if music.is_loaded():
        music.play()
        music.set_state("combat")
```

The folder holds the new cue, one `.res` sound (a `SynthSampleConfiguration`) per part and `<cue>.bake.json`, the list of those files. The cue names its sounds in a comment line that starts with `//@baked`, so it needs no catalog and no import. Export the whole folder. Do not edit it: change the cue and bake again. A second bake replaces and removes only files that the list names, and writes nothing if another file is in the way, or if the folder holds the bake of another cue with the same name. `--out` stays inside the project.

What it keeps: `set_state()` and transitions on their beats and bars, with `fade`, `stutter`, `sync`, `fill`, intros and outros; named layers, switched live by their params; `when` and `after` rules; a state's own `tempo`; stingers; silent [markers](#silent-markers-gameplay-written-as-a-pattern) on lines of their own, where their copied lines give the same notes as live (see below); `beat` and `bar`, `get_key()`, `get_chord()` and `play_quantized()`.

**Markers.** A line that plays only markers is copied where it stays in step with the recording. It is left out, and listed with its line number:

- where a loop of its state is cut at `--bars` (in the state's lines or any of its layers): then all marker lines of that state and its layers go;
- where it reads `game()`, itself or through a `let`: the recording stays as the params were when it was baked;
- where its notes, compared with the live cue's, differ. A random marker line (`degradeBy`, `irand`, `?`) will usually not survive, as random choices are numbered by their place in the text, which the new cue changes.

A kept line gives `note_played`, `CueReactive` and `get_upcoming_notes()` the notes it gave live. All marker lines of one state, layer, intro, outro, stinger or fill are compared together. With `override_seed` the game changes a random marker line and not the recording.

A `stutter` repeats the recording, so what still rings from the notes before is repeated too: a slice can be louder than live.

A recording is played as one note a beat, and finer where a `stutter` needs it. No such note outlasts its own slice of the recording: in a slower tempo (a fade between states of different tempo, a `tempo` glide, `set_tempo()`) there are short gaps between them, and in a faster one each is cut short. Nothing is stretched.

What it cannot keep. The bake lists this, with line numbers where one line is the cause:

- `bind` and `game()` stay at the value the params had when baked (their defaults, or `--param`).
- Random choices and patterns longer than the longest loop repeat after that many bars.
- `note_played`, `CueReactive` and `get_upcoming_notes()` report the recordings' notes, not the notes of the instruments. A line that plays markers together with sounds loses its markers: give them a line of their own.
- Each recording is an instrument of its own, so `set_track_emitter()`, `set_track_volume()`, `set_track_muted()`, `set_track_bus()`, `get_level()` and `get_band_level()` do not know the cue's instrument names: `set_track_volume("kick", -6)` on a baked cue changes nothing, and `set_track_emitter("kick", ...)` moves nothing. They work with the names of the recordings (after the `/` in the keys of `CuePlayer.players`), once the cue is loaded. A recording is one line or a few lines together, so it may hold more than one instrument.
- `CuePlayer.tuning` and `tuning_amount` change nothing: the sound stays in the tuning it was baked with.
- A `stutter` for which a bar cut to fit both its beats and its slices would take more than 48 notes (the default `stutter 1` in 7/8 or 9/8) is left out: a plain switch. A cue with a `stutter` has `on now` turned into `on beat`.
- `duck` works among the lines of a state, and from them onto a layer, but not from a layer onto the lines, nor between states and stingers or fills.
- A stinger is recorded in the first state's key and chords and at the file's tempo. Started again, it ends what still rings of the one before.
- A switch without `fade` ends the old state's echoes and release tails with its notes; live they ring on. With `fade` they fade with the state. After a switch in the middle of a beat (`on now`) the old state plays to the end of its slice.
- A state entered between two of its slices (`sync`, `play_from()`) is heard from the next one.

A bake that would give a cue that does not load (too many layers on a fine grid, a text above the language's limit) is refused, and nothing is written.

**Cost.** The forest demo on a desktop x86 core with the debug library, as [Check mix](#check-the-mix) estimates it: live, a state takes about 2 to 4 % of real time and its instruments have up to 6 voices; baked, about 0.1 to 0.2 %, with one note at a time in each recording. It is not measured on a phone or in a browser. The price is space: 5.9 MB of 16-bit sound (5.1 MB on disk, compressed) for the demo's 10 files at 44100 Hz. It needs more memory than the live cue: loading the baked demo grew static memory by 7 to 11 MB and the live one by 2 to 10 MB, depending on what the game had loaded before. The sound grows with the seconds of music: about 10 MB a minute of stereo, half that in mono or at 22050 Hz.

A recording is heard at the level of the live cue (the forest demo: every bar within 0.05 dB, apart from the bars where a state begins). The very first pass of a loop already has the tail that the live cue only has from its second. A sum above full scale is stored quieter and played twice at once.

### Check the mix

**Check mix** in the Cue dock's toolbar renders every state of the open tab, saved or not, and says in plain sentences what would go wrong. It only runs when you press it and can be cancelled. The demo cues take 2 to 15 seconds; three states with six instruments each at 60 BPM took half a minute, and a long, slow cue with many states takes minutes. Click a finding to go to its line. After an edit the result says that the text has changed since.

It warns about:

- **Clipping:** the instruments of a state add up to more than full scale. In a game every instrument is its own `AudioSynthPlayer`, so this means that a bus at volume 0 dB gets too much. The finding names the instruments that add most and how far to turn them down with `trim_db` in [your instrument catalog](#3-play-your-own-patches). A single instrument that is over full scale by itself is cut off by its own player and gets its own warning. Noise (in drums, for example) differs every time, so for a sound with noise the suggested cut leaves 2 dB of room, and an overshoot under 2 dB is rendered up to three more times: it is listed as information when one of those renders is not over, and is a warning otherwise.
- **A silent state:** it has lines, but nothing is heard. A state written as `silence` is left alone.
- **Cut notes:** all voices of an instrument were busy. Release tails count.

It also lists the loudness of each state in LUFS and how far apart they are, each instrument's peak and voices, and about what it costs in percent of real time. The cost is a rough guide: it is measured on your machine, and the editor uses the debug library.

What is rendered: every state by itself from its start, its intro included, with `when` rules off. Once with the params at their defaults, and once turned up so that the layers are on (a param that a layer needs low is set low). Each state plays 8 bars after its intro, or up to 32 when the later of those 32 bars have notes that the first ones lack. A state that is too long or slow to keep in memory (about 3 minutes of audio, less with many instruments) is cut short, and the check says so. The first line of the result says what was left out, for example `no warnings in what was checked; 1 state only partly checked`. A state or stinger that is not checked at all is a warning. A state that is silent in what was rendered but has a note later is only listed as silent for its first bars. Each stinger is asked for once, at the start of the second bar of the first state, and rendered from where its quant starts it; one that starts or ends after bar 33 is listed as not or only partly checked. The length is chosen from the notes, so a louder mix of lines can be missed: `--bars 32` renders them all. **Not** checked: transition fills, outros, crossfades between two states, params in between, bus and player volumes, and your game's other sounds. No warnings does not mean that it sounds good.

The same check from the command line, for example in CI. It takes files and folders:

```
godot --headless --path project -s ../tools/cue_mix_check.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue
```

The exit code is 0 without warnings, 1 with warnings and 2 for wrong usage or a cue with errors. `--json` prints one line per file. `--max-spread <lu>` and `--target <lufs>` (within 2 LU) turn loudness into warnings. `--bars <n>`, `--sample-rate <hz>`, `--no-cost` and `--catalog <file>` change what is rendered and listed. In your own project, copy `tools/cue_mix_check.gd` next to your project files and run it with `-s res://cue_mix_check.gd`, or call `CueMixCheck.run(source, CueCatalog.load_project())`.

For this cue:

```
tempo 120

state explore:
  s("hat*4").gain(0.5)
  n("<0 2>").scale("D4:minor").s("pad")

state combat:
  s("kick*4")
  s("snare*4")
  note("[48,55,60,63]").s("lead")

state ruins:
  s("hat*8").gain(0)
```

it says (the instrument lines and costs are cut here):

```
res://example.cue: 2 warnings
  warning: line 10: State "combat": 14 notes of "lead" cut off, as all its 6 voices were busy. Raise its "polyphony" in the instrument catalog, shorten its release, or play fewer notes at once.
  warning: line 12: State "ruins" is silent: it has lines, but nothing is heard with its params at their defaults or turned up. Look for a gain of 0, a mask or a pattern of rests.
  info: line 3: The states are 6.5 LU apart, from "explore" at -19.1 LUFS to "combat" at -12.6 LUFS.
  state explore: -19.1 LUFS, peak -10.6 dBFS (8 bars)
  state combat: -12.6 LUFS, peak -1.9 dBFS (8 bars)
  state ruins: too short or quiet for LUFS, peak -120.0 dBFS (8 bars)
```
## 2. Change state

```gdscript
music.set_state("fight")   # switches at the next bar line, with the transition's fade
music.stinger("found")     # a one-off phrase on the next beat
music.state_changed.connect(func(from: String, to: String) -> void: print(from, " -> ", to))
```

`state_changed` fires when the switch is heard, not when you ask for it. `get_state()` runs ahead of it: it gives the state the music is being made in, so it changes when the switch is scheduled, a moment before you hear it. After `stop()` no signal follows: a switch that was scheduled but not yet heard is never reported, though `get_state()` had already shown it (and reads `""` while stopped).

## Layers: exploring, danger rises, drums come in

For music that gets fuller as something in the game grows, keep one state and give it named layers. Nothing restarts: the layers play silently from the start and fade in where the music is.

```cue
tempo 96
param danger 0..1 = 0

state explore:
  n("<0 2 4 [6 4]>").scale("D3:minor").s("pad").slow(2)
  n("0 ~ 0 3").scale("D2:minor").s("bass")
  layer drums when danger > 0.5 margin 0.1 fade 1:
    s("kick(3,8)")
    s("~ snare ~ snare").gain(0.8)
    s("hat*8").gain(0.4)
  layer alarm when danger > 0.8 fade 2:
    n("0 4").scale("D4:minor").s("lead")

state fight:
  n("0 0 3 4").scale("D2:minor").s("bass").fast(2)
  s("kick*4")
  s("~ snare")

transition explore -> fight on bar fade 0.5 sync
transition fight -> explore on bar fade 2 sync
bind pad.gain <- danger 1..0.6
```

```gdscript
func _process(_delta: float) -> void:
    music.set_param("danger", clampf(1.0 - nearest_enemy_distance() / 30.0, 0.0, 1.0))
```

- The drums join above 0.5 and leave at 0.4 or below (`margin 0.1`), so a distance that trembles does not switch them back and forth.
- They take a bar to fade in or out (`fade 1`), and turn around from where they are if the danger passes.
- `bind pad.gain` turns the pad down as the danger rises, also the chord that is sounding.
- `sync` on the transitions keeps the beat going through the switch to `fight` and back, instead of starting the state over.

The [language reference](cue-language.html#layers) has the exact rules.

## A way into the fight, and a way out

A state can have an `intro`, played once when it is entered, and an `outro`, played when it is left. The music gets a drum fill into the fight and an ending out of it, and the game code stays the same `set_state`.

```cue
tempo 120

state explore:
  n("<0 2 4 2>").scale("D3:minor").s("pad")
  s("hat*4").gain(0.4)

state fight:
  intro 1:
    s("kick*4")
    s("snare*16").gain(saw.range(0.1, 0.7))
  s("kick*4")
  s("~ snare ~ snare")
  n("0 0 3 4").scale("D2:minor").s("bass").fast(2)
  outro 1:
    s("kick snare kick ~")
    n("7 4 2 0").scale("D4:minor").s("lead")

transition explore -> fight on beat
transition fight -> explore on beat fade 1
```

- `set_state("fight")` waits for the next beat, plays the one-bar fill, then the fight loops.
- `set_state("explore")` waits for the next beat, plays the one-bar ending, then brings the pad back over a bar.
- The ending costs its length: here the pad returns up to a beat and a bar (2.5 s) after the request. A transition with `skip outro` leaves at once, for a death screen or a menu. It does not cut an ending that has already started: that one is finished first.
- `on beat` answers quickly, but the next state may then start in the middle of a bar of the cue, and a later `on bar` switch cuts it in the middle of one of its own bars. Where that sounds wrong, leave on the bar.
- A condition that flickers, an enemy at the edge of its range say, gets a fill and an ending each time round. Debounce it in the game: call `set_state` once it has held for a moment.
- An ending that has started is finished. If the enemy comes back during it, call `set_state("fight")` as usual: the fight is entered again, fill and all, right after the ending.

While the ending plays, `get_state()` is still `"fight"` and `get_pending_state()` says what follows, so compare with both if you only want to ask once (asking again is harmless). `get_section()` gives `"intro"`, `"body"` or `"outro"`, and `section_changed` fires when each is heard:

```gdscript
music.section_changed.connect(func(state: String, section: String) -> void:
    if state == "fight" and section == "body":
        $Enemies.attack())          # the fill is over
```

The [language reference](cue-language.html#intro-and-outro) has the exact rules.

## Let the cue pick its state

Instead of calling `set_state` from your game logic, report what is happening as params and let the cue decide. The composer then owns the mapping from numbers to music, and no state flickers when a number hovers around a limit.

```cue
tempo 120
key D:minor

param danger 0..1 = 0
param health 0..1 = 1

state explore:
  n("<0 2 4 2>").scale().s("pad")
  s("hat*4").gain(0.4)

state combat hold 4:
  intro 1:
    s("snare*16").gain(saw.range(0.1, 0.7))
  s("kick*4")
  s("~ snare ~ snare")
  n("0 0 3 4").scale("D2:minor").s("bass").fast(2)

state last_stand:
  s("kick ~ ~ ~")
  n("<0 -1>").scale("D2:minor").s("bass")
  n("7 4 2 0").scale("D4:minor").s("lead").slow(2)

transition * -> combat on bar
transition * -> explore on bar fade 1
transition * -> last_stand on beat

when health < 0.2: * -> last_stand
when danger > 0.6 for 1: explore -> combat
when danger < 0.3 for 4: combat -> explore
when health > 0.4: last_stand -> combat
```

```gdscript
func _process(_delta: float) -> void:
    music.set_param("danger", clampf(1.0 - nearest_enemy_distance() / 30.0, 0.0, 1.0))
    music.set_param("health", player.health / player.max_health)
```

- `combat` comes when danger has been above 0.6 for a bar, stays at least 4 bars (`hold 4`), and ends once danger has been below 0.3 for 4 bars. Between 0.3 and 0.6 nothing changes.
- The first rule has priority: while health is below 0.2 the music is `last_stand`, whatever the danger.
- Every switch uses the pair's `transition`, as `set_state` would.
- Listen to `state_changed` if the game wants to know. `set_state` still works, for a boss or a cutscene; `music.rules_enabled = false` turns the rules off altogether.

This cue is `cue/demo/rules_demo.cue`: play it in the Cue dock and move the sliders. Without a game, check it with `tools/cue_render.gd` and a scenario of param changes:

```json
{"duration_cycles": 24, "events": [
    {"at": 2, "set_param": "danger", "value": 0.9},
    {"at": 8, "set_param": "danger", "value": 0.1},
    {"at": 16, "set_param": "health", "value": 0.1}
]}
```

```sh
godot --headless --path project -s ../tools/cue_render.gd -- res://addons/godot_synth/cue/demo/rules_demo.cue --scenario /tmp/fight.json --out /tmp/fight.wav --analysis /tmp/fight_analysis.json
```

The summary of the analysis lists each switch with the line of the rule that asked for it. The [language reference](cue-language.html#rules-when) has the exact rules.

## Music that moves on by itself

Some changes need no game at all: a boss intro that moves on to the fight, a fight that alternates between two parts, a victory tune that returns after 4 bars. Write them as `after` rules:

```cue
tempo 120
key D:minor

state boss_intro:
  s("snare*16").gain(saw.range(0.1, 0.7))
state boss:
  s("kick*4")
  n("0 0 3 4").scale("D2:minor").s("bass")
state boss_break:
  s("kick ~ ~ ~")
state boss_rage:
  s("kick*8")
  n("7 4 2 0").scale("D4:minor").s("lead")
state victory:
  n("0 2 4 7").scale("D4:minor").s("lead")
state explore:
  n("<0 2 4 2>").scale().s("pad")

transition * -> victory on beat
transition boss_break -> boss_rage on bar stutter 1

after 2: boss_intro -> boss
after 8: boss -> boss_break | boss_rage@2
after 2: boss_break -> boss_rage
after 8: boss_rage -> boss
after 4: victory -> explore
```

```gdscript
music.play()                 # starts in boss_intro; the fight goes on by itself
music.set_state("victory")   # when the boss falls; "explore" follows 4 bars later
```

Which way an alternative goes is drawn from the cue's `seed`: the same seed gives the same music, and `cue_render` and the timeline show what the game will play. The [language reference](cue-language.html#timed-switches-after) has the exact rules.

## Tape stop

The player dies and the music winds down like a record that is switched off:

```gdscript
extends Node

@onready var music: CuePlayer = $Music

func _ready() -> void:
	music.load_source("""
tempo 120
state combat:
  s("kick*4")
  n("0 3 5 7").scale("D2:minor").s("bass")
state game_over:
  n("<0 -2>").scale("D3:minor").s("pad")
""")
	music.tape_stopped.connect(_on_music_stopped)
	music.play()

# Call this when the player dies.
func game_over() -> void:
	music.tape_stop(1.5)

func _on_music_stopped() -> void:
	music.set("state", "game_over")
	music.play()
```

- **`tape_stop(seconds)`** slows all of the music of the cue down and lets its pitch fall until nothing is left, then stops the player as `stop()` does and emits `tape_stopped`. It begins after what has already been scheduled, up to `lookahead` seconds after the call. States, layers, fills and stingers all wind down; half of the music of that time is heard, stretched over it. A cue that was changed away from and still rings out falls in pitch too but is not faded: what is left of it is cut at the end, as by `stop()`.
- **While it winds down** `set_state`, `stinger`, `set_tempo`, `change_cue` and `play_quantized` are refused, and nothing switches by itself. `reload_source()` is refused too, but keeps its text for the next `play()`. `play()` and `stop()` end it at once, without the signal. It stands still while the player is paused.
- **Short ones.** Under 0.05 s it is `stop()`, with the signal on the next frame. The longest is 30 s.
- **Between two states**, so that the music goes on, write [`stop` on the transition](cue-language.html#tape-stop): `transition combat -> game_over on bar stop 0.5`.
- **A sound of your own.** `AudioSynthPlayer.schedule_pitch_scale_ramp(scale, frame, ramp_frames)` ramps the playing speed of the voices' pitch on top of `pitch_scale`, for slow motion for example. `scale` is kept within 0.01 and 4, `frame` is on the clock of `get_mixed_frames()`, and `restart_stream()`, `stop()` and `play()` set it back to 1:

```gdscript
var synth: AudioSynthPlayer = $Synth
var half_second := int(AudioServer.get_mix_rate() / 2.0)
synth.schedule_pitch_scale_ramp(0.5, synth.get_mixed_frames(), half_second) # slow down
synth.schedule_pitch_scale_ramp(1.0, synth.get_mixed_frames() + 4 * half_second, half_second) # and back
```

`AudioSynthPlayer.schedule_silence(frame)` ends all sound of a player on an exact frame: its voices stop, the echoes and reverb of its effects are cleared, and notes asked for before the call do not start. Notes asked for after it are untouched, on the same frame too. Fade to nothing before it, or it clicks.

## Stutter

The player is hit, or time freezes, and the music catches on one slice:

```gdscript
extends Node

@onready var music: CuePlayer = $Music

func _ready() -> void:
	music.load_source("""
tempo 120
state combat:
  s("kick*4")
  n("0 3 5 7").scale("D2:minor").s("bass")
""")
	music.play()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		hit()

func hit() -> void:
	music.stutter(0.5, 4) # half a bar: one eighth of a bar, four times
```

- **`stutter(bars, into)`** repeats the whole cue from the next beat that is not yet scheduled, so up to `lookahead` seconds and a beat after the call. For `bars` bars it plays the first `into`th of that span `into` times, then goes on where it would have been by then. `bars` is 1 unless given, above 0 and at most 4. `into` is 2 to 64, or 0 (the default) for slices of an eighth of a bar.
- **What repeats** is what [`stutter` on a transition](cue-language.html#stutter) repeats, of every state and fill that is playing. Stingers and `play_quantized()` sounds are not.
- **`game()` values** are those of the moment the stutter begins, when its first beat is scheduled: a `set_param()` in the same frame as the call counts, whichever comes first.
- **During it** a switch brings the new state in as ever, and `change_cue()` the new cue. So does an outro: a stutter that reaches the outro of a state that is being left ends there. A second call replaces what is left of the first. `stop()` and `tape_stop()` end it.
- It returns `false` before `play()`, during a tape stop or a transition's `stop`, when a waiting `change_cue()` takes over on or before its first beat, and for other values.
- `note_played` and `get_upcoming_notes()` tell the repeats as they sound. A saved position does not keep it.
- **Offline**, a scenario event `{"at": 3.5, "stutter": 0.5, "into": 4}` does the same in `tools/cue_render.gd`.

## From one cue to another

A state switch stays within one cue. To go from the forest's cue to the boss's, call `change_cue`: the new cue comes in exactly on the next bar of the running one, with no stop in between. Put this script on a `Node`, run the scene and press Enter (`ui_accept`):

```gdscript
extends Node

const FOREST := """tempo 110
param danger 0..1 = 0.2
state walk:
  n("<0 2 4 2>").scale("D3:minor").s("pad")
  s("hat*4").gain(0.4)
"""

const BOSS := """tempo 140
param danger 0..1 = 0.5
state fight:
  s("kick*4")
  s("~ snare ~ snare")
  n("0 0 3 4").scale("D2:minor").s("bass").fast(2)
"""

var music := CuePlayer.new()
var in_boss := false

func _ready() -> void:
    add_child(music)
    music.cue_changed.connect(func(_to: CueFile) -> void: print("changed"))
    music.load_source(FOREST)
    music.play()

func _unhandled_input(event: InputEvent) -> void:
    if event.is_action_pressed("ui_accept"):
        in_boss = not in_boss
        music.change_source(BOSS if in_boss else FOREST, {"fade": 1})
```

With cue files, pass the resource: `music.change_cue(preload("res://music/boss.cue"))`. Both calls return the diagnostics, as `load_source` does; with an error, the running cue goes on as before. While nothing plays, they load the cue and do not start it.

| Option | Meaning |
| --- | --- |
| `at` | Where, counted in the running cue: `"bar"` (default), `"beat"`, `"N bars"` (the next bar line whose number is a multiple of N, such as `"4 bars"` for the end of a phrase), `"N beats"` (the next beat whose number, counted from the start of the cue, is a multiple of N, such as `"2 beats"`) or `"now"` |
| `fade` | Bars of the running cue, 0 by default. 0 is a cut: the old cue gets no new notes, the ones still held are released and ring out. Above 0 it plays on and fades out while the new one fades in |
| `state` | The state the new cue starts in, by default its first |
| `params` | `{name: value}` for the new cue. A param both cues have (`danger` above) keeps its value unless given here |

- The music is scheduled a little ahead. Where the next bar line is too near for that, the change takes the one after, so `"now"` means about 0.15 s from now.
- `cue_changed` fires when the change is heard. From then on `beat`, `bar`, `note_played`, `state_changed`, `get_state()`, `get_heard_cycle()` and `play_quantized`'s grid are the new cue's, counted from its start. Until then they are the old cue's; `get_pending_cue()` says what is coming.
- While a change waits, `set_state` and `stinger` go to the old cue only, so a state asked for then may never be heard: give the new cue's in `state`, or call again on `cue_changed`. `set_param` sets the old cue's param and that of the coming cue, unless `params` named it.
- After a change `music.conductor`, `music.transport` and `music.players` are other objects: read them again rather than keeping a reference.
- Asking again while a change waits replaces it and finds the boundary anew: call `change_cue` once, not every frame as you may `set_state`, or the change may never come. `get_pending_cue()` tells what already waits. From shortly before the boundary of a cut (about the lookahead), and once the new cue has started to be mixed, it can no longer be withdrawn: it happens, and the new request follows it, counted in that cue (with `"4 bars"`, its fourth bar line). `cue_changed` fires for both.
- A change during a fade lets the older cue finish its fade. Above three old cues that still fade or ring out, the quietest ends with a short ramp.
- The call makes the new cue's players, which takes a few milliseconds for each, more for a large cue. The running cue is kept fed meanwhile. Starting them also holds up the mixer for a moment (about 1 ms for 7 instruments, 5 to 8 ms for 42, on one test machine): try a very large cue on the slowest device you target.
- `stop()`, `play()` and `load_cue()` drop a waiting change and whatever is still fading.

## One progression for the whole cue

Give the cue a key and chords, and write the parts with `chord()` or `voiced()` instead of note names. Change the `chords` line, and pad, arpeggio and bass all move with it. A state may have chords of its own.

```cue
tempo 96
key D:minor
chords "<0 5 2 6>"

let pad = n("[0,1,2]").voiced().s("pad")
let bass = n("0 ~ 0 2").chord().transpose(-12).s("bass")

state explore:
  pad
  bass

state combat:
  chords "<0 6 5 6>"
  pad
  bass
  n("0 1 2 3 2 1 2 1").chord().s("arp")

transition * -> combat on bar
```

`n("0")` is the root of the chord, `1` the third, `2` the fifth. A chord may have a [colour](cue-language.html#chord-colours), as in `chords "<0 5:maj7 3:sus2 4:dom7>"`: a chord of four notes then has its seventh or sixth at `3`. The sound effects of [section 9](#9-sound-effects-in-key-and-on-the-beat) with `"snap": "chord"` land on the same chord. See [Playing the chords](cue-language.html#playing-the-chords) for the rules.

## Ducking: music that pumps

`duck` dips an instrument on every hit of another and lets it swell back. There is no compressor and no side-chain bus: the cue knows every hit before it sounds, so the dip starts on the hit's own frame, and an offline render is the same as live.

```cue
tempo 120

duck pad by kick to 0.3 over 0.25
duck bass by kick to 0.4 over 0.2

state groove:
  s("kick*4")
  note("<[48,55,63] [44,51,60]>").s("pad")
  note("36*8").s("bass")
```

`duck target by trigger [to gain] [over bars]` stands at the top of the file:

- **target**: an instrument, or `*` for every instrument of the cue but the trigger. It ducks in every state and layer, fills and stingers included.
- **trigger**: an instrument. A `marker` makes no sound, so `duck * by marker` pumps without a drum.
- **to**: the gain at the bottom, 0 to 1. Default 0.4.
- **over**: bars from the bottom back to full, at most 16. Default 0.25. The way down is 256 frames.

Several statements may name one target; where their dips overlap, the deepest counts. A trigger ducks only when it is heard: a layer that is off and a note of velocity 0 do nothing, and while a trigger is turned down by a fade of its layer, a crossfade or `bind <trigger>.gain` its dips are smaller by as much (a bound gain above 1 makes them no deeper). With `duck * by kick` and `duck * by snare` the kick and the snare duck each other; name the targets to keep the drums steady.

Sound effects played with `play_quantized` are not ducked and do not trigger. The demo is `cue/demo/duck_demo.cue`.

## Saving and resuming the music

A save game can bring the music back where it was: the same state, the same bar, the same params and the same random choices (an [`after`](#music-that-moves-on-by-itself) leaves at the same bar, for the same state), instead of the cue from its start. `get_position_data()` describes what is heard now, and `play_from()` goes on from there. Paste this on a node next to your `CuePlayer`:

```gdscript
extends Node

const SAVE_PATH := "user://music.json"

@onready var music: CuePlayer = $"../CuePlayer"

func save_music() -> void:
	var data: Dictionary = music.get_position_data()
	if data.is_empty():
		return # not playing
	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(data))

func load_music() -> void:
	var data: Variant = null
	if FileAccess.file_exists(SAVE_PATH):
		data = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	# No save, or one from another version of the cue: start from the beginning.
	if not data is Dictionary or not music.play_from(data, 0.5):
		music.play()
```

Load the cue first (`load_assigned()`, `load_cue()` or `autoplay`). The data holds only strings, numbers, arrays and dictionaries, so `var_to_str()` and `ConfigFile` keep it too.

The music starts on the bar line at or before the saved position, so the first thing you hear is a downbeat (in a state entered in the middle of that bar, where it was entered). `beat` and `bar` count on from that number. The second argument of `play_from()` fades in over that many seconds.

You can also write the data yourself. Every key is optional: `music.play_from({"state": "combat", "bar": 8})` plays `combat` as if it had been playing for 8 bars, its intro first. `"params": {"danger": 0.8}` sets params.

The limits:

- Data from a cue whose text has changed since, comments included, is refused. `play_from()` then returns false with a warning and nothing changes. So is data with a wrong value in it.
- A crossfade or a tempo glide that was under way is over. Stingers, fills and `play_quantized` notes are not restored, and neither is a `change_cue()` that was waiting: save the cue you want to load.
- Saved during an outro, the state plays its lines to the next switch point and then the outro again. A switch that was waiting is asked for again and comes on the bar it was due (after the replayed outro, for a state with one). One that a `when` or `after` rule had waiting is left to the rule, unless its `stop` or `stutter` had begun. What the game has asked for is saved, also while an earlier switch is still on its way.
- A long note that still sounds at the start, such as a pad in its third bar, is played anew with what is left of its length, so its attack is heard again. Drums are not, nor notes with less than an eighth of a bar left, nor notes that began more than 16 bars back. Echoes and reverb tails begin empty, and so does a duck that was under way.
- `hold` and the time of an `after` count from where the state was entered, or an `after` from where the rules were last turned on. The `for` of a `when` rule counts anew.
- A position is at most 1000000 bars.

To hear what a player heard, give the saved data to the offline renderer as `"from"` in a scenario:

```json
{"from": {"state": "combat", "bar": 8}, "duration_cycles": 4, "events": [{"at": 2, "set_state": "explore"}]}
```

`duration_cycles` and `at` count from the bar the render starts on.

## Editing while the game runs

Run the game from the editor (F5) and tune it where it sounds:

- **Cues.** Save a `.cue` in the **Cue** dock, or change it in another program and come back to the editor. A running `CuePlayer` that loaded that file goes over to the new text on the next bar, without a break in the music. It stays in its state, at the same bar of it, so an 8 bar progression does not start over. The params, the layers that are on and a tempo set with `set_tempo()` stay too, and `set_state()`, `set_param()` and `set_tempo()` called while the new text waits hold in it. A player that is stopped plays the new text at its next `play()`.
- **Sounds.** Change a saved sound in the inspector: a `.tres` file, or a sound saved inside a scene. The game has it at once, without saving. A change of a base value (amplitude, cutoff, an effect's mix) reaches the held notes, which go on. Any other change (a waveform, a new effect, an envelope time) releases the sounding notes and applies from the next one.

There is nothing to set up. It goes over Godot's debugger connection, so it needs a game started from the editor, or with its remote debugger. An exported release build has none of it. To turn it off, clear **Editor Settings > Godot Synth > Live Editing**.

The new text never cuts into a change of state. While a switch waits, plays its fill or outro, or a crossfade, layer fade or tempo glide is under way, the old text plays on, and the new one comes on the first bar line after that. This can be some bars later, for `on 8 bars` say. The wait has an end: 16 bars past that bar line, or past the switch that was waiting then, the new text comes in anyway and takes a waiting switch with it. With `reload_source()` and an `"at"` of `"now"` or `"beat"`, a text that has to wait comes on a bar line.

`stop()` and `play()` do not lose a saved text: the next `play()` plays it, unless the game has loaded another cue since. `play_from()` goes on with the text that was loaded.

Two things count anew. `bar` and `beat` numbers go on from the first bar of the state that plays, so a transition `on 4 bars` counts from that line. A stinger called just before the new text comes in may be cut off. A note that sounds across the bar line where the new text comes in is struck again there, as with `play_from()`.

A text with errors is not sent: the dock shows them, and the game plays the old one on. If the state that played is gone, the new text starts in its first state. A new version is a change of cue like any other: `cue_changed` is emitted (see [From one cue to another](#from-one-cue-to-another)).

A tool or a game of yours can do the same with `reload_source()`. It takes the options of `change_source()`:

```gdscript
extends Node

const OLD := """tempo 120
state calm:
  note("48 52 55 59").s("pad").slow(4)
"""

@onready var music := CuePlayer.new()

func _ready() -> void:
	add_child(music)
	music.load_source(OLD)
	music.play()
	await get_tree().create_timer(3.0).timeout
	# Goes on in the second bar or later of the progression, not at its start.
	for problem: Dictionary in music.reload_source(OLD.replace("48 52", "50 53")):
		push_warning(problem["message"])
```

What does not follow:

- A copy made after an edit reads the file: a cue loaded later, or the first one-shot of an instrument, has a saved sound as it was last saved.
- Cue instruments made from a preset class have no file to edit. A sound saved as a patch does (see the next section).
- A structural change to a patch that a cue plays puts its bound controls back to the patch's values until their params change.
- The instrument catalog and sound effect recipes are not sent. The sounds inside a recipe are.

## See and steer the game's music

Run the game from the editor (F5), open the **Cue** dock and press **Game**. The dock shows what the music of the running game does now:

- the state that is heard, with its intro or outro, the switch that waits and in how many bars it comes;
- bar and beat, tempo, key and the cue's file;
- the params, moving as the game moves them.

A state or stinger button calls `set_state()` or `stinger()`, a slider calls `set_param()`, and **Stop** and **Play** call `stop()` and `play()`. These are the `CuePlayer`'s own methods, so the game gets the same signals as from its own code. A slider you hold stays where your hand is. When you let go, it shows the game's value: a game that writes a param on every frame takes it back at once.

With several `CuePlayer` nodes, or several running instances of the game, choose one in the list at the top. At first it is the first one that plays. The choice holds when the same node path comes back after a change of scene.

The view asks the game about ten times a second, only while it or the [map](#the-map-the-states-and-the-ways-between-them) is visible and the game is not paused in the debugger. A game that nobody watches does nothing extra, no node or autoload is added to it, and an exported release build has none of it. It works whether **Editor Settings > Godot Synth > Live Editing** is on or off; that setting is about edits.

### Save a session

**Save session...** writes what was played (the game's and your own calls to `set_state()`, `stinger()`, `set_param()` and `stutter()`) as a scenario, the JSON that `tools/cue_render.gd` takes. Render it with the cue the game played:

```
godot --headless --path project -s ../tools/cue_render.gd -- res://addons/godot_synth/cue/demo/forest_demo.cue --scenario res://session.json --out res://session.wav
```

After saving, a window shows this command with your paths, to copy. The dock's timeline cannot open a scenario file.

The replay has the same states and stingers on the same beats and bars. The times of the events are rounded to 1/32 of a bar, and of the values a param gets within that only the last is kept. The cue's `when` rules are not written down: they act again as the params move.

A session is one run of the player: `play()` starts a new one, and after `stop()` the last run can still be saved. It starts where `play()` or `play_from()` did, if the view saw the music soon enough. A cue keeps only its latest calls (`CueConductor.log_limit`), so with a param written on every frame, opening the view a few seconds late gives a session from then on. Once the view watches, the run is kept:

- up to about six minutes, the longest that can be rendered at once (longer at a slower tempo);
- up to 60,000 events. A param counts at most 32 times a bar, so at 120 BPM ten params written on every frame still fit into six minutes; with more, the start goes earlier.

The session also starts later after a change of cue, or after a time with the view hidden in which much happened. It then has a `from` position, and the message says which bar it starts at and why. Such a session is close but not exact: long notes, stingers asked for before that bar and the "for" of a rule start as with [`play_from()`](#saving-and-resuming-the-music). The view waits for a moment with no outro, fade or waiting switch to take that position, at most 16 bars; a session that had to start inside one can switch a bar late.

A scenario cannot say these, and the message names those it saw:

- `set_tempo()`: the replay keeps the tempo of its start;
- `rules_enabled = false`: the replay runs the rules;
- `change_cue()` and a saved edit of the cue: the session starts after it, and belongs to the new cue;
- `tape_stop()`: the replay plays on;
- a cue loaded with `load_source()` has no file: save its text as a `.cue` to render it.

A `set_state()` for the state that a rule already waits to switch to is not recorded.

## 3. Play your own patches

A cue can play any sound you have made, not only the built-in instruments.

1. In the inspector, save the sound's configuration (`VASynthConfiguration`, `ResonatorSynthConfiguration`, `SynthDrumConfiguration` or `SynthFormantConfiguration`) as a resource, for example `res://sounds/choir.tres`.
2. Open the **Instruments** dock at the bottom of the editor, beside **Cue**. The first time, press **Create**: it writes `res://cue_instruments.json` and sets the project setting `godot_synth/cue/project_catalog`.
3. Drag `choir.tres` from the FileSystem dock onto the panel (or use **Add Patch...**). The instrument gets the file's name, and the usual controls the sound has (`lpf`, `lpq`, `hpf`, `detune`).
4. Set the role and the default note, listen with **Play note** and **Phrase**, and press **Measure**: it sets `trim_db` so that the sound is as loud as the built-in instruments.
5. Press **Save** (or Ctrl+S), and use the name in a cue:

```cue
state calm:
  n("<0 2 4>").scale("D3:minor").s("choir")
```

The **Cue** dock completes and checks the new name at once.

In the panel:

- **Controls a cue can move**: each row is a control a cue writes (`.lpf(800)`), the parameter of the sound it sets, the range the cue writes and the range the parameter gets. The list of parameters holds only what this sound has. The sliders under **Hear it** move a control while a note plays; they save nothing.
- Built-in instruments are read-only. **Copy to project** makes your own version; with the same name it replaces the built-in one.
- **Add > Built-in preset** and **Add > Silent marker** add the other two kinds of instrument.
- After a rename, the panel lists the cues that still use the old name. It does not change them.
- **More > Copy instrument table for prompts** copies the saved instruments for a language model that writes cues.

The catalog is a JSON file, and you can also edit it by hand. The panel leaves what you did not change as it was written, so the two go together:

```json
{
  "version": 1,
  "instruments": {
    "choir": {"config": "res://sounds/choir.tres", "role": "pad", "trim_db": -3}
  }
}
```

The built-in instruments stay available, and an entry with one of their names replaces it. The [catalog reference](cue-language.html#project-catalog) lists every key.

## 4. Set a parameter

```gdscript
music.set_param("danger", 0.8)   # clamped to the range the cue declares
```

A loaded cue also has the properties `state` and `params/<name>`, so `AnimationPlayer` and `Tween` can drive it:

```gdscript
create_tween().tween_property(music, "params/danger", 1.0, 4.0)
```

In an animation, type the track path yourself (for example `Music:params/danger`): the editor does not list these properties, because the cue is only loaded while the game runs.

## 5. Tempo and seed

```gdscript
music.set_tempo(120.0)   # from the next bar line, until the next load; at most 1000
```

Random choices in a cue (`?`, `choose` and the like) come from its `seed` line. To get another variation, set `override_seed` and `seed_override` before loading.

**Tempo from the cue.** A cue can set the tempo itself: `state combat tempo 140:`, a glide with `transition explore -> combat on bar tempo 2`, or `bind tempo <- danger 90..140`, which follows `set_param`. Signals, `get_time_to_next()` and `judge()` follow the changes. See [Tempo](cue-language.md#tempo).

## 6. Bus and volume

```gdscript
music.bus = &"Music"
music.volume_db = -6.0
```

Both apply to every instrument of the cue and can change while it plays. With `bus` left empty, each instrument uses the bus of its configuration (`Master`).

### One instrument louder, softer or on its own bus

A settings menu that mutes the drums, and a pad that sounds muffled while the player is under water:

```gdscript
extends Node

var music := CuePlayer.new()
var low_pass := AudioEffectLowPassFilter.new()

func _ready() -> void:
    AudioServer.add_bus()
    var index := AudioServer.bus_count - 1
    AudioServer.set_bus_name(index, "Pad")
    low_pass.cutoff_hz = 20000.0   # open: changes nothing you can hear
    AudioServer.add_bus_effect(index, low_pass)

    add_child(music)
    music.set_track_bus("pad", &"Pad")   # once, before it sounds
    music.load_source("""
tempo 100
state explore:
  n("<0 3 4 3>").scale("C3:minor").s("pad")
  s("kick ~ snare ~")
""")
    music.play()

func _on_drums_toggled(on: bool) -> void:
    music.set_track_muted("kick", not on)
    music.set_track_muted("snare", not on)

func _on_water_entered() -> void:
    create_tween().tween_property(low_pass, "cutoff_hz", 600.0, 0.5)
    music.set_track_volume("pad", -4.0, 0.5)   # and a little softer, over half a second

func _on_water_left() -> void:
    create_tween().tween_property(low_pass, "cutoff_hz", 20000.0, 0.5)
    music.set_track_volume("pad", 0.0, 0.5)
```

The name is that of the instrument in the catalog (what `s("...")` says), not of a line or a state. The settings hold for that instrument in every state and layer, for its `play_quantized()` notes and for cues loaded later, until you set them again. So a menu can set them before any cue is loaded.

- `set_track_volume(instrument, db, fade_sec)` is added to `volume_db` and to what the cue itself does (fades, layers, ducking). `-80` or lower is silent, `24` is the most. Without a fade it changes at once, without a click. A fade takes real seconds, also in slow motion (`Engine.time_scale`), and waits while the tree is paused.
- `set_track_muted(instrument, muted, fade_sec)` keeps the volume, so unmuting returns to it.
- `set_track_bus(instrument, bus)` wins over `bus` and `one_shot_bus`. `&""` takes it back. For a volume slider for one instrument, you can also move its bus's slider.
- An instrument on an [emitter](positional-audio.md#one-instrument-of-the-music-from-a-place) plays on the emitter's bus, not this one. Its volume still counts.
- None of this is saved by `get_position_data()`: keep it with your game's settings.
- Moving an instrument to another bus while it sounds can click: Godot fades it out of the old bus but not into the new one. The same is true of `bus`. Choose the bus before the music plays, or while the instrument is muted (and unmute a moment later, not in the same frame), and change the bus's effects when something happens, as above.

## 7. Pause

The music follows the `SceneTree`: `get_tree().paused = true` freezes it, and unpausing resumes it where it was. To keep it running under a pause menu, set `keep_playing_when_paused`.

## 8. Loading screens and hitches

The cue is scheduled a little ahead of what you hear (`lookahead`, 0.15 s). If a frame takes longer than that, the notes that should have started in the gap are skipped rather than played all at once. State switches, binds and fades still happen. A long note whose start was missed, such as a pad, is skipped too and returns at its next onset.

Before a load you know will block the main thread, schedule further ahead:

```gdscript
var ahead: float = music.prebuffer(3.0)   # up to 10 seconds
load_level()
```

`prebuffer` returns how many seconds are scheduled. Each instrument can only have so many events waiting, so a dense cue may get less than you ask for (it takes up to 0.1 s to try). No notes are lost: the rest is scheduled on later frames (of held params and gain ramps, only the newest are kept).

Whatever is already scheduled can no longer change, so a `set_state` or `set_param` right after this takes effect about three seconds later. `get_skipped_note_count()` counts notes that were passed over because their time had gone by, and `get_late_event_count()` counts events that arrived late or were refused because an instrument had too many waiting.

## 9. Sound effects in key and on the beat

`play_quantized` plays one note of a catalog instrument on the music's grid: a coin on the next sixteenth, a menu blip in the scale. The instrument does not have to appear in the cue. It gets its own player, so it takes no voice from the music and no state change fades it; `stop()` ends it.

Give the cue a [key](cue-language.html#key-and-chords) and, if you like, chords. The game then needs no music theory:

```cue
tempo 96
key D:minor
chords "<0 5 2 6>"

state explore:
  n("0 ~ 2 ~").scale().s("bass")
```

```gdscript
func _ready() -> void:
    music.prepare_one_shots(["lead", "arp"]) # at load time, not in the middle of play

func pick_up_coin() -> void:
    var coin: Dictionary = music.play_quantized("lead", music.scale_note(4, 5), "beat/4",
            {"duration": 0.1, "max_wait": 0.2, "play_if_later": true})
    if coin.scheduled:
        print("sounds in %.0f ms" % (coin.delay * 1000.0))

func pick_up_gem() -> void:
    # D5, moved to the nearest note of the chord that sounds when the note starts.
    music.play_quantized("lead", 74, "beat/2", {"snap": "chord"})

func drum_hit() -> void:
    # A drum is not a note of the key: without "snap": false it would be moved in pitch.
    music.play_quantized("kick", 36, "beat", {"snap": false})
```

The call is `play_quantized(instrument, note, quant = "beat/4", options = {})`.

| Option | Default | Meaning |
|---|---|---|
| `velocity` | `0.8` | 0 to 1 |
| `duration` | `0.15` | seconds until note-off, at most 30 |
| `max_wait` | `INF` | seconds; a grid point further away is not waited for |
| `play_if_later` | `false` | play at once instead of not at all when the grid point is too far or there is no music |
| `snap` | `true` | `true`: move the note into the key; `"chord"`: onto the nearest note of the chord; `false`: leave it |

An unknown option or a value of the wrong type is warned about once and plays nothing (`reason = "bad_argument"`).


| `quant` | Starts on | Longest delay at 96 bpm, 4/4 |
|---|---|---|
| `"now"` | the next mix block | none added |
| `"beat/4"` (default) | a quarter of a beat (a sixteenth) | 156 ms |
| `"beat/3"` | a third of a beat (triplet eighths) | 208 ms |
| `"beat/2"` | half a beat (an eighth) | 313 ms |
| `"beat"` | a beat | 625 ms |
| `"bar"` | a bar | 2.5 s |

`beat/N` takes any N from 1 to 64. The beat is the one the cue's `tempo` line counts, and the grid starts with the cue, so a one-shot falls on exactly the same audio frame as a note of the music on that point. The delay is taken from the audio clock, not from what the cue has already scheduled ahead, so it is at most one grid step (right after `play()`, add the 0.1 s before the first beat). The output latency of the audio driver comes on top, as it does for the music.

- **Longest wait.** With `max_wait`, a grid point further away than that is not waited for: the note is skipped, or played at once with `play_if_later`.
- **Key.** The key is the cue's (its `key` line, or that of the state playing), unless the game sets `CuePlayer.key`, which wins while it is not empty. `get_key()` tells which is in effect at the heard position. `snap_note(midi)` gives the nearest note of the key (halfway goes down), and `scale_note(degree, octave)` the note of a degree, also below 0 and above the octave. Without any key, `scale_note` returns -1, which is not a note, and nothing is moved.
- **Snapping is on by default.** A cue with a `key` moves every `play_quantized` note into it, although the game set nothing: pass `"snap": false` for drums or a fixed pitch.
- **The key and chord of the note's start.** A note waiting for the next bar gets that bar's chord, and the key of a state whose switch is scheduled by then. A state asked for after the call does not move a note already queued. `"chord"` falls back to the key where there is no chord, and to the note as written where there is no key.
- **The chord.** `get_chord()` gives the MIDI notes of the chord heard now, root first, in the key's octave (three, or two to five for a chord with a [colour](cue-language.html#chord-colours)): empty while stopped or without one.
- **Not playing.** With the cue stopped or nothing loaded, `"now"` still plays (a menu blip on the title screen) and the grid words return `reason = "not_playing"`, unless `play_if_later` is set: then the sound plays at once and is not lost. While the node is paused nothing plays, not even `"now"`; set `keep_playing_when_paused` for a pause menu that should make sound.
- **Many at once.** No more notes of an instrument can wait for their grid point than it has voices (`reason = "full"`, counted by `get_dropped_one_shot_count()`), and the same note asked for twice on the same frame plays once. Notes waiting for the grid do not keep a `"now"` note from playing.
- **First frame.** A grid call in the frame of `play()` schedules the start of the cue right away, so that a long first frame cannot separate the sound from the music. What you call later in that same frame applies from after that start: `set_param` about a quarter of a second in, `set_state`, `stinger` and `set_tempo` at their next quant point or bar line. Call them before the first grid sound to have them from the first note.
- **Where to call `prepare_one_shots`.** Not from the `_ready()` of a child of the `CuePlayer`: Godot does not let the node add its players then.
- **Tempo changes.** `set_tempo` takes effect at a bar line, and a one-shot already waiting for that bar line stays on it. That is not so where the cue changes the tempo itself, at a switch or from a bound param: see [A sound that waits](cue-language.md#tempo).
- **Mix.** One-shots follow `bus`, `volume_db` and the [settings of their instrument](#one-instrument-louder-softer-or-on-its-own-bus). Set `one_shot_bus` to give them their own bus.

**When not to quantize.** A grid adds delay. Feedback that answers the player's hand, such as a button press, a footstep, a hit or a shot, has to feel instant: use `"now"` (still in key), or a `max_wait` of a few tens of milliseconds with `play_if_later`. Quantize rewards and ambience that may arrive a moment later: pickups, level-ups, combo counters.

## 10. The music's time in your game

A light that flashes on the beat, an enemy that spawns on a note, a button press judged against the beat: these follow one clock, the music **as it is heard**. It is the audio clock corrected by the output latency and your player's calibration, it moves smoothly between audio blocks, it never runs backwards while the music plays, and it stands still while the node is paused. Positions are in cycles (one cycle is one bar), counted from the start of the cue.

### Signals: beats, bars and notes

```gdscript
func _ready() -> void:
    music.beat.connect(func(bar_index: int, beat_in_bar: int) -> void:
        $Light.flash(beat_in_bar == 0))      # both count from 0
    music.bar.connect(func(bar_index: int) -> void:
        $Counter.text = str(bar_index + 1))
    music.note_played.connect(func(instrument: String, note: int, velocity: float) -> void:
        if instrument == "kick":
            $Camera.shake(velocity))
```

`bar`, `beat`, `note_played`, `state_changed` and `section_changed` are emitted from `_process`, when the thing is heard and not when it is queued. At the same moment the order is state, section, bar, beat, notes. `section_changed(state, section)` comes only from cues with an intro or outro: `"intro"`, `"body"` or `"outro"`, also at the start of the cue. A state entered again after its own outro reports its parts but no `state_changed`. **After a long frame every one that was missed is emitted, each once and in order**, including notes the audio skipped, so that no gameplay event is lost. A handler that only wants the latest can compare with `get_heard_cycle()`. Handlers may stop, restart or reload the music, and free the node with `queue_free()`.

After a long stall (a window being dragged, a slow load, a breakpoint) that means very many calls in one frame: a minute is about 700 signals for a simple cue and several thousand for a dense one, and the frame that catches up can take a large part of a second. Keep handlers cheap, or skip what is old: `if music.get_heard_cycle() - bar_index > 1.0: return`.

`note_played` reports the notes of the cue's patterns (not those of `play_quantized`), with the velocity the pattern wrote; a note of velocity 0, such as `gain(0)`, is not reported. It costs nothing while nothing is connected, and you can connect at any time.

### Silent markers: gameplay written as a pattern

The `marker` instrument makes no sound. A composer writes events with it, and the game gets them as `note_played`:

```cue
state fight:
  s("kick*4")
  s("marker(3,8)")              // spawn an enemy
  note("<72 76>").s("marker")   // the note number can carry what to do
```

```gdscript
music.note_played.connect(func(instrument: String, note: int, _velocity: float) -> void:
    if instrument == "marker":
        spawn_enemy(note))        # 60 where the pattern gives none
```

`gain(game("spawns"))` switches markers off from the game. For more kinds with their own names, add `"spawn": {"silent": true}` to your [project catalog](cue-language.html#project-catalog).

### Judging a press

```gdscript
func _input(event: InputEvent) -> void:
    if event.is_action_pressed("hit"):
        var off_ms: float = music.judge("beat/2", Time.get_ticks_usec())
        if absf(off_ms) <= 50.0:
            print("good")
        elif off_ms < 0.0:
            print("early")
        else:
            print("late")        # also INF: stopped or paused
```

`judge(quant, time_usec)` returns the milliseconds from the nearest grid point (`"beat"`, `"bar"` or `"beat/N"`): below 0 early, above 0 late.

### Calibration

Two delays are not known to the game, and each has its own setting, both -500..500 ms:

- `input_offset_ms`: how late a press reaches the game. Input events carry no time of their own: the time you take in `_input` is when the game got the event, up to a frame (16 ms at 60 fps) after the press, and the controller and the screen add their own delay. Above 0, `judge` counts every press that much earlier. It moves nothing else.
- `calibration_offset_ms`: how much later the sound is heard than the driver says. Above 0, every signal and query comes later, and so `judge` counts presses as that much earlier too. Raising it while the music plays holds the position until the music has caught up. A negative offset larger than `lookahead` delays signals instead of making them earlier.

A calibration screen measures them in two steps. First, with the sound off, flash a light on each `beat`, have the player press along, and add the average of the `judge` results to `input_offset_ms`. Then play a steady beat without the light, have the player press to what they hear, and add the average to `calibration_offset_ms`:

```gdscript
music.input_offset_ms += average_of_judge_results        # step 1: watching
music.calibration_offset_ms += average_of_judge_results  # step 2: listening
```

**Which drivers need it.** The clock relies on the output latency the audio driver reports, which is read again about once a second, so that another output device is followed within a second or two. In Godot 4.7:

| Driver | Reports |
|---|---|
| PulseAudio (Linux) | the stream's latency |
| Web | the browser's output latency and Godot's buffer |
| WASAPI (Windows) | usually only its period (about 10 ms), not the device's delay |
| ALSA (Linux), CoreAudio (macOS, iOS), OpenSL (Android) | nothing (0) |

On the last two rows calibration is needed, not optional: without it the signals run ahead of the speakers by the whole delay of the device, which with Bluetooth headphones can be a few hundred milliseconds. Where a driver reports too little, the clock stays one driver block behind what has been mixed.

### Where the music is

```gdscript
$Ring.scale = Vector2.ONE * (1.2 - 0.2 * music.get_beat_phase())  # 0 on the beat, up to 1
$Bar.value = music.get_bar_phase()
var seconds: float = music.get_time_to_next("bar")              # "beat", "bar", "beat/N"
```

`get_heard_cycle()` is the position itself. For visuals only: to start a sound on the grid use `play_quantized`, which counts on the clock that is mixed, ahead of the heard one.

### Notes before they sound

```gdscript
var upcoming: Array = []

func _ready() -> void:
    music.upcoming_notes_changed.connect(_refresh)
    music.bar.connect(func(_i: int) -> void: _refresh())

func _refresh() -> void:
    upcoming = music.get_upcoming_notes("marker", 2.0)["notes"]   # the next 2 bars

func _process(_delta: float) -> void:
    var now: float = music.get_heard_cycle()
    for note: Dictionary in upcoming:
        var away: float = note.cycle - now     # in bars; 0 as it sounds
        # draw it away * pixels_per_bar above the line, while away >= 0
```

The answer is `{"notes": [{"cycle", "note", "velocity", "instrument"}], "until_cycle"}`. An instrument of `""` asks for all of them at once; each note names its `"instrument"`. These are the notes that then sound, random choices included. It holds up to `until_cycle`, which stops at a state switch that is waiting (before an outro has started, where it starts; during it, where the next state enters), and it is void once `upcoming_notes_changed` is emitted (a state request or switch, a stinger, a change of a param that the pattern reads with `game()`, a tempo change, `play` or `stop`), at most once a frame: ask again. Each call queries the pattern, so ask on a signal and not every frame.

A demo of all of this is in `addons/godot_synth/cue/demo/music_clock_demo.tscn`.

## Visuals that follow the music

Add a `CueReactive` node to make a light, a sprite or a shader react to single notes, with no code: set its **Player** to your `CuePlayer` (or make it a child of it), name **Instruments** (`kick`) or a **Role** (`drums`), pick a **Target** node and a **Target Property** or a **Shader Uniform**. This script builds such a scene: a square that jumps and brightens with every kick.

```gdscript
extends Node2D

func _ready() -> void:
    var music := CuePlayer.new()
    add_child(music)
    music.load_source("""
tempo 110
state loop:
  s("kick*4")
  s("hat*8").gain(0.5)
""")

    var square := ColorRect.new()
    square.position = Vector2(200, 200)
    square.size = Vector2(100, 100)
    square.pivot_offset = square.size / 2
    square.color = Color.ORANGE
    add_child(square)

    var pulse := CueReactive.new()
    pulse.player = music
    pulse.instruments = PackedStringArray(["kick"])
    pulse.target = square
    pulse.target_property = "scale"
    pulse.minimum = 1.0          # its own scale between hits
    pulse.maximum = 1.5          # and half as much again on a hit
    pulse.anticipate_ms = 60.0   # starts to grow just before the kick
    add_child(pulse)

    music.play()
```

- **Envelope.** Each note raises a value from 0 to its velocity (to 1 with **Use Velocity** off). The rise takes **Attack Ms**, and the value then falls to 5 % in **Decay Ms**. Where notes overlap the highest counts; nothing adds up.
- **Anticipate.** A cue knows its notes ahead, so the rise can start **Anticipate Ms** before the hit. At Attack Ms or more the peak is on the hit and the rise takes that long. A note that only becomes known shortly before (a state switch, a changed param) rises from wherever it then is. One that is not foretold at all still flashes when it is heard. At 0 the node asks for nothing ahead, and the fall counts from the frame that shows the hit.
- **Output.** A float property or uniform (`energy`, `scale:x`, `modulate:a`) goes from **Minimum** to **Maximum**. A vector or color is its own value times that number, a color keeping its alpha. To fade between two colors, set it on `modulate:r` and so on, or use a shader uniform.
- **At rest** the target is at Minimum, also after the music stops. With a Minimum of 0 a `scale` or `modulate` vanishes or goes black between hits.
- **The old value** (of a part such as `position:y`, only that part: your game can still move `position:x`) is put back when the node leaves the tree, is disabled or gets another target. What your game wrote to that property in the meantime is lost: animate a parent node instead, or read `get_value()` and set it yourself.
- **Several nodes** on one property or uniform share the old value, which returns when the last lets go. The one with the highest envelope counts, with its own Minimum and Maximum (kick and snare on one light).
- **Materials** are changed where they are: every node sharing one changes with it. Turn on **Local to Scene** or use **Make Unique** if only one should.
- **Pause.** The node pauses with the tree. With `keep_playing_when_paused`, make it a child of the player or set its process mode to Always.
- **Code.** `get_value()` is the envelope (0..1), `value_changed` follows it and `hit(instrument, note, velocity)` is `note_played` for the chosen instruments.

It follows notes, not sound: it hits on the frame the note is heard, can lead it, and tells instruments apart, but a long pad note only flashes where it starts, and `play_quantized` notes are not followed. To follow how loud the sound actually is, with its attack and tail, use the level meters below. The timing relies on the same clock as the signals, so see [Calibration](#calibration).

## 11. Make things move with the music

Lights, shaders and UI can pulse with the sound, at little cost and without an FFT. Switch the meter on and read it each frame. This script, on a `Node2D`, plays a cue and draws a bar for each band:

```gdscript
extends Node2D

var music := CuePlayer.new()

func _ready() -> void:
    music.meter_enabled = true
    add_child(music)
    music.load_source("""
tempo 110
state loop:
  s("kick*4")
  s("hat*8").gain(0.5)
  n("0 0 3 4").scale("D2:minor").s("bass")
""")
    music.play()

func _process(_delta: float) -> void:
    queue_redraw()

func _draw() -> void:
    var bands: Array = [AudioSynthPlayer.BAND_LOW, AudioSynthPlayer.BAND_MID, AudioSynthPlayer.BAND_HIGH]
    for i in bands.size():
        var height := 600.0 * music.get_band_level(bands[i])
        draw_rect(Rect2(40 + i * 60, 300 - height, 40, height), Color.ORANGE)
    # One instrument alone: a circle that jumps with the kick.
    draw_circle(Vector2(300, 250), 20.0 + 100.0 * music.get_level("kick"), Color.WHITE)
```

- `get_level()` is the whole cue, `get_level("bass")` one instrument in every group. `get_band_level(band, instrument)` likewise. One synth has `meter_enabled`, `get_level()`, `get_peak()` and `get_band_level()` too.
- Levels are linear amplitude from 0 to 1, often well under 0.5: scale them to taste, or use `linear_to_db()`.
- A level rises at once and falls over `meter_release_ms` (150), however often you read it. It is measured over 512 frames (about 12 ms at 44.1 kHz, 5 ms at 96 kHz), so a very low bass note can read a little above its RMS.
- It is measured before `volume_db`, `set_track_volume()`, muting and the bus, so turning the music down does not stop the lights.
- It is the sound being mixed, which is heard the output latency later (see [Calibration](#calibration)). For flashes on the beat use the signals of the previous section, which follow the heard time.

