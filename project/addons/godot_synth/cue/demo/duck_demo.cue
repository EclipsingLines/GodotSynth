// Pumping: the pad and the bass dip on every kick and swell back.
// Raise "drive" for hats, which nudge the bass down a little more.
tempo 120

param drive 0..1 = 0

duck pad by kick to 0.3 over 0.25
duck bass by kick to 0.4 over 0.2
duck bass by hat to 0.8 over 0.05

state groove:
  s("kick*4")
  note("<[48,55,63] [44,51,60]>").s("pad")
  note("36*8").s("bass")

  layer hats when drive > 0.5 fade 2:
    s("~ hat ~ hat ~ hat ~ hat")
