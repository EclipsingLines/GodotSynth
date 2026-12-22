extends RefCounted
## Fixed cases for the safety limits of CueValidator, used by test_cue_fuzz.gd.
##
## MUSICAL holds cues a musician would write: every one must be accepted.
## HOSTILE holds cues that would freeze or exhaust a game: every one must be
## rejected with the given code. A source without a "state" line is the layers
## of one state.

const MUSICAL: Array = [
	# Dense hats with patterned dynamics.
	["hats32 gain and velocity", 's("hat*32").gain("[0.9 0.4 0.6 0.4]*8").velocity("[1 0.6]*16")'],
	["hats32 gain sometimes ply", 's("hat*32").gain("[0.9 0.4 0.6 0.4]*8").sometimes(ply(2))'],
	["hats16 every ply saw", 's("hat*16").every(4, ply(3)).sometimesBy(0.2, ply(4)).gain(saw.range(0.3, 1).fast(4))'],
	["hats16 off speed", 'param speed 1..2 = 1\nstate a:\n  s("hat*16").off(0.125, gain(0.4)).fast(game("speed"))\n'],
	["drum stack iter speed", 'param speed 1..2 = 1\nstate a:\n  stack(s("kick*4"), s("~ snare"), s("hat*16")).every(4, iter(4)).fast(game("speed"))\n'],
	["hats32 off humanised", 's("hat*32").off(0.125, gain(0.5)).late(rand.range(0, 0.01))'],
	["hats16 sine gain", 's("hat*16").gain(sine.range(0.3, 1))'],
	["hats16 perlin gain pan shape", 's("hat*16").gain(perlin.range(0.2, 0.9)).velocity(rand.range(0.5, 1)).legato(tri.range(0.2, 0.8))'],
	["hats32 rand degrade", 's("hat*32").degradeBy(0.2).gain(rand.range(0.4, 0.8)).hpf(sine.range(4000, 9000).slow(8))'],
	["hats accents mini", 's("hat*16").gain("1 0.3 0.6 0.3 0.9 0.3 0.6 0.3 1 0.3 0.6 0.3 0.9 0.3 0.7 0.5")'],
	["hats roll", 's("hat*8").every(4, fast(2)).every(8, ply(4)).gain("[0.8 0.5]*4")'],
	["hats triplets", 's("hat*24").gain("[1 0.5 0.5]*8").velocity(sine.range(0.6, 1).slow(2))'],
	["hats subdivided", 's("[hat hat] [hat hat hat] hat*4 [hat*2 hat*3]").gain(saw.range(0.4, 0.9))'],
	["hats nested speed", 's("[hat*6 hat*6]*<2 2 1>").every(4, rev()).sometimes(rev()).gain(sine)'],
	["hats sometimes chain", 's("hat*16").sometimes(rev()).rarely(ply(2)).every(3, iter(4)).gain(sine.range(0.4, 1))'],
	["hats64", 's("hat*64").gain(sine.range(0.2, 0.8))'],
	["hats struct accents", 's("hat").struct("1*16").gain("1 0.5".fast(8))'],
	# Kits and big stacks.
	["basic kit", 'stack(s("kick*4"), s("~ snare ~ snare"), s("hat*8"))'],
	["break kit", 's("kick kick:1 ~ kick ~ ~ kick ~")\n  s("~ snare ~ [snare snare:1]")\n  s("hat*16").gain("[1 0.6 0.8 0.6]*4")\n  s("~ ~ ~ hat?").late(0.0625)'],
	["full band", 's("kick(3,8)")\n  s("~ snare").gain(0.8)\n  s("hat*16").degradeBy(0.3)\n  n("0 ~ 0 3 5 ~ 3 0").scale("D:minor").s("bass").lpf(900)\n  n("<[0,2,4] [3,5,7] [4,6,8] [0,2,4]>").scale("D3:minor").s("pad")\n  n("0 2 4 7 9 7 4 2").scale("D4:minor").s("arp").fast(2).gain(sine.range(0.3, 0.8).slow(4))\n  n("<7 ~ 9 ~>").scale("D4:minor").s("lead").off(0.125, add(2))'],
	["ten layers", 's("kick*4")\n  s("~ snare")\n  s("hat*8")\n  s("hat*16").gain(0.3)\n  s("kick(5,16)")\n  s("snare(3,8,2)")\n  n("0 0 3 0").scale("C:minor").s("bass")\n  n("0 4 7 4").scale("C4:minor").s("arp").fast(4)\n  n("<0 3 4 3>").scale("C3:minor").s("pad")\n  n("7 ~ ~ 9").scale("C4:minor").s("lead")'],
	["chord pad stack", 'stack(n("0 2 4").scale("A:minor").s("pad"), n("7 9 11").scale("A:minor").s("pad").slow(2), n("<0 5 3 4>").scale("A2:minor").s("bass"))'],
	["superimpose chords", 'n("<0 3 4 2>*2").scale("E:dorian").s("pad").superimpose(add(2)).superimpose(add(4))'],
	["arp off canon", 'n("0 2 4 7 4 2 0 -3").scale("G4:majPent").s("arp").off(0.125, add(7)).off(0.0625, gain(0.4)).gain(0.7)'],
	["arp run", 'n(run(16)).scale("C4:majPent").s("arp").every(2, rev()).gain(saw.range(0.4, 1))'],
	["arp irand", 'n(irand(8).segment(16)).scale("C4:minor").s("arp").legato(0.5)'],
	["lead rand melody", 'n(rand.range(0, 12).segment(8)).scale("A4:minPent").s("lead").slow(2)'],
	["bass line", 'n("0 0 ~ 0 3 ~ 5 3").scale("F:minor").s("bass").lpf(sine.range(300, 1500).slow(8)).lpq(tri.range(1, 4).slow(4))'],
	["note names", 'note("c3 e3 g3 bb3 c4 bb3 g3 e3").s("bass").lpf("400 800 1200 800").every(4, fast(2))'],
	# Polymeter.
	["three against four", 's("kick*3, snare*4")\n  s("hat*5, hat*7").gain(0.5)'],
	["five seven nine", 'n("0 1 2 3 4").scale("C:minor").s("arp")\n  n("0 2 4 6 8 10 12").scale("C4:minor").s("lead").gain(0.4)\n  s("hat*9")'],
	["slow cycles polymeter", 's("kick(3,8)").slow(3)\n  s("snare(5,16)").slow(5)\n  s("hat(7,12)").fast(1.5)'],
	["weighted steps", 'n("0@3 4 7@2 5 3@1.5 2").scale("D:minor").s("lead").gain("1@3 0.5 0.8@4")'],
	["angle brackets", 's("<kick*4 [kick ~ kick ~] kick(3,8)>, <~ snare>*2, hat*<8 16>")'],
	["pipe choice", 's("kick | kick*2 | [kick kick:1], hat*8 | hat*16 | [hat*3]*4")'],
	# Euclids.
	["euclid kit", 's("kick(3,8), snare(5,16,4), hat(11,16)")'],
	["euclid method", 's("hat").euclid(13, 16).gain(sine).every(4, euclidRot(7, 16, 2))'],
	["euclid patterned", 's("hat").euclid("<3 5 7>", 8)\n  s("kick").euclidRot(3, 8, "<0 2 4>")'],
	["euclid dense", 's("hat(13,32)").ply(2).gain("[1 0.4]*16")'],
	["struct mask", 's("kick").struct("1 0 0 1 0 0 1 0")\n  s("hat*16").mask("<1 0 1 1>")\n  s("snare").struct("0 1".fast(2))'],
	["mask phrase", 'n("0 2 4 7 4 2 4 2").scale("C:minor").s("arp").fast(2).mask("<1 1 1 0>/2")'],
	["segment sweep", 'note("c2").s("bass").segment(16).lpf(saw.range(200, 2000).slow(4))'],
	["segment pad", 'n(sine.range(0, 7).segment(12)).scale("D:dorian").s("pad")'],
	# Nested every and sometimes.
	["nested every", 's("kick*4").every(4, every(2, ply(2))).every(8, fast(2))'],
	["every of sometimes", 's("hat*8").every(2, sometimes(ply(2))).every(3, rarely(rev())).every(5, often(late(0.0625)))'],
	["sometimes of sometimes", 'n("0 2 4 7").scale("C:minor").s("lead").sometimes(sometimes(add(7))).sometimesBy(0.3, rev())'],
	["cycles tricks", 's("kick snare kick snare").someCycles(fast(2)).someCyclesBy(0.2, rev()).almostNever(ply(4)).almostAlways(gain(0.8))'],
	["every chain", 's("hat*16").every(3, rev()).every(4, iter(4)).every(5, fast(2)).every(7, palindrome())'],
	# Several signals.
	["four signals", 'n("0 2 4 7 9 7 4 2").scale("C:minor").s("lead").gain(sine.range(0.4, 0.9)).velocity(tri.range(0.6, 1)).legato(saw.range(0.3, 1).slow(2)).transpose("<0 5>")'],
	["filter motion", 's("kick*4").lpf(sine.range(200, 4000).slow(16)).lpq(perlin.range(1, 3)).gain(cat(1, 0.8))'],
	["signal range of signal", 's("hat*16").gain(sine.range(tri.range(0.1, 0.5), saw.range(0.6, 1).slow(4)))'],
	["shifted signal", 's("hat*16").gain(sine.fast(3).range(0.2, 1).late(0.25))'],
	["binds and params", 'param danger 0..1 = 0\nstate a:\n  s("hat*16").gain(game("danger")).degradeBy(game("danger").range(0.8, 0))\n  s("kick*4").gain(game("danger").range(0.5, 1))\n  n("0 3").scale("D:minor").s("pad")\nbind pad.lpf <- danger 400..4000\n'],
	# game() time factors.
	["speed pattern", 'param speed 1..2 = 1\nstate a:\n  s("hat*16").fast(game("speed"))\n'],
	["speed kit", 'param speed 0.5..2 = 1\nstate a:\n  stack(s("kick*4"), s("~ snare"), s("hat*8"), n("0 3").scale("C:minor").s("bass")).fast(game("speed"))\n'],
	["slow by game", 'param d 1..4 = 2\nstate a:\n  n("0 2 4 7").scale("C:minor").s("pad").slow(game("d"))\n'],
	["slow by ranged game", 'param d 0..10 = 2\nstate a:\n  n("0 2 4 7").scale("C:minor").s("pad").slow(game("d").range(1, 4))\n'],
	["slow by signal", 's("hat*8").slow(sine.range(1, 4))'],
	["humanised melody", 'n("0 2 4 5 7 5 4 2").scale("G:major").s("lead").late(rand.range(0, 0.02)).gain(0.7)'],
	["speed by signal", 's("hat*16").fast(sine.range(1, 2).slow(8))'],
	["ply by game", 'param heat 1..4 = 1\nstate a:\n  s("hat*8").ply(game("heat"))\n  s("kick*4")\n'],
	["iter by pattern", 's("kick hat snare hat").iter("<4 3>")\n  n("0 1 2 3").scale("C:minor").s("arp").iter(8)'],
	["patterned factors", 's("hat*8").fast("<1 2 1.5>")\n  s("kick*2").slow("<1 2>")\n  s("snare").early("<0 0.125>").late(0.5)'],
	["mini factors", 's("kick*<4 8> snare/2 hat*<2 3 4> [kick hat]*2")'],
	["hats48 game speed", 'param speed 1..2 = 1\nstate a:\n  s("hat*48").fast(game("speed"))\n'],
	["hats64 slow by game", 'param drag 1..2 = 1\nstate a:\n  s("hat*64").gain("[1 0.5]*8").slow(game("drag"))\n'],
	["polymeter with humanising", 's("hat*12, hat*16").late(rand.range(0, 0.01))\n  s("kick*5")'],
	# Layers that share no time value: one humanised, one on a fine grid.
	["humanised hats and a late lead", 'state a:\n  s("hat*8").late(rand.range(0, 0.01))\n  n("0 2 4 7").scale("C:minor").s("lead").late(0.0833)\n'],
	["phasing pair and humanised hats", 'state a:\n  s("kick*4")\n  s("kick*4").fast(1.01)\n  s("hat*16").late(rand.range(0, 0.01))\n'],
	["swung hats and a speeding bass", 'param speed 1..2 = 1\nstate a:\n  s("hat*16").late("0 0.0333".fast(8))\n  n("0 0 3 5").scale("A:minor").s("bass").fast(game("speed"))\n'],
	# Dense cues over many genres and tempos.
	["dense drum and bass break", 'tempo 170\nstate a:\n  s("kick ~ ~ kick ~ ~ kick ~").every(4, ply(2))\n  s("~ snare ~ [snare snare:1]").sometimes(late(0.0625))\n  s("hat*16").gain("[1 0.5 0.8 0.5]*4").degradeBy(0.1)\n'],
	["house kit with sine hats", 'tempo 128\nstate a:\n  s("kick*4")\n  s("~ snare").every(8, ply(4))\n  s("hat*16").gain(sine.range(0.4, 0.9).fast(2)).sometimes(ply(2))\n  n("0 0 ~ 0 3 0 ~ 5").scale("F:minor").s("bass").lpf(sine.range(300, 2000).slow(8))\n  n("<[0,2,4] [3,5,7]>").scale("F3:minor").s("pad")\n'],
	["arp with two echo taps", 'tempo 140\nstate a:\n  n("0 2 4 7 4 2".fast(2)).scale("C4:minor").s("arp").off(0.125, add(7)).off(0.25, gain(0.4)).gain(sine.range(0.5, 0.9).slow(4))\n'],
	["six eight with a doubled line", 'tempo 96 6/8\nstate a:\n  n("0 4 7 9 7 4").scale("D4:dorian").s("arp").every(3, rev()).superimpose(add(12).gain(0.3))\n  s("kick ~ ~ snare ~ ~")\n  s("hat*12").gain("1 0.4 0.4".fast(4))\n'],
	["swung and humanised kit", 'tempo 90\nstate a:\n  s("hat*8").late("0 0.0625".fast(4)).gain(rand.range(0.5, 0.9))\n  s("kick ~ kick:1 ~")\n  s("~ snare").late(0.02)\n  n("0 ~ 3 ~ 5 ~ 3 ~").scale("G2:minPent").s("bass").late(rand.range(0, 0.01))\n'],
	["random lead over euclids", 'tempo 160\nstate a:\n  n(irand(12).segment(16)).scale("A3:minor").s("lead").legato(rand.range(0.3, 0.9)).lpf(perlin.range(500, 4000).slow(4))\n  s("kick(3,8), hat(11,16), snare(2,8,2)")\n'],
	["heat driven layers", 'param heat 0..1 = 0\nstate a:\n  s("hat*16").degradeBy(game("heat").range(0.6, 0)).gain(game("heat").range(0.4, 1))\n  s("kick*8").mask("1 0 1 1")\n  n("0 3 5 7".fast(2)).scale("C:minor").s("arp").sometimesBy(game("heat"), add(12))\n'],
	["fast breakbeat", 'tempo 175\nstate a:\n  s("kick ~ ~ ~ ~ ~ kick ~, ~ ~ ~ ~ snare ~ ~ ~").fast(2)\n  s("hat*32").gain("[0.9 0.3 0.5 0.3]*8").every(4, rev())\n  n("0 ~ 0 ~ -2 ~ -4 ~").scale("E2:minor").s("bass").superimpose(add(7).gain(0.5))\n'],
	["chords and palindrome arp", 'state a:\n  n("<0 3 4 2>").scale("C:major").s("pad").superimpose(add(2)).superimpose(add(4)).slow(2)\n  n("0 2 4 7 9 11 12 11 9 7 4 2 0 2 4 7").scale("C4:major").s("arp").palindrome()\n  n("7 ~ ~ 9 ~ 11 ~ ~").scale("C4:major").s("lead").off(0.1875, gain(0.5))\n'],
	["shuffled rolls", 'tempo 150\nstate a:\n  s("[kick*2 ~] snare [~ kick] snare").sometimes(rev()).every(4, fast(2))\n  s("hat*16").sometimes(ply(2)).rarely(ply(3)).gain(saw.range(0.3, 0.9).fast(4))\n'],
	["phrases and a gated hat", 'tempo 120\nlet riff = n("0 0 3 0 5 0 7 5").scale("D2:minor").s("bass")\nstate a:\n  cat(riff, riff.transpose(5), riff, riff.every(2, ply(2)))\n  cat(s("kick*4"), s("kick*4 kick*8").gain(0.8))\n  s("hat*16").struct("1 1 0 1".fast(4))\n'],
	["euclids and iter", 'tempo 110\nstate a:\n  s("hat(13,16)").gain("1 0.6".fast(8)).pan(sine.slow(3))\n  s("kick(5,16), snare(3,16,4)")\n  n(run(16)).scale("A4:minPent").s("arp").iter(4).gain(0.5)\n'],
	["chord stabs", 'tempo 132\nstate a:\n  n("[0,4,7] [2,5,9] [4,7,11] [5,9,12]".fast(2)).scale("C:major").s("pad").struct("1 ~ 1 1 ~ 1 1 ~".fast(1))\n  s("hat*24").gain("[1 0.4 0.6]*8")\n  s("kick*4, ~ snare")\n'],
	["masked hats and iter kick", 'tempo 165\nstate a:\n  s("hat*16").mask("<1 1 1 0>").gain(tri.range(0.4, 0.8).fast(8))\n  s("kick snare kick kick").iter(4).every(8, palindrome())\n  n("<7 9 11 9>*8").scale("E4:minor").s("lead").degradeBy(0.25).off(0.125, add(-7))\n'],
	["speeding band", 'param speed 1..2 = 1\nstate a:\n  stack(s("kick*4"), s("~ snare"), s("hat*16"), n("0 2 4 7").scale("C:minor").s("arp").fast(4)).fast(game("speed"))\n'],
	["dense lead with slow drums", 'tempo 100\nstate a:\n  s("hat*64").gain(sine.range(0.1, 0.6)).hpf(9000)\n  s("kick ~ ~ ~")\n  s("~ ~ snare ~")\n  n("0 1 2 3 4 5 6 7").scale("C4:minor").s("lead").sometimes(fast(2))\n'],
	["every chain at speed", 'tempo 180\nstate a:\n  s("kick*4").gain(1)\n  s("~ snare").superimpose(late(0.03125).gain(0.3))\n  s("hat*16").every(2, rev()).every(3, ply(2)).every(5, fast(2))\n'],
	["fully shaped arp", 'tempo 126\nstate a:\n  n("0 3 7 10 12 10 7 3".fast(2)).scale("C3:minor").s("arp").lpf(sine.range(200, 3000).slow(16)).lpq(4).attack(0.01).decay(0.1).sustain(0.5).release(0.1).pan(rand.range(-0.3, 0.3)).detune(perlin.range(0, 0.1))\n'],
	["drums with cycle tricks", 'tempo 138\nstate a:\n  s("kick*4, hat*8, ~ snare").someCycles(fast(2)).almostNever(ply(4))\n  note("<c4 eb4 g4 bb4>*8").s("lead").off(0.0625, gain(0.5)).off(0.125, gain(0.25))\n'],
	["four chord loop", 'tempo 115\nstate a:\n  s("hat*16").early(rand.range(0, 0.005)).velocity(perlin.range(0.6, 1))\n  s("kick kick:1 ~ kick").late("0 0.02".fast(2))\n  n("0 2 4 2".fast(4)).scale("<C:major A:minor F:lydian G:mixolydian>").s("arp").every(4, iter(4)).gain("1 0.7".fast(8))\n  n("<0 5 3 4>").scale("C2:major").s("bass").segment(8)\n'],
	# Long arrange lists.
	["arrange sixteen", 'cat(s("kick*4"), s("kick*4"), s("kick*4"), s("kick*2 snare*2"), s("hat*8"), s("hat*8"), s("hat*16"), s("hat*16"), s("kick(3,8)"), s("kick(5,8)"), s("snare*4"), s("snare*8"), s("hat*4"), s("~"), s("kick"), s("kick*8"))'],
	["arrange phrases", 'let v = n("0 2 4 7").scale("C:minor").s("lead")\nlet w = n("7 4 2 0").scale("C:minor").s("lead")\nlet p = cat(v, v, w, v)\nstate a:\n  cat(p, p.fast(2), p.rev(), p, p, p.add(2), w, w)\n  cat(s("kick*4"), s("kick*4"), s("kick*4"), s("kick*4").ply(2))\n'],
	["arrange angle", 'n("<0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1 0 2 4 6 8 10 12 14 12 10 8 6 4 2 0 3 6 9>*4").scale("C:minor").s("arp")'],
	["arrange song", 'let k = s("kick*4")\nlet h = s("hat*16").gain("[1 0.5]*8")\nlet b = n("0 0 3 5").scale("A:minor").s("bass")\nstate a:\n  cat(k, k, k, stack(k, h), stack(k, h), stack(k, h, b), stack(k, h, b), stack(k, h, b))\nstate b:\n  stack(k, h, b).every(4, fast(2))\nstate c:\n  stack(h, b).slow(2)\ntransition a -> b on 4 bars fade 2\ntransition b -> c\nstinger hit on beat: n("0 4 7 12").scale("A:minor").s("lead").fast(4)\n'],
	["three states", 'let d = stack(s("kick(3,8)"), s("~ snare"), s("hat*16").degradeBy(0.2))\nstate calm:\n  n("<0 2 4 2>").scale("D:minor").s("pad").slow(2)\nstate tense:\n  d\n  n("0 ~ 0 3").scale("D:minor").s("bass").lpf(900)\nstate fight:\n  d.fast(2)\n  n("0 3 5 7").scale("D4:minor").s("lead").every(4, rev())\ntransition calm -> tense on bar fade 1 fill s("hat*32").gain(saw)\n'],
	["dense at fast tempo", 'tempo 174\nstate a:\n  s("kick ~ ~ kick ~ kick ~ ~")\n  s("~ snare ~ snare")\n  s("hat*32").gain("[1 0.5 0.7 0.5]*8").sometimes(ply(2))\n  n("0 0 0 3").scale("E:minor").s("bass").lpf(sine.range(300, 900))\n'],
	["slow tempo dense", 'tempo 60\nstate a:\n  s("hat*64").gain(sine)\n  s("kick*8")\n'],
]

const HOSTILE: Array = [
	# The review's cases.
	["iter of a segmented count", "E_LIMIT_COMPLEXITY", 'let c = "1000 999".fast(450).segment(1)\nstate a:\n  s("hat").iter(c)\n'],
	["iter inside sometimesBy", "E_LIMIT_COMPLEXITY", 'let c = "0.5 0.4".fast(400).segment(1)\nstate a:\n  s("hat").sometimesBy(c, iter(1000))\n'],
	["struct then 768 signals", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat*400").struct("1").gain(g)\n'],
	["segment then 768 signals", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat*400").segment(1).gain(g)\n'],
	["euclid then 768 signals", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat*400").euclid(1, 1).gain(g)\n'],
	["mask then 768 signals", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat").mask("1*400").gain(g)\n'],
	["struct then ply", "E_LIMIT_COMPLEXITY", 's("hat*400").struct("1").ply(500)'],
	["patterned iter", "E_LIMIT_COMPLEXITY", 's("hat").iter("<1000 999>*300")'],
	["fast tempo chain", "E_LIMIT_COMPLEXITY", 'tempo 1000 1/4\nstate a:\n  s("hat*500").add("1").ply(1).rev().iter(4).palindrome().degradeBy(0.1).late(0.1)\n'],
	["fast tempo layers", "E_LIMIT_COMPLEXITY", 'tempo 1000 1/4\nstate a:\n%LAYERS6%'],
	["100 states", "E_LIMIT_PLAYERS", '%STATES100%'],
	["400 states", "E_LIMIT_PLAYERS", '%STATES400%'],
	# Fragments that run a link many times.
	["segment then ply", "E_LIMIT_COMPLEXITY", 's("hat*200").segment(1).ply(100)'],
	["mask then ply", "E_LIMIT_COMPLEXITY", 's("hat").mask("1*400").ply(200)'],
	["long struct", "E_LIMIT_COMPLEXITY", 's("hat*200").struct("1/64")'],
	["long segment", "E_LIMIT_COMPLEXITY", 's("hat*8").segment(0.001)'],
	["long euclid source", "E_LIMIT_COMPLEXITY", 's("hat*200").slow(64).segment(0.01).fast(64)'],
	["segment of stack", "E_LIMIT_DENSITY", 'stack(sine, saw, tri, rand, perlin, square, sine, saw).segment(128).s("hat")'],
	["struct of struct", "E_LIMIT_COMPLEXITY", 's("hat*256").struct("1").struct("1").struct("1*2").struct("1").struct("1*4").struct("1")'],
	["polyphonic mask", "E_LIMIT_DENSITY", 's("hat*128").mask(stack(1, 1, 1, 1, 1, 1, 1, 1))'],
	["mask chain", "E_LIMIT_COMPLEXITY", 's("hat*512").mask("1*512").mask("1*256").mask("1*128").gain(sine).pan(sine)'],
	# Work built at query time.
	["every patterned count", "E_LIMIT_COMPLEXITY", 's("hat*64").every("<1000 999>*64", rev())'],
	["iter patterned by signal", "E_LIMIT_COMPLEXITY", 's("hat*64").iter(sine.range(1, 1000).segment(64))'],
	["run patterned", "E_LIMIT_COMPLEXITY", 'n(run("<512 500>*64")).s("arp")'],
	["run patterned in gain", "E_LIMIT_COMPLEXITY", 's("hat*64").gain(run("<512 500>*4"))'],
	["irand patterned", "E_LIMIT_COMPLEXITY", 's("hat*500").gain(irand("4 5".fast(200))).gain(irand("4 5".fast(200)))'],
	["euclid patterned steps", "E_LIMIT_COMPLEXITY", 's("hat").euclid(1, "<1024 1023>*200")'],
	["probability over iter", "E_LIMIT_COMPLEXITY", 's("hat*64").someCyclesBy("0.5*64", iter(1000))'],
	["off patterned", "E_LIMIT_COMPLEXITY", 's("hat*200").off("0.1 0.2".fast(256), iter(512))'],
	["patterned speed of heavy source", "E_LIMIT_COMPLEXITY", 's("hat*500").fast("1 1".fast(500))'],
	# Arguments sampled many times.
	["gain of a heavy pattern", "E_LIMIT_COMPLEXITY", 's("hat*500").gain(stack(s("hat*64").struct("1"), s("hat*64").struct("1")))'],
	["gain of heavy point query", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat*256").gain(g)\n'],
	["range of heavy ends", "E_LIMIT_COMPLEXITY", '%SINES%state a:\n  s("hat*128").range(g, g)\n  s("hat*64").gain(sine.range(g, 1))\n'],
	["struct inside gain", "E_LIMIT_COMPLEXITY", 's("hat*256").gain(s("hat*256").struct("1"))'],
	["long events inside gain", "E_LIMIT_COMPLEXITY", 's("hat*256").gain("1 0".fast(16).segment(0.01))'],
	["weighted sequence sampled", "E_LIMIT_COMPLEXITY", 's("hat*500").gain("1@2 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1")'],
	# Branch doubling.
	["sometimes chain", "E_LIMIT_DENSITY", 's("hat*16").sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev())'],
	["sometimes chain sparse", "E_LIMIT_DENSITY", 's("~ hat").sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev()).sometimes(rev())'],
	["superimpose ladder", "E_LIMIT_DENSITY", 's("hat").superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev())'],
	["silent ladder", "E_LIMIT_COMPLEXITY", 'silence.superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev()).superimpose(rev())'],
	["let stack ladder", "E_LIMIT_DENSITY", '%LADDER_STACK%'],
	["let cat ladder", "E_LIMIT_COMPLEXITY", '%LADDER_CAT%'],
	# Plain density and counts.
	["hats past the limit", "E_LIMIT_DENSITY", 's("hat*513")'],
	["fast million", "E_LIMIT_REPEAT", 's("hat").fast(1000000)'],
	["replicate billion", "E_LIMIT_REPEAT", 's("arp!1000000000")'],
	["mini factor million", "E_LIMIT_REPEAT", 's("<hat>*1000000")'],
	["iter too long", "E_LIMIT_REPEAT", 's("hat").iter(100000)'],
	["ply times ply", "E_LIMIT_DENSITY", 's("hat").ply(64).ply(64)'],
	["fast times fast", "E_LIMIT_DENSITY", 's("hat").fast(64).fast(64)'],
	["euclid times fast", "E_LIMIT_DENSITY", 's("hat(1000,1024)")'],
	["silent steps", "E_LIMIT_COMPLEXITY", '%SILENT%'],
	["huge tempo", "E_LIMIT_TEMPO", 'tempo 100000\nstate a:\n  s("hat")\n'],
	# Time.
	["slow by sine", "E_LIMIT_DENSITY", 's("hat").slow(sine)'],
	["slow by game reaching 0", "E_LIMIT_DENSITY", 'param x 0..1 = 0\nstate a:\n  s("hat").slow(game("x"))\n'],
	["slow by range reaching 0", "E_LIMIT_DENSITY", 's("hat").slow(sine.range(-1, 1))'],
	["two signal factors", "E_LIMIT_RESOLUTION", 's("hat").fast(sine.range(1, 2)).fast(tri.range(1, 2))'],
	["signal factor over signal shift", "E_LIMIT_RESOLUTION", 's("hat").late(rand).fast(sine.range(1, 2))'],
	["nested subdivisions", "E_LIMIT_RESOLUTION", '%NESTED%'],
	["long slow", "E_LIMIT_RESOLUTION", 's("hat").slow(40000000)'],
	# Work repeated per piece or per hap, which the number of pieces does not show.
	["struct over a fragmented rhythm", "E_LIMIT_COMPLEXITY", 'tempo 240\nlet b = "1".mask("1*650")\nstate a:\n  s("hat*40").struct(b)\n'],
	["cat ladder over dense hats", "E_LIMIT_COMPLEXITY", '%DEEP_CAT%'],
	["degrade chain over dense hats", "E_LIMIT_COMPLEXITY", '%DEGRADES%'],
	["struct over a lopsided source", "E_LIMIT_COMPLEXITY", 's("hat*100 kick").struct("1*2")'],
	# Many sources at once.
	["many layers", "E_LIMIT_COMPLEXITY", '%LAYERS400%'],
	["heavy stinger", "E_LIMIT_COMPLEXITY", 'state a:\n  s("hat")\nstinger x: s("hat*400").struct("1").ply(500)\n'],
	["heavy fill", "E_LIMIT_COMPLEXITY", 'state a:\n  s("hat")\ntransition a -> a fill s("hat*400").struct("1").struct("1*4")\n'],
	["players through fills", "E_LIMIT_PLAYERS", '%STATES19%'],
]


## The source of a case: placeholders expanded and bare layers put in a state.
static func expand(source: String) -> String:
	if source.contains("%SINES%"):
		var lets := "let a = stack(sine, sine, sine, sine, sine, sine, sine, sine)\n"
		lets += "let b = stack(a, a, a, a, a, a, a, a)\n"
		lets += "let c = stack(b, b, b, b, b, b)\n"
		lets += "let g = stack(c, c)\n"
		source = source.replace("%SINES%", lets)
	if source.contains("%LAYERS6%"):
		var layer := "  s(\"[hat*6 hat*6]*<2 2 1>\").every(4, rev()).sometimes(rev()).gain(sine)\n"
		source = source.replace("%LAYERS6%", layer.repeat(6))
	for count: int in [19, 100, 400]:
		if source == "%%STATES%d%%" % count:
			source = "let x = s(\"hat kick lead arp pad bass snare\")\n"
			for i: int in range(count):
				source += "state a%d:\n  x\n" % i
			source += "transition a0 -> a1 fill x\n"
	for kind: String in ["stack", "cat"]:
		if source == "%%LADDER_%s%%" % kind.to_upper():
			source = "let w0 = s(\"hat hat\")\n"
			for i: int in range(1, 31):
				source += "let w%d = %s(w%d, w%d)\n" % [i, kind, i - 1, i - 1]
			if kind == "cat":
				source += "state a:\n  w30.gain(sine).fast(256)\n"
			else:
				source += "state a:\n  w30\n"
	if source == "%DEEP_CAT%":
		source = "tempo 380\nlet w0 = s(\"hat*500\")\n"
		for i: int in range(1, 101):
			source += "let w%d = cat(w%d, w%d)\n" % [i, i - 1, i - 1]
		source += "state a:\n  w100\n"
	if source == "%DEGRADES%":
		source = "s(\"hat*500\")" + ".degrade()".repeat(100)
	if source == "%NESTED%":
		source = "s(\"%shat hat%s\")" % ["[".repeat(30), " hat]*<1 1>".repeat(30)]
	if source == "%SILENT%":
		source = "s(\"%s\").fast(64)" % "~ ".repeat(2000).strip_edges()
	if source == "%LAYERS400%":
		source = "  s(\"hat\").rev().rev().rev().rev().rev().rev().rev().rev()\n".repeat(400).strip_edges()
	for line: String in source.split("\n"):
		if line.begins_with("state "):
			return source
	return "state a:\n  %s\n" % source
