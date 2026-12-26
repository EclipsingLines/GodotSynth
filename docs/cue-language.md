---
layout: custom_default
title: Cue Language Reference
---

# Cue Language Reference

A cue is a text file that describes adaptive game music. It writes patterns in a Strudel-style mini-notation, combines them into states, and switches between states with quantized transitions, stingers, game params and binds. One cycle is one bar. Check a file with `tools/cue_check.gd` and render it with `tools/cue_render.gd`.

## 1. A complete example

```cue
// forest.cue
tempo 96
seed 7
param danger 0..1 = 0
param depth = 0

let bass = n("0 ~ 0 3").scale("D:minor").s("bass").lpf(900)
let drums = stack(s("kick(3,8)"), s("~ snare").gain(0.8), s("hat*8").degradeBy(0.3))

state explore:
  bass
  n("<0 2 4 [6 4]>").scale("D4:minor").s("pad").slow(2)
  s("hat*4").gain(game("danger"))

state combat:
  bass.fast(2)
  drums
  n("0 3 5 7").scale("D4:minor").s("lead")
    .every(4, rev())
    .gain(sine.range(0.5, 1).slow(4))

transition explore -> combat on bar fade 1 fill s("hat")
transition * -> explore on 4 bars fade 2

stinger found on beat: n("0 4 7 12").scale("D4:major").s("lead").fast(4)
bind pad.lpf <- danger 400..4000
```

- The initial state is the first state declared, `explore`; `combat` replaces it when the transition fires.
- `bass` is a `let`, so both states reuse the same pattern, and `combat` plays it faster.
- `game("danger")` reads the numeric param `danger` at query time, so the hats follow the game.
- Two transitions: `explore -> combat` on the next bar with a one-cycle crossfade and a hat fill, and a rule from any state back to `explore`, which waits for the next 4-bar boundary and crossfades over 2 cycles.
- A stinger, `found`, plays once on the next beat, while `bind` maps `danger` onto the pad's low-pass cutoff.

## 2. Lexical rules

- The language is line-oriented: a statement ends at a newline. The loader appends a final newline to the file and strips `\r`.
- A comment starts with `//` and runs to the end of the line. There are no block comments.
- Identifiers match `[a-zA-Z_][a-zA-Z0-9_]*`. Function names are camelCase (`degradeBy`), and user names (let, state, param, stinger) match `[a-z_][a-z0-9_]*` and must not be a keyword or a library function (`E_RESERVED`); `vowel` is the one function whose name stays free.
- Keywords are `tempo seed let param state transition stinger bind on fade fill len now beat bar bars beats`. `layer`, `when`, `after`, `margin`, `sync`, `intro`, `outro`, `skip`, `key` and `chords` mean something only where a layer header, a section header, a transition or a [key or chords line](#key-and-chords) has them, and stay free as names.
- Numbers match `-?[0-9]+(\.[0-9]+)?`.
- Strings are double-quoted, have no escapes and no newlines, and every string is mini-notation: a name such as `"danger"` or a scale such as `"C:minor"` is a one-atom mini sequence.
- Whitespace between tokens is free, but newlines are only allowed inside `( ... )` and before a continuation line that starts with `.`.

## 3. Statements

| Statement | Form | Meaning |
|---|---|---|
| `tempo` | `tempo 120` or `tempo 90 3/4` | BPM with an optional meter. One cycle is one bar, the default is `tempo 120 4/4`, and cps = bpm / 60 / beats per bar. The denominator is informational. At most one per file. States may have [tempos of their own](#tempo). |
| `seed` | `seed 42` | Seed of every random function (default 0). At most one per file. |
| `let` | `let name = expr` | Binds a pattern or a transform. Lets are resolved in file order, so a forward reference is an error (`E_UNKNOWN_IDENT`). |
| `key` | `key D:minor` | The [key](#key-and-chords), written without quotes: at the start of a line for the file (at most one), or under a state's header for that state. |
| `chords` | `chords "<0 5:maj7 3:sus2 4:dom7>"` | [Chords](#key-and-chords) as degrees of the key, each with an optional [colour](#chord-colours), for the file (at most one) or under a state's header, after its `key`. |
| `tuning` | `tuning just C` | The [tuning](#tuning) of the instruments, drums apart. At most one per file. |
| `param` | `param name lo..hi = default` or `param name = default` | A numeric game param. The range defaults to `0..1`, and the default must lie inside it (`E_RANGE`). |
| `state` | `state name [hold B] [tempo BPM]:` then lines, named layers, an intro and an outro | Each line is exactly two spaces and then an expression. Blank and comment lines may sit between lines. The state plays the `stack` of its lines. It may also hold named layers, one intro and one outro. A file needs at least one state (`E_NO_STATE`), and the first state declared is the initial one. |
| `layer` | `layer name when param > number [margin M] [fade F]:` then lines | Inside a state, indented by two spaces; its lines are indented by four. Heard only while the condition holds. `<` works too. See [Layers](#layers). |
| `intro`, `outro` | `intro N:` or `outro N:` then lines | Inside a state, indented by two spaces; its lines are indented by four. `N` is a whole number of bars, 1 or more. See [Intro and outro](#intro-and-outro). |
| `transition` | `transition from -> to [on Q] [fade F] [tempo G] [sync] [skip outro] [stop B] [stutter B [into N]] [fill expr]` | A switch rule. `from` is a state name or `*`; the clauses are optional and in that order. `stop B` [winds the old state down](#tape-stop) over `B` bars, `stutter B` [repeats a slice of it](#stutter). `tempo G` [glides](#tempo) to the new state's tempo over `G` cycles. |
| `stinger` | `stinger name [on Q] [len L]: expr` | A one-shot quantized pattern played for `len` cycles (default 1). |
| `when` | `when param > number [for B]: from -> to` | A [rule](#rules-when) that switches state by itself. `<` works too, `from` may be `*`, and `B` is in bars. |
| `after` | `after B: from -> to [@W] [\| to [@W]]...` | [Leaves a state by itself](#timed-switches-after) once it has played `B` bars. |
| `bind` | `bind inst.control <- param [lo..hi]` | Continuously maps a param onto an instrument control. The control range defaults to the catalog's range for that control. A change glides there over the scheduling window (see below). |
| `bind tempo` | `bind tempo <- param lo..hi` | The [tempo](#tempo) follows a param, between two numbers of BPM. |

Every keyword, with the form it is written in:

<!-- BEGIN GENERATED: keywords -->
| Keyword | Form | What it does |
|---|---|---|
| `tempo` | `tempo bpm [beats/unit]` | Beats per minute and meter. One cycle is one bar. A state's header may give the state its own (tempo bpm), a transition may glide to it (tempo cycles), and bind tempo lets a param drive it. |
| `seed` | `seed number` | Seed of every random function. |
| `let` | `let name = expr` | Names a pattern or a transform, to use further down. |
| `param` | `param name [lo..hi] = default` | A number the game can set. The range is 0..1 when left out. |
| `state` | `state name [hold bars] [tempo bpm]:` | A state of the music. Its lines follow, indented two spaces, with layers, an intro and an outro among them. |
| `transition` | `transition from -> to [on quant] [fade cycles] [tempo cycles] [sync] [skip outro] [stop bars | stutter bars [into n]] [fill expr]` | How to switch between states. from may be * for any state. |
| `stinger` | `stinger name [on quant] [len cycles]: expr` | A short phrase the game can play over the music. |
| `bind` | `bind instrument.control <- param [lo..hi]  |  bind tempo <- param lo..hi` | Makes a param move an instrument's control, or the tempo (between two numbers of BPM, read on each beat). |
| `on` | `on quant` | When a transition or stinger happens: now, beat, bar, N beats or N bars. |
| `fade` | `fade cycles` | Crossfades a transition over this many cycles. |
| `fill` | `fill expr` | A pattern played along with the switch. |
| `len` | `len cycles` | How long a stinger plays (default 1). |
| `now` | `on now` | Right away. |
| `beat` | `on beat` | At the next beat. |
| `bar` | `on bar` | At the next bar line. |
| `bars` | `on N bars` | At the next bar whose number is a multiple of N. |
| `beats` | `on N beats` | At the next beat that is a multiple of N. |
| `tuning` | `tuning name [steps] [root] \| "path"` | The tuning of the cue's instruments, those of the role drums apart: just, pythagorean, meantone, werckmeister or equal N from a root (else the key's, else C), or a SynthTuning or Scala .scl file. |
| `key` | `key root:mode` | The key of the cue, or under a state's header of that state: what scale() without an argument and the game's sound effects use. |
| `chords` | `chords "degrees"` | The chords that chord() and the game's sound effects follow, as degrees of the key, each with an optional colour as in 4:dom7, at the top of the file or under a state's header. |
| `when` | `when param > number [for bars]: from -> to` | Switches state by itself when a param passes a limit (> or <). from may be * for any state. The first rule that applies wins. |
| `after` | `after bars: from -> to [@weight] [\| to [@weight]]...` | Leaves a state by itself once it has played that many bars. Between alternatives the cue's seed picks, a heavier one more often. |
| `for` | `for bars` | How long the condition of a rule must have held. Left out: not at all. |
| `hold` | `state name hold bars:` | How long the state stays at least, from where it is entered, before a rule can leave it. set_state() is not held back. |
| `duck` | `duck target by trigger [to gain] [over bars]` | Dips the target instrument on every hit of the trigger and lets it swell back. target may be * for all but the trigger. A silent marker can be the trigger. |
| `by` | `duck target by trigger` | Names the instrument whose hits duck the target. |
| `to` | `to gain` | The gain at the bottom of a duck, 0 to 1 (default 0.4). |
| `over` | `over bars` | How many bars a duck takes from the bottom back to full, above 0 and at most 16 (default 0.25). |
<!-- END GENERATED: keywords -->

Quantization `Q` is one of: `now` (the next scheduler window edge), `beat` (the next multiple of 1 / beats-per-bar cycle), `bar` (the next whole cycle), `N bars` (the next global cycle that is a multiple of N, counted from cue start), or `N beats`. Transitions default to `on bar` and stingers to `on beat`.

## 4. Mini-notation

| Syntax | Meaning |
|---|---|
| `a b c` | A sequence; the steps share the cycle equally. |
| `~` | A rest. |
| `[a b]` | A subsequence crammed into one step. |
| `<a b c>` | One item per cycle. |
| `a*2`, `a*<2 3>` | Fast: repeat the step, or cycle through the factors. |
| `a/2` | Slow. |
| `a!3`, `a !` | Replicate (`a!` is `a!2`; a bare `!` step repeats the previous step). |
| `a@3` | Weight: give the step more of the cycle. |
| `a?`, `a?0.3` | Drop the step with probability 0.5 or 0.3, seeded. |
| `a b \| c d` | Pick one alternative per cycle, seeded. |
| `a b, c d` | Stack, at the top level or inside `[]` or `<>`. |
| `a(3,8)`, `a(3,8,2)` | Euclidean rhythm: k onsets over n steps, rotated left by r. |
| `bd:3`, `C:minor` | The `:` suffix, used as a variant index or a scale mode. |
| `c4 eb3 f#5 a` | Note names, with octave default 3. |
| `0 -3 2.5` | Numbers. |

Not in v1: `_` elongation, `.` foot grouping, `{}` polymeter, `%` steps per cycle, and nested modifiers on factors other than a number or `<seq>`.

Euclid test vectors: `(3,8)` = `1 0 0 1 0 0 1 0`, `(5,8)` = `1 0 1 1 0 1 1 0`, `(3,8,2)` = `0 1 0 0 1 0 1 0`.

Atom typing: in `s()` the atom `kick:2` gives `{s: "kick", n: 2}`; in `note()` a name gives a MIDI note (`c4` = 60, accidentals `#`, `s` = sharp, `b` = flat) and a number is MIDI; in `n()` an atom is a number, either a scale degree or a semitone offset from C4 when there is no scale (with warning `W_N_WITHOUT_SCALE`); in a numeric argument an atom is a number; in `scale()` an atom is `root[octave]:mode`.

## 5. Expressions and functions

A grammar sketch:

```
expr := primary ( "." call )*
primary := call | name | string | number | "(" expr ")"
```

A chain link always has parentheses (`.rev()`).

A constructor called free returns a pattern (`s("kick")`, `stack(a, b)`). A method called free returns a *transform*, a function from pattern to pattern (`fast(2)`, `rev()`), and a chain on a transform composes (`fast(2).rev()`). A transform appears only where a function expects one (`every(4, fast(2))`), which replaces JS arrow functions. A bare name is a let, a no-argument constructor (`silence`, `sine`, `rand`) or a no-argument transform (`rev`, `degrade`). Kinds are checked by the validator (`E_KIND`).

Patterned arguments: every numeric argument of a method accepts a number, a mini string (`fast("<1 2>")`) or a pattern or signal (`gain(sine.range(0.3, 1))`, `gain(game("danger"))`). Time-shaping functions (`fast slow early late ply segment iter euclid`) use innerJoin; controls use appLeft (structure from the receiver, the argument sampled at each hap's whole begin).

<!-- BEGIN GENERATED: functions -->
| Name | Kind | Signature | What it does |
|---|---|---|---|
| `add` | method | `add(numeric)` | Adds to the numbers: scale degrees before scale(), semitones after it. |
| `almostAlways` | method | `almostAlways(transform)` | Applies the transform to about 90 % of the events. |
| `almostNever` | method | `almostNever(transform)` | Applies the transform to about 10 % of the events. |
| `attack` | method | `attack(numeric)` | Seconds the note takes to reach full level. Instruments with an envelope have it. |
| `cat` | constructor | `cat(pattern...)` | Plays one pattern per cycle, in turn. |
| `chord` | method | `chord([string])` | Reads the numbers as notes of the chord playing, or of a progression given here: 0 root, 1 third, 2 fifth, 3 the root an octave up (the seventh in a chord such as 4:dom7). Needs a key. |
| `decay` | method | `decay(numeric)` | Seconds from full level down to the sustain level. On drums and arp it is how long the hit rings, however short the note: a longer one opens a hi-hat. |
| `degrade` | method | `degrade()` | Drops about half the events, seeded. |
| `degradeBy` | method | `degradeBy(numeric)` | Drops events with this probability, seeded. |
| `detune` | method | `detune(numeric)` | Pitch offset in cents, on instruments that have it. |
| `early` | method | `early(numeric)` | Shifts the pattern earlier, in cycles. |
| `euclid` | method | `euclid(numeric, numeric)` | Spreads the hits evenly over the steps. |
| `euclidRot` | method | `euclidRot(numeric, numeric, numeric)` | euclid(), rotated left by some steps. |
| `every` | method | `every(numeric, transform)` | Applies the transform in one cycle out of this many, starting with the first. |
| `fast` | method | `fast(numeric)` | Speeds the pattern up by the factor. |
| `gain` | method | `gain(numeric)` | Loudness: multiplies the velocity. |
| `game` | constructor | `game(string)` | The current value of a game param. |
| `glide` | method | `glide(numeric)` | Seconds a note slides to its pitch. Only on a saved patch of yours with a mono or legato voice (no built-in instrument has it). |
| `hpf` | method | `hpf(numeric)` | High-pass filter cutoff, on instruments that have it. |
| `irand` | signal | `irand(numeric)` | A seeded random whole number below the count. |
| `iter` | method | `iter(numeric)` | Starts one step later each cycle, over this many steps. |
| `late` | method | `late(numeric)` | Shifts the pattern later, in cycles. |
| `legato` | method | `legato(numeric)` | Note length, as a part of the event's time (default 1). |
| `lpf` | method | `lpf(numeric)` | Low-pass filter cutoff, on instruments that have it. |
| `lpq` | method | `lpq(numeric)` | Low-pass filter resonance, on instruments that have it. |
| `mask` | method | `mask(numeric)` | Silences the pattern where the mask is 0. |
| `n` | constructor, method | `n(numeric)` | Numbers: scale degrees with scale(), else semitones from C4. |
| `note` | constructor, method | `note(numeric)` | Notes by name or MIDI number. |
| `off` | method | `off(numeric, transform)` | Layers a transformed copy, shifted late, over the pattern. |
| `often` | method | `often(transform)` | Applies the transform to about 75 % of the events. |
| `palindrome` | method | `palindrome()` | Plays forwards and backwards in turn. |
| `pan` | method | `pan(numeric)` | Place from left to right: 0 left, 0.5 centre (the default), 1 right. Every instrument that makes a sound has it. |
| `perlin` | signal | `perlin` | Smooth seeded noise from 0 to 1. |
| `ply` | method | `ply(numeric)` | Repeats every event inside its own time. |
| `rand` | signal | `rand` | A seeded random value from 0 to 1. |
| `range` | method | `range(numeric, numeric)` | Maps a 0..1 signal onto the range from low to high. |
| `rarely` | method | `rarely(transform)` | Applies the transform to about 25 % of the events. |
| `release` | method | `release(numeric)` | Seconds the note takes to fade out after it ends. |
| `rev` | method | `rev()` | Plays each cycle backwards. |
| `run` | constructor | `run(numeric)` | The numbers 0 to the count minus one, in one cycle. |
| `s` | constructor, method | `s(string)` | Plays instruments of the catalog by name. |
| `saw` | signal | `saw` | A rising ramp from 0 to 1, once per cycle. |
| `scale` | method | `scale([string])` | Reads the numbers as degrees of a root:mode scale, or with no argument of the state's key. |
| `segment` | method | `segment(numeric)` | Samples the pattern this many times per cycle. |
| `seq` | constructor | `seq(pattern...)` | Squeezes the patterns into one cycle, one after another. |
| `silence` | constructor | `silence` | A pattern with no events. |
| `sine` | signal | `sine` | A sine wave from 0 to 1, one period per cycle. |
| `slow` | method | `slow(numeric)` | Slows the pattern down by the factor. |
| `someCycles` | method | `someCycles(transform)` | Applies the transform in about half the cycles. |
| `someCyclesBy` | method | `someCyclesBy(numeric, transform)` | Applies the transform in a cycle with this probability. |
| `sometimes` | method | `sometimes(transform)` | Applies the transform to about half the events. |
| `sometimesBy` | method | `sometimesBy(numeric, transform)` | Applies the transform to events with this probability. |
| `square` | signal | `square` | 0 for half a cycle, then 1. |
| `stack` | constructor | `stack(pattern...)` | Plays the patterns at the same time. |
| `struct` | method | `struct(numeric)` | Takes the rhythm from another pattern: its events that are not 0. |
| `superimpose` | method | `superimpose(transform)` | Layers a transformed copy over the pattern. |
| `sustain` | method | `sustain(numeric)` | Level a held note stays at after the decay, 0 to 1 of the full level. |
| `transpose` | method | `transpose(numeric)` | Moves the notes by semitones. |
| `tri` | signal | `tri` | A triangle wave from 0 to 1, one period per cycle. |
| `velocity` | method | `velocity(numeric)` | How hard the notes are played, 0 to 1 (default 0.8). |
| `voiced` | method | `voiced([string])` | Like chord(), with the chord's notes kept in the octave from the key's root up, so that changes move by small steps. Needs a key. |
| `vowel` | method | `vowel(numeric)` | The vowel sung: 0 a, 1 e, 2 i, 3 o, 4 u, and blends between. On saved formant sounds of yours (no built-in instrument has it). |
<!-- END GENERATED: functions -->

What the groups do:

- Constructors: `s n note stack cat seq silence run game` make patterns, sounds, notes or stacks from their arguments.
- Signals: `sine saw tri square rand perlin irand` are 0..1 continuous signals; use them with `.range(lo, hi)`, `.segment(k)` and `.slow(k)`.
- Time: `fast slow early late ply rev palindrome iter segment range` change when and how often events happen.
- Structure: `struct mask euclid euclidRot` reshape the rhythm of a pattern.
- Random (seeded): `degrade degradeBy sometimesBy sometimes often rarely almostNever almostAlways someCyclesBy someCycles` drop or keep events; the `sometimes*` shortcuts use probabilities 0.5, 0.75, 0.25, 0.1 and 0.9, and `someCycles` uses 0.5.
- Higher-order: `every(k, t)` applies transform t when the cycle count mod k is 0, `superimpose(t)` layers t of the pattern on top of it, and `off(c, t)` superimposes t of a copy shifted late by c.
- Pitch: `scale transpose add` map scale degrees, transpose by semitones or add to numbers.
- Controls: `s n note gain velocity legato lpf hpf lpq attack decay sustain release pan glide detune vowel` set notes and controls; which of them an instrument accepts is in section 8.

Scales are written `root[octave]:mode` with octave default 3: `major minor dorian phrygian lydian mixolydian locrian harmonicMinor melodicMinor majPent minPent blues chromatic`. Degrees index the scale and wrap into octaves both ways, so degree -1 in `C:major` is B2.

Hap values and scheduling: a note's length is its whole's duration times `legato` (default 1), `velocity` defaults to 0.8, `gain` multiplies velocity, and controls go through the instrument's control map. Randomness: every draw is a hash of the seed, the call site's ordinal in the file and the cycle position, so the same file, seed and time give the same events offline and live.

## 6. Runtime semantics

- The global cycle is 0 at play. Entering a state at switch point `t0` restarts its patterns: they are queried at `cycle - t0`. With `sync` they are not restarted, see [In phase](#in-phase-sync).
- `set_state(b)` picks the rule `a -> b`, else `* -> b`, else the default (`on bar`, no fade, no fill). If `a` has an [outro](#intro-and-outro), it plays at the switch point and the switch follows it.
- The switch point is the next quant boundary at or after the end of the already scheduled window, so events already handed to the audio thread are never rewritten. A new request before the pending switch is applied replaces it (last request wins).
- Crossfade (`fade F` cycles): the old state keeps playing its own timeline, its group gain follows `cos(x*pi/2)` and the new state's `sin(x*pi/2)` for x in 0..1 over F cycles (approximated with 16 linear gain ramps), then the old state stops. `fade 0` is a hard cut, and notes already started still release normally.
- Reversal: a state that is switched back to while it is still fading goes on from the gain it has, along the same equal-power curve, over the whole `fade` of the new rule. With `fade 0` it gets to full over 256 frames. A state that is left while still fading in goes down from where it got to.
- Fill: plays its first `max(1, F)` cycles from the switch point, layered on the new state.
- Stingers: `stinger(name)` plays at the next Q boundary for `len` cycles, layered. Retriggering restarts it, and a stinger does not change the state.
- Params: `set_param` clamps into the param's range, `game("name")` reads the value current at query time, and an unknown param name is a validator error.
- Binds: the bound value is `lerp(lo, hi, (v - pmin) / (pmax - pmin))`, applied once per scheduler window (only when it changed) to every player of that instrument. A pattern that sets a control also bound on that instrument is `E_BIND_CONFLICT`.
- `bind inst.gain` is a gain on the players of the instrument, after their effects, so it also changes notes that are already sounding. It multiplies with the crossfade and layer gains and does not touch `play_quantized` sounds; the range is `0..1` unless written (values are limited to 0..4). `velocity` and `legato` are fixed when a note starts and cannot be bound (`E_BIND_CONTROL`): write `.velocity(game("p"))` on the pattern.
- Players are created per (group, instrument) at load, where the group is a state name, a named layer of a state, `transitions` or `stingers`. An intro and an outro use the players of their state.

### In phase (`sync`)

```cue
transition explore -> combat on bar fade 1 sync
```

Without `sync` the new state starts over at the switch. With it, the new state **counts from where the replaced state did**: it enters where it would be had it been playing along, so the groove goes on.

- The count of a state starts at cue start for the first state, and at the switch point for a state entered without `sync`. A state entered with `sync` takes over the count of the one it replaces. So after `explore -> combat sync -> explore sync` all three count from the start, and after a switch without `sync` the next synced ones count from that switch.
- States of different length: each pattern repeats in its own period from that count. A 3-bar phrase entered 4 bars into the count starts at its second bar.
- Re-entry: the count is that of the state being left, not the one the state had on its last visit.
- Tempo changes move nothing, as the count is in cycles.
- A note that began before the switch point is not started late: a pad written `slow(2)` that is entered half way is heard from its next onset. A named layer does not have this gap, as it plays all along.
- Fills and stingers are not affected: they start at their own beginning.

### Intro and outro

```cue
state explore:
  n("<0 2 4>").scale("D3:minor").s("pad")

state combat:
  intro 2:
    s("snare*8")
  s("kick*4")
  outro 1:
    s("kick ~ ~ ~")
    n("7 4 2 0").scale("D4:minor").s("lead")

transition explore -> combat on bar
transition combat -> explore on beat fade 1
```

- **Intro.** When the state is entered, the intro's lines play for its `N` bars, counted from the switch point, so a one-bar phrase in `intro 2:` plays twice. Then the state's lines and layers begin, at their first bar. Every entry plays the intro again, and so does the start of the cue for the first state.
- **Sync.** A `sync` entry skips the intro: it goes on in the count of the state it replaces.
- **Outro.** When a transition leaves the state, the outro starts at the point where the switch would have happened (its `on` quant). The state's lines and layers stop there, and the outro plays for its `N` bars, counted from that point. The new state enters when it is over.
- **Waiting time.** An outro adds exactly its length to the wait: with `on beat` and `outro 1:` the new state comes in at most one beat and one bar after the request. Where that is too long, `skip outro` on a transition switches at the quant point as if there were no outro. It does not shorten an outro that has begun.
- **Bar lines.** After a switch `on beat` or `on now` the new state may start in the middle of a bar of the cue. Its own bars count from there, while a later `on bar` switch still waits for the cue's bar line, so it lands in the middle of one of them.
- **Fade.** The `fade` of a transition belongs to the switch, which is where the outro ends. So the outro plays in full and is not faded; then the new state (its intro, or its lines) fades in over `F` bars, and notes of the outro that are still ringing fade out over `F`. Without `fade` they release as written. A `fill` also comes with the switch, after the outro. A state *without* an outro that is left with a fade goes on playing during it as before, from its intro into its lines. A state with an intro fades in during its intro: for a fill that leads in at full level, leave `fade` out of the transition.
- **Leaving during an intro.** A state is left the same way whether its intro is over or not: the intro stops at the switch point and the outro plays.
- **Changes of mind.** Until an outro has begun, a new request replaces the pending one, and asking for the current state takes it back, as without outros. **An outro that has begun is finished.** A request during it only changes which state follows, and that state enters where the outro ends, whatever the `on` of its rule says (its `fade`, `sync` and `fill` count). Asking for the state that is being left brings it back the same way: it is entered anew after the outro, with its intro, by the rule from itself to itself if there is one (`combat -> combat`, or `* -> combat`), without a crossfade.
- **Asking again.** Requesting what is already pending during an outro changes nothing, so game code may call `set_state` whenever it likes, every frame included.
- **Sync after an intro.** The count of a state with an intro starts at its first bar *after* the intro. A state left while still in its intro has not started counting: a `sync` successor then counts from where the intro began.
- **Layers** begin with the lines, after the intro, as their params stand then, without a fade: a fade still running from an earlier visit ends at the switch, also in a state without an intro that is entered again after its own outro. During an outro they are not played, and notes of theirs that still ring follow the params as usual.
- **Stingers, params and binds** work during an intro or outro as at any time. `game()` in a section reads the param as it is then.

### Tape stop

`stop B` winds the state that is left down, as a tape or a record that is switched off: over the last `B` bars before the switch it gets slower and lower until nothing is left, and the new state starts clean, at full speed, on the switch.

```cue
state combat:
  s("kick*4")
  n("0 3 5 7").scale("D2:minor").s("bass")

state game_over:
  n("<0 -2>").scale("D3:minor").s("pad")

transition combat -> game_over on bar stop 0.5
```

- **The switch keeps its time.** The wind-down happens before it: the last `B` bars up to the switch. `B` is more than 0 and at most 4.
- **Pitch and rhythm.** The speed falls evenly from 1 to nothing, so only the first half of the music of that span is heard, stretched over all of it: a note that would start a quarter of the way in starts later, about 0.29 of the way. Note lengths stretch the same way. The pitch of the old state's voices follows the speed, also of a note that was already sounding. Envelopes, LFOs and effects keep their timing, so a drum or noise sound falls less audibly than a held note. The gain goes to nothing over the last 30 %.
- **At the switch** the old state ends there: its voices stop, and what still rings in its effects is cleared. Nothing of it comes back when the state is entered again, however soon.
- **What winds down.** The old state with its layers, and its outro where it plays one (the last `B` bars of the outro, or all of it if the outro is shorter). Stingers, fills and states that are still fading from an earlier switch go on as they are.
- **A change of cue** (`change_cue()`) that takes over during a wind-down ends the old cue with its fade, or a short ramp without one. No note of it starts after that.
- **A late request.** If less than `B` bars are left, the wind-down takes what is left after the notes already scheduled. Below about 50 ms (as with `on now`) it is a plain cut.
- **Changes of mind.** Until the wind-down begins, a new request replaces the pending one. **A wind-down that has begun is finished**: a later request only changes which state follows at the switch, without the `fade` of its rule. Asking for the state that is winding down brings it back the same way, at full speed. Rules (`when`) wait until the switch.
- **Other clauses.** `fade` cannot be used with `stop` (`E_CLAUSE_CONFLICT`): there is nothing left to cross-fade. `sync`, `fill` and `tempo` work at the switch as without `stop`: a `sync` successor counts on as if the music had not slowed down. `skip outro` leaves the outro out, and the wind-down is then of the state itself.
- To stop the whole cue this way, call [`CuePlayer.tape_stop()`](adaptive-music.html#tape-stop).

### Stutter

The beat repeat before a drop: `stutter B into N` makes the state that is left hang on one slice. Over the last `B` bars before the switch it repeats the first `N`th of that span `N` times, ta-ta-ta-ta, and then the new state hits.

```cue
tempo 128
state build:
  s("kick*4")
  s("hat*8").gain(0.6)
  n("0 2 4 7 9 7 4 2").scale("A3:minor").s("lead")

state drop:
  s("kick*4, ~ snare ~ snare")
  note("a1*8").s("bass")

transition build -> drop on bar stutter 1 into 8
```

- **Which notes.** The slice is `B / N` of a bar. Every note of the old state (its lines and layers, or its outro where that is what plays) that starts in the first slice of the span sounds again in each of the others, with the same pitch, velocity and controls, random ones too, and none lasts past the end of its slice. Its other notes in the span are not played. A note that already sounds when the span begins goes on to its own end. An instrument with nothing in the slice is silent for the span. It repeats notes, not audio, so it is the same with every instrument, live and in a render, and release tails and effects ring on as usual.
- **The numbers.** `B` is more than 0 and at most 4. `N` is a whole number from 2 to 64. Without `into` the slices are an eighth of a bar (`N` is 8 times `B`, at least 2). Both words stay free as names.
- **The switch keeps its time**, and so do the position, the bar and the beat.
- **Not repeated:** stingers, the transition's `fill`, the new state, and states still fading from an earlier switch. `bind` goes on moving, `duck` ducks on the repeated hits, and a layer that is switched on or off during the span fades in the repeats as it would in the notes. A `game()` value is the one the param had when the stutter began, that is when its first beat was scheduled: a `set_param` before that counts, one after it waits until the stutter is over.
- **A late request.** The slices are counted back from the switch and keep their length, so if less than `B` bars are left there are fewer of them, on the same grid. With less than two left there is no stutter.
- **Changes of mind.** Until the stutter begins, a new request replaces the pending one. **A stutter that has begun is finished**: a later request only changes which state follows at the switch. Rules (`when`) wait until the switch.
- **Other clauses.** `stop` and `stutter` cannot both be used (`E_CLAUSE_CONFLICT`). With `fade`, the fade still begins at the switch: the old state stutters up to it and then fades out playing its own notes again. `sync`, `fill`, `tempo` and `skip outro` work as without.
- The game can do the same to the whole cue at any time with [`CuePlayer.stutter()`](adaptive-music.html#stutter).

### Layers

```cue
param danger 0..1 = 0

state explore:
  n("<0 2 4>").scale("D3:minor").s("pad")
  layer drums when danger > 0.5 fade 2:
    s("kick*4")
    s("~ snare ~ snare").gain(0.8)
```

A layer plays all the time its state plays, in phase with it, at gain 0 while off. Turning it on or off changes only its gain, so nothing restarts and a note that is already sounding comes in with the rest.

- **Condition.** `param > N` turns the layer on when the value is above `N`; it goes off when the value is back at `N - margin` or below. `param < N` mirrors this: on below `N`, off at `N + margin` or above. A value trembling around `N` therefore turns it on once.
- **Margin.** Without `margin` it is a twentieth of the param's range, but no more than the range has behind the threshold, so `danger > 0` on a `0..1` param goes off again at 0. `margin 0` is allowed.
- **Fade.** `fade F` is the time in cycles from silent to full, a straight line in amplitude. Turned around half way, it goes back from where it is, taking the time it took to get there. The time is counted in cycles, so a tempo change moves nothing. Without `fade`, or with `fade 0`, the change takes 256 frames, so it does not click.
- **When a change happens.** At the next scheduler window after `set_param`, not on a beat or bar line. Several changes within one window count as the last one.
- **Before play.** A param set before `play()` (or before the first window) decides how the layers start: on at full or silent, without a fade.
- **State switches.** A layer's condition follows its param at all times, so within the margin it is on or off by the param's history since `play()`, also in a state that is entered later. A state that enters takes its layers as the param stands; its crossfade is their fade in. While a state fades out, its layers still follow the param at their own fade: a state that is switched back to before the fade-out ends has them where that got them (one that enters through its intro has them as the param stands instead), and after it ends they are as the param stands, without a fade of their own. (Notes that still ring from a state left without a fade follow such a change over 256 frames.) A state's crossfade and a layer's fade multiply.
- **Layers are per state.** `drums` in two states are two layers, each with its own players, and each may have its own condition. Two layers that use one instrument have a player each.
- **Cost.** While a layer is silent, instruments of the catalog role `drums` are not played at all: their hits are over before the layer could be heard. A long one-shot with that role, a cymbal that rings for seconds say, is missing its tail when the layer fades in: give it another role in your catalog. Every other instrument plays as if it were heard, at gain 0, so that a sustained note is there when the layer fades in, and costs as much. All layers count towards the limits.
- **What the game is told.** `note_played` and `get_upcoming_notes()` leave out the notes of a layer that is off, markers too, as the player does not hear them. A layer that is fading out is still reported until the fade ends.

A bound control takes its first value at once. After that a change of its param glides to the new value over the window being scheduled (a frame or so in a game, 1/32 cycle in `cue_render`), so sweeping a param makes no stepping noise. The new value is reached at the end of that window. A custom `CueSink` receives glides as `param_ramp()`, which calls `param()` unless it is overridden.

### Rules (`when`)

```cue
param danger 0..1 = 0
param health 0..1 = 1

state explore:
  s("pad")
state combat hold 4:
  s("kick*4")
state last_stand:
  s("kick ~ ~ ~")

when health < 0.2: * -> last_stand
when danger > 0.6 for 1: explore -> combat
when danger < 0.3 for 4: combat -> explore
```

The game only reports numbers; the cue says when the state changes. A rule is a statement at the top of the file (not indented).

- **The switch** is exactly that of `set_state`: the transition rule of the pair, its quant, fade, fill, `sync` and outro.
- **Condition.** `param > N` holds above `N` and `param < N` below it. At exactly `N` neither holds.
- **`for B`.** The condition must have held for `B` bars, without a break. The time is counted in cycles from the point where the changed param took effect, or from the entry into the current state if that is later. Without `for` there is no wait.
- **`hold B`** on a state: no rule leaves it until `B` bars after it was entered, its intro included. `set_state` is not held back.
- **When it switches.** At the transition's next boundary at or after the point where `for` and `hold` are both satisfied. With `on 4 bars` that may be some bars later.
- **Priority.** Rules are read in file order, and the first one whose `from` matches the current state and whose `for` and `hold` are done decides. A rule that leads to the current state decides "stay": `health < 0.2: * -> last_stand` written first keeps `last_stand` while health is low, whatever the rules below say. A rule that is still waiting for its `for` blocks nothing.
- **A waiting switch.** A switch a rule has asked for is dropped again when its condition stops holding, or when a rule that decides says otherwise, as long as neither the outro nor the switch has begun. After that it is finished like any other.
- **The game comes first.** What `set_state` asked for is never replaced or dropped by a rule. Once it is carried out, the rules look at the new state from its entry on. To keep a cutscene state, give it a `hold`, or write rules `from` named states and not `*`. `set_state(<current state>)` drops a switch a rule has waiting, but the rule asks again while its condition holds: to stay, use `hold` or `rules_enabled`. A game that calls `set_state` on every frame should turn the rules off.
- **Off switch.** `CuePlayer.rules_enabled = false` (also `CueConductor.rules_enabled`) stops the rules and drops a switch one of them has waiting. Turned on again, `for` counts from then.
- **No endless switching.** A rule leaves a state no sooner than one beat after it was switched to, so two rules that both hold take turns, at their transitions' quant. `W_RULE_FLAPS` warns about the obvious cases. Leave a gap between the limits (`> 0.6` in, `< 0.3` out) or add `for` or `hold`.
- **At the start.** A param set before `play()` counts from cycle 0. A rule without `for` that holds there switches at once, as `set_state` right after `play()` would.
- **Windows.** The points where rules switch depend on where the param changes took effect, not on how long the scheduler's windows are. After a long hitch, every switch that fell due in it is made, in order. A change of a param takes effect at the next window.

### Timed switches (`after`)

Music that moves on by itself, with no game code:

```cue
tempo 120

state calm:
  s("pad")
state variation:
  s("pad")
  s("hat*8").gain(0.4)
state bridge:
  s("kick ~ ~ ~")
state victory:
  s("kick*4")

after 8: calm -> variation | bridge@0.5
after 8: variation -> calm
after 4: bridge -> calm
after 4: victory -> calm
```

`after B: from -> to` is a statement at the top of the file, beside `when`. `B` is a number of bars above 0. `from` is a state, not `*`: the time counts from where that state was entered. `to` is another state.

- **The time** counts from where the state was entered, its intro included, as `hold` does. Entering it again starts again from 0.
- **The switch** is exactly that of `set_state`: the transition of the pair, with its quant, fade, fill, `sync` and outro. `after 8` on a transition `on bar` leaves 8 bars after the entry. A time that is not on the transition's quant, as `1.5` with `on bar`, waits for the next place the quant allows. With an [outro](#intro-and-outro) the outro begins there.
- **`stop` and `stutter`** on the transition run in the last bars *before* the switch, so the switch is decided when they begin: from then on rules wait, and `set_state` only changes where it leads. One that is longer than the time up to the switch is cut short and the switch stays where it is (`W_AFTER_CUT`).
- **Alternatives.** `to | other` chooses between states. `@W` is a weight above 0, 1 when left out: `bridge@2` comes twice as often as a state without one. The choice is drawn from the cue's `seed`, the rule and the number of states entered before, so the same history takes the same way in the game, in `cue_render` and in the timeline, and one visit differs from the next. `seed` gives a different way through the same cue.
- **`hold`** still holds: the state is left at the later of the two.
- **With `when`.** All rules stand in one list in file order, and the first that applies wins. An `after` applies from the moment its time is up (or its `stop` or `stutter` has to begin). If another rule moves the music elsewhere before that, the time is gone with the state.
- **The game comes first**, as with `when`. `set_state(<current state>)` drops a switch that waits, but the rule asks again.
- **Off switch.** `rules_enabled = false` stops `when` and `after` alike. Turned on again, the time of an `after` counts from then, so nothing that fell due while the rules were off fires late.
- **Loops.** States that lead to each other take turns for as long as the cue plays. No state is left sooner than one beat after it was switched to.

### Tempo

A cue plays at the tempo of its `tempo` line. A state may have its own, and a transition may glide to it:

```cue
tempo 100

state explore:
  n("<0 2 4>").scale("D3:minor").s("pad")

state combat hold 4 tempo 140:
  s("kick*4")
  s("hat*8").gain(0.4)

transition explore -> combat on bar fade 1 tempo 2
transition combat -> explore on bar tempo 4
```

Or the tempo follows a game value, such as a timer that runs out:

```cue
tempo 100
param hurry 0..1 = 0

state level:
  s("kick*4")
  n("0 2 4 7").scale("D4:minor").s("lead")

bind tempo <- hurry 100..150
```

- **State tempo.** `state name tempo BPM:`, with `hold` in either order. Everything of the state plays at it: intro, lines, layers and outro. A state without one plays at the tempo of the file's `tempo` line. The meter is that of the file for every state; a state takes a number of BPM alone.
- **At a switch** the tempo changes where the new state comes in: at the switch point, or after the outro, which plays at the old tempo. Stingers and `play_quantized` sounds follow the tempo of the moment. During a crossfade both states play at the new tempo.
- **Glide.** `tempo G` on a transition moves there over `G` cycles from where the new state comes in, linear in BPM, in steps of 1/16 bar (at least 4 steps, and longer ones past 16 bars). A switch during a glide starts from the tempo there is. Without it the tempo steps.
- **Bound tempo.** `bind tempo <- param lo..hi` puts the param's range on `lo` to `hi` BPM (`lo` may be the higher). It is read on each beat and glided to over that beat, so a change is heard up to a beat plus the lookahead after `set_param`. The value at the start counts at once. The bind is the only owner of the tempo: state tempos, `tempo` on a transition and `CuePlayer.set_tempo()` cannot be used with it (`E_BIND_CONFLICT`; `set_tempo` warns and returns false). The `tempo` line then gives the meter, and the tempo of sounds played while the cue is stopped is that of the param.
- **Notes keep their length.** A note that is sounding when the tempo changes ends where it was going to when it started. `.gain()` and other values of a note are as written; delays and LFOs in beats follow the new tempo.
- **A sound that waits.** A `play_quantized` sound that already waits for a grid point keeps the audio frame it was given: if the tempo changes before that point (a switch, a bound tempo), it lands beside the grid.
- **From code.** `CuePlayer.set_tempo(bpm)` sets the tempo from the next bar line, also over the playing state's own, and takes the place of the file's `tempo` line for the states without one: the next switch to a state with a tempo of its own plays that. `get_tempo()` is the tempo at the end of what is scheduled, a little ahead of what is heard.

### Key and chords

A cue says its key and chords once, and both its patterns and the game's sound effects use them.

```cue
key D:minor
chords "<0 5 2 6>"

let riff = n("0 2 4 7").scale().s("lead")

state explore:
  riff
  n("0 ~ 0 ~").scale().s("bass")

state victory:
  key F:major
  chords "<0 3 4 0>"
  riff

transition explore -> victory on bar
```

- `key` takes what `scale()` takes, `root[octave]:mode`, without quotes. A state's own `key` and `chords` stand directly under its header, `key` first, indented by two spaces; a state without them has the file's.
- `scale()` with no argument reads the key of the state that plays it: `riff` sounds in D minor in `explore` and in F major in `victory`, with the same random choices. Its layers, intro and outro use the state's key too. A transition's fill uses the key of the state it leads to. A stinger uses the file's key, as it may play over any state. With no key where one is needed, the cue does not load (`E_NO_KEY`). `scale("C:minor")` works as before.
- `chords` is [mini-notation](#4-mini-notation) of whole numbers, degrees of the key counted from 0, one chord at a time. The chord on degree `d` is the notes `d`, `d+2` and `d+4` of the key: `0` in D minor is D F A. A [colour](#chord-colours) after a colon makes another chord on that degree, as in `4:dom7`. A rest (`~`) means no chord. Patterns play the chords with [`chord()`](#playing-the-chords), and the game reads them for its [sound effects](adaptive-music.html#9-sound-effects-in-key-and-on-the-beat).
- **At a switch** the new state's key and chords count from the switch point, at the start of a crossfade too. The chords count with the lines of the part that is playing: from the start of an intro, again from the start of the body, and on through an outro. With `sync` they count on as the patterns do.

#### Playing the chords

`chord()` reads the numbers of `n()` as notes of the chord that is playing, where `scale()` reads them as degrees of the key. Write the progression once, and pads, arpeggios and basses follow it in every state.

```cue
key D:minor
chords "<0 5 2 6>"

state explore:
  n("[0,1,2]").chord().s("pad")
  n("0 1 2 3 2 1").chord().s("arp")
  n("0 ~ 0 2").chord().transpose(-12).s("bass")
```

| Number | Note of the chord | In D minor on degree 0 |
|---|---|---|
| `0` | root | D3 |
| `1` | third | F3 |
| `2` | fifth | A3 |
| `3` | root, an octave up | D4 |
| `-1` | fifth, an octave down | A2 |

That is a plain chord of three notes. In a chord with a [colour](#chord-colours) the numbers count its own notes from the lowest up: in `0:7`, `3` is the seventh (C4), `4` the root an octave up and `-1` the seventh an octave down.

- **Result.** Notes, as after `scale()`. `add()` and `transpose()` after `chord()` are semitones; `add()` before it moves through the chord's notes.
- **Which chord.** That of the state the line belongs to, counted as its `chords` are: in its intro, body, outro and layers, and after a `sync` switch. Written last among the calls that change time, `chord()` gives the chord `get_chord()` names where the note starts, except during a crossfade (below). A note that sounds on into the next chord keeps its pitch.
- **Order.** `chord()` takes the chord at its own place in the chain, as `scale("<..>")` does. Write it after `slow`, `fast`, `early`, `late`, `off` and `cat`: `n("0 1 2 3").slow(2).chord()` plays two bars in the chords heard over them, and `cat(n("0 1"), n("2 1")).chord()` follows the chords bar by bar. Written before them, `chord()` picks the notes first and they are then moved, chords and all: `n("0 1 2 3").chord().slow(2)` stretches the progression with the notes. It is still the state's own progression and key, going on from where the state began, not those of a state played before or after.
- **Stingers** play over any state, so their `chord()` follows the chord of the state playing. They still need a file-wide `chords` and `key`.
- **Fills** play the chords and key of the state they lead to.
- **Fades.** During a crossfade the old state keeps its own chords and key while it fades out, as its `scale()` lines do, although `get_chord()` already names the new state's.
- **A progression of its own.** `chord("<0 3 4>")` reads this one, in the state's key. It is an ordinary pattern: it counts like any other in its line, and `get_chord()` does not know it.
- **Close voicing.** `voiced()` is `chord()` with the chord's notes kept between the key's root and the octave above, so that a pad moves by small steps and does not jump with the root. `0` is then the lowest note, not always the root: the chords of the example become D F A, D F Bb, F A C and E G C. It takes a progression too.
- **Without chords.** A rest in `chords` silences the notes that start on it; events without `n` are not touched. `chord()` without a progression where there are no chords is an error (`E_NO_CHORDS`), and without a key `E_NO_KEY`.
- **`CuePlayer.key`**, set by the game, moves its sound effects but not the cue's patterns.

#### Chord colours

Write a colour after the degree and a colon, in `chords` or in the progression of `chord()` and `voiced()`: `chords "<0:7 5:maj7 3:sus2 4:dom7>"`. Without one the chord is the plain chord of three notes. The first six colours take their notes from the key, so the same colour sounds a little different on each degree:

| Written | Notes of the chord (the number is the degree) | In D minor | Good for |
|---|---|---|---|
| `0:7` | root, third, fifth, seventh | D F A C | A softer home chord. |
| `0:9` | root, third, fifth, seventh, ninth | D F A C E | A wide, dreamy pad. |
| `5:6` | root, third, fifth, sixth | Bb D F G | A warm chord at rest. |
| `3:sus2` | root, second, fifth | G A D | Light and open, for exploring. |
| `4:sus4` | root, fourth, fifth | A D E | It waits for something to happen. |
| `0:5` | root and fifth | D A | Open, neither happy nor sad; strong in a low part. |

The others have the same shape in every key: only the note they stand on comes from the degree. They can bring in notes the key does not have.

| Written | Semitones above the root | In D minor | Good for |
|---|---|---|---|
| `3:maj` | 0 4 7 | G B D | A ray of light in a minor key. |
| `6:min` | 0 3 7 | C Eb G | A sudden shadow. |
| `4:dim` | 0 3 6 | A C Eb | Something is wrong. |
| `0:aug` | 0 4 8 | D F# A# | Magic, or a dream. |
| `4:dom7` | 0 4 7 10 | A C# E G | It pulls back home, to `0`. |
| `5:maj7` | 0 4 7 11 | Bb D F A | Calm and glowing. |
| `3:min7` | 0 3 7 10 | G Bb D F | Mellow, for night scenes. |

```cue
tempo 96
key D:minor
chords "<0:7 5:maj7 3:sus2 4:dom7>"

state explore:
  n("[0,1,2,3]").voiced().s("pad")
  n("0 1 2 3 4 3 2 1").chord().s("arp")
  n("0 ~ 0 ~").chord().transpose(-12).s("bass")
```

- **Four notes in a pad.** `n("[0,1,2]")` plays only the lowest three. `n("[0,1,2,3]")` plays all four; on a chord of three notes it doubles the root (with `voiced()`, the lowest note) an octave up.
- **One line, two meanings.** `n("0 1 2 3")` reaches the seventh in a `:7` chord but the octave in a plain one.
- **Higher numbers** are always higher notes. Past the last note the chord starts again an octave up. A `9` chord is wider than an octave, so it starts again two octaves up: in `0:9`, `4` is E4 and `5` is D5.
- **`voiced()`** folds every note into the octave above the key's root, the ninth too: `0:9` becomes D E F A C.
- **Keys of five or six notes** (`majPent`, `minPent`, `blues`) count their own notes. A step past the end of the key is in the next octave, so a colour there can repeat a note of the chord higher up (`6` in a key of five notes ends on the root). It is played as a note of its own; `voiced()` plays it once.

### Tuning

`tuning name [steps] [root]` or `tuning "path"` plays the cue in another [tuning](tuning.md) than equal temperament:

```text
tuning just C
tuning equal 19
tuning pythagorean D
tuning meantone
tuning werckmeister Bb
tuning "res://music/slendro.tres"
```

(One of them: a file has at most one.) Without a root, the root of the file's `key` is used, else C; the root keeps its equal-tempered pitch. A file is a saved `SynthTuning` or Scala `.scl` text. Notes are MIDI keys as before, and are tuned when they are sent; instruments with the catalog role `drums` are not. A state's own `key` does not change the tuning. `CuePlayer.tuning` replaces it from the game, and `tuning_amount` blends it in.

## 7. Diagnostics

Every diagnostic is `{code, message, line, col, severity}` with 1-based line and col.

| Code | Meaning |
|---|---|
| `E_SYNTAX` | The source does not parse. |
| `E_UNKNOWN_IDENT` | A name is not a let and not a known function. |
| `E_UNKNOWN_FUNCTION` | A call names a function the library does not have. |
| `E_UNKNOWN_INSTRUMENT` | `s()` names an instrument that is not in the catalog. |
| `E_UNKNOWN_CONTROL` | A bind names a control that its instrument does not have. |
| `E_UNKNOWN_STATE` | A transition, a rule or `set_state` names a state that is not declared. |
| `E_AFTER_FROM` | An `after` from `*`: it names the state whose time it counts. |
| `E_AFTER_SELF` | An `after` that leads to the state it starts from. |
| `E_UNKNOWN_PARAM` | `game()`, a bind, a layer or a rule names a param that is not declared. |
| `E_UNKNOWN_SCALE` | A `scale()` string or a `key` names an unknown scale. |
| `E_NO_KEY` | `chords`, or `scale()` without an argument, where there is no key. |
| `E_NO_CHORDS` | `chord()` or `voiced()` without a progression, where there are no chords. |
| `E_CHORD` | Something in `chords`, or in the progression of `chord()`, is not a whole number, or two chords at once. |
| `E_ARITY` | A function is called with too few or too many arguments. |
| `E_ARG_TYPE` | An argument has the wrong type, for example a number where a string is required. |
| `E_TUNING` | A `tuning` with an unknown name, a wrong root or number of steps, or a file that is missing or no tuning. |
| `E_KIND` | A pattern is used where a transform is required, or the other way round. |
| `E_DUPLICATE` | A name is declared twice, or a state has two intros or two outros. |
| `E_RESERVED` | A user name is a keyword or a library function (`vowel` excepted). |
| `E_RANGE` | A param default, tempo or range is out of bounds, the length of an intro or outro is not a whole number of bars of 1 or more, a `for`, a `hold`, an `after`, a state's tempo or a bound tempo is not above 0, or the weight of an alternative is not above 0 and at most 1000000. |
| `E_NO_STATE` | The file declares no state. |
| `E_CLAUSE_CONFLICT` | A transition has both `stop` and `fade`. |
| `E_BIND_CONFLICT` | A bind targets a control that a pattern also sets on the same instrument, or a `bind tempo` stands beside state tempos or a transition's `tempo`. |
| `E_BIND_CONTROL` | A bind targets `velocity` or `legato`, which are fixed when a note starts. |
| `E_MINI` | A mini-notation semantic error such as Euclidean `n = 0`. A mini syntax error is `E_SYNTAX` at the string's column plus the offset inside it. |
| `E_LIMIT_SOURCE` `E_LIMIT_DEPTH` `E_LIMIT_REPEAT` `E_LIMIT_NUMBER` `E_LIMIT_DENSITY` `E_LIMIT_COMPLEXITY` `E_LIMIT_RESOLUTION` `E_LIMIT_PLAYERS` `E_LIMIT_TEMPO` `E_LIMIT_LAYERS` `E_LIMIT_RULES` `E_LIMIT_ALTERNATIVES` | The cue is past a safety limit (section 10). |
| `W_N_WITHOUT_SCALE` | `n()` is used without `scale()`. |
| `W_UNUSED_LET` | A let is never used. |
| `W_UNKNOWN_CONTROL` | A pattern sets a control that an instrument it plays does not have, so it does nothing there. The message lists the controls the instrument has. |
| `W_LAYER_NEVER` | A layer's condition cannot hold within its param's range. |
| `W_LAYER_STAYS` | A layer's written margin reaches past the range, so once on it never goes off. |
| `W_RULE_NEVER` | A rule that cannot apply: its condition cannot hold within the param's range, or a rule above for the same states always decides first. |
| `W_RULE_ALWAYS` | A rule whose condition holds for every value of the param. |
| `W_RULE_SELF` | A rule from a state to itself. It never switches, and only blocks the rules below it in that state. |
| `W_RULE_FLAPS` | Two rules without `for` or `hold` that lead back and forth on the same param with no gap between their limits. |
| `W_AFTER_CUT` | A transition's `stop` or `stutter` is longer than the time up to the switch of the `after` that leads through it. |
| `W_OUTRO_NEVER` | An outro that cannot play: the cue has no other state, or every transition out of this one says `skip outro`. |
| `W_CATALOG` | Given when a cue is loaded or rendered, not by `cue_check`: a control of an instrument it plays has a `target` the sound does not have, or a catalog of your own given as `CuePlayer.catalog` or `--catalog` has an unknown key or control name. |

`tools/cue_check.gd` prints one JSON line per file, and `tools/cue_render.gd` renders a cue plus a scenario to WAV, and with `--midi` writes what it played to a [MIDI file](midi.md).

A scenario is a JSON object with `duration_cycles` (8), `sample_rate` (44100), `tail_sec` (2) and `events`, each `{"at": cycle, ...}` with one of `"set_state": name`, `"stinger": name`, `"set_param": name, "value": number` or `"stutter": bars` (with `"into": n` if wanted, as [`CuePlayer.stutter()`](adaptive-music.md#stutter)). It may have `from`, a position as `CuePlayer.get_position_data()` gives it or [written by hand](adaptive-music.md#saving-and-resuming-the-music): the render then starts there, and `duration_cycles` and `at` count from that bar.

## 8. Instruments

Instruments come from the catalog: the built-in ones below, plus those of your [project catalog](#project-catalog). The table columns are `name | role | tags | controls | description`. The controls `gain velocity legato` work on every instrument, and `pan` on every instrument that makes a sound. `marker` makes no sound: its notes are events for the game. `lpf hpf lpq` exist only where the preset has that filter, and `detune` (in cents, -100 to 100) on the pitched instruments `arp bass lead pad`.

A `bind` to a control the instrument does not have is an `E_UNKNOWN_CONTROL` that lists the ones it has. A pattern that sets such a control is reported as `W_UNKNOWN_CONTROL`, and the setting does nothing on that instrument.

### Envelope and pan

| Control | Unit | Meaning | Example |
|---|---|---|---|
| `attack` | seconds | From silence to full level. | `s("pad").attack(0.05)` |
| `decay` | seconds | From full level down to the sustain level. | `s("bass").decay(0.1).sustain(0.3)` |
| `sustain` | 0 to 1 | The level a held note stays at, as a share of full level. Not on drums. | `s("lead").sustain(0.4)` |
| `release` | seconds | From the end of the note to silence. | `s("pad").release(0.3)` |
| `pan` | 0 to 1 | 0 left, 0.5 centre, 1 right. | `s("hat*4").pan("0.3 0.7")` |

The ranges, outside which a number is clamped:

| Instruments | `attack` | `decay` | `release` |
|---|---|---|---|
| `bass`, `lead` | 0.001 to 2 | 0.01 to 3 | 0.005 to 3 |
| `pad` | 0.005 to 4 | 0.01 to 4 | 0.01 to 4 |
| `arp` | 0.001 to 0.5 | 0.01 to 2 (rings) | 0.005 to 3 |
| `kick` | 0.001 to 0.1 | 0.03 to 2 (rings) | 0.005 to 1 |
| `snare` | 0.001 to 0.1 | 0.02 to 2 (rings) | 0.005 to 1 |
| `hat` | 0.001 to 0.1 | 0.01 to 1.5 (rings) | 0.005 to 1 |

A decay marked "rings" is heard in full however short the note is, so the step length does not cut it: `s("hat*8").decay("0.05 0.05 0.05 0.4")` opens every fourth hi-hat. On the other instruments the release starts when the note ends, whatever stage the envelope is in.

A control belongs to the note it is written on: the next note on the same voice starts from the instrument's own sound again, unless a bind has set the control. This holds for `attack decay sustain release pan glide`. The older controls (`lpf hpf lpq detune`), and `vowel`, stay on the voice until a later note sets them again, so when some notes of an instrument use one, set it on the others too (`detune(0)`).

A bind on these glides like any other, without clicks: an envelope time that changes while its stage is running changes the speed of what is left of the stage, not the level, a sustain level moves over 5 ms, and a voice that is heard moves to its new place over 3 ms.

### Slides

A saved patch whose configuration has `voice_mode` mono or legato ([Mono, legato and glide](modulation.md#mono-legato-and-glide)) plays one note at a time, and `legato` above 1 makes its notes overlap, which is what a slide needs. `glide(seconds)`, 0 to 2, sets the time of the note it is written on (without it, the patch's `glide_time`); such a patch in your [project catalog](#project-catalog) has the control by itself. No built-in instrument has it.

With a catalog entry `"acid": {"config": "res://acid.tres"}`:

```
tempo 130
state main:
  note("a1 a1 c2 a1").s("acid").legato("1 1.1 1 0.5").glide(0.08)
```

Here the second note reaches into the third, so the third slides up from it without a new attack, and the others start anew.

Pan is equal power, with the centre at the level of a note without `pan`. At the hard sides the one channel is therefore 3 dB louder than each channel of a centred note, which can reach the limiter on a loud mix. A voice is mono, effects of its own included, and is placed where it joins the mix, so its delay sits at the same place; a master effect chain keeps the two sides apart where its effects do (a reverb spreads them).

`CueRenderer` adds 2 seconds of tail after the last cycle, or more when a cue lengthens a release or a ringing decay beyond that. A `tail_sec` given in the scenario is used as it is.

Catalog instruments are level matched with an optional `trim_db` (0 or negative) in `catalog/instruments.json`, which becomes the configuration's `headroom_db`: sustained instruments sit at -19 LUFS on a held note, percussive ones peak at -10 dBFS. The hi-hat has no trim while its preset is silent.

<!-- BEGIN GENERATED: instruments -->
```text
arp | arp | plucky, bright | gain, velocity, legato, detune, attack, decay, sustain, release, pan | Plucky arpeggio voice: pulse, triangle and sine layers, band-pass filter, ping-pong delay.
bass | bass | low, warm | gain, velocity, legato, lpf, lpq, detune, attack, decay, sustain, release, pan | Low bass: square, sine and triangle layers, low-pass filter, light overdrive.
hat | drums | bright, noisy, short | gain, velocity, legato, hpf, attack, decay, release, pan | Hi-hat: noise and square layers, high-pass filter, bitcrush. Closed as it is; decay(0.4) opens it.
kick | drums | punchy, low | gain, velocity, legato, lpf, lpq, attack, decay, release, pan | Kick drum: sine and square body with a noise click, fast pitch drop, low-pass filter, clip distortion.
lead | lead | bright, sustained | gain, velocity, legato, detune, attack, decay, sustain, release, pan | Bright lead: pulse, sine and triangle layers, band-pass filter, vibrato, ping-pong delay.
marker | marker | silent, gameplay | gain, velocity, legato | Silent marker: no sound, the game gets each one as CuePlayer.note_played.
pad | pad | soft, slow, ambient | gain, velocity, legato, lpf, lpq, detune, attack, decay, sustain, release, pan | Slow pad: 1.5 s attack, 2 s release, sine and triangle layers, low-pass filter, reverb.
snare | drums | punchy, noisy | gain, velocity, legato, hpf, attack, decay, release, pan | Snare drum: noise and square layers, high-pass filter, clip distortion, short reverb.
```
<!-- END GENERATED: instruments -->

<a id="project-catalog"></a>

### Project catalog

The project setting `godot_synth/cue/project_catalog` names a JSON file of your own instruments. It is merged over the default catalog: a new name is added, and a name that exists is replaced as a whole. `CuePlayer`, `CueRenderer`, `tools/cue_check.gd`, the editor's check on save and `tools/cue_prompt.gd` all use the merged catalog. A catalog given explicitly (`CuePlayer.catalog`, `--catalog`) is used alone. In a script, `CueCatalog.load_project()` returns the merged catalog and `CueCatalog.load_default()` the built-in one.

The **Instruments** dock edits this file, so you need not write it by hand: see [Play your own patches](adaptive-music.html#3-play-your-own-patches).

```json
{
  "version": 1,
  "instruments": {
    "choir": {
      "config": "res://sounds/choir.tres",
      "role": "pad",
      "tags": ["soft"],
      "description": "My choir pad.",
      "polyphony": 4,
      "default_note": 60,
      "trim_db": -3,
      "controls": {
        "lpf": {"target": "fx0.cutoff", "lo": 20, "hi": 20000},
        "detune": {"target": "pitch", "lo": -100, "hi": 100, "out_lo": -1, "out_hi": 1}
      }
    }
  }
}
```

The file holds `version` (1) and `instruments`. An instrument's name starts with a letter and continues with letters, digits or `_`.

| Key | Default | Meaning |
|---|---|---|
| `preset` | | A built-in `VASynthPreset` class, such as `"PadSynthPreset"`. An entry has one of `preset`, `config` or `silent`. |
| `config` | | A `res://` or `uid://` path of a saved `SynthConfiguration` (virtual analog or resonator), in a file of its own: a resource saved inside a scene is not supported. Every player loads its own copy from the file, so a cue changes neither the file nor your own nodes. |
| `silent` | `false` | `true` makes a marker: no sound and no player, only [`CuePlayer.note_played`](adaptive-music.html) and `get_upcoming_notes`. No `preset`, `config` or `controls`. |
| `role` | `""` | What the instrument is for, such as `bass` or `drums`. |
| `tags` | `[]` | Words that describe the sound. |
| `description` | `""` | One sentence, shown in the prompt table. |
| `polyphony` | 4 | Voices per player, 1 to 32. |
| `default_note` | 60 | The MIDI note of an event without `n` or `note`. |
| `trim_db` | 0 | Level trim, -24 to 0 dB. It adds to the configuration's `headroom_db` (at most 24 dB together). |
| `controls` | `{}` | The controls beyond `gain velocity legato`, by name: `lpf`, `hpf`, `lpq`, `attack`, `decay`, `sustain`, `release`, `pan` or `detune`. `pan` and, for a saved patch, the envelope controls are there without being named. |

A control is an object:

| Key | Default | Meaning |
|---|---|---|
| `target` | | A parameter of the sound: one of the engine's (`pitch`, `pulse_width`, a resonator's `decay` or `release`) or `fx<i>.<name>` for effect `i` of the voice effect chain, such as `fx0.cutoff`, or `master.fx<i>.<name>` for one of the master chain (of a saved patch; all notes share it), or `macro.<name>` for a [macro](#macro-targets) of a saved patch. |
| `lo`, `hi` | | The range a cue writes. Values outside it are clamped. |
| `curve` | `"linear"` | `"linear"` or `"log"` (with `lo` above 0). |
| `out_lo`, `out_hi` | `lo`, `hi` | The parameter values that `lo` and `hi` give. |

A `target` can also reach inside a parameter's modulation: `<parameter>.amount`, `<parameter>.source.<field>` or `<parameter>.note`, as in `amplitude.source.release`, `fx0.cutoff.source.rate` or `decay.note` (see [the names](modulation.html#changing-a-modulation-while-it-plays)). A control with such a target belongs to its note. A control with a plain parameter as its target sets the base value, so it replaces what the patch saved there, the parameter's modulation still applies on top, and it stays on the voice until a later note sets it.

A saved patch needs no mapping for its envelope. When its `amplitude` is modulated by an `ADSR`, it has `attack` (0.001 to 5 s), `decay` (0.01 to 5 s), `sustain` (0 to 1) and `release` (0.005 to 4 s); with a sustain of 0 its decay rings out, as on the drums. A resonator has `decay` (0.01 to 30 s) and `release` (0.005 to 2 s), the time the string or object takes to fall by 60 dB while the note is held and after it. A [sample sound](engines.html#sample-engine) has `detune` (-100 to 100 cents) too. A control the entry names itself is used as written.

A control whose `target` the sound does not have is left out of patterns and binds, and loading a cue that plays the instrument says so once (`W_CATALOG`). Unknown keys of an entry are ignored with a warning. So is a control named `gain`, `velocity` or `legato`. A control with a name the language does not have is warned about too: no pattern can set it, though a `bind` can. A control with a `macro.` target is for binds and is not warned about.

<a id="macro-targets"></a>
**Macro targets.** A [macro](modulation.html#macros) of a saved patch moves many settings at once, so one `bind` can too. With a patch that has a macro `danger`, the control may have any name:

```json
{
  "version": 1,
  "instruments": {
    "menace": {
      "config": "res://sounds/menace.tres",
      "role": "pad",
      "description": "A pad that gets rougher with danger.",
      "controls": {"danger": {"target": "macro.danger", "lo": 0, "hi": 1}}
    }
  }
}
```

```
param threat 0..1 = 0

state explore:
  s("menace")

bind menace.danger <- threat
```

A bound macro does not set a base value: the parameters that follow it move as their sources say. It glides over the scheduling window, or over the macro's `smoothing_ms` if that is longer, the same live and in a render. A macro belongs to the instrument's player: the same macro on two instruments needs a bind for each. A patch without the macro makes the control one the sound does not have (`W_CATALOG`).

Problems in the project catalog are warned about once, and the built-in instruments keep working. A patch that cannot be loaded stops a cue that plays it from loading, with an `E_CATALOG` diagnostic that says why. `CueCatalog.load_project().validate_presets()` loads every instrument and lists what is wrong, including control targets a sound does not have.

## 9. Using and exporting cue files

A `.cue` file is a Godot resource of type `CueFile`, whose `source` property is the file's text. Nothing is imported or converted, and you edit the file in any text editor. The inspector shows the text read-only.

There are two ways to give a `CuePlayer` its cue:

- `cue`: drag the `.cue` from the FileSystem dock onto this property. The scene then depends on the file.
- `cue_path`: a `res://`, `user://` or absolute path, read as a plain file.

When both are set, `cue` wins. `autoplay` and `load_assigned()` follow that rule, while `load_cue(path)` and `load_source(text)` load exactly what you pass them, whatever the properties say.

Changing `cue` while the game runs has no effect until you call `load_assigned()`. With neither property set, `load_assigned()` keeps the cue that is already loaded.

```gdscript
$CuePlayer.load_assigned()                 # the cue property, else cue_path
$CuePlayer.load_cue("user://my_song.cue")  # any path, also in an exported game
var cue: CueFile = load("res://music/forest.cue")
$CuePlayer.load_source(cue.source)
```

**Rendering to files.** `tools/cue_render.gd` renders a cue to WAV and MIDI, to [one WAV per instrument](adaptive-music.md#stems-one-file-per-instrument) (`--stems`) and to [a seamless loop of one state](adaptive-music.md#loops-a-state-as-a-wav-that-repeats) (`--loop`).

**Errors in the editor.** With the Godot Synth plugin enabled, a `.cue` that is added or saved with errors is reported as a warning in the Output panel, one line per error: `res://music/forest.cue:3:6: E_UNKNOWN_INSTRUMENT: unknown instrument 'gong'`. The editor notices outside changes when its window regains focus. A file with errors still loads as a `CueFile`; `CuePlayer` refuses to play it and returns the diagnostics.

**Exporting.** With the default export mode, "Export all resources in the project", `.cue` files are included without an include filter. The source text is what ends up in the game, so `FileAccess` and `load_cue` work on the same `res://` paths as in the editor. In the "selected scenes" and "selected resources" modes:

- A cue assigned to a `cue` property is exported with its scene. A cue that is only loaded by path has to be selected yourself.
- Godot does not follow script class names, so the `addons/godot_synth` scripts, `godot_synth.gdextension` and `cue/catalog/instruments.json` have to be in the export too, with or without cues. Without them the game fails with parse errors such as `Could not find type "AudioSynthPlayer"`. Add `addons/godot_synth/*.gdextension,addons/godot_synth/*.gd,addons/godot_synth/*.json` to the preset's non-resource include filter. "Selected scenes" mode lets you select nothing but scenes, so there the filter is the way.
- The project catalog and the patches it names are added by the plugin, so it has to be enabled. In the exported copy of the catalog, `uid://` paths are written as `res://` paths.

If you export a project that has no `.godot/` folder yet (a fresh clone or a CI job), either run `godot --headless --import` first or keep the plugin enabled. Godot's first scan does not know the `.cue` extension, and without one of those two the export silently leaves the files out. With the plugin, the preset's export mode and filters apply to cues as they do in an imported project.

## 10. Safety limits

A game may load any text as a cue, so `CuePlayer.load_source()` rejects a cue that is estimated to be too heavy with an `E_LIMIT_*` error, before anything is compiled or played. The limits are the constants of `CueValidator`.

| Limit | Value | Code |
|---|---|---|
| Length of the source, in characters | 32768 | `E_LIMIT_SOURCE` |
| Calls and parentheses nested inside each other (the outermost expression counts as one level) | 32 | `E_LIMIT_DEPTH` |
| `[ ]` and `< >` nested inside one string | 32 | `E_LIMIT_DEPTH` |
| Total depth: chain links, calls, brackets and the lets they go through | 128 | `E_LIMIT_DEPTH` |
| A repeat count or speed-up: `fast ply segment iter run euclid every`, `* ! @ (k,n)`, and the size of an `early late off` shift | 1024 | `E_LIMIT_REPEAT` |
| Any number | 1000000000 | `E_LIMIT_NUMBER` |
| Events in one cycle of a state (all lines, those of its layers too), an intro, an outro, a stinger or a fill | 512 | `E_LIMIT_DENSITY` |
| Named layers in one state | 16 | `E_LIMIT_LAYERS` |
| `when` and `after` rules in one cue | 64 | `E_LIMIT_RULES` |
| States one `after` chooses between | 16 | `E_LIMIT_ALTERNATIVES` |
| Work to query one cycle of a state, an intro, an outro, a stinger or a fill (below) | 8000 | `E_LIMIT_COMPLEXITY` |
| Work per second of the same | 15000 | `E_LIMIT_COMPLEXITY` |
| Pattern objects the file builds | 20000 | `E_LIMIT_COMPLEXITY` |
| Parts a cycle is cut into by constant steps and factors | 32000000 | `E_LIMIT_RESOLUTION` |
| The same when a signal or `game()` value is also used as a time factor | 1024 | `E_LIMIT_RESOLUTION` |
| Players: instruments per state and per named layer, summed over the states, the layers, the transitions and the stingers | 128 | `E_LIMIT_PLAYERS` |
| Tempo | 1000 bpm, 64 beats per bar | `E_LIMIT_TEMPO` |

The figures are estimated from the source, not measured. The estimate of pieces (below) is meant as an upper bound, which the tests and the fuzzer check against real queries. The work figures are calibrated on measurements and are not a proof: the tests and the fuzzer count the steps real queries take and fail when they are far above the estimate. A cue can be rejected although it would in fact run. The first limit found is reported, and for a state, stinger or fill the message names the heaviest layer, its line and the figure.

- **Events** are onsets. They multiply through `fast ply segment * ! euclid`, and add up through `stack superimpose off sometimes` (and `often`, `rarely` and the like). Slowing a pattern down does not lower its bound.
- **Pieces** are what a query returns: onsets and the fragments of longer or cut events (`segment`, `struct`, `mask`, `euclid`, patterned arguments). Whatever follows runs once for each piece, and `struct` queries its source once for each piece of the rhythm, over the whole of that piece's event.
- **Work** is about one unit for one piece passing one step, roughly 10 to 50 microseconds in a debug build. A patterned argument of a control is charged the cost of reading it at one instant; a time argument (`iter`, `every`, `ply` and so on) is charged what it builds again at every query. A small query of a short `struct` event is charged the densest stretch of its source, so a source with its events bunched together costs more than an even one.
- **Work per second** is the work of one cycle times the cycles per second, plus the cost of a small query times 60 scheduler windows per second. A cue slower than one cycle per second (240 bpm in 4/4) is charged as if it ran at that rate. Where states have tempos of their own, a state that can be left with a `fade` is charged at the fastest of them, since it plays on under whatever comes next; any other at its own, or a faster one it can glide from. Stingers and fills, which outlast switches too, are charged at the fastest of all, and everything under a bound tempo at its upper end. `CuePlayer.set_tempo()` refuses a tempo at which the loaded cue would pass this limit; `transport.set_cps()` does not check it.
- **Parts of a cycle**: constant grids combine by their least common multiple and constant time factors multiply. One signal or `game()` time factor is allowed; two nested ones are rejected. Layers, `cat` parts and sequence parts side by side keep their own grids, so a humanised layer does not limit the grid of another.
- **`slow()`** of a signal or a `game()` value that can come arbitrarily close to 0 is rejected with `E_LIMIT_DENSITY`, because it is an unbounded speed-up: write `slow(sine.range(1, 4))`, or give the param a range that does not reach 0.

**What the limits leave.** These figures are from a debug build on a 4-core Linux machine, for querying and scheduling only, not the audio. The 97 musical test cues used a median of 2% of real time and at most 6%. The heaviest accepted cue found by searching near the limits used about 30% of real time on average, but about 110% during its busiest quarter second: the limits count work per cycle and per second, so a cue may put hundreds of events, each passing several links, into one eighth of a cycle. That is a stall of up to about a quarter of a second in every cycle, with skipped notes, not a freeze. A cue with 128 players loaded in about half a second, and the process used about 500 MB at its peak (about 130 MB with one player). The limits apply to each state, stinger and fill on its own: during a crossfade two states, a fill and any stingers play together, so their costs add up.

Time fractions are exact while their numbers stay small. A signal or `game()` value with many decimals used as a time factor, such as a param set to 1.234567 passed to `fast()`, can lose onsets: this is a known limitation of the time arithmetic, not something these limits prevent.

`tools/cue_fuzz.gd` is the fuzzer for the language (`--seed`, `--count`, `--budget-ms`; `--case` repeats one case).
