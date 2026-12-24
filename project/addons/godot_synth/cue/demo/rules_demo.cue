// The game only reports numbers; the rules at the bottom pick the state.
// Open it in the Cue dock, press Play and move the sliders.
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
