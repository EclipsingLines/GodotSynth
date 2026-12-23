extends SceneTree
# Intros and outros against a model of the documented rules, over random requests, params,
# stingers, window lengths, tempo changes and stalls (fixed seeds). The model knows nothing of
# the conductor: after every window it must have the same notes on the same frames, the same
# state, pending state and section, and the same log of switches and sections. The runs are in
# meters of 3 to 7 beats, many of them with windows that end on a beat.
# Run: bash tests/verify.sh --no-build tests/test_cue_sections_model.gd

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const SinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")

const SR := 8000
const SEEDS := 40
const TICKS := 400

# Every part has one note on each quarter of a bar, its number telling which part it is.
const CUE := """tempo 240 %d/4
param p 0..1 = 0
state a:
  intro 2:
    note("40*4").s("bass")
  note("41*4").s("bass")
  layer l when p > 0.5 margin 0:
    note("42*4").s("lead")
  outro 1:
    note("43*4").s("bass")
state b:
  note("50*4").s("bass")
  outro 2:
    note("51*4").s("bass")
state c:
  intro 1:
    note("60*4").s("bass")
  note("61*4").s("bass")
  layer l when p > 0.5 margin 0:
    note("62*4").s("lead")
state d:
  note("70*4").s("bass")
transition a -> b on bar
transition b -> a on 3 beats
transition a -> c on now fade 1
transition c -> a on 2 bars sync
transition c -> b on 2 beats fade 2 fill note("90*4").s("lead")
transition b -> b on bar fill note("91*4").s("lead")
transition * -> d on beat skip outro
transition d -> a on now
stinger hit on beat len 1: note("99*4").s("lead")
"""

# state -> [intro bars, outro bars, the first note of each part: intro, body, layer, outro]
const STATES := {
	"a": [2, 1, 40, 41, 42, 43],
	"b": [0, 2, 0, 50, 0, 51],
	"c": [1, 0, 60, 61, 62, 0],
	"d": [0, 0, 0, 70, 0, 0],
}
# "from>to": [quant, fade, fill note, sync, skip outro]
const RULES := {
	"a>b": ["bar", 0, 0, false, false], "b>a": ["3 beats", 0, 0, false, false], "a>c": ["now", 1, 0, false, false],
	"c>a": ["2 bars", 0, 0, true, false], "c>b": ["2 beats", 2, 90, false, false], "b>b": ["bar", 0, 91, false, false],
	"*>d": ["beat", 0, 0, false, true], "d>a": ["now", 0, 0, false, false],
}

# The documented rules, over cycles. A source plays one note on every quarter bar counted from
# its origin, between start and end.
class Model:
	var sources: Array[Dictionary] = []
	var state := "a"
	var section := ""              # "intro", "body" or "outro", of what has been scheduled
	var entered := 0.0             # where the state was entered
	var body := 0.0                # the cycle its lines count from
	var body_at := 0.0             # where they start to play: after the intro
	var outro_at := -1.0           # where its outro began, -1 while it has not
	var pending := {}              # {to, at}: at is the switch, or the outro's start before it begins
	var done := 0.0
	var p := 0.0
	var on := false
	var log: Array = []
	var stinger: Dictionary = {}
	var seen := {}                 # what the runs went through, for the coverage check
	var beats := 4

	# A position that lies on a beat, whichever way it was worked out.
	func on_beat(c: float) -> float:
		return roundf(c * beats) / beats if absf(c * beats - roundf(c * beats)) < 1.0e-6 else c

	func start() -> void:
		_enter("a", 0.0, false, 0.0)
		log.append(["section", "a", "intro", 0.0])

	func count(what: String) -> void:
		seen[what] = seen.get(what, 0) + 1

	func rule(from: String, to: String) -> Array:
		if RULES.has(from + ">" + to):
			return RULES[from + ">" + to]
		return RULES.get("*>" + to, ["bar", 0, 0, false, false])

	func boundary(quant: String) -> float:
		var steps := {"beat": float(beats), "2 beats": beats / 2.0, "3 beats": beats / 3.0, "bar": 1.0, "2 bars": 0.5}
		return done if quant == "now" else on_beat(ceilf(done * steps[quant] - 1.0e-9) / steps[quant])

	func request(to: String) -> void:
		if outro_at >= 0.0:
			# Finished; only where it leads changes.
			if to != pending["to"]:
				pending["to"] = to
				count("changed during an outro")
			return
		if to == state:
			if not pending.is_empty():
				count("taken back")
			pending = {}
			return
		pending = {"to": to, "at": boundary(rule(state, to)[0])}

	func hit() -> void:
		var at := on_beat(ceilf(done * beats - 1.0e-9) / beats)
		if not stinger.is_empty() and stinger["end"] > at:
			stinger["end"] = at
		stinger = {"group": "stingers", "note": 99, "origin": at, "start": at, "end": at + 1.0}
		sources.append(stinger)

	func _source(group: String, note: int, origin: float, start: float, end: float, of: String) -> void:
		sources.append({"group": group, "note": note, "origin": origin, "start": start, "end": end, "of": of})

	func _enter(to: String, at: float, sync: bool, count_from: float) -> void:
		var info: Array = STATES[to]
		state = to
		entered = at
		outro_at = -1.0
		body = count_from if sync else at
		body_at = at
		section = "body"
		if info[0] > 0 and not sync:
			body = on_beat(at + info[0])
			body_at = body
			section = "intro"
			_source(to, info[2], at, at, body, to)
		elif info[0] > 0:
			count("intro skipped by sync")
		_source(to, info[3], body, body_at, INF, to)
		if info[4] > 0:
			_source(to + "#l", info[4], body, body_at, INF, to)

	# Where the pending request's switch is, its outro included.
	func switch_at() -> float:
		if pending.is_empty():
			return INF
		if outro_at >= 0.0 or rule(state, pending["to"])[4]:
			return pending["at"]
		return on_beat(pending["at"] + STATES[state][1])

	func _body_reached(to_c: float) -> void:
		if section == "intro" and outro_at < 0.0 and body_at < to_c \
				and not (not pending.is_empty() and pending["at"] <= body_at):
			section = "body"
			log.append(["section", state, "body", body_at])

	# The notes of one window as [cycle, type, track, note].
	func window(end: float) -> Array:
		var to_c := on_beat(end)
		var was := on
		on = p > 0.5
		# As the layers have done since before intros: in a window long enough to hold the end of an
		# earlier visit's fade and the entry after it, that visit's layer keeps what it had too.
		var reentered: String = pending["to"] if switch_at() < to_c else ""
		var entry := switch_at()
		var lingering: Array = sources.filter(func(s: Dictionary) -> bool:
			return reentered != "" and reentered != state and s.get("of", "") == reentered and s["end"] <= entry)
		_body_reached(to_c)
		if not pending.is_empty() and outro_at < 0.0 and pending["at"] < to_c and switch_at() > pending["at"]:
			var t: float = pending["at"]
			for s: Dictionary in sources:
				if s.get("of", "") == state:
					s["end"] = minf(s["end"], t)
			outro_at = t
			if t < body_at:
				count("left during the intro")
			count("outro")
			pending["at"] = on_beat(t + STATES[state][1])
			_source(state, STATES[state][5], t, t, pending["at"], state)
			section = "outro"
			log.append(["section", state, "outro", t])
			if pending["at"] < to_c:
				count("outro and switch in one window")
		if not pending.is_empty() and pending["at"] < to_c:
			_switch()
			_body_reached(to_c)
		var out: Array = []
		for s: Dictionary in sources:
			var from := maxf(done, s["start"])
			var k := ceili((from - float(s["origin"])) * 4.0 - 1.0e-7)
			while true:
				var at: float = s["origin"] + k / 4.0
				if at >= minf(to_c, s["end"]) - 1.0e-7:
					break
				var group: String = s["group"]
				var muted := group.contains("#") and not on and not (was and s in lingering)
				var instrument := "bass" if s["note"] in [40, 41, 43, 50, 51, 60, 61, 70] else "lead"
				out.append([at, "muted_note" if muted else "note", group + "/" + instrument, s["note"]])
				k += 1
		done = to_c
		return out

	func _switch() -> void:
		var t: float = pending["at"]
		var to: String = pending["to"]
		var r := rule(state, to)
		var old := state
		var old_end: float = t + r[1]
		var left: float = outro_at if outro_at >= 0.0 else t
		# A state left during its intro had not begun to count its body.
		var count_from := body if left > body else entered
		if r[3] and left <= body:
			count("synced from an intro")
		if to == old:
			count("entered anew")
			if r[2] > 0:
				count("the rule to itself")
		for s: Dictionary in sources:
			if s.get("of", "") == old:
				s["end"] = minf(s["end"], old_end)
		for s: Dictionary in sources:
			if s.get("of", "") == to and s["end"] > t:
				s["end"] = t
		pending = {}
		log.append(["switch", old, to, t])
		_enter(to, t, r[3], count_from)
		if r[2] > 0:
			sources.append({"group": "transitions", "note": r[2], "origin": t, "start": t, "end": t + maxf(1.0, r[1])})
		log.append(["section", to, section, t])

var failures: Array[String] = []
var catalog: CueCatalog

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

# Frames of the events, under the tempo map as it is while their window is scheduled.
static func framed(events: Array, transport: SynthTransport) -> Array:
	var out: Array = events.map(func(e: Array) -> String: return "%09d %s %s %d" % [transport.cycle_to_frame(e[0]), e[1], e[2], e[3]])
	out.sort()
	return out

func run_seed(seed_value: int, compiled: Dictionary, scan: Dictionary, seen: Dictionary) -> String:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var transport := SynthTransport.new()
	transport.sample_rate = SR
	transport.reset_tempo(1.0)
	var sink := SinkScript.new()
	var conductor := ConductorScript.new(compiled, catalog, sink, transport.cycle_to_frame, scan)
	conductor.log_limit = 0
	conductor.start()
	var model := Model.new()
	model.beats = compiled["tempo"]["beats"]
	model.start()
	var done := 0.0
	var failure := ""
	# Some runs ask often, so that requests meet intros and outros; some seldom, so that they end.
	var busy := 0.05 + 0.3 * float(seed_value % 4) / 3.0
	for tick: int in TICKS:
		for i: int in 2:
			if rng.randf() < busy:
				var to: String = ["a", "b", "c", "d"][rng.randi() % 4]
				conductor.set_state(to)
				model.request(to)
		if rng.randf() < 0.1:
			var value: float = [0.0, 1.0][rng.randi() % 2]
			conductor.set_param("p", value)
			model.p = value
		if rng.randf() < 0.05:
			conductor.stinger("hit")
			model.hit()
		if rng.randf() < 0.03:
			transport._scheduled_to = done   # the windows here are not from poll_window()
			transport.set_cps([0.5, 1.0, 1.7, 3.0][rng.randi() % 4])
			model.count("tempo change")
		# Lengths of whole beats, added up, end a window on a beat or a hair to the side of it.
		var length: float = [1.0 / 64.0, 1.0 / 16.0, 0.25, 0.3125, 1.0 / model.beats, 1.0 / model.beats, 2.0 / model.beats][rng.randi() % 7]
		if rng.randf() < 0.03:
			length = 2.0 + float(rng.randi() % 400) / 64.0
			model.count("stall")
		var from := sink.events.size()
		var to := done + length
		conductor.process_window(done, to)
		var wanted := framed(model.window(to), transport)
		var got: Array = []
		for e: Dictionary in sink.events.slice(from):
			if e["type"] in ["note", "muted_note"]:
				got.append("%09d %s %s %d" % [e["on_frame"], e["type"], e["track"], int(e["note"])])
		got.sort()
		done = to
		var here := "tick %d, to cycle %f: " % [tick, to]
		if got != wanted:
			failure = here + "notes\n  conductor only %s\n  model only %s" % [
					got.filter(func(e: String) -> bool: return not e in wanted).slice(0, 8),
					wanted.filter(func(e: String) -> bool: return not e in got).slice(0, 8)]
			break
		var pending := conductor.get_pending_state()
		if conductor.get_state() != model.state or pending != model.pending.get("to", "") or conductor.get_section() != model.section:
			failure = here + "the conductor is in %s %s, pending '%s'; the model in %s %s, %s" % [
					conductor.get_state(), conductor.get_section(), pending, model.state, model.section, model.pending]
			break
		var at: float = model.pending.get("at", -1.0)
		if not is_equal_approx(conductor.get_pending_cycle(), at):
			failure = here + "the next change is at %f, the model has %f" % [conductor.get_pending_cycle(), at]
			break
	if failure == "":
		var said: Array = []
		for e: Dictionary in conductor.get_log():
			if e["type"] == "section":
				said.append(["section", e["state"], e["section"], e["cycle"]])
			elif e["type"] == "switch":
				said.append(["switch", e["from"], e["to"], e["cycle"]])
		if said != model.log:
			var i := 0
			while i < mini(said.size(), model.log.size()) and said[i] == model.log[i]:
				i += 1
			failure = "the log differs at entry %d: %s, the model has %s (by %s cycles)" % [i, said.slice(i, i + 3), model.log.slice(i, i + 3),
					[0, 1, 2].map(func(k: int) -> String: return String.num_scientific(float(said[i + k].back()) - float(model.log[i + k].back())) if i + k < mini(said.size(), model.log.size()) else "-")]
	for what: String in model.seen:
		seen[what] = seen.get(what, 0) + model.seen[what]
	transport.free()
	return failure

func _initialize() -> void:
	catalog = CatalogScript.load_default()
	var seen := {}
	var bad: Array[String] = []
	for seed_value: int in SEEDS:
		var beats := 3 + seed_value % 5
		var parsed: Dictionary = ParserScript.parse(CUE % beats)
		var compiled: Dictionary = LibScript.compile(parsed["ast"], 0)
		var failure := run_seed(seed_value, compiled, ScanScript.instruments(parsed["ast"]), seen)
		if failure != "":
			bad.append("seed %d, %d/4, %s" % [seed_value, beats, failure])
		if bad.size() >= 3:
			break
	check("conductor and model agree over %d random runs" % SEEDS, bad.is_empty(), "\n".join(bad))
	var needed := ["outro", "left during the intro", "changed during an outro", "taken back", "entered anew", "the rule to itself",
			"intro skipped by sync", "synced from an intro", "outro and switch in one window", "stall", "tempo change"]
	var rare: Array = needed.filter(func(what: String) -> bool: return seen.get(what, 0) < 10)
	check("the runs went through every case", bad.size() > 0 or rare.is_empty(), "%s: %s" % [rare, seen])
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
