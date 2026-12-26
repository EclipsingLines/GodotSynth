class_name CueConductor
extends RefCounted
## The cue state machine: initial state, quantized switches, crossfades, fills, layers, intros,
## outros and the "when" and "after" rules that switch by themselves.
## Clock-agnostic.
##
## It drives a CueScheduler and a CueSink, so the live CuePlayer and the offline cue_render share
## the same state logic. Frames are relative to cycle 0, as the scheduler and sink expect; after
## start_at() they are relative to the cycle it started on.

const FADE_SEGMENTS := 16
## A change of gain that would be a step is ramped over at least this many frames where something
## can be sounding: a layer with no fade time, or a switch without fade back to a state that is
## fading.
const DECLICK_FRAMES := 256
## A wind-down ("stop B") shorter than this many frames, about 50 ms, is left out: a plain cut.
const MIN_WIND_FRAMES := 2205
## The part of a wind-down at its end over which the gain goes to nothing.
const WIND_FADE := 0.3
## The playing speed a wind-down ramps to: the least a player takes.
const WIND_SCALE := 0.01
## The longest "stutter", in bars, and the most repeats it has.
const MAX_STUTTER_BARS := 4.0
const MAX_STUTTER_INTO := 64
## A tempo glide is steps of constant tempo, this many to a bar, but at least MIN_GLIDE_STEPS and
## at most MAX_GLIDE_STEPS in all.
const GLIDE_STEPS_PER_BAR := 16
const MIN_GLIDE_STEPS := 4
const MAX_GLIDE_STEPS := 256

var scheduler: CueScheduler            # public: params and controls live here (GS-028)
var beats_per_bar: int = 4
## Entries get_log() keeps at most; past it the oldest quarter is dropped, so a param set every
## frame cannot grow the log for as long as the game runs. 0 keeps everything (offline rendering).
var log_limit: int = 1024
## Off: the cue's "when" and "after" rules switch nothing, and a switch one of them has waiting is
## dropped unless its outro, stop or stutter has begun. Turned on again, "for" and "after" count
## from then.
var rules_enabled: bool = true:
	set(value):
		if value == rules_enabled:
			return
		rules_enabled = value
		_since.fill(INF)
		if value:
			_armed = _scheduled_to
		if not value and not _outro and not _winding and not _stuttering and is_pending_by_rule():
			_drop_pending(_scheduled_to)
var compiled: Dictionary
var has_keys: bool = false             # the cue has a key, in the file or in a state
var catalog: CueCatalog
var sink: CueSink
var cycle_to_frame: Callable
## Changes the tempo from a cycle on, as (cycle: float, cps: float), and reads it at one, as
## (cycle: float) -> float: [method SynthTransport.set_cps_at] and
## [method SynthTransport.get_cps_at]. Only called for a cue with state tempos or a bound tempo.
var set_cps_at: Callable
var cps_at: Callable
## The tempo of the states that have none of their own, in BPM: that of the cue's tempo line,
## until the player is given another.
var file_bpm: float = 120.0

## How close to a beat a position of a cue with sections is taken to be on it, in cycles. Far above
## the rounding of a position after days of play, far below a frame.
const ON_BEAT := 1.0e-9
## Switches whose key and chords can still be asked for, at most. The oldest is dropped.
const KEPT_SPANS := 256
## The random site of the first "after" rule's choice: far from those of patterns and chords.
const AFTER_SITES := 1 << 30

var _tempos: Dictionary = {}           # state -> its own tempo in BPM
var _tempo_bind: Variant = null        # {param, lo, hi} where a param drives the tempo
var _bound_beat: int = -1              # the last beat the bound tempo was read at
var _glide_until: float = 0.0          # where the last tempo glide ends
var _sectioned: bool = false           # the cue has intros or outros
var _on_beats: bool = false            # positions are snapped to beats: it has those, or rules
var _rules: Array = []                 # compiled "when" and "after" rules, in file order
var _sites: PackedInt32Array = []      # per rule: which "after" rule it is, -1 for a "when" rule
var _timed: bool = false               # there is an "after" rule
var _armed: float = 0.0                # no "after" counts from before this: rules were turned on
var _visit: int = 0                    # how many states have been entered before this one
var _holds: Dictionary = {}            # state -> the bars it stays at least
var _since: PackedFloat64Array = []    # per rule: since when its condition has held, INF if not
var _entry: float = 0.0                # where the current state was entered, its intro included
var _switched_in: bool = false         # it was entered by a switch, not by start()
var _spans: Array[Dictionary] = []     # {at, state, origin, intro_from, visit, game} of each state entered
var _ducker: CueDucker                 # null in a cue without "duck"
var _bound_gains: Dictionary = {}      # instrument -> {at, from, to, frames}: its bound gain's last ramp
var _scales: Dictionary = {}           # key text -> CueTheory.parse_scale(text)
var _pairs: Dictionary                 # {group: PackedStringArray} from CueScan; used by binds
var _stinger_src: Dictionary = {}      # name -> id of the last instance
var _bind_last: Dictionary = {}        # "<inst>.<control>" -> last emitted mapped value
var _current: String = ""
var _current_srcs: PackedStringArray = []  # the state's own source and one per layer
var _origin: float = 0.0               # the cycle the current state's patterns count from
var _intro_from: float = 0.0           # where its intro began; _origin without one
var _body_due: bool = false            # its intro is followed by a body not yet recorded
var _outro: bool = false               # the current state's outro has begun
var _outro_from: float = 0.0           # where it began
var _winding: bool = false             # the old state is winding down to the pending switch
var _tape: bool = false                # wind_down() was called: nothing switches any more
var _stuttering: bool = false          # the old state is repeating a slice up to the pending switch
var _envelopes: Dictionary = {}        # state -> Array of {start, end, from, to}: its crossfade gain
var _latch: Dictionary = {}            # layer group -> bool: is the layer on
var _layer_env: Dictionary = {}        # layer group -> {start, end, from, to}: its gain, in cycles
var _moving: Dictionary = {}           # layer groups whose gain has still to be sent
var _layers_started: bool = false
# {to, t_sw, rule, by} or empty; t_sw moves to the outro's end once it begins. "rule" is the
# transition rule, "by" the index of the "when" rule that asked, -1 for the game.
var _pending: Dictionary = {}
var _scheduled_to: float = 0.0
var _live: Array[Dictionary] = []      # {id, state} for old instances that may still be fading
var _ramps: Array[Dictionary] = []     # queued gain entries {group, gain, start, end}
var _log: Array[Dictionary] = []
var _log_dropped: int = 0
var _counter: int = 0
var _started: bool = false

## p_pairs: {group: PackedStringArray} from CueScan.instruments(ast); used by GS-028 (binds). May be {}.
func _init(p_compiled: Dictionary, p_catalog: CueCatalog, p_sink: CueSink, p_cycle_to_frame: Callable, p_pairs: Dictionary = {}) -> void:
	compiled = p_compiled
	catalog = p_catalog
	sink = p_sink
	cycle_to_frame = p_cycle_to_frame
	_pairs = p_pairs
	beats_per_bar = maxi(1, int(compiled["tempo"]["beats"]))
	_sectioned = not (compiled.get("sections", {}) as Dictionary).is_empty()
	_rules = compiled.get("rules", [])
	_holds = compiled.get("holds", {})
	_tempos = compiled.get("tempos", {})
	_tempo_bind = compiled.get("tempo_bind")
	file_bpm = float(compiled["tempo"]["bpm"])
	_on_beats = _sectioned or not _rules.is_empty() or has_tempo_changes()
	_since.resize(_rules.size())
	_since.fill(INF)
	var sites := 0
	for rule: Dictionary in _rules:
		_sites.append(sites if rule.has("after") else -1)
		if rule.has("after"):
			sites += 1
	_timed = sites > 0
	for text: String in (compiled.get("keys", {}) as Dictionary).values():
		if text != "":
			has_keys = true
			_scales[text] = CueTheory.parse_scale(text)
	_make_scheduler()

## Whether the cue changes its own tempo: its states have tempos, or a param drives it.
func has_tempo_changes() -> bool:
	return not _tempos.is_empty() or _tempo_bind != null

## Whether a param drives the tempo.
func has_bound_tempo() -> bool:
	return _tempo_bind != null

## The tempo in BPM that start([param initial]) begins at, a bound one with the params as they
## are by default or as [param params] has them.
func start_bpm(initial: String = "", params: Dictionary = {}) -> float:
	if _tempo_bind != null:
		var name: String = _tempo_bind["param"]
		var p: Dictionary = compiled["params"].get(name, {})
		return _bound_bpm(clampf(float(params.get(name, p.get("default", 0.0))),
				float(p.get("lo", 0.0)), float(p.get("hi", 1.0))))
	var states: Dictionary = compiled["states"]
	if states.is_empty():
		return file_bpm
	return float(_tempos.get(initial if states.has(initial) else String(states.keys()[0]), file_bpm))

## Resets all runtime state and starts `initial` (empty or unknown: the first state) at cycle 0.
func start(initial: String = "") -> void:
	_reset()
	var states: Dictionary = compiled["states"]
	if states.is_empty():
		push_error("CueConductor: no states to start")
		return
	_current = initial if states.has(initial) else String(states.keys()[0])
	if has_tempo_changes() and set_cps_at.is_valid():
		set_cps_at.call(0.0, _cps(start_bpm(_current)))
	_add_state(_current, 0.0, false)
	_note_span(0.0)
	_record_section(0.0, "intro" if _body_due else "body")
	_started = true

## Like [method start], part way through: as if `p["state"]` had been playing since the cycle
## `p["entry"]`, from the cycle `p["at"]` on. p is what CueResume.read() returns. The state's
## patterns count from "origin" (its intro from "intro_from"), so that random choices and all
## that depends on the cycle are as they were. Crossfades and glides are over. "params" are set,
## "layers" are the layer groups that were on, and "to" is the state a switch was waiting for
## ("" none), asked for at the cycle "asked" and due at "switch" (below "asked": worked out anew).
## cycle_to_frame has to give 0 for "at".
func start_at(p: Dictionary) -> void:
	_reset()
	var at: float = p["at"]
	_current = p["state"]
	var params: Dictionary = p["params"]
	for name: String in params:
		scheduler.controls["params"][name] = params[name]
	for group: String in p["layers"]:
		_latch[group] = true
	if has_tempo_changes() and set_cps_at.is_valid():
		set_cps_at.call(at, _cps(start_bpm(_current, params)))
	_scheduled_to = at
	_entry = _on_beat(p["entry"])
	_switched_in = _entry > 0.0
	_visit = int(p.get("visit", 0))
	_armed = float(p.get("timer", 0.0))
	_add_held_state(_current, _on_beat(p["intro_from"]), _on_beat(p["origin"]), at)
	_note_span(_entry)
	for name: String in params:
		_record({"type": "param", "cycle": at, "name": name, "value": params[name]})
	_record_section(at, "intro" if _body_due else "body")
	_started = true
	if p["to"] != "":
		var due: float = p["switch"]
		_request(p["to"], maxf(at, p["asked"]), -1, _on_beat(due) if due >= float(p["asked"]) - ON_BEAT else -1.0)

func _reset() -> void:
	_current = ""
	_current_srcs = PackedStringArray()
	_origin = 0.0
	_intro_from = 0.0
	_body_due = false
	_outro = false
	_outro_from = 0.0
	_winding = false
	_tape = false
	_stuttering = false
	_envelopes = {}
	_latch = {}
	_layer_env = {}
	_moving = {}
	_layers_started = false
	_pending = {}
	_since.fill(INF)
	_entry = 0.0
	_switched_in = false
	_armed = 0.0
	_visit = 0
	_scheduled_to = 0.0
	_live = []
	_ramps = []
	_stinger_src = {}
	_bind_last = {}
	_bound_gains = {}
	_log = []
	_log_dropped = 0
	_counter = 0
	_started = false
	_spans = []
	_bound_beat = -1
	_glide_until = 0.0
	_make_scheduler()

func is_started() -> bool:
	return _started

## Requests a switch to `name` on its quantized boundary. False when not started or unknown.
func set_state(name: String) -> bool:
	if not _started:
		push_warning("CueConductor: set_state before start")
		return false
	var states: Dictionary = compiled["states"]
	if not states.has(name):
		push_warning("CueConductor: unknown state '%s'" % name)
		return false
	# What a "when" rule has waiting becomes the game's: no rule drops it any more.
	if is_pending_by_rule() and name == _pending["to"]:
		_pending["by"] = -1
		return true
	# The game asks to be where the music is scheduled to be: what a rule did there is its own now.
	if name == _current:
		_spans.back()["game"] = true
	# An outro that has begun is finished: a request then only changes where it leads, which may
	# be back into the same state. Its boundary is the outro's end, so the rule's quant is moot.
	# So are a wind-down and a stutter.
	if _outro or _winding or _stuttering:
		if name == _pending["to"]:
			return true
	elif name == _current:
		if not _pending.is_empty():
			_pending = {}
			_record({"type": "request", "cycle": _scheduled_to, "from": _current, "to": name, "cancelled": true})
		return true
	_request(name, _scheduled_to, -1)
	return true

# Makes `name` the pending state, as asked at cycle `at` by the "when" rule `by`, -1 for the game.
func _request(name: String, at: float, by: int, due: float = -1.0) -> void:
	var rule := _find_rule(_current, name)
	var t_sw: float = _pending["t_sw"] if _outro or _winding or _stuttering else _on_beat(CueScheduler.next_boundary(at, rule["quant"], beats_per_bar))
	if due >= 0.0:
		t_sw = due
	_pending = {"to": name, "t_sw": t_sw, "rule": rule, "by": by}
	var entry := {
		"type": "request",
		"cycle": at,
		"from": _current,
		"to": name,
		"t_sw": t_sw,
		"quant": rule["quant"],
		"fade": float(rule["fade"]),
		"has_fill": rule["fill"] != null,
		"sync": rule.get("sync", false),
		"cancelled": false,
	}
	if by >= 0:
		entry["when_line"] = int(_rules[by]["line"])   # of an "after" rule too
	_record(entry)

# Takes back a waiting switch of a "when" rule.
func _drop_pending(at: float) -> void:
	var line := int(_rules[_pending["by"]]["line"])
	_pending = {}
	_record({"type": "request", "cycle": at, "from": _current, "to": _current, "cancelled": true, "when_line": line})

## Whether the pending switch was asked for by a rule of the cue ("when" or "after"), not by
## set_state().
func is_pending_by_rule() -> bool:
	return not _pending.is_empty() and int(_pending["by"]) >= 0

## Where what is under way at [param at] ends, -1 if nothing is: a switch that waits or was made
## there, a crossfade, a layer's fade or a tempo glide. A conductor that takes the state up there
## with [method start_at] would cut it short. For a switch it is a beat after it, so that the next
## boundary lies past it.
func busy_until(at: float) -> float:
	var until := -1.0
	if not _pending.is_empty():
		until = maxf(at, float(_pending["t_sw"])) + 1.0 / beats_per_bar
	elif _entry > at - ON_BEAT:
		until = _entry + 1.0 / beats_per_bar
	for envelope: Array in _envelopes.values():
		for segment: Dictionary in envelope:
			if float(segment["end"]) > at + ON_BEAT and segment["from"] != segment["to"]:
				until = maxf(until, float(segment["end"]))
	for fade: Dictionary in _layer_env.values():
		if float(fade["end"]) > at + ON_BEAT and fade["from"] != fade["to"]:
			until = maxf(until, float(fade["end"]))
	# A bound tempo glides on every beat and is read anew by whoever takes over.
	if not has_bound_tempo() and _glide_until > at + ON_BEAT:
		until = maxf(until, _glide_until)
	return until

## The tempo at [param at] in cycles per second where it is not the one the state has, as after
## set_tempo() in a state with its own, else 0.
func set_tempo_at(at: float) -> float:
	if not has_tempo_changes() or has_bound_tempo() or not cps_at.is_valid() or _glide_until > at + ON_BEAT:
		return 0.0
	var cps: float = cps_at.call(at)
	return 0.0 if is_equal_approx(cps, _cps(float(_tempos.get(_current, file_bpm)))) else cps

## Takes over since when the conditions of the "when" rules have held in [param other], a conductor
## of another version of this cue, [param shift] cycles off. Only for rules that are still in place.
func take_rule_times(other: CueConductor, shift: float) -> void:
	if other._rules.size() != _rules.size():
		return
	for i in _rules.size():
		if _sites[i] >= 0 or other._sites[i] >= 0:
			continue
		if other._rules[i]["to"] == _rules[i]["to"] and other._rules[i]["for"] == _rules[i]["for"]:
			_since[i] = other._since[i] + shift

## The state that is playing now (the old one until a pending switch is applied, so also during
## its outro).
func get_state() -> String:
	return _current

func get_pending_state() -> String:
	if _pending.is_empty():
		return ""
	return String(_pending["to"])

## Which part of the current state is scheduled: "intro", "body" or "outro". "" before start.
func get_section() -> String:
	if not _started:
		return ""
	if _outro:
		return "outro"
	return "intro" if _intro_from < _origin and _scheduled_to <= _origin else "body"

## Where the pending request next changes the music, -1.0 when none: where the current state's
## outro begins if it has one to play, and once that has begun, where the new state enters.
func get_pending_cycle() -> float:
	if _pending.is_empty():
		return -1.0
	return float(_pending["t_sw"])

## End of the last processed window.
func get_scheduled_to() -> float:
	return _scheduled_to

func process_window(from_c: float, to_c: float) -> void:
	from_c = _on_beat(from_c)
	to_c = _on_beat(to_c)
	if to_c <= from_c:
		return
	# With rules, the window is cut wherever they have to be looked at again, so that what they do
	# does not depend on how long the windows are. Binds glide over the whole window.
	var at := from_c
	var window_end := to_c
	while at < window_end:
		var cut := window_end
		if not _rules.is_empty() and rules_enabled and _started and not _tape:
			cut = minf(cut, _apply_rules(at))
		# The tempo changes inside a window only where the window is cut: what is turned into frames
		# before a change then does not depend on how long the windows are.
		if has_tempo_changes() and _started:
			cut = minf(cut, _tempo_cut(at))
		# Where the wind-down or the stutter before the switch begins: the window ends there, so
		# that it starts on the same note however long the windows are.
		var lead_at := _lead_cycle()
		if lead_at > at + ON_BEAT:
			cut = minf(cut, lead_at)
		var live: Array[Dictionary] = []
		for entry in _live:
			if scheduler.has_source(String(entry["id"])):
				live.append(entry)
		_live = live
		# Before the switch: what enters in this window is still to come, and is set, not faded.
		_update_layers(at, cut)
		_reach_body(cut)
		if not _outro and not _pending.is_empty() and float(_pending["t_sw"]) < cut and _outro_bars() > 0:
			_start_outro()
		if lead_at <= at + ON_BEAT and (_outro or _outro_bars() == 0):
			if _wind_bars() > 0.0:
				_start_wind(at)
			else:
				_start_stutter(at)
		# A long window can hold the outro, the switch at its end and the intro after it.
		if not _pending.is_empty() and float(_pending["t_sw"]) < cut:
			_apply_switch()
			if _timed and rules_enabled and not _tape:
				cut = _enter_timed(cut)
			_reach_body(cut)
		_emit_ramps(cut)
		_emit_layers(at, cut)
		if at == from_c:
			_emit_binds(from_c, window_end)
		scheduler.process_window(at, cut)
		if _ducker != null:
			_ducker.advance(int(cycle_to_frame.call(cut)))
		_scheduled_to = cut
		at = cut

func _cps(bpm: float) -> float:
	return bpm / 60.0 / float(beats_per_bar)

func _bound_bpm(value: float) -> float:
	var p: Dictionary = compiled["params"].get(_tempo_bind["param"], {})
	var pmin := float(p.get("lo", 0.0))
	var pmax := float(p.get("hi", 1.0))
	var t := 0.0 if pmax == pmin else (value - pmin) / (pmax - pmin)
	return lerpf(float(_tempo_bind["lo"]), float(_tempo_bind["hi"]), t)

# Where the window has to end, at or after `at`, for the tempo: the next beat where a param
# drives it, else where the pending switch brings the next state in. On a beat, the bound tempo
# is read and glided to over that beat.
func _tempo_cut(at: float) -> float:
	if _tempo_bind == null:
		if _pending.is_empty():
			return INF
		var entry := float(_pending["t_sw"])
		if not _outro:
			entry = _on_beat(entry + _outro_bars())
		return entry if entry > at + ON_BEAT else INF
	var beat := floori((at + ON_BEAT) * beats_per_bar)
	if beat > _bound_beat and absf(at - float(beat) / beats_per_bar) <= ON_BEAT and set_cps_at.is_valid():
		var value := float(scheduler.controls["params"].get(_tempo_bind["param"], 0.0))
		var target := _cps(_bound_bpm(value))
		if _bound_beat < 0:
			set_cps_at.call(at, target)   # the first value counts at once
		else:
			_glide(at, 1.0 / beats_per_bar, target)
		_bound_beat = beat
	return float(beat + 1) / beats_per_bar

# From the tempo there is at `from_c` to `target` over `length` cycles, linear in BPM. A glide
# that was under way there is replaced.
func _glide(from_c: float, length: float, target: float) -> void:
	var from: float = cps_at.call(from_c)
	if length <= 0.0 or is_equal_approx(from, target):
		set_cps_at.call(from_c, target)
		_glide_until = from_c
		return
	_glide_until = from_c + length
	var steps := clampi(ceili(length * GLIDE_STEPS_PER_BAR - ON_BEAT), MIN_GLIDE_STEPS, MAX_GLIDE_STEPS)
	for i in steps:
		# The tempo in the middle of the step, so that the glide takes as long as a smooth one.
		set_cps_at.call(from_c + length * float(i) / float(steps), lerpf(from, target, (float(i) + 0.5) / float(steps)))
	# On the beat where it ends on one: a rounding step past it, that beat would read the last step.
	set_cps_at.call(_on_beat(from_c + length), target)

# Looks at the rules at cycle `at` and returns the next cycle at which to look again, INF if
# nothing is coming.
func _apply_rules(at: float) -> float:
	var params: Dictionary = scheduler.controls["params"]
	for i in range(_rules.size()):
		var rule: Dictionary = _rules[i]
		if _sites[i] >= 0:
			if _since[i] == INF:
				_since[i] = at   # no condition: it always holds
			continue
		var value := float(params.get(rule["param"], 0.0))
		if not (value > float(rule["threshold"]) if rule["above"] else value < float(rule["threshold"])):
			_since[i] = INF
		elif _since[i] == INF:
			_since[i] = at
	var next := INF
	# An outro that has begun is finished, and what the game asked for is left to happen.
	if not _outro and not _winding and not _stuttering and (_pending.is_empty() or is_pending_by_rule()):
		if not _pending.is_empty() and _since[_pending["by"]] == INF:
			_drop_pending(at)
		for i in range(_rules.size()):
			var rule: Dictionary = _rules[i]
			if _since[i] == INF or (rule["from"] != "*" and rule["from"] != _current):
				continue
			var due := _due(i)
			var to: String
			var switch_at := -1.0
			if _sites[i] >= 0:
				to = _choice(i)
				switch_at = _switch_cycle(to, due)
				# A "stop" or "stutter" runs before the switch, so it has to be asked for that early.
				var lead := _lead_of(to)
				if lead > 0.0:
					due = minf(due, maxf(_entry, _on_beat(switch_at - lead)))
			else:
				to = rule["to"]
			if due > at + ON_BEAT:
				next = minf(next, due)
				continue
			# The first rule that applies decides, to stay included.
			if to == _current:
				if not _pending.is_empty():
					_drop_pending(at)
			elif _pending.is_empty() or _pending["to"] != to:
				_request(to, at, i, switch_at if switch_at >= at - ON_BEAT else -1.0)
			else:
				_pending["by"] = i
			break
	if not _pending.is_empty():
		# The rules of the state that comes are first due a beat after it is entered.
		var entry := float(_pending["t_sw"])
		if not _outro:
			entry = _on_beat(entry + _outro_bars())
		var first := _on_beat(entry + 1.0 / beats_per_bar)
		if first > at + ON_BEAT:
			next = minf(next, first)
	return next

# The cycle from which rule `i`, whose condition holds, applies to the current state. For an
# "after" rule, the cycle where its time is up.
func _due(i: int) -> float:
	var due: float
	if _sites[i] >= 0:
		due = maxf(_entry, _armed) + float(_rules[i]["after"])
	else:
		due = maxf(_since[i], _entry) + float(_rules[i]["for"])
	due = maxf(due, _entry + float(_holds.get(_current, 0.0)))
	# No state is left at the very place it was switched to, so that two rules whose conditions
	# both hold take turns instead of switching without end.
	if _switched_in:
		due = maxf(due, _entry + 1.0 / beats_per_bar)
	return _on_beat(due)

# Where the "after" rule `i` leads on this visit of its state. Drawn from the seed, the rule and the
# number of the visit alone, so that the same history takes the same way whatever the windows.
func _choice(i: int) -> String:
	var targets: Array = _rules[i]["targets"]
	if targets.size() == 1:
		return targets[0]["to"]
	var total := 0.0
	for target: Dictionary in targets:
		total += float(target["weight"])
	var left := CueSignals.hash01(int(compiled["seed"]), AFTER_SITES + _sites[i], CueFrac.make(_visit)) * total
	for target: Dictionary in targets:
		left -= float(target["weight"])
		if left < 0.0:
			return target["to"]
	return targets.back()["to"]

# Where a switch to `to`, asked for at `due`, would happen.
func _switch_cycle(to: String, due: float) -> float:
	return _on_beat(CueScheduler.next_boundary(due, _find_rule(_current, to)["quant"], beats_per_bar))

# How long before the switch to `to` its "stop" or "stutter" has to be known. 0 where an outro comes
# first: the gesture never begins before that.
func _lead_of(to: String) -> float:
	var rule := _find_rule(_current, to)
	if not rule.get("skip_outro", false) and int(_section(_current, "outro").get("bars", 0)) > 0:
		return 0.0
	return float(rule.get("stop", 0.0)) + float(rule.get("stutter", 0.0))

# The first place where an "after" rule that has still to ask would change the music: its switch, or
# where the "stop" or "stutter" before it begins. INF without one. Not before what is scheduled.
func _timed_change() -> float:
	if _tape or _outro or _winding or _stuttering or not (_pending.is_empty() or is_pending_by_rule()):
		return INF
	# A rule that waits for its quant gives way only to those above it.
	var end: int = _rules.size() if _pending.is_empty() else int(_pending["by"])
	var first := INF
	for i in range(end):
		if _sites[i] < 0 or _rules[i]["from"] != _current:
			continue
		var to := _choice(i)
		var at := _switch_cycle(to, _due(i))
		# One that is past has been blocked by a rule above it.
		if at < _scheduled_to - ON_BEAT or to == get_pending_state():
			continue
		var lead := _lead_of(to)
		if lead > 0.0:
			at = maxf(_entry, _on_beat(at - lead))
		first = minf(first, maxf(at, _scheduled_to))
	return first

# A state has just been entered within a window that ends at `cut`: looks at the rules for it, as
# its "after" rule may be due, or its "stop" or "stutter" begin, right away or before `cut`. Returns
# where the window has to end.
func _enter_timed(cut: float) -> float:
	var next := minf(cut, _apply_rules(_entry))
	if _pending.is_empty():
		return next
	var lead_at := _lead_cycle()
	if lead_at <= _entry + ON_BEAT and _outro_bars() == 0:
		if _wind_bars() > 0.0:
			_start_wind(_entry)
		else:
			_start_stutter(_entry)
	elif lead_at > _entry + ON_BEAT:
		next = minf(next, lead_at)
	var due := float(_pending["t_sw"])
	return minf(next, due) if due > _entry + ON_BEAT else next

## The cycle the "after" rules count from where that is later than where the state was entered:
## rules_enabled was turned on there.
func get_timer_from() -> float:
	return _armed

## The most recent entries, oldest first. See log_limit.
func get_log() -> Array[Dictionary]:
	return _log

## The key in effect at a cycle, as written in the cue, "" without one. A switch counts from the
## cycle it is scheduled for, a pending one included. Before the oldest switch still known, its key.
func key_at(cycle: float) -> String:
	return (compiled.get("keys", {}) as Dictionary).get(_span_at(cycle).get("state", ""), "")

## The key play() would start in: that of `initial`, or of the first state.
func start_key(initial: String = "") -> String:
	var states: Dictionary = compiled["states"]
	if states.is_empty():
		return ""
	var state := initial if states.has(initial) else String(states.keys()[0])
	return (compiled.get("keys", {}) as Dictionary).get(state, "")

## CueTheory.parse_scale() of a key of this cue, {} for any other text.
func scale_of(text: String) -> Dictionary:
	return _scales.get(text, {})

## The degree of the key the chord at a cycle is built on, or null where the state has no chords,
## or has a rest. The chords count with the lines of the part that plays: from the start of an
## intro, again from the start of the body, and on through an outro.
func chord_degree_at(cycle: float) -> Variant:
	var chord: Variant = _chord_value_at(cycle)
	return null if chord == null else chord[0]

## The colour (CueTheory.CHORD_COLOURS) of that chord, "" for a plain triad or without a chord.
func chord_colour_at(cycle: float) -> String:
	var chord: Variant = _chord_value_at(cycle)
	return "" if chord == null else chord[1]

# The chord at a cycle as [degree, colour], or null.
func _chord_value_at(cycle: float) -> Variant:
	var span := _span_at(cycle)
	var pattern: CuePattern = (compiled.get("chords", {}) as Dictionary).get(span.get("state", ""))
	if pattern == null:
		return null
	var origin: float = span["origin"] if cycle + ON_BEAT >= float(span["origin"]) else span["intro_from"]
	var at := cycle - origin + ON_BEAT
	var k := floori(at)
	for hap: CueHap in pattern.query_arc(CueFrac.new(k), CueFrac.new(k + 1)):
		if hap.part.begin.to_float() <= at and at < hap.part.end.to_float():
			return hap.value
	return null

## What chord() in a stinger reads: [degree, parsed key, colour] of the chord at a cycle, as
## [method chord_degree_at], [method key_at] and [method chord_colour_at] have them, [] where there
## is no chord or no key.
func chord_at(cycle: float) -> Array:
	var chord: Variant = _chord_value_at(cycle)
	var scale := scale_of(key_at(cycle))
	if chord == null or scale.is_empty():
		return []
	return [chord[0], scale, chord[1]]

func _note_span(at: float, game: bool = false) -> void:
	_spans.append({"at": at, "state": _current, "origin": _origin, "intro_from": _intro_from, "visit": _visit,
			"game": game})
	if _spans.size() > KEPT_SPANS:
		_spans.pop_front()

# The state entered last at or before `cycle`, or the pending one where its switch is due by then.
func _span_at(cycle: float) -> Dictionary:
	if _spans.is_empty():
		return {}
	var at := cycle + ON_BEAT
	if not _pending.is_empty():
		# The switch waits for the end of an outro that has still to begin.
		var entry := float(_pending["t_sw"])
		if not _outro:
			entry = _on_beat(entry + _outro_bars())
		if at >= entry:
			return _pending_span(entry)
	for i in range(_spans.size() - 1, -1, -1):
		if at >= float(_spans[i]["at"]):
			return _spans[i]
	return _spans[0]

# What _apply_switch() will note: the counts as _add_state() will set them.
func _pending_span(entry: float) -> Dictionary:
	var to: String = _pending["to"]
	var origin := 0.0
	var intro_from := 0.0
	if (_pending["rule"] as Dictionary).get("sync", false):
		var left_at := _outro_from if _outro else float(_pending["t_sw"])
		origin = _origin if left_at > _origin else _intro_from
		intro_from = origin
	else:
		origin = _on_beat(entry + int(_section(to, "intro").get("bars", 0)))
		intro_from = entry
	return {"at": entry, "state": to, "origin": origin, "intro_from": intro_from}

## Entries dropped from the front of get_log() since start(): entry i there is number
## get_log_dropped() + i of all that were recorded.
func get_log_dropped() -> int:
	return _log_dropped

func _record(entry: Dictionary) -> void:
	_log.append(entry)
	if log_limit <= 0 or _log.size() <= log_limit:
		return
	var cut := _log.size() - (log_limit - log_limit / 4)
	for i in range(_log.size() - cut):
		_log[i] = _log[i + cut]   # in place: callers may hold the array
	_log.resize(_log.size() - cut)
	_log_dropped += cut

## Plays `name` from its next quantized boundary, layered over the current state. A retrigger
## ends the previous instance at the new start. False when not started or unknown.
func stinger(name: String) -> bool:
	if not _started or not compiled["stingers"].has(name):
		push_warning("CueConductor: unknown stinger '%s'" % name)
		return false
	var st: Dictionary = compiled["stingers"][name]
	var t0 := _on_beat(CueScheduler.next_boundary(_scheduled_to, st["quant"], beats_per_bar))
	var id := _new_id("stinger", name)
	if _stinger_src.has(name):
		var prev: Dictionary = scheduler.get_source(_stinger_src[name])
		if not prev.is_empty() and float(prev["end"]) > t0:
			scheduler.set_source_end(_stinger_src[name], t0)
	scheduler.add_source(id, "stingers", st["pattern"], t0, t0, _on_beat(t0 + float(st["len"])))
	_stinger_src[name] = id
	_record({"type": "stinger", "cycle": t0, "name": name, "requested": _scheduled_to})
	return true

## Sets a game param, clamped into its declared range. False when not started, unknown or
## not finite.
func set_param(name: String, value: float) -> bool:
	if not _started or not compiled["params"].has(name):
		push_warning("CueConductor: unknown param '%s'" % name)
		return false
	if not is_finite(value):
		push_warning("CueConductor: param '%s' needs a finite value, got %f" % [name, value])
		return false
	var p: Dictionary = compiled["params"][name]
	var v := clampf(value, float(p["lo"]), float(p["hi"]))
	scheduler.controls["params"][name] = v
	_record({"type": "param", "cycle": _scheduled_to, "name": name, "value": v})
	return true

func get_param(name: String) -> float:
	var params: Dictionary = scheduler.controls["params"]
	if not params.has(name):
		push_warning("CueConductor: unknown param '%s'" % name)
		return 0.0
	return float(params[name])

func _make_scheduler() -> void:
	scheduler = CueScheduler.new(catalog, sink, cycle_to_frame)
	var defaults: Dictionary = {}
	var params: Dictionary = compiled["params"]
	for name: String in params:
		defaults[name] = float(params[name]["default"])
	scheduler.controls = {"params": defaults, "read": {}, "chord": chord_at}
	scheduler.skip_empty_spans = _on_beats
	_ducker = null
	if not (compiled.get("ducks", []) as Array).is_empty():
		_ducker = CueDucker.new(compiled["ducks"], _pairs, catalog, sink)
		scheduler.on_hits = _duck_hits

# A position worked out in one way can differ in the last bit from the same one worked out another
# way: in 3/4, 2/3 + 1 is not 5/3. A cue with sections or rules takes every position that lies on a beat as
# the same number, window edges too, so that they compare as equal. A cue without either is left
# as it is, and its events with it.
func _on_beat(c: float) -> float:
	if not _on_beats:
		return c
	var beat := roundf(c * beats_per_bar) / beats_per_bar
	return beat if absf(c - beat) < ON_BEAT else c

func _new_id(prefix: String, name: String) -> String:
	var id := "%s:%s:%d" % [prefix, name, _counter]
	_counter += 1
	return id

func _find_rule(from: String, to: String) -> Dictionary:
	var rule := CueLib.find_rule(compiled["transitions"], from, to)
	if not rule.is_empty():
		return rule
	return {"quant": {"kind": "bar", "count": 1}, "fade": 0.0, "fill": null}

# {bars, pattern} of a state's "intro" or "outro", or {}.
func _section(state: String, kind: String) -> Dictionary:
	return (compiled.get("sections", {}) as Dictionary).get(state, {}).get(kind, {})

# How long the outro is that the pending request plays first.
func _outro_bars() -> int:
	if (_pending["rule"] as Dictionary).get("skip_outro", false):
		return 0
	return int(_section(_current, "outro").get("bars", 0))

# The log names sections only for a cue that has them.
func _record_section(cycle: float, section: String) -> void:
	if not (compiled.get("sections", {}) as Dictionary).is_empty():
		_record({"type": "section", "cycle": cycle, "state": _current, "section": section})

# Records the start of the body after an intro, unless the state is left before it.
func _reach_body(to_c: float) -> void:
	if not _body_due or _outro or _origin >= to_c \
			or not _pending.is_empty() and float(_pending["t_sw"]) <= _origin:
		return
	_body_due = false
	_record_section(_origin, "body")

# The body and its layers stop where the switch would have been, the outro plays, and the switch
# waits for its end. Gains are left as they are.
func _start_outro() -> void:
	var t := float(_pending["t_sw"])
	var outro := _section(_current, "outro")
	for id: String in _current_srcs:
		scheduler.limit_source(id, t)
		scheduler.end_stutter(id, t)
		_live.append({"id": id, "state": _current})
	var bars := int(outro["bars"])
	_current_srcs = PackedStringArray([_new_id("outro", _current)])
	var end := _on_beat(t + bars)
	scheduler.add_source(_current_srcs[0], _current, outro["pattern"], t, t, end)
	scheduler.set_count(_current_srcs[0], _intro_from, _origin)
	_outro = true
	_outro_from = t
	_pending["t_sw"] = end
	_record_section(t, "outro")

# How long the current state winds down before the pending switch, in cycles; 0 without one.
func _wind_bars() -> float:
	if _pending.is_empty():
		return 0.0
	return float((_pending["rule"] as Dictionary).get("stop", 0.0))

# Where the pending switch's "stop" or "stutter" begins, in cycles; INF without one, or when it
# has begun. It never begins before the outro.
func _lead_cycle() -> float:
	var lead := _wind_bars() + _stutter_bars()   # a transition has one of the two
	if lead <= 0.0 or _winding or _stuttering or _tape:
		return INF
	var entry := float(_pending["t_sw"])
	if not _outro:
		entry = _on_beat(entry + _outro_bars())
	var at := entry - lead
	if _outro:
		at = maxf(at, _outro_from)
	elif _outro_bars() > 0:
		at = maxf(at, float(_pending["t_sw"]))
	return at

# How long the current state repeats a slice before the pending switch, in cycles; 0 without one.
func _stutter_bars() -> float:
	if _pending.is_empty():
		return 0.0
	return float((_pending["rule"] as Dictionary).get("stutter", 0.0))

## The repeats of a stutter of [param bars] bars that names no number: slices of an eighth of a
## bar, at least 2.
static func default_into(bars: float) -> int:
	return clampi(roundi(bars * 8.0), 2, MAX_STUTTER_INTO)

# The current state repeats a slice from here to the pending switch. The slices are counted back
# from the switch, so that they keep their length and their place on the grid where the switch was
# asked for late: there are fewer of them then, and with less than two left nothing happens.
func _start_stutter(at: float) -> void:
	var end := float(_pending["t_sw"])
	var rule: Dictionary = _pending["rule"]
	var bars := _stutter_bars()
	var into := int(rule.get("into", 0))
	if into <= 0:
		into = default_into(bars)
	var slice := bars / float(into)
	var count := mini(into, floori((end - at) / slice + 1.0e-6))
	if count < 2:
		return
	_stuttering = true
	var start := _on_beat(end - slice * count)
	for id: String in _current_srcs:
		scheduler.stutter_source(id, start, slice, end)
	_record({"type": "stutter", "cycle": start, "state": _current, "bars": slice * count,
			"into": count, "until": end})

## The first beat at or after [param at], where a stutter() asked for there begins.
func next_beat(at: float) -> float:
	return ceilf(at * beats_per_bar - 1.0e-6) / beats_per_bar

## Repeats a slice of all that plays, as CuePlayer.stutter() does: from the next beat that is at or
## after [param from] and not yet scheduled, for [param bars] bars, the first [param into]th of that
## span over and over (0: slices of an eighth of a bar). Then the music goes on where it would have
## been. Stingers play on. What the cue brings in during it, as a switch does, plays as ever, and a
## second call replaces what is left of the first. False before start(), during a wind-down, or
## with [param bars] outside (0, 4] or [param into] that is neither 0 nor 2 to 64.
func stutter(bars: float = 1.0, into: int = 0, from: float = 0.0) -> bool:
	if not _started or _tape or _winding:
		return false
	if not (bars > 0.0 and bars <= MAX_STUTTER_BARS) or (into != 0 and (into < 2 or into > MAX_STUTTER_INTO)):
		return false
	var count := default_into(bars) if into == 0 else into
	var beat := next_beat(maxf(from, _scheduled_to))
	var until := beat + bars
	for src: Dictionary in scheduler.get_sources():
		if src["group"] == "stingers":
			continue
		var id: String = src["id"]
		# A fill, or a state that is fading out, ends when it would have; an intro of the current
		# state goes on being repeated into its body.
		var last := until if _current_srcs.has(id) else minf(until, float(src["end"]))
		if last > beat:
			scheduler.stutter_source(id, beat, bars / float(count), last)
		else:
			scheduler.end_stutter(id, beat)
	_record({"type": "stutter", "cycle": beat, "bars": bars, "into": count, "until": until,
			"requested": _scheduled_to, "game": true})
	return true

## Up to where the sources as they are say what will be heard, -1 without an end: the pending
## switch's next change, or where its stutter will begin.
func get_prediction_limit() -> float:
	var limit := get_pending_cycle()
	if _stutter_bars() > 0.0 and (_outro or _outro_bars() == 0):
		var lead := _lead_cycle()
		if lead != INF:
			limit = minf(limit, maxf(lead, _scheduled_to))
	if _timed and rules_enabled and _started:
		var timed := _timed_change()
		if timed != INF and (limit < 0.0 or timed < limit):
			limit = timed
	return limit

# The groups of a state: its own and those of its layers.
func _groups_of(state: String) -> PackedStringArray:
	var out := PackedStringArray([state])
	for layer: Dictionary in _layers_of(state):
		out.append(layer["group"])
	return out

# The current state winds down from `at` to the pending switch: its notes are spread over that
# time, its pitch falls and its gain goes to nothing at the end. It cannot be taken back.
func _start_wind(at: float) -> void:
	var end := float(_pending["t_sw"])
	var f0 := int(cycle_to_frame.call(at))
	var frames := int(cycle_to_frame.call(end)) - f0
	if frames < MIN_WIND_FRAMES:
		return
	_winding = true
	for id: String in _current_srcs:
		scheduler.limit_source(id, end)
		scheduler.end_stutter(id, at)
		scheduler.wind_source(id, at, end - at)
	for group: String in _groups_of(_current):
		sink.pitch_ramp(group, WIND_SCALE, f0, roundi(float(frames) * (1.0 - WIND_SCALE)))
	var from := end - (end - at) * WIND_FADE
	var kept: Array[Dictionary] = []
	for entry in _ramps:
		if String(entry["group"]) != _current or float(entry["start"]) < from:
			kept.append(entry)
	_ramps = kept
	var gain := _state_gain(_current, from)
	_cut_envelope(_current, from)
	_ramp(_current, gain, 0.0, from, end)
	_record({"type": "wind", "cycle": at, "state": _current, "until": end})

## Whether the "stop" or "stutter" before the pending switch has begun: the switch is then decided.
func is_gesture_begun() -> bool:
	return _winding or _stuttering

## Where the scheduled switches after heard_span()'s "index" lead, as far as a saved position has to
## know: the last state the game has asked for among them, else the one entered next, as the rules
## make the later ones again.
func state_asked_after(index: int) -> String:
	for i in range(_spans.size() - 1, index, -1):
		if _spans[i]["game"]:
			return _spans[i]["state"]
	return _spans[index + 1]["state"]

## Whether a wind-down is under way: notes may have been sent that start after what is scheduled.
func is_winding() -> bool:
	return _winding or _tape

## Winds the whole cue down from the cycle [param at] on, as CuePlayer.tape_stop() does: every
## source slows to a stand over [param length] cycles and nothing switches any more. The pitch
## and the gain are the caller's.
func wind_down(at: float, length: float) -> void:
	_pending = {}
	_winding = false
	_stuttering = false
	_tape = true
	for src: Dictionary in scheduler.get_sources():
		scheduler.end_stutter(src["id"], at)
		scheduler.limit_source(src["id"], at + length)
		scheduler.wind_source(src["id"], at, length)

func _layers_of(state: String) -> Array:
	return (compiled.get("layers", {}) as Dictionary).get(state, [])

# Enters `state` at `at`. Its intro plays first, counting from `at`, then its own pattern and one
# source per layer, counting from the intro's end. A synced state has no intro: all count from
# `origin`.
func _add_state(state: String, at: float, sync: bool, origin: float = 0.0) -> void:
	var intro := {} if sync else _section(state, "intro")
	_origin = origin if sync else at
	_intro_from = _origin
	_body_due = not intro.is_empty()
	_current_srcs = PackedStringArray()
	var start := at
	if _body_due:
		start = _on_beat(at + int(intro["bars"]))
		_origin = start
		_intro_from = at
		_current_srcs.append(_new_id("intro", state))
		scheduler.add_source(_current_srcs[0], state, intro["pattern"], at, at, start)
	var id := _new_id("state", state)
	scheduler.add_source(id, state, compiled["states"][state], _origin, start)
	_current_srcs.append(id)
	for layer: Dictionary in _layers_of(state):
		id = _new_id("layer", layer["group"])
		scheduler.add_source(id, layer["group"], layer["pattern"], _origin, start)
		_current_srcs.append(id)

# The sources of a state that is playing already at `at`: as _add_state() left them, from there on,
# with the notes that still sound.
func _add_held_state(state: String, intro_from: float, origin: float, at: float) -> void:
	var intro := _section(state, "intro")
	_origin = origin
	_intro_from = intro_from
	_body_due = not intro.is_empty() and at < origin
	_current_srcs = PackedStringArray()
	var start := maxf(at, origin) if _body_due else at
	if not intro.is_empty() and intro_from < origin:
		if _body_due:
			_current_srcs.append(_new_id("intro", state))
			scheduler.add_source(_current_srcs[0], state, intro["pattern"], intro_from, at, origin)
		scheduler.hold_over(state, intro["pattern"], intro_from, intro_from, at, origin)
	var id := _new_id("state", state)
	scheduler.add_source(id, state, compiled["states"][state], origin, start)
	_current_srcs.append(id)
	# A synced state counts from before it was entered: nothing of it sounded then.
	var since := maxf(origin, _entry)
	scheduler.hold_over(state, compiled["states"][state], origin, since, at)
	for layer: Dictionary in _layers_of(state):
		id = _new_id("layer", layer["group"])
		scheduler.add_source(id, layer["group"], layer["pattern"], origin, start)
		_current_srcs.append(id)
		scheduler.hold_over(layer["group"], layer["pattern"], origin, since, at)

## Where the state heard at `cycle` came from: {at, state, origin, intro_from, last}, "last" when
## no later one has been scheduled. A switch that is only pending does not count.
func heard_span(cycle: float) -> Dictionary:
	if _spans.is_empty():
		return {}
	var i := _spans.size() - 1
	while i > 0 and cycle + ON_BEAT < float(_spans[i]["at"]):
		i -= 1
	var out: Dictionary = _spans[i].duplicate()
	out["last"] = i == _spans.size() - 1
	out["index"] = i
	return out

## The switch ahead of what is heard at `cycle`, scheduled or waiting: {"due": the cycle where it
## is to happen, the start of the outro if the state plays one, -1 without a switch, "entry": the cycle
## where the new state comes in, after that outro, -1 without a switch, "outro": whether the outro
## plays at `cycle`}.
func heard_switch(cycle: float) -> Dictionary:
	var span := heard_span(cycle)
	var due := -1.0
	var entry := -1.0
	var outro := false
	if not span.is_empty() and not span["last"]:
		var next: Dictionary = _spans[int(span["index"]) + 1]
		var bars := 0
		if not _find_rule(span["state"], next["state"]).get("skip_outro", false):
			bars = int(_section(span["state"], "outro").get("bars", 0))
		entry = float(next["at"])
		due = _on_beat(entry - bars)
		outro = bars > 0
	elif _outro:
		due = _outro_from
		entry = float(_pending["t_sw"])
		outro = true
	elif not _pending.is_empty():
		due = float(_pending["t_sw"])
		entry = _on_beat(due + _outro_bars())
	return {"due": due, "entry": entry, "outro": outro and cycle + ON_BEAT >= due}

## The layer groups that are on, in the order of the cue.
func get_layers_on() -> PackedStringArray:
	var out := PackedStringArray()
	var all: Dictionary = compiled.get("layers", {})
	for state: String in all:
		for layer: Dictionary in all[state]:
			if _latch.get(layer["group"], false):
				out.append(layer["group"])
	return out

func _is_sounding(state: String) -> bool:
	if state == _current:
		return true
	return _live.any(func(entry: Dictionary) -> bool: return entry["state"] == state)

# Turns each layer on or off by its param. A state that is heard fades its layers at their own
# rate. One that is not has them where the param stands, ready for when it enters.
func _update_layers(from_c: float, to_c: float) -> void:
	var all: Dictionary = compiled.get("layers", {})
	if all.is_empty():
		return
	var params: Dictionary = scheduler.controls["params"]
	# Where the pending switch is, past the outro that is still to begin.
	var entry := INF
	if not _pending.is_empty():
		entry = float(_pending["t_sw"])
		if not _outro:
			entry = _on_beat(entry + _outro_bars())
	for state: String in all:
		# For a state that enters in this window, what counts is how things are at the switch.
		var entering: bool = entry < to_c and _pending["to"] == state
		var look := entry if entering else from_c
		var heard := _is_heard(state, look)
		for layer: Dictionary in all[state]:
			var group: String = layer["group"]
			var value := float(params.get(layer["param"], 0.0))
			var was: bool = _latch.get(group, false)
			var on := CueLib.layer_is_on(layer["above"], layer["threshold"], layer["margin"], value, was)
			_latch[group] = on
			if not _layers_started:
				_set_layer(layer, from_c)
				continue
			# During an intro the layers have not begun to sound: they begin with the body as the
			# param stands then, without a fade of their own. The ramp is over before the body
			# where it can be, for notes of the last visit that may still ring.
			if state == _current and not _outro and _intro_from < _origin and from_c < _origin:
				if on != was:
					if int(cycle_to_frame.call(_origin)) - int(cycle_to_frame.call(from_c)) >= DECLICK_FRAMES:
						_fade_layer(layer, from_c, 0.0)
					else:
						_set_layer(layer, _origin)
					_record({"type": "layer", "cycle": from_c, "state": state, "name": layer["name"], "on": on})
				continue
			if heard:
				if on != was:
					_fade_layer(layer, from_c, float(layer["fade"]))
					_record({"type": "layer", "cycle": from_c, "state": state, "name": layer["name"], "on": on})
				continue
			var env: Dictionary = _layer_env[group]
			if on == was and not (entering and (env["to"] != (1.0 if on else 0.0) or float(env["end"]) > look)):
				continue
			_settle_layer(layer, state, look, from_c)
	_layers_started = true

# The layer of a state that enters at `at` where its param stands, without a fade of its own. Where
# the state's gain is 0, or nothing of it has played yet, a step cannot be heard, and a first hit on
# the switch keeps its attack. Where notes of the last visit may still ring (it was left without a
# fade), it is a short ramp from `ramp_from`.
func _settle_layer(layer: Dictionary, state: String, at: float, ramp_from: float) -> void:
	if not _envelopes.has(state) or _state_gain(state, at) <= 1.0e-6:
		_set_layer(layer, at)
	else:
		_fade_layer(layer, ramp_from, 0.0)

# Whether the state's patterns are still playing at `at`.
func _is_heard(state: String, at: float) -> bool:
	return state == _current or _live.any(func(entry: Dictionary) -> bool:
		return entry["state"] == state and float(scheduler.get_source(String(entry["id"])).get("end", at)) > at)

# The layer's gain at its target from `at` on.
func _set_layer(layer: Dictionary, at: float) -> void:
	var group: String = layer["group"]
	var target := 1.0 if _latch.get(group, false) else 0.0
	_layer_env[group] = {"start": at, "end": at, "from": target, "to": target,
			"before": _gain_of(_layer_env.get(group, {}), at) if _layer_env.has(group) else target}
	_moving[group] = true
	scheduler.audible_until[group] = INF if target > 0.0 else at

# Where a ramp from `at` has had the DECLICK_FRAMES that keep it from clicking.
func _declick_end(at: float) -> float:
	var f0 := int(cycle_to_frame.call(at))
	# The frames a cycle takes, from a whole one, or where the tempo changes from the start of it.
	var span := 1.0 / 64.0 if has_tempo_changes() else 1.0
	var per_cycle := maxi(1, roundi(float(int(cycle_to_frame.call(at + span)) - f0) / span))
	var length := float(DECLICK_FRAMES) / float(per_cycle)
	if has_tempo_changes():
		# The tempo can change within that cycle, as in a glide: count the frames there are.
		for i in 8:
			var got := int(cycle_to_frame.call(at + length)) - f0
			if got >= DECLICK_FRAMES:
				break
			length *= float(DECLICK_FRAMES + 1) / float(maxi(1, got))
	return at + length

# Towards on or off at `rate` cycles from silent to full, from the gain it has: a fade that turns
# around half way takes half as long back.
func _fade_layer(layer: Dictionary, at: float, rate: float) -> void:
	var group: String = layer["group"]
	var target := 1.0 if _latch[group] else 0.0
	var gain := _gain_of(_layer_env.get(group, {}), at)
	var end := maxf(at + absf(target - gain) * rate, _declick_end(at))
	_layer_env[group] = {"start": at, "end": end, "from": gain, "to": target, "before": gain,
			"step": rate <= 0.0}
	_moving[group] = true
	# It is still heard while it fades, unless it has no fade.
	scheduler.audible_until[group] = INF if target > 0.0 else (end if rate > 0.0 else at)

# Sends the part of each layer's fade that falls into the window, so that it is turned into frames
# at the tempo that plays it. A piece ends on a whole cycle, where the tempo may change.
func _emit_layers(from_c: float, to_c: float) -> void:
	for group: String in _moving.keys():
		var env: Dictionary = _layer_env[group]
		if float(env["start"]) >= to_c:
			continue # set for where an intro ends
		var at := maxf(from_c, float(env["start"]))
		var stop := maxf(at, minf(to_c, float(env["end"])))
		while true:
			var next := minf(stop, floorf(at) + 1.0)
			var f0 := int(cycle_to_frame.call(at))
			sink.layer_gain_ramp(group, _gain_of(env, next), f0, maxi(0, int(cycle_to_frame.call(next)) - f0))
			if next >= stop:
				break
			at = next
		if float(env["end"]) <= to_c:
			_moving.erase(group)

static func _gain_of(segment: Dictionary, at: float) -> float:
	if segment.is_empty():
		return 1.0
	var start := float(segment["start"])
	var end := float(segment["end"])
	var x := 1.0 if at >= end else clampf((at - start) / (end - start), 0.0, 1.0)
	return lerpf(float(segment["from"]), float(segment["to"]), x)

# The triggers among the notes of a window: scheduler.collect()'s entries.
func _duck_hits(entries: Array[Dictionary]) -> void:
	for entry in entries:
		var value: Variant = (entry["hap"] as CueHap).value
		if not value is Dictionary or CueScheduler.velocity_of(value) <= 0.0:
			continue
		var inst := String(value.get("s", ""))
		var ducks := _ducker.ducks_of(inst)
		if ducks.is_empty():
			continue
		var on: float = entry["on"]
		# A trigger that is faded ducks as much as it is heard: not at all in a layer that is off.
		var group := String(entry["src"]["group"])
		var heard := _state_gain(group.get_slice("#", 0), on)
		if _layer_env.has(group):
			var env: Dictionary = _layer_env[group]
			if on < float(env["start"]):
				heard *= float(env.get("before", 1.0))
			else:
				# A step is only a ramp to keep it from clicking: the hit on it is heard as it ends.
				heard *= float(env["to"]) if env.get("step", false) else _gain_of(env, on)
		var frame := int(cycle_to_frame.call(on))
		heard *= minf(1.0, _bound_gain(inst, frame))
		if heard <= 1.0e-6:
			continue
		for duck: Dictionary in ducks:
			_ducker.hit(duck["target"], frame, 1.0 - (1.0 - float(duck["to"])) * heard,
					int(cycle_to_frame.call(on + float(duck["over"]))) - frame)

# The crossfade gain of a state at `at`: that of the last segment that has begun by then.
func _state_gain(state: String, at: float) -> float:
	var current: Dictionary = {}
	for segment: Dictionary in _envelopes.get(state, []):
		if float(segment["start"]) <= at:
			current = segment
	return _gain_of(current, at)

# Forgets the segments that will not be ramped any more, and all but the last that began.
func _cut_envelope(state: String, at: float) -> void:
	var kept: Array = []
	for segment: Dictionary in _envelopes.get(state, []):
		if float(segment["start"]) < at:
			# The window that is being made may hold triggers from before the last segment.
			if _ducker == null or float(segment["start"]) <= _scheduled_to:
				kept.clear()
			kept.append(segment)
	_envelopes[state] = kept

func _ramp(state: String, from_gain: float, gain: float, start: float, end: float) -> void:
	_ramps.append({"group": state, "gain": gain, "start": start, "end": end})
	(_envelopes[state] as Array).append({"start": start, "end": end, "from": from_gain, "to": gain})

func _apply_switch() -> void:
	var p := _pending
	_pending = {}
	var t := float(p["t_sw"])
	var to := String(p["to"])
	var rule: Dictionary = p["rule"]
	# What has wound down is silent: the new state comes in clean, without a crossfade.
	var wind := _winding
	_winding = false
	_stuttering = false
	var fade := 0.0 if wind else float(rule["fade"])
	var sync: bool = rule.get("sync", false)
	var old := _current
	if wind:
		# Everything of it ends and back to full speed, on the switch and before its first notes.
		for group: String in _groups_of(old):
			sink.silence(group, int(cycle_to_frame.call(t)))
			sink.pitch_ramp(group, 1.0, int(cycle_to_frame.call(t)), 0)
	var old_end := t + fade if fade > 0.0 else t
	var to_sounding := _is_sounding(to)
	# A synced state takes over the count of the one it replaces. One that was left during its
	# intro had not begun to count its body: the count is then where the intro began.
	var left_at := _outro_from if _outro else t
	var count := _origin if left_at > _origin else _intro_from
	_outro = false
	# First: what follows is turned into frames at the tempo that plays it. The tempo takes a fade
	# with it, so the old state goes on under the new one.
	if _tempo_bind == null and not _tempos.is_empty() and set_cps_at.is_valid():
		_glide(t, float(rule.get("glide", 0.0)), _cps(float(_tempos.get(to, file_bpm))))
	for id: String in _current_srcs:
		scheduler.limit_source(id, old_end)
		scheduler.end_stutter(id, t)   # a fade goes on with the old state's own notes
		_live.append({"id": id, "state": old})
	for entry in _live:
		if String(entry["state"]) != to:
			continue
		var s := scheduler.get_source(String(entry["id"]))
		if not s.is_empty() and float(s["end"]) > t:
			scheduler.set_source_end(String(entry["id"]), t)
			scheduler.end_stutter(String(entry["id"]), t)
	# Back into the same state, after its outro: it is entered anew, and there is nothing to
	# crossfade.
	if to != old:
		_crossfade(old, to, t, fade, to_sounding)
	elif wind:
		_cut_envelope(to, t)
		_ramp(to, 1.0, 1.0, t, t)
	_current = to
	_entry = t
	_switched_in = true
	_visit += 1
	_add_state(to, t, sync, count)
	_note_span(t, int(p["by"]) < 0)
	# Layers begin with the lines as their params stand, so no fade of the last visit runs on into
	# them: not one through an intro, nor, without one, in a state that is entered anew.
	if _body_due or to == old:
		for layer: Dictionary in _layers_of(to):
			if float(_layer_env[layer["group"]]["end"]) > _origin:
				_settle_layer(layer, to, t, t)
	if rule["fill"] != null:
		var fill_id := _new_id("fill", to)
		scheduler.add_source(fill_id, "transitions", rule["fill"], t, t, t + maxf(1.0, fade))
		scheduler.set_count(fill_id, _intro_from, _origin)
	var switched := {"type": "switch", "cycle": t, "from": old, "to": to, "fade": fade, "fill": rule["fill"] != null, "sync": sync}
	if has_tempo_changes():
		switched["frame"] = int(cycle_to_frame.call(t))   # no longer a matter of one tempo
	_record(switched)
	_record_section(t, "intro" if _body_due else "body")

# The gain ramps of a switch at `t`.
func _crossfade(old: String, to: String, t: float, fade: float, to_sounding: bool) -> void:
	# Where the two states' gains are now, before their queued ramps are dropped.
	var in_gain := _state_gain(to, t)
	var out_gain := _state_gain(old, t)
	# Only a state that is still heard goes on from there: one that was cut off starts over.
	var in_partial := to_sounding and in_gain > 1.0e-6
	var kept: Array[Dictionary] = []
	for entry in _ramps:
		var group := String(entry["group"])
		if (group == old or group == to) and float(entry["start"]) >= t:
			continue
		kept.append(entry)
	_ramps = kept
	_cut_envelope(old, t)
	_cut_envelope(to, t)
	if fade > 0.0:
		# A state that is still fading goes on up from where it is; any other starts at 0.
		var angle := asin(minf(in_gain, 1.0)) if in_partial else 0.0
		if not in_partial:
			_ramp(to, 0.0, 0.0, t, t)
		var up_before := in_gain if in_partial else 0.0
		var down_before := out_gain
		for i in range(1, FADE_SEGMENTS + 1):
			var c0 := t + fade * float(i - 1) / float(FADE_SEGMENTS)
			var c1 := t + fade * float(i) / float(FADE_SEGMENTS)
			var x := float(i) / float(FADE_SEGMENTS)
			var up := 1.0
			var down := 0.0
			if i < FADE_SEGMENTS:
				up = sin(angle + (PI / 2.0 - angle) * x) if in_partial else sin(x * PI / 2.0)
				down = out_gain * cos(x * PI / 2.0)
			_ramp(to, up_before, up, c0, c1)
			_ramp(old, down_before, down, c0, c1)
			up_before = up
			down_before = down
	elif in_partial:
		_ramp(to, in_gain, 1.0, t, _declick_end(t))
	else:
		_ramp(to, 1.0, 1.0, t, t)

## A bound control glides to its new value over the window, so that sweeping a param makes no
## steps. Its first value after start() is set at once: there is nothing to glide from.
func _emit_binds(from_c: float, to_c: float) -> void:
	var params: Dictionary = scheduler.controls["params"]
	var frame := int(cycle_to_frame.call(from_c))
	var window := maxi(0, int(cycle_to_frame.call(to_c)) - frame)
	for b: Dictionary in compiled["binds"]:
		var inst: String = b["inst"]
		var control: String = b["control"]
		if not params.has(b["param"]) or not compiled["params"].has(b["param"]):
			continue
		var target: String = catalog.control_target(inst, control)
		var level := control == "gain"   # no parameter of the sound: a gain on the player
		if (target == "" and not level) or catalog.is_dead_control(inst, control) or catalog.is_silent(inst):
			continue
		var p: Dictionary = compiled["params"][b["param"]]
		var pmin := float(p["lo"])
		var pmax := float(p["hi"])
		var t := 0.0 if pmax == pmin else (float(params[b["param"]]) - pmin) / (pmax - pmin)
		var rng: Vector2 = Vector2(0.0, 1.0) if level else catalog.control_range(inst, control)
		var lo: float = float(b["lo"]) if b["lo"] != null else rng.x
		var hi: float = float(b["hi"]) if b["hi"] != null else rng.y
		var mapped: float = clampf(lerpf(lo, hi, t), 0.0, 4.0) if level else catalog.map_control_value(inst, control, lerpf(lo, hi, t))
		var key := inst + "." + control
		if _bind_last.has(key) and _bind_last[key] == mapped:
			continue
		var first := not _bind_last.has(key)
		_bind_last[key] = mapped
		var glide := 0 if first else maxi(DECLICK_FRAMES, window)
		if level:
			# What a player's gain does, for "duck": from the gain it has, as the playback ramps it.
			_bound_gains[inst] = {"at": frame, "from": mapped if first else _bound_gain(inst, frame), "to": mapped, "frames": glide}
		for group: String in _pairs:
			if inst in _pairs[group]:
				if level:
					sink.level_gain_ramp(group + "/" + inst, mapped, frame, glide)
				elif first:
					sink.param(group + "/" + inst, target, mapped, frame)
				else:
					sink.param_ramp(group + "/" + inst, target, mapped, frame, window)

# The bound gain of an instrument at a frame at or after its last ramp's start, 1 without a bind.
func _bound_gain(inst: String, frame: int) -> float:
	var ramp: Dictionary = _bound_gains.get(inst, {})
	if ramp.is_empty():
		return 1.0
	var passed := frame - int(ramp["at"])
	if passed >= int(ramp["frames"]):
		return ramp["to"]
	return lerpf(ramp["from"], ramp["to"], maxf(0.0, float(passed) / float(ramp["frames"])))

## Sends what is left of the dips, for a render whose last window is made: its tail comes back up.
func finish_ducks() -> void:
	if _ducker != null:
		_ducker.advance(1 << 62)

func _emit_ramps(to_c: float) -> void:
	var kept: Array[Dictionary] = []
	for entry in _ramps:
		if float(entry["start"]) >= to_c:
			kept.append(entry)
			continue
		var f0 := int(cycle_to_frame.call(float(entry["start"])))
		var f1 := int(cycle_to_frame.call(float(entry["end"])))
		var state := String(entry["group"])
		sink.gain_ramp(state, float(entry["gain"]), f0, maxi(0, f1 - f0))
		for layer: Dictionary in _layers_of(state):
			sink.gain_ramp(layer["group"], float(entry["gain"]), f0, maxi(0, f1 - f0))
	_ramps = kept
