// Assigned to a CuePlayer in main.tscn: reaches the export as a dependency of the scene.
tempo 240
seed 1

state calm:
  n("0 2 4 7").scale("C4:minor").s("lead")

state fight:
  stack(s("kick*4"), s("hat*8"))

transition calm -> fight on bar
