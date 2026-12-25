extends RefCounted
## What one CuePlayer of the running game was asked to do, kept as a scenario for
## CueRenderer. synth_live_music.gd makes one per player while the editor watches, and calls
## update() on every poll.
##
## The source is the conductor's log, which is short (CueConductor.log_limit): it is copied
## here as it grows. A session starts at the start of the run while the log still has all of it,
## else at a position taken from the player (CuePlayer.get_position_data) while it was watched.

const Resume := preload("../cue/cue_resume.gd")

## The renderer applies the events of a scenario between windows of this many bars.
const WINDOW := 1.0 / 32.0
## A position to start a session from is taken this often, in bars.
const CHECKPOINT_BARS := 8.0
## Events that are kept, and sent to the editor, at most.
const MAX_EVENTS := 20000
## A session longer than this cannot be rendered: CueRenderer.MAX_FRAMES at 44100 Hz, with room
## for the tail.
const MAX_SECONDS := 370.0
const _EPS := 1.0e-9

var events: Array[Dictionary] = []   # {c: cycle of the game's run, k: kind, n: name, v: value}
var checkpoints: Array[Dictionary] = []   # {at: cycle, from: Dictionary, {} for a plain start}

var _log: Array = []          # the conductor's log that is being read: another one is another run
var _seen := 0                # entries of it that were read, the dropped ones counted
var _conductor: CueConductor
var _source := ""
var _cue_path := ""
var _heard := 0.0             # the furthest heard position of the run
var _min_bpm := INF
var _start_bpm := 0.0
var _asked := ""              # state and boundary of the last request that was kept
var _why_late := ""           # why the session does not begin with the run
var _tempo_changed := false
var _rules_off := false
var _tape := false


## Reads what is new. Call it on every poll, whether the player plays or not.
func update(player: CuePlayer) -> void:
	var conductor := player.conductor
	if conductor == null:
		return
	var log: Array = conductor.get_log()
	var playing := player.is_playing()
	var lost := false
	if _conductor != conductor or not is_same(_log, log):
		if not playing:
			return   # loaded and never played: the run that was recorded stays
		# A play() starts the conductor anew; a change of cue brings another conductor.
		var changed := _conductor != null and _conductor != conductor and player._deck.from_cycle > 0.0
		_begin(player)
		if changed:
			_why_late = "The cue changed during the game (change_cue or a saved edit): the session starts there."
	var dropped := conductor.get_log_dropped()
	if _seen < dropped:
		lost = true
		events.clear()
		checkpoints.clear()
		_asked = ""
		_why_late = "The view was not watching when the music was at first: the session starts where it could be taken up."
		_seen = dropped
	for i: int in range(_seen - dropped, log.size()):
		_read(log[i])
	_seen = dropped + log.size()
	if playing:
		_watch(player)
		if checkpoints.is_empty():
			if not lost and _why_late.is_empty() and dropped == 0:
				_checkpoint_at_start(player)
			if checkpoints.is_empty():
				_checkpoint_here(player)
		elif _heard - float(checkpoints.back()["at"]) >= CHECKPOINT_BARS and conductor.busy_until(_heard) < 0.0:
			_checkpoint_here(player)
		_prune()


## {"scenario", "notes", "cue", "bars", "events"}, or {"error"} when there is nothing to save.
func session() -> Dictionary:
	if checkpoints.is_empty():
		return {"error": "Nothing has played yet while this view was watching."}
	var limit := _max_bars()
	var start: Dictionary = checkpoints.back()
	for checkpoint: Dictionary in checkpoints:
		if _heard - float(checkpoint["at"]) <= limit:
			start = checkpoint
			break
	var at: float = start["at"]
	var out: Array = []
	var last := 0.0
	var written: Dictionary = {}   # param name -> the value the replay has
	var in_window: Dictionary = {}   # param name -> index in out, within the window `window`
	var window := -1.0
	var from: Dictionary = (start["from"] as Dictionary).duplicate(true)
	# A position has the params as they are when it is taken, a little ahead of where it starts.
	for event: Dictionary in events:
		if float(event["c"]) > at + _EPS:
			break
		if event["k"] == "set_param":
			written[event["n"]] = event["v"]
	if from.has("params"):
		from["params"].merge(written, true)
	written = (from.get("params", {}) as Dictionary).duplicate()
	var beats := _conductor.beats_per_bar
	for event: Dictionary in events:
		var cycle: float = event["c"]
		# What is at the start of a position is in it already; a run's start is not a position.
		if cycle < at - _EPS:
			continue
		var t := window_of(cycle, at, beats)
		if t != window:
			window = t
			in_window.clear()
		var made := {"at": t, String(event["k"]): String(event["n"])}
		if event["k"] == "set_param":
			made["value"] = event["v"]
			var name: String = event["n"]
			if in_window.has(name):
				out[in_window[name]] = made   # the last value of a window is the one that stays
				written[name] = event["v"]
				continue
			if written.has(name) and written[name] == event["v"]:
				continue
			written[name] = event["v"]
			in_window[name] = out.size()
		out.append(made)
		last = maxf(last, t)
	var bars := maxf(1.0, ceilf(maxf(_heard - at, last + WINDOW) - _EPS))
	var scenario := {"duration_cycles": bars, "events": out}
	if not from.is_empty():
		scenario["from"] = from
	var notes: Array = []
	if not _why_late.is_empty():
		notes.append(_why_late)
	elif at > float(checkpoints[0]["at"]):
		notes.append("The game ran longer than cue_render can render at once: the session is its last part.")
	if at > 0.0:
		notes.append("It starts at bar %d of the game's run." % (floori(at) + 1))
	if bars > limit + 1.0:
		scenario["sample_rate"] = 22050
		notes.append("It is long: the sample rate is 22050 Hz so that cue_render can take it.")
	if _tempo_changed:
		notes.append("The game changed the tempo (set_tempo), which a scenario cannot say: the replay keeps the tempo of its start.")
	if _rules_off:
		notes.append("rules_enabled was off in the game; the replay runs the cue's \"when\" rules.")
	if _tape:
		notes.append("tape_stop() is not part of a scenario: the replay plays on.")
	if _cue_path.is_empty():
		notes.append("The cue was loaded from text: save that text as a .cue file to render it.")
	return {"scenario": scenario, "notes": notes, "cue": _cue_path, "bars": bars, "events": out.size()}


## Where in a scenario that starts at `start` an event of the game's cycle `cycle` goes: the edge of
## a render window from which the same beats and bars lie ahead, so that a switch or a stinger finds
## the same boundary.
static func window_of(cycle: float, start: float, beats: int) -> float:
	var k := floorf((cycle - start) / WINDOW + 1.0e-6)
	var edge := start + k * WINDOW
	var beat := ceilf(edge * beats - 1.0e-6) / beats
	if edge < cycle - 1.0e-7 and beat < cycle - 1.0e-7:
		k += 1.0
	return k * WINDOW


func _begin(player: CuePlayer) -> void:
	_conductor = player.conductor
	_log = _conductor.get_log()
	_source = player._deck.source
	_cue_path = player._deck.path
	_seen = 0
	events.clear()
	checkpoints.clear()
	_heard = 0.0
	_min_bpm = INF
	_start_bpm = 0.0
	_asked = ""
	_why_late = ""
	_tempo_changed = false
	_rules_off = false
	_tape = false


func _read(entry: Dictionary) -> void:
	var cycle := float(entry.get("cycle", 0.0))
	match String(entry.get("type", "")):
		"request":
			# What the cue's own rules asked for happens again by itself.
			if entry.has("when_line"):
				_asked = ""
				return
			var to: String = entry["to"]
			var asked := to if entry.get("cancelled", false) else "%s@%s" % [to, entry.get("t_sw")]
			# A game may ask on every frame for the state it wants.
			if asked != _asked:
				_asked = asked
				events.append({"c": cycle, "k": "set_state", "n": to})
		"stinger":
			events.append({"c": float(entry.get("requested", cycle)), "k": "stinger", "n": entry["name"]})
		"param":
			events.append({"c": cycle, "k": "set_param", "n": entry["name"], "v": float(entry["value"])})
		"switch":
			_asked = ""


func _watch(player: CuePlayer) -> void:
	_heard = maxf(_heard, player.get_heard_cycle())
	var bpm := player.get_tempo()
	if bpm > 0.0:
		_min_bpm = minf(_min_bpm, bpm)
	# set_tempo() is in no log. The tempo of the tempo line is what it changes.
	if _start_bpm > 0.0 and not is_equal_approx(_conductor.file_bpm, _start_bpm):
		_tempo_changed = true
	_rules_off = _rules_off or (not player.rules_enabled and not (_conductor.compiled.get("rules", []) as Array).is_empty())
	_tape = _tape or player._tape_end >= 0


# The whole run is in the log: the session starts where play() did.
func _checkpoint_at_start(player: CuePlayer) -> void:
	var spans: Array = _conductor._spans
	var at: float = player._deck.from_cycle
	if spans.is_empty() or float(spans[0]["at"]) > at + _EPS:
		return
	var span: Dictionary = spans[0]
	var compiled := _conductor.compiled
	var line_bpm := float(compiled["tempo"]["bpm"])
	_start_bpm = _conductor.file_bpm
	var retimed := not is_equal_approx(_start_bpm, line_bpm)
	_tempo_changed = _tempo_changed or retimed
	var plain: bool = at == 0.0 and span["state"] == (compiled["states"] as Dictionary).keys()[0] \
			and not player.override_seed and int(compiled["seed"]) == player._deck.seed and not retimed
	var from: Dictionary = {}
	if not plain:
		var params: Dictionary = {}
		for name: String in compiled["params"]:
			params[name] = float(compiled["params"][name]["default"])
		from = {"state": span["state"], "position": at, "entry": span["at"], "origin": span["origin"],
				"intro_from": span["intro_from"], "params": params, "seed": compiled["seed"]}
		if retimed:
			from["tempo"] = maxf(Resume.MIN_TEMPO_BPM, _start_bpm)
	checkpoints.append({"at": at, "from": from})


func _checkpoint_here(player: CuePlayer) -> void:
	var from := player.get_position_data()
	if from.is_empty():
		return
	from.erase("section")
	var at := maxf(floorf(float(from["position"]) + 1.0e-6), float(from["entry"]))
	if _start_bpm <= 0.0:
		_start_bpm = _conductor.file_bpm
	if checkpoints.is_empty() or at > float(checkpoints.back()["at"]):
		checkpoints.append({"at": at, "from": from})


func _max_bars() -> float:
	var bpm := _min_bpm if is_finite(_min_bpm) else 120.0
	return MAX_SECONDS * bpm / 60.0 / float(_conductor.beats_per_bar)


# Keeps what a session can still be made of.
func _prune() -> void:
	var limit := _max_bars()
	var changed := false
	while checkpoints.size() > 1 and (_heard - float(checkpoints[0]["at"]) > limit + CHECKPOINT_BARS
			or events.size() > MAX_EVENTS and float(events[events.size() - MAX_EVENTS]["c"]) > float(checkpoints[0]["at"])):
		checkpoints.remove_at(0)
		changed = true
	if changed or events.size() > MAX_EVENTS:
		var first: float = checkpoints[0]["at"] if not checkpoints.is_empty() else 0.0
		var i := 0
		while i < events.size() and float(events[i]["c"]) < first - _EPS:
			i += 1
		events = events.slice(maxi(i, events.size() - MAX_EVENTS))
