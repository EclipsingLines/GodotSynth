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
## Events that are kept, and sent to the editor, at most. A param makes at most 32 a bar, so ten
## written on every frame at 120 BPM still keep a run as long as can be rendered; and the reply to
## the editor (about 6 MB then) stays within the 8 MB the debugger takes in one message.
const MAX_EVENTS := 60000
## The first position is not waited for longer than this, in bars, for nothing to be under way.
const WAIT_BARS := 16.0
## A session longer than this cannot be rendered: CueRenderer.MAX_FRAMES at 44100 Hz, with room
## for the tail.
const MAX_SECONDS := 370.0
const _EPS := 1.0e-9

var max_events := MAX_EVENTS   # smaller in tests
var events: Array[Dictionary] = []   # {c: cycle of the game's run, k: kind, n: name, v: value}
var checkpoints: Array[Dictionary] = []   # {at: cycle, from: Dictionary, {} for a plain start}

var _log: Array = []          # the conductor's log that is being read: another one is another run
var _seen := 0                # entries of it that were read, the dropped ones counted
var _conductor: CueConductor
var _deck := 0                # instance id of the player's deck: a change of cue brings another
var _cue_path := ""
var _heard := 0.0             # the furthest heard position of the run
var _min_bpm := INF
var _start_bpm := 0.0
var _asked := ""              # state and boundary of the last request that was kept
var _why_late := ""           # why the session does not begin with the run
var _last: Dictionary = {}    # param name -> index in `events` of its last event
var _start_request := ""      # the switch that waited when the run began with play_from()
var _cut_full := false        # a start was dropped because there were too many events
var _cut_long := false        # or because it lies too far back to be rendered
var _waited := -1.0           # where the wait for the first position began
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
		# Another deck is another cue: change_cue(), a saved edit or a load. A play() is not.
		var changed := _deck != 0 and _deck != player._deck.get_instance_id()
		_begin(player)
		if changed:
			_why_late = "The cue changed during the game (change_cue(), change_source(), a saved edit or a load): the session starts there."
	var dropped := conductor.get_log_dropped()
	if _seen < dropped:
		lost = true
		_clear_events()
		checkpoints.clear()
		_why_late = "The view was not watching when the music was at first: the session starts where it could be taken up."
		_seen = dropped
	for i: int in range(_seen - dropped, log.size()):
		_read(log[i])
	_seen = dropped + log.size()
	if playing:
		_watch(player)
		if checkpoints.is_empty():
			# A new version of the cue that takes the old one up part way, with its layers, is
			# only known from a position.
			var resumed: bool = player._deck.start_data.is_empty() and player._deck.from_cycle > 0.0
			if not lost and not resumed and dropped == 0:
				_checkpoint_at_start(player)
			if checkpoints.is_empty():
				# A position inside an outro or a fade does not replay the same: wait a while.
				if _waited < 0.0:
					_waited = _heard
				if conductor.busy_until(_heard) < 0.0 or _heard - _waited >= WAIT_BARS:
					_checkpoint_here(player)
		elif _heard - float(checkpoints.back()["at"]) >= CHECKPOINT_BARS and conductor.busy_until(_heard) < 0.0:
			_checkpoint_here(player)
		_prune(player)


## {"scenario", "notes", "cue", "bars", "events"}, or {"error"} when there is nothing to save.
func session(player: CuePlayer) -> Dictionary:
	# Asked for while still waiting for a quiet place: take this one.
	if checkpoints.is_empty() and player.is_playing() and player.conductor == _conductor:
		_checkpoint_here(player)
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
		if event["k"] == "set_param" and float(event["c"]) <= at + _EPS:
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
		if event["k"] == "stutter":
			# On its own beat, not the window's: the call says where it began.
			out.append({"at": cycle - at, "stutter": event["bars"], "into": event["into"]})
			last = maxf(last, cycle - at)
			continue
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
	if _cut_full:
		notes.append("The game made too many events (params written on every frame) to keep all of them: the session is the last part of the run.")
	elif _cut_long or at > float(checkpoints[0]["at"]):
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
	_deck = player._deck.get_instance_id()
	_cue_path = player._deck.path
	_seen = 0
	_clear_events()
	checkpoints.clear()
	_start_request = ""
	_cut_full = false
	_cut_long = false
	_waited = -1.0
	_heard = 0.0
	_min_bpm = INF
	_start_bpm = 0.0
	_why_late = ""
	_tempo_changed = false
	_rules_off = false
	_tape = false
	var start: Dictionary = player._deck.start_data
	if not start.is_empty() and not (start["to"] as String).is_empty():
		# play_from() asks for the switch that waited. The position says it already, with its
		# bar; asking again in the replay would move it to the next one.
		_start_request = "%s@%s" % [start["to"], maxf(float(start["at"]), float(start["asked"]))]


func _clear_events() -> void:
	events.clear()
	_last.clear()
	_asked = ""


func _read(entry: Dictionary) -> void:
	var cycle := float(entry.get("cycle", 0.0))
	match String(entry.get("type", "")):
		"request":
			# What the cue's own rules asked for happens again by itself.
			if entry.has("when_line"):
				_asked = ""
				return
			var to: String = entry["to"]
			if _start_request == "%s@%s" % [to, cycle]:
				_start_request = ""
				_asked = "%s@%s" % [to, entry.get("t_sw")]
				return
			var asked := to if entry.get("cancelled", false) else "%s@%s" % [to, entry.get("t_sw")]
			# A game may ask on every frame for the state it wants.
			if asked != _asked:
				_asked = asked
				events.append({"c": cycle, "k": "set_state", "n": to})
		"stinger":
			events.append({"c": float(entry.get("requested", cycle)), "k": "stinger", "n": entry["name"]})
		"stutter":
			# A transition's stutter is in the cue and happens again by itself.
			if entry.get("game", false):
				events.append({"c": cycle, "k": "stutter", "n": "", "bars": entry["bars"], "into": entry["into"]})
		"param":
			_read_param(cycle, entry["name"], float(entry["value"]))
		"switch":
			_asked = ""


# Thinned as it is read: one value per param and render window, and only what changes.
func _read_param(cycle: float, name: String, value: float) -> void:
	if _last.has(name):
		var before: Dictionary = events[_last[name]]
		if window_of(float(before["c"]), 0.0, _conductor.beats_per_bar) == window_of(cycle, 0.0, _conductor.beats_per_bar):
			before["c"] = cycle
			before["v"] = value
			return
		if before["v"] == value:
			return
	_last[name] = events.size()
	events.append({"c": cycle, "k": "set_param", "n": name, "v": value})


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


# The whole run is in the log: the session starts where play() or play_from() did.
func _checkpoint_at_start(player: CuePlayer) -> void:
	var compiled := _conductor.compiled
	var start: Dictionary = player._deck.start_data
	var at: float = player._deck.from_cycle
	var line_bpm := float(compiled["tempo"]["bpm"])
	var spans: Array = _conductor._spans
	if start.is_empty() and (spans.is_empty() or float(spans[0]["at"]) > at + _EPS):
		return
	_start_bpm = _conductor.file_bpm
	var retimed := not is_equal_approx(_start_bpm, line_bpm)
	_tempo_changed = _tempo_changed or retimed
	var plain: bool = start.is_empty() and at == 0.0 and spans[0]["state"] == (compiled["states"] as Dictionary).keys()[0] \
			and not player.override_seed and int(compiled["seed"]) == player._deck.seed and not retimed
	var from: Dictionary = {}
	if not plain:
		var seed_value: int = compiled["seed"]
		if not start.is_empty():
			# What play_from() started with, the layers and a waiting switch included.
			from = {"state": start["state"], "position": start["asked"], "entry": start["entry"],
					"origin": start["origin"], "intro_from": start["intro_from"],
					"params": (start["params"] as Dictionary).duplicate(), "layers": (start["layers"] as Array).duplicate()}
			for key: String in ["visit", "timer"]:
				if start.get(key, 0) > 0:
					from[key] = start[key]
			if start["to"] != "":
				from["to"] = start["to"]
				if float(start["switch"]) >= 0.0:
					from["switch"] = start["switch"]
		else:
			var params: Dictionary = {}
			for name: String in compiled["params"]:
				params[name] = float(compiled["params"][name]["default"])
			from = {"state": spans[0]["state"], "position": at, "entry": spans[0]["at"], "origin": spans[0]["origin"],
					"intro_from": spans[0]["intro_from"], "params": params}
		# As CueResume.describe() writes it: JSON does not keep a larger whole number.
		from["seed"] = seed_value if absi(seed_value) <= Resume._EXACT else str(seed_value)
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
func _prune(player: CuePlayer) -> void:
	var limit := _max_bars()
	var changed := false
	while checkpoints.size() > 1 and _heard - float(checkpoints[0]["at"]) > limit + CHECKPOINT_BARS:
		checkpoints.remove_at(0)
		changed = true
		_cut_long = true
	if events.size() > max_events:
		_cut_full = true
		changed = true
		# Down to three quarters, so that this is not done on every poll.
		var oldest := float(events[events.size() - max_events * 3 / 4]["c"])
		while not checkpoints.is_empty() and float(checkpoints[0]["at"]) < oldest:
			checkpoints.remove_at(0)
		if checkpoints.is_empty():
			_checkpoint_here(player)
	if not changed:
		return
	var first: float = checkpoints[0]["at"] if not checkpoints.is_empty() else _heard
	var i := 0
	while i < events.size() and float(events[i]["c"]) < first - _EPS:
		i += 1
	events = events.slice(maxi(i, events.size() - max_events))
	_last.clear()
	for k: int in events.size():
		if events[k]["k"] == "set_param":
			_last[events[k]["n"]] = k
