class_name CueDucker
extends RefCounted
## The gain of the instruments a cue ducks ("duck pad by kick"), as ramps for a CueSink.
##
## Each hit of a trigger is a dip: down over ATTACK frames, then a straight way back up. Where dips
## of one instrument overlap the deepest counts. The conductor hands in the hits of a window, then
## advance() sends the ramps that start before the window's end. A ramp starts at a hit, at a bottom,
## where two dips cross or where one is over, and is worked out from the hits up to there alone: the
## events do not depend on how long the windows are. A later hit replaces the ramp that is running.

const ATTACK := 256

var sink: CueSink

var _by_trigger: Dictionary = {}   # instrument -> Array of {target, to, over}
# instrument -> {tracks, hits, dips, next, sent, until}. A dip is {at, from, bottom, release}.
var _targets: Dictionary = {}

## ducks: compiled["ducks"]. pairs: {group: PackedStringArray} from CueScan.
func _init(ducks: Array, pairs: Dictionary, catalog: CueCatalog, p_sink: CueSink) -> void:
	sink = p_sink
	var tracks: Dictionary = {}   # instrument -> its tracks, in the order of the pairs
	for group: String in pairs:
		for inst: String in pairs[group]:
			if catalog.has_instrument(inst) and not catalog.is_silent(inst):
				if not tracks.has(inst):
					tracks[inst] = []
				(tracks[inst] as Array).append(group + "/" + inst)
	for duck: Dictionary in ducks:
		var trigger: String = duck["trigger"]
		var names: Array = tracks.keys() if duck["target"] == "*" else [duck["target"]]
		for target: String in names:
			if target == trigger or not tracks.has(target):
				continue
			if not _targets.has(target):
				_targets[target] = {"tracks": tracks[target], "hits": [], "dips": [],
						"next": -1, "sent": 1.0, "until": 0}
			if not _by_trigger.has(trigger):
				_by_trigger[trigger] = []
			_by_trigger[trigger].append({"target": target, "to": float(duck["to"]), "over": float(duck["over"])})

## What a hit of [param instrument] ducks: an Array of {target, to, over}, empty if nothing.
func ducks_of(instrument: String) -> Array:
	return _by_trigger.get(instrument, [])

## A hit at [param frame] that dips [param target] to [param bottom] and lets it back up over
## [param release] frames.
func hit(target: String, frame: int, bottom: float, release: int) -> void:
	(_targets[target]["hits"] as Array).append({"at": frame, "bottom": bottom, "release": maxi(ATTACK, release)})

## Sends the ramps that start before [param end]. Every hit before it has been handed in.
func advance(end: int) -> void:
	for target: String in _targets:
		var state: Dictionary = _targets[target]
		var hits: Array = state["hits"]
		if hits.size() > 1:
			hits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["at"] < b["at"])
		var used := 0
		while true:
			var t: int = state["next"]
			if used < hits.size() and (t < 0 or int(hits[used]["at"]) < t):
				t = hits[used]["at"]
			if t < 0 or t >= end:
				break
			var dips: Array = state["dips"]
			_prune(dips, t)
			while used < hits.size() and int(hits[used]["at"]) <= t:
				var dip: Dictionary = hits[used]
				dip["at"] = t
				# From the gain there is: a hit never turns the gain up first.
				dip["from"] = maxf(_gain(dips, t), float(dip["bottom"]))
				dips.append(dip)
				used += 1
			var next := _next_turn(dips, t)
			state["next"] = next
			var gain := 1.0 if next < 0 else _gain(dips, next)
			var sent: float = state["sent"]
			# Nothing to say where the gain rests at what it was last told.
			if t >= int(state["until"]) and is_equal_approx(gain, sent) and is_equal_approx(_gain(dips, t), sent):
				continue
			state["sent"] = gain
			state["until"] = maxi(t, next)
			for track: String in state["tracks"]:
				sink.duck_gain_ramp(track, gain, t, maxi(0, next - t))
		state["hits"] = hits.slice(used)

static func _value(dip: Dictionary, t: int) -> float:
	var passed := t - int(dip["at"])
	if passed < ATTACK:
		return lerpf(dip["from"], dip["bottom"], float(passed) / ATTACK)
	return lerpf(dip["bottom"], 1.0, minf(1.0, float(passed - ATTACK) / float(dip["release"])))

static func _gain(dips: Array, t: int) -> float:
	var gain := 1.0
	for dip: Dictionary in dips:
		gain = minf(gain, _value(dip, t))
	return gain

static func _end(dip: Dictionary) -> int:
	return int(dip["at"]) + ATTACK + int(dip["release"])

# Drops the dips that are over, and those that another one, at its bottom or past it, stays under
# for good: it is lower now and back up later.
static func _prune(dips: Array, t: int) -> void:
	for i in range(dips.size() - 1, -1, -1):
		var dip: Dictionary = dips[i]
		var gone := _end(dip) <= t
		if not gone and t >= int(dip["at"]) + ATTACK:
			for other: Dictionary in dips:
				if not is_same(other, dip) and t >= int(other["at"]) + ATTACK and _end(other) >= _end(dip) \
						and _value(other, t) <= _value(dip, t):
					gone = true
					break
		if gone:
			dips.remove_at(i)

# The first frame after `t` where the lowest gain turns, -1 when no dip is left.
static func _next_turn(dips: Array, t: int) -> int:
	var next := -1
	for dip: Dictionary in dips:
		for knot: int in [int(dip["at"]) + ATTACK, _end(dip)]:
			if knot > t and (next < 0 or knot < next):
				next = knot
	if next < 0:
		return -1
	# Up to the next knot every dip is a straight line. The lowest one now, of equals the one that
	# goes lowest, gives way where another crosses it.
	var low: Dictionary = dips[0]
	for dip: Dictionary in dips:
		var diff := _value(dip, t) - _value(low, t)
		if diff < 0.0 or diff == 0.0 and _value(dip, next) < _value(low, next):
			low = dip
	var turn := next
	for dip: Dictionary in dips:
		var above := _value(dip, t) - _value(low, t)
		var after := _value(dip, next) - _value(low, next)
		if after < -1.0e-9:
			# The frame before the crossing, and from there one frame across it: every frame is exact.
			turn = mini(turn, t + maxi(1, floori(float(next - t) * above / (above - after))))
	return turn
