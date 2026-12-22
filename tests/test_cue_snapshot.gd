extends SceneTree
# Guards what the pattern engine returns: every hap of every query below, in
# order, hashed per cue. A change that only makes the engine faster keeps every
# hash. After a change that is meant to alter results, copy the new hashes from
# the FAIL lines into HASHES.
#
# The cues live here, not in the corpus, so that editing a corpus or demo cue
# does not disturb them. Floats are rounded (see fixtures/cue_snapshot.gd), so
# the hashes do not depend on the platform.

const Snapshot = preload("res://../tests/fixtures/cue_snapshot.gd")

const SEED := 11

const CUES := {
	"steps": """state a:
  s("kick*4")
  s("hat hat [hat hat hat] ~")
  s("~ snare:2 kick!3 hat@3")
  s("<kick snare [hat hat]>, hat*<2 3 1.5>")
  s("kick | hat*2 | [snare snare], bass? pad?0.7")
""",
	"euclid_struct_mask": """state a:
  s("kick(3,8), snare(5,16,4)")
  s("hat").euclid("<3 5 7>", 8)
  s("hat*16").mask("<1 0 1 1>")
  s("snare").struct("1 0 0 1 1".fast(2))
  n(sine.range(0, 7).segment(12)).scale("D:dorian").s("pad")
  s("kick").euclidRot(3, 8, "<0 2 4>")
""",
	"time": """state a:
  n("0 2 4 7").scale("C:minor").s("lead").slow(3)
  n("0 1 2").scale("C:minor").s("arp").fast(1.5).late(0.3333)
  s("hat*5").early(0.125).rev()
  s("kick snare hat").iter(4).palindrome()
  s("hat snare").ply(3)
  s("kick*3").slow(sine.range(1, 3))
  s("hat*8").fast("<1 2 1.5>")
  s("kick*8").fast(64).slow(64)
""",
	"random_and_every": """state a:
  s("hat*8").degradeBy(0.3).gain(rand.range(0.4, 0.8))
  s("kick*4").every(4, fast(2)).sometimes(rev()).rarely(ply(2))
  s("snare(3,8)").sometimesBy(0.4, fast(2)).pan(perlin)
  s("kick snare kick snare").someCycles(fast(2)).someCyclesBy(0.2, rev())
  n("<0 3 4>").scale("E:dorian").s("pad").off(0.25, add(7)).superimpose(add(2))
  n(irand(8).segment(16)).scale("C4:minor").s("arp").legato(tri.range(0.2, 0.8))
""",
	"values": """let riff = n("0 0 3 5").scale("A:minor").s("bass")
state a:
  cat(riff, riff.transpose(5), riff.add(2), silence)
  seq(s("kick"), s("hat hat"))
  note("c3 eb3 [g3,bb3]").s("pad").lpf("400 800 1200").lpq(sine.range(1, 4).slow(4))
  n(run(8)).scale("C:majPent").s("arp").gain(saw).velocity(square).detune(0.1)
  s("hat*16").gain(sine.range(tri.range(0.1, 0.5), saw.range(0.6, 1).slow(4)))
""",
	"game_params": """param danger 0..1 = 0.25
param speed 1..2 = 1
state a:
  s("hat*16").degradeBy(game("danger").range(0.8, 0)).gain(game("danger"))
  s("kick*4")
  s("snare*4").every(2, ply(2))
  n("0 3").scale("D:minor").s("pad").fast(game("speed"))
  n("0 2 4").scale("D:minor").s("lead").lpf(800).gain(game("danger").range(0.5, 1))
stinger hit on beat: n("0 4 7 12").scale("A:minor").s("lead").fast(4)
""",
}

## Recorded with the engine as it was before it was optimised.
const HASHES := {
	"steps": "c6aff5f2e87a59f3",
	"euclid_struct_mask": "e86709fdc16a0b83",
	"time": "ca33c576088a3599",
	"random_and_every": "49bb0941c4142bc5",
	"values": "93e405629867c4e7",
	"game_params": "7e0d82ca9da89235",
}

var failures := 0


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures += 1


func _initialize() -> void:
	for name: String in CUES:
		var got := _hash(CUES[name])
		check("snapshot " + name, got == HASHES[name], "the results changed, hash is now \"%s\"" % got)
	_test_cache()
	quit(1 if failures > 0 else 0)


## Every query goes to the same compiled patterns, so whatever one query leaves
## behind shows in the next.
func _hash(source: String) -> String:
	var compiled := Snapshot.compile(source, SEED, false)
	if compiled.is_empty():
		return "does not compile"
	var snapshot := Snapshot.new()
	var text: PackedStringArray = []
	var patterns := Snapshot.patterns(compiled, true)
	for label: String in patterns:
		var p: CuePattern = patterns[label]
		var normal := Snapshot.controls(compiled, "default")
		var high := Snapshot.controls(compiled, "hi")
		text.append("== %s\n" % label)
		# Small windows, then other params in the same windows, then whole cycles.
		text.append(snapshot.windows_text(p, 32, 0, 48, normal))
		text.append(snapshot.windows_text(p, 32, 40, 16, high))
		text.append(snapshot.windows_text(p, 7, -9, 6, normal))
		text.append(snapshot.windows_text(p, 24, 101, 12, {}))
		for c: int in [0, 1, 3, 5000]:
			text.append(snapshot.query_text(p, CueFrac.make(c), CueFrac.make(c + 1), normal))
		text.append(snapshot.query_text(p, CueFrac.make(-7, 3), CueFrac.make(5, 4), high))
		for i: int in range(0, 9, 2):
			text.append(snapshot.query_text(p, CueFrac.make(i, 8), CueFrac.make(i, 8), normal))
		text.append(snapshot.query_text(p, CueFrac.from_float(1.2345678), CueFrac.from_float(1.2501234), normal))
	return "".join(text).sha256_text().left(16)


## A state caches what it can (CuePattern.cached). Compiled while count_work is
## on, nothing is cached, and both must answer any window alike.
func _test_cache() -> void:
	var sources: Array = CUES.values()
	# Cut too finely for the int64 math to be exact in every window: a cache over
	# coarse parts would answer differently, so there must be none.
	sources.append("state a:\n  s(\"arp:1@0.000001 snare?0.3 kick\")\n")
	sources.append("state a:\n  note(\"eb3@1 [60*0.333333 eb3] c4\").s(\"bass\")\n")
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	var difference := ""
	for source: String in sources:
		var with_cache := Snapshot.compile(source, SEED, false)
		CuePattern.count_work = true
		var without := Snapshot.compile(source, SEED, false)
		CuePattern.count_work = false
		var snapshot := Snapshot.new()
		snapshot.exact = true
		var a := Snapshot.patterns(with_cache, false)
		var b := Snapshot.patterns(without, false)
		for label: String in a:
			var at := CueFrac.zero()
			for i: int in range(40):
				var den: int = [32, 150, 7, 4, 400, 500000][rng.randi_range(0, 5)]
				var end := at.add(CueFrac.make(rng.randi_range(0, maxi(1, den / 8)), den))
				if end.den > 1000000:
					end = CueFrac.from_float(end.to_float())
				var controls := Snapshot.controls(with_cache, "default" if i % 3 > 0 else "hi")
				var got := snapshot.query_text(a[label], at, end, controls)
				if difference == "" and got != snapshot.query_text(b[label], at, end, controls):
					difference = "%s in %s: %s" % [label, source.left(60), got]
				at = end if rng.randf() < 0.85 else CueFrac.make(rng.randi_range(-8, 40), 8)
	check("cached patterns answer like uncached ones", difference == "", difference)
