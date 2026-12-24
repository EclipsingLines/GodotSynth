// forest_demo.cue: adaptive demo for the GodotSynth cue runtime (real catalog instruments only)
tempo 96
seed 7
// the key and chords: for the game's sound effects, the music below names its own scales
key D:minor
chords "<0 5 2 6>"
param danger 0..1 = 0

let bass = n("0 ~ 0 3").scale("D:minor").s("bass")
let drums = stack(s("kick(3,8)"), s("~ snare").gain(0.8), s("hat*8").degradeBy(0.3))

state explore:
  bass.lpf(900)
  n("<0 2 4 [6 4]>").scale("D4:minor").s("pad").slow(2)
  s("hat*4").gain(game("danger"))
  // drums join as the danger rises, in step with the music that is already playing
  layer drums when danger > 0.5 margin 0.1 fade 1:
    s("kick(3,8)")
    s("~ snare ~ snare").gain(0.6)

state tense:
  bass.fast(2).lpf(1400)
  n("<0 2 4 [6 4]>").scale("D4:minor").s("pad")
  // The last hit of each bar is open: a longer decay.
  s("hat*8").gain(0.6).decay("0.08 0.08 0.08 0.08 0.08 0.08 0.08 0.4")

// combat: a bar of rising snare roll leads in, and a falling lead ends it
state combat:
  intro 1:
    s("kick*4")
    s("snare*16").gain(saw.range(0.1, 0.5))
  bass.fast(2)
  drums
  n("0 3 5 7").scale("D4:minor").s("lead")
    .every(4, rev())
    .gain(sine.range(0.5, 1).slow(4))
  outro 1:
    s("kick snare kick ~")
    n("0 ~ 0 ~").scale("D2:minor").s("bass")
    n("7 4 2 0").scale("D4:minor").s("lead").gain(0.8)

transition explore -> tense on bar fade 1 sync fill s("hat*16").gain(0.4)
// into the fight without a fade: the intro is the transition
transition * -> combat on bar
// out of it on the next bar line, so that the ending is a whole bar of the music
transition combat -> explore on bar fade 1
transition * -> explore on 4 bars fade 2

stinger found on beat: n("0 4 7 12").scale("D4:major").s("lead").fast(4)
stinger hit: s("snare kick").gain(0.9)

bind pad.lpf <- danger 400..4000
