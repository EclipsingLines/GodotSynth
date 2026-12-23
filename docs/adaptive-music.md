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

There is no code completion, hover help or playback in the editor yet.

## 2. Change state

```gdscript
music.set_state("fight")   # switches at the next bar line, with the transition's fade
music.stinger("found")     # a one-off phrase on the next beat
music.state_changed.connect(func(from: String, to: String) -> void: print(from, " -> ", to))
```

`state_changed` fires when the music reaches the switch, not when you ask for it.

## 3. Play your own patches

A cue can play any sound you have made, not only the built-in instruments.

1. In the inspector, save the sound's configuration (`VASynthConfiguration` or `ResonatorSynthConfiguration`) as a resource, for example `res://sounds/choir.tres`.
2. Write a project catalog, `res://music/instruments.json`:

```json
{
  "version": 1,
  "instruments": {
    "choir": {"config": "res://sounds/choir.tres", "role": "pad", "trim_db": -3}
  }
}
```

3. Choose that file in **Project > Project Settings > Godot Synth > Cue > Project Catalog**.
4. Use the name in a cue:

```cue
state calm:
  n("<0 2 4>").scale("D3:minor").s("choir")
```

The built-in instruments stay available, and an entry with one of their names replaces it. The [catalog reference](cue-language.html#project-catalog) lists every key, including `controls` that let a cue set the patch's filter, pitch and other parameters.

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

## 6. Bus and volume

```gdscript
music.bus = &"Music"
music.volume_db = -6.0
```

Both apply to every instrument of the cue and can change while it plays. With `bus` left empty, each instrument uses the bus of its configuration (`Master`).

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
