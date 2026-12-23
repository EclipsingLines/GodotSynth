// Loaded by path, with an instrument of the project's own catalog.
tempo 240
seed 1

state calm:
  n("0 2 4 7").scale("C4:minor").s("choir")

state fight:
  stack(n("0*4").scale("C3:minor").s("bass"), n("0 4").scale("C4:minor").s("choir"))

transition calm -> fight on bar
