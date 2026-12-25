class_name CueResume
extends RefCounted
## The saved position of a cue's music, for [method CuePlayer.get_position_data],
## [method CuePlayer.play_from] and the "from" of a [CueRenderer] scenario.
##
## The data is a Dictionary of strings, numbers, arrays and dictionaries, so that JSON, var_to_str()
## and ConfigFile keep it. read() takes what comes from disk as it is: it checks every value.

const VERSION := 1
## The furthest position that is taken, in bars: at 120 BPM more than three weeks.
const MAX_BARS := 1_000_000.0
## The slowest tempo of saved data, in BPM. CuePlayer.set_tempo() takes slower ones, at which the
## music stands as good as still; they are saved as this.
const MIN_TEMPO_BPM := 1.0

const _KEYS: Array[String] = ["version", "cue", "state", "section", "position", "bar", "entry",
		"origin", "intro_from", "params", "layers", "to", "switch", "seed", "tempo", "key",
		"visit", "timer"]
const _EPS := 1.0e-6
# More than prebuffer() reaches ahead at any tempo.
const _AHEAD_BARS := 64
# The largest whole number a JSON number keeps.
const _EXACT := 9007199254740992

## What "cue" holds: a hash of the cue's text that does not depend on its line endings.
static func hash_of(source: String) -> String:
	return source.replace("\r\n", "\n").sha256_text().left(16)

## The data of [param conductor] as it is heard at cycle [param heard]. [param file_bpm] is the
## tempo of the cue's tempo line, [param key] the game's own key.
static func describe(conductor: CueConductor, source: String, heard: float, file_bpm: float, key: String) -> Dictionary:
	var span := conductor.heard_span(heard)
	if span.is_empty():
		return {}
	var state: String = span["state"]
	var ahead := conductor.heard_switch(heard)
	var section := "body"
	if ahead["outro"]:
		section = "outro"
	elif heard < float(span["origin"]) and float(span["intro_from"]) < float(span["origin"]):
		section = "intro"
	var compiled := conductor.compiled
	var seed_value: int = compiled["seed"]
	var out := {
		"version": VERSION,
		"cue": hash_of(source),
		"state": state,
		"section": section,
		"position": heard,
		"entry": float(span["at"]),
		"origin": float(span["origin"]),
		"intro_from": float(span["intro_from"]),
		"params": (conductor.scheduler.controls["params"] as Dictionary).duplicate(),
		"layers": Array(conductor.get_layers_on()),
		"seed": seed_value if absi(seed_value) <= _EXACT else str(seed_value),
	}
	# Only a cue with "after" rules reads them: which alternative this visit takes, and from when
	# its time counts where rules were turned on in the state.
	var after := (compiled.get("rules", []) as Array).any(func(rule: Dictionary) -> bool: return rule.has("after"))
	if after and int(span["visit"]) > 0:
		out["visit"] = int(span["visit"])
	var timer := conductor.get_timer_from()
	# It can be past "position": the rules were turned on in what is scheduled and not yet heard.
	if after and timer > float(span["at"]):
		out["timer"] = timer
	# A switch that is scheduled but not heard yet, or one that waits. What a rule has waiting is
	# left to the rules, unless its "stop" or "stutter" has begun. Where the switch is scheduled,
	# what the game has asked for is saved, and what rules have done further on is not.
	var to := conductor.get_pending_state()
	if not span["last"]:
		if to == "" or conductor.is_pending_by_rule():
			to = conductor.state_asked_after(span["index"])
	elif conductor.rules_enabled and conductor.is_pending_by_rule() and not conductor.is_gesture_begun():
		to = ""
	if to != "":
		out["to"] = to
		if ahead["due"] >= 0.0:
			out["switch"] = ahead["due"]
	if not is_equal_approx(conductor.file_bpm, file_bpm):
		out["tempo"] = maxf(MIN_TEMPO_BPM, conductor.file_bpm)
	if key != "":
		out["key"] = key
	return out

## The seed the data asks for, null when it has none or none that can be read.
static func seed_of(data: Dictionary) -> Variant:
	var value: Variant = data.get("seed")
	if value is int:
		return value
	if value is float and is_finite(value) and value == floorf(value) and absf(value) <= float(_EXACT):
		return int(value)
	if value is String and (value as String).is_valid_int() and str((value as String).to_int()) == value:
		return (value as String).to_int()
	return null

## Checks [param data] against the compiled cue and its text. Returns {"error": text}, or what
## [method CueConductor.start_at] takes plus "tempo" (0 for none), "key" (null for none), "seed"
## (null for none) and "saved": whether it names its cue, as saved data does.
## [param max_cps] is the fastest tempo the cue can be played at, [param default_state] the state
## of data that names none ("": the first).
static func read(data: Dictionary, compiled: Dictionary, source: String, max_cps: float = INF, default_state: String = "") -> Dictionary:
	if data.size() > _KEYS.size():
		return _error("it has keys that a position does not have")
	for name: Variant in data:
		if not (name is String or name is StringName) or not _KEYS.has(String(name)):
			return _error("unknown key '%s'" % str(name).left(40))
	if data.has("version"):
		var version: Variant = data["version"]
		if not (version is int or version is float) or version != VERSION:
			return _error("\"version\" is not %d" % VERSION)
	if data.has("cue"):
		var cue_hash: Variant = data["cue"]
		if not cue_hash is String or cue_hash != hash_of(source):
			return _error("it was saved from another cue, or from another version of this one")

	var states: Dictionary = compiled["states"]
	var state := default_state if states.has(default_state) else String(states.keys()[0])
	for name: String in ["state", "to"]:
		if data.has(name):
			var value: Variant = data[name]
			if not (value is String or value is StringName) or not states.has(String(value)):
				return _error("\"%s\" is not a state of the cue" % name)
	state = String(data.get("state", state))
	if data.has("section"):
		var section: Variant = data["section"]
		if not section is String or not section in ["intro", "body", "outro"]:
			return _error("\"section\" is \"intro\", \"body\" or \"outro\"")

	if data.has("bar") and data.has("position"):
		return _error("it has both \"bar\" and \"position\"")
	for name: String in ["bar", "position", "entry", "origin", "intro_from", "timer"]:
		if data.has(name) and not _is_position(data[name]):
			return _error("\"%s\" is not a number of bars from 0 to %d" % [name, int(MAX_BARS)])
	var position := float(data.get("position", data.get("bar", 0.0)))
	var entry := float(data.get("entry", 0.0))
	if entry > position + _EPS:
		return _error("\"entry\" is after the position")
	var timer := float(data.get("timer", 0.0))
	if timer > position + _AHEAD_BARS:
		return _error("\"timer\" is too far after the position")
	var visit: Variant = data.get("visit", 0)
	if not (visit is int or visit is float) or not (visit >= 0 and visit <= _EXACT) or float(visit) != floorf(float(visit)):
		return _error("\"visit\" is not a whole number of 0 or more")
	var intro: Dictionary = (compiled.get("sections", {}) as Dictionary).get(state, {}).get("intro", {})
	var intro_bars := float(intro.get("bars", 0))
	# Without them, the state was entered at "entry" and has played its intro from there.
	var origin := float(data.get("origin", entry + intro_bars))
	var intro_from := float(data.get("intro_from", entry if not data.has("origin") else origin))
	if origin > entry + intro_bars + _EPS or intro_from > origin + _EPS or intro_from > entry + _EPS:
		return _error("\"entry\", \"origin\" and \"intro_from\" do not fit together")

	var declared: Dictionary = compiled["params"]
	var params: Dictionary = {}
	var given: Variant = data.get("params", {})
	if not given is Dictionary or (given as Dictionary).size() > declared.size():
		return _error("\"params\" is not a Dictionary of the cue's params")
	for name: Variant in given:
		var value: Variant = given[name]
		if not (name is String or name is StringName) or not declared.has(String(name)):
			return _error("the cue has no param '%s'" % str(name).left(40))
		if not (value is float or value is int) or not is_finite(float(value)):
			return _error("the param '%s' needs a finite number" % name)
		params[String(name)] = clampf(float(value), float(declared[String(name)]["lo"]), float(declared[String(name)]["hi"]))

	var groups: Dictionary = {}
	for of_state: Array in (compiled.get("layers", {}) as Dictionary).values():
		for layer: Dictionary in of_state:
			groups[layer["group"]] = true
	var layers: Array = []
	var on: Variant = data.get("layers", [])
	if not on is Array or (on as Array).size() > groups.size():
		return _error("\"layers\" is not a list of the cue's layers")
	for group: Variant in on:
		if not group is String or not groups.has(group):
			return _error("\"layers\" is not a list of the cue's layers")
		layers.append(group)

	var to := String(data.get("to", ""))
	var due := -1.0
	if data.has("switch"):
		var value: Variant = data["switch"]
		# No switch is further off than one period of its transition and what is scheduled ahead.
		var quant: Dictionary = CueLib.find_rule(compiled["transitions"], state, to).get("quant", {})
		if to == "" or not (value is float or value is int) \
				or not (value >= 0 and value <= position + maxi(1, int(quant.get("count", 1))) + _AHEAD_BARS):
			return _error("\"switch\" is not the bar at which the switch to \"to\" is due")
		due = float(value)
	# Asking for the state one is in does nothing, unless it is to enter anew after its outro.
	if to == state and (due < 0.0 or not (compiled.get("sections", {}) as Dictionary).get(state, {}).has("outro")):
		to = ""
	var tempo := 0.0
	if data.has("tempo"):
		var value: Variant = data["tempo"]
		if not (value is float or value is int) or not (value >= MIN_TEMPO_BPM and value <= CuePlayer.MAX_TEMPO_BPM):
			return _error("\"tempo\" is not a tempo from %d to %d" % [int(MIN_TEMPO_BPM), int(CuePlayer.MAX_TEMPO_BPM)])
		tempo = float(value)
		if compiled.get("tempo_bind") != null:
			return _error("\"tempo\" is given, but the cue's tempo follows a param")
		if tempo / 60.0 / float(compiled["tempo"]["beats"]) > max_cps:
			return _error("the cue is too heavy to play at its \"tempo\"")
	var key: Variant = null
	if data.has("key"):
		key = data["key"]
		if not key is String or key != "" and not bool(CueTheory.parse_scale(key)["ok"]):
			return _error("\"key\" is not a key")
	var seed_value: Variant = null
	if data.has("seed"):
		seed_value = seed_of(data)
		if seed_value == null:
			return _error("\"seed\" is not a whole number")

	return {
		"state": state,
		# The bar line at or before the position, so that the first thing heard is a downbeat,
		# or where the state was entered if that is later.
		"at": maxf(floorf(position + _EPS), entry),
		"asked": position,
		"entry": entry,
		"origin": origin,
		"intro_from": intro_from,
		"params": params,
		"layers": layers,
		"to": to,
		"switch": due,
		"visit": int(visit),
		"timer": timer,
		"tempo": tempo,
		"key": key,
		"seed": seed_value,
		"saved": data.has("cue"),
	}

static func _is_position(value: Variant) -> bool:
	if not (value is float or value is int):
		return false
	return float(value) >= 0.0 and float(value) <= MAX_BARS   # also false for NaN

static func _error(text: String) -> Dictionary:
	return {"error": text}
