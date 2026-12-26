---
layout: custom_default
title: Sound Effects
---

# Sound Effects

`SynthSfxPlayer` plays a coin, a footstep or a laser from one line, and no two shots sound quite the same.

```gdscript
var sfx := SynthSfxPlayer.new()

func _ready() -> void:
    add_child(sfx)

func _on_coin_taken() -> void:
    sfx.play("coin")
```

Ready-made recipes: `coin`, `jump`, `laser`, `hit`, `explosion`, `footstep_grass`, `footstep_stone`, `footstep_wood`, `menu_move`, `menu_accept`, `menu_cancel`, `powerup` and `switch`. They are resources in `addons/godot_synth/sfx/recipes/`. The sounds have no position: there is no panning or distance fading yet. The ready-made recipes are loaded by path, so a project that exports only selected scenes or resources has to add `addons/godot_synth/sfx/recipes/*.tres` to its include filter. The [Sounds dock](presets.html#the-sounds-dock) in the editor lists them with your own recipes: click one to hear a shot.

Open `addons/godot_synth/sfx/demo/sfx_demo.tscn` and run it to click through all of them.

## Options

```gdscript
sfx.play("hit", {"volume_db": -6.0, "pitch": -3.0})   # quieter, three semitones down
sfx.play("coin", {"variation": 0.0})                  # the plain sound, every time
var seed_used := sfx.play("laser")                    # remember a shot you liked
sfx.play("laser", {"seed": seed_used})                # and hear exactly it again
```

`variation` goes from 0 (every shot alike) to 1 (as much as the recipe allows). The node has the same setting for all shots, and `volume_db` and `bus` for everything it plays.

The same seed and options give the same samples, whatever else is sounding, noise oscillators included, for recipes built on `VASynthConfiguration`, `SynthDrumConfiguration` or `SynthFormantConfiguration`, and on `ResonatorSynthConfiguration` without voice effects. A formant sound with no breath or growl, such as `robot_voice`, has nothing random in it, so without variations every seed gives the same samples. Other configurations repeat too, as long as they have no voice effects. A random modulation source, an `LFO` with the noise wave, never repeats, on the virtual analog engine either; the inspector warns about it. A `master_effect_chain` is shared by all shots and keeps what it heard, so put effects in the voice `effect_chain`.

## How loud

The ready-made and generated sounds are all about equally loud. That a footstep should be quieter than an explosion is a decision of your game, and there are three places to make it:

- in the recipe: `volume_db` of a duplicate of it (a layer has its own, so lower both),
- on the shot: `sfx.play("footstep_wood", {"volume_db": -12.0})`,
- on the node or the bus: the node's `volume_db` and `bus`, for everything that plays there.

Many shots at once add up and can pass full scale: four loud ones in one frame already can. Give the node a bus of its own and put an `AudioEffectHardLimiter` on it (see [A limiter for the sum of your players](effects.html#a-limiter-for-the-sum-of-your-players)).

## Pausing

`SynthSfxPlayer` follows its `process_mode` like other nodes. In a paused tree a node with the default mode plays nothing: `play()` returns -1 and no shot is kept for later. Shots that are sounding when the pause begins stop where they are and go on when it ends; call `stop_all()` before pausing if they should not. **Menu sounds need a player with `process_mode` set to `PROCESS_MODE_ALWAYS`**:

```gdscript
var menu_sfx := SynthSfxPlayer.new()
menu_sfx.process_mode = Node.PROCESS_MODE_ALWAYS
add_child(menu_sfx)
```

## Your own recipes

A `SynthSfxRecipe` is a resource you edit in the inspector. Duplicate a ready-made one, or make a new one:

| Setting | Meaning |
|---|---|
| `configuration` | The sound: a configuration for any engine. |
| `note`, `length`, `volume_db` | MIDI note, seconds to note-off, level (0 dB is the most). |
| `variations` | What differs from shot to shot. |
| `layer`, `delay` | A second sound played with it, such as a click on a body, and how late. |
| `max_shots`, `min_interval` | Limits, see below. |

Each variation names a parameter, a range (`low`, `high`) and a spread: `Even`, or mostly near the `Middle`. The parameter is `pitch` (semitones), `volume_db`, `length` (seconds) or anything the configuration has, such as `pulse_width` or `fx0.cutoff`. The drawn value is **added** to what the recipe is set to, so 0 is the sound as designed. A parameter that its modulation source sets alone (mode Absolute, as `amplitude` usually is) takes no offset: use `volume_db`. The inspector warns about a name the configuration does not have, and has a button that plays a shot.

Give the amplitude envelope a sustain of 0 and a short release: then the sound ends by itself, and a shot that has to make room fades out quickly.

Use your recipes by putting them in the node's `recipes` dictionary, or pass the resource to `play()`. A name in `recipes` wins over a ready-made one.

## Many shots at once

- At most `max_shots` of a recipe sound in one `SynthSfxPlayer`. One more releases the **oldest**: it is the furthest into its decay, and the newest is what the player just did.
- A shot that has not started yet cannot give way: in a burst within one mix block, the first `max_shots` are heard.
- A shot within `min_interval` seconds of the last one of the same recipe is left out, so ten coins in one frame are one coin.
- `play()` returns the seed of the shot, or -1 when nothing was played.

## How many players

One `SynthSfxPlayer` is enough for a game, for example as an autoload. A second one is useful for a different bus or process mode, such as the menu. Do not give every enemy its own: each node has its own voices and its own shot limits.

The players and voices of the recipes in the node's `recipes` are made when it enters the scene. A ready-made recipe, or one passed to `play()` as a resource, is prepared at its first shot, which takes a few milliseconds once. If that matters, call `prepare(sfx.get_recipe("explosion"))` while the game loads, or set `prepare_builtins_on_ready` to make all ready-made ones at the start: about 150 voices, so only on the one node that needs them. Call `prepare()` again after editing a configuration; another configuration or a raised `max_shots` is noticed by itself. Of recipes that are not listed by name, such as generated ones, the 16 last played stay ready. Set `use_builtin_recipes` to false if you only use your own.

## Generator

```gdscript
var laser := SynthSfxGenerator.make("laser", 1234)        # the same seed, the same sound
var cousin := SynthSfxGenerator.mutate(laser, 0.3, 1)     # a neighbour of it
sfx.play(cousin)
ResourceSaver.save(cousin, "res://sounds/my_laser.tres")
```

Categories: `coin`, `jump`, `laser`, `hit`, `explosion`, `footstep`, `blip`, `powerup` and `switch`. A generated recipe is rendered once to set its level and to make sure it is neither silent, clipping nor endless. That takes milliseconds (more for explosions and power-ups), so generate at load time rather than in the middle of play.

## Baking

To have a sound as files in your project, see [Bake to files](#bake-to-files). From code, for weak devices or to use a sound in another player:

```gdscript
var wav: AudioStreamWAV = recipe.bake(7)        # seed 7, mono
var wide: AudioStreamWAV = recipe.bake(7, true) # stereo
```

A baked sample is the live sound without the player's volume, sample for sample when it is rendered at the mix rate (`bake()`'s last argument; 44100 unless you give `AudioServer.get_mix_rate()`). Bake a few seeds and pick one at random to keep the variety.

## Bake to files

A sound can be written to WAV files that a game plays as ordinary samples. They cost next to nothing at run time and need no synth on the target platform. The patch stays the thing you edit: after a change, bake again.

1. Select a saved sound (a configuration or a `SynthSfxRecipe`) and press **Bake to WAV...** at the top of the inspector. This makes `<sound>_bake.tres`, a `SynthBake`, beside it and shows it. For a sound built into a scene, or one of the addon's, you are asked where to save it. The bake of a built-in sound holds a copy of it, so save the sound as a file first if you mean to go on editing it.
2. Set what you want and press **Bake**, then **Play**.

`coin_bake.tres` writes `coin_baked.wav` beside itself. With several `takes` it writes `coin_baked_1.wav`, `coin_baked_2.wav`, ... and `coin_baked.tres`, an `AudioStreamRandomizer` that plays one of them at random, never the same twice in a row. With several `notes` the note is in the name (`coin_baked_c4_1.wav`), and there is a randomizer for each note. Use either as any other stream:

```gdscript
$AudioStreamPlayer.stream = load("res://sounds/coin_baked.tres")
$AudioStreamPlayer.play()
```

| Setting | Meaning |
|---|---|
| `source` | A `SynthConfiguration` or a `SynthSfxRecipe`. |
| `notes`, `velocity`, `length` | What to play on a configuration: MIDI notes (empty: the sound's `synth_note`, or 60), velocity, seconds to note-off. A recipe has its own. |
| `takes`, `seed` | How many versions, 1 to 16. A recipe's takes are `recipe.bake(seed)`, `recipe.bake(seed + 1)`, ... |
| `variations` | For a configuration: what differs from take to take, as in a recipe. |
| `sample_rate` | 44100, 22050 or 48000. |
| `stereo` | `Auto` writes stereo only if the two sides differ. |
| `normalize`, `peak_db` | Off by default: the sounds already share a loudness. On, the loudest file of the bake peaks at `peak_db`, and all the others get the same gain. |
| `output_path` | Folder and base name, such as `res://sounds/coin`. |

The same from code:

```gdscript
var bake := SynthBake.new()
bake.source = load("res://addons/godot_synth/presets/synth/bass.tres")
bake.notes = PackedInt32Array([36, 43])
bake.takes = 2
bake.output_path = "res://sounds/bass"
if bake.bake() != OK:
    push_error(bake.last_message)
```

**What is in a file.** The sound as `SynthOfflineMixer` renders it, with the voice effects and the `master_effect_chain` and their tails, as 16 bit. The silent end is cut off, the start is never trimmed. A configuration's sound can be up to 30 seconds (a `length` of up to 20) and ends after 2 seconds of silence; a recipe ends at 6 seconds, as `recipe.bake()` does. A sound still heard at the limit is faded out. Sounds are not looped. Noise is the same in every bake for `VASynthConfiguration`; other engines and an `LFO` with the noise wave do not repeat.

**Nothing of yours is overwritten.** `<output>.baked.cfg` lists the files a bake wrote. Only those are ever replaced, and any other file in the way stops the bake with its name. No file is deleted: after fewer takes or another note, the message names the files that are no longer used. A failed bake leaves the old files. A copy of a `SynthBake` with the same `output_path` is refused; after moving or renaming one, it carries on. Import settings you have changed for a WAV stay, and so does the uid of a randomizer and its `playback_mode`, `random_pitch` and volume offset. Keep the `.baked.cfg` in version control with the files.

**Keeping them up to date.** The inspector says when the sound, the bake's settings or the addon's version have changed since the last bake. **Project > Tools > Bake synth sounds** bakes every saved `SynthBake` that needs it. From the command line, for a build or a CI job:

```bash
godot --headless --path my_game --import    # once for a fresh clone
godot --headless --path my_game -s res://addons/godot_synth/bake/bake_all.gd -- --check
```

`--check` writes nothing and exits with 1 if something is not up to date. Without it the stale sounds are baked; `--force` bakes all of them. Files or folders after the options limit the search. Files baked outside the editor are imported the next time the editor or `--import` runs.

An export needs only the WAVs and randomizers. In the export mode for all resources the `SynthBake` resources come along too, which does no harm. Streams that are loaded only by a path built at run time have to be in the export preset's include filter, as with any other file.
