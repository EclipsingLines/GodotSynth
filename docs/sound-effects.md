---
layout: custom_default
title: Sound Effects
---

# Sound Effects

`SfxPlayer` plays a coin, a footstep or a laser from one line, and no two shots sound quite the same.

```gdscript
var sfx := SfxPlayer.new()

func _ready() -> void:
    add_child(sfx)

func _on_coin_taken() -> void:
    sfx.play("coin")
```

Ready-made recipes: `coin`, `jump`, `laser`, `hit`, `explosion`, `footstep_grass`, `footstep_stone`, `footstep_wood`, `menu_move`, `menu_accept`, `menu_cancel`, `powerup` and `switch`. They are resources in `addons/godot_synth/sfx/recipes/`. The sounds have no position: there is no panning or distance fading yet. The ready-made recipes are loaded by path, so a project that exports only selected scenes or resources has to add `addons/godot_synth/sfx/recipes/*.tres` to its include filter.

Open `addons/godot_synth/sfx/demo/sfx_demo.tscn` and run it to click through all of them.

## Options

```gdscript
sfx.play("hit", {"volume_db": -6.0, "pitch": -3.0})   # quieter, three semitones down
sfx.play("coin", {"variation": 0.0})                  # the plain sound, every time
var seed_used := sfx.play("laser")                    # remember a shot you liked
sfx.play("laser", {"seed": seed_used})                # and hear exactly it again
```

`variation` goes from 0 (every shot alike) to 1 (as much as the recipe allows). The node has the same setting for all shots, and `volume_db` and `bus` for everything it plays.

The same seed and options give the same samples, noise included, for recipes built on `VASynthConfiguration`. Other configurations repeat too, as long as they have no voice effects and no random modulation source. A `master_effect_chain` is shared by all shots and keeps what it heard, so put effects in the voice `effect_chain`.

## Your own recipes

A `SfxRecipe` is a resource you edit in the inspector. Duplicate a ready-made one, or make a new one:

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

- At most `max_shots` of a recipe sound in one `SfxPlayer`. One more releases the **oldest**: it is the furthest into its decay, and the newest is what the player just did.
- A shot that has not started yet cannot give way: in a burst within one mix block, the first `max_shots` are heard.
- A shot within `min_interval` seconds of the last one of the same recipe is left out, so ten coins in one frame are one coin.
- `play()` returns the seed of the shot, or -1 when nothing was played.

Players and voices are made when the node enters the scene (for `recipes` and the ready-made ones), so a first shot costs what any other does. A recipe passed as a resource is prepared at its first shot; call `prepare(recipe)` earlier to avoid that, and again after editing its configuration. Of recipes that are not listed by name, such as generated ones, the 16 last played stay ready. Set `use_builtin_recipes` to false if you only use your own.

## Generator

```gdscript
var laser := SfxGenerator.make("laser", 1234)        # the same seed, the same sound
var cousin := SfxGenerator.mutate(laser, 0.3, 1)     # a neighbour of it
sfx.play(cousin)
ResourceSaver.save(cousin, "res://sounds/my_laser.tres")
```

Categories: `coin`, `jump`, `laser`, `hit`, `explosion`, `footstep`, `blip`, `powerup` and `switch`. A generated recipe is rendered once to set its level and to make sure it is neither silent, clipping nor endless. That takes milliseconds (more for explosions and power-ups), so generate at load time rather than in the middle of play.

## Baking

For weak devices, or to use a sound in another player:

```gdscript
var wav: AudioStreamWAV = recipe.bake(7)        # seed 7, mono
var wide: AudioStreamWAV = recipe.bake(7, true) # stereo
```

A baked sample is the live sound without the player's volume, sample for sample when it is rendered at the mix rate (`bake()`'s last argument; 44100 unless you give `AudioServer.get_mix_rate()`). Bake a few seeds and pick one at random to keep the variety.
