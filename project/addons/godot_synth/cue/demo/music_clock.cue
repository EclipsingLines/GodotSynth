// music_clock.cue: the music of music_clock_demo.gd. The "marker" instrument makes no sound: its
// notes are the gameplay events that fall towards the line.
tempo 100
seed 3

let beatbox = stack(s("kick*4"), s("~ snare ~ snare").gain(0.7), s("hat*8").gain(0.35))

state easy:
  beatbox
  n("0 ~ 3 4").scale("D2:minor").s("bass")
  s("marker*4")

state hard:
  beatbox
  n("0 0 3 4").scale("D2:minor").s("bass").fast(2)
  s("marker(5,8)")

transition easy -> hard on bar
transition hard -> easy on bar
