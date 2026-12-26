extends RefCounted
## What the Cue dock's map shows of a cue: the states, the ways between them, what makes each one
## happen and how the switch goes. No drawing here.
##
## A model is {nodes, edges, any, note, errors}.
## nodes: [{name, line, initial, tempo, key, intro, outro, hold, layers}], in the file's order.
## edges: one per pair [from, to] that a "transition" names or a rule takes, {from, to, reasons,
## how, line}. any: one per state that a "*" leads to, {to, reasons, how, line, except}. "except" are the states that have their own way there.
## A reason is {kind: "game"|"when"|"after", line, short, text}; "how" is {short, text}.

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")

const DEFAULT_NOTE := "Any other change by set_state() is made on the next bar, without a fade"
## And where a state that is left this way has an outro.
const OUTRO_NOTE := ", after the outro of the state it leaves, if that has one"
## A cue with more is not drawn: the map would not be readable, and the editor would stall.
const MAX_STATES := 100
const MAX_ARROWS := 200
const TOO_LARGE := "This cue is too large to draw: the map shows at most %d states and %d arrows."


## The model of a cue's text. "errors" holds what stops it: parse and compile errors, and states
## that do not exist (the other checks of CueValidator need the project's instruments).
static func of_source(source: String) -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not bool(parsed["ok"]):
		return _failed(parsed["diagnostics"])
	# Before compiling: what is too much to draw is also slow to work out.
	var sizes := {"state": 0, "transition": 0}
	for item: Variant in parsed["ast"].get("items", []):
		if item is Dictionary and sizes.has(item.get("type")):
			sizes[item["type"]] += 1
	if sizes["state"] > MAX_STATES or sizes["transition"] > MAX_ARROWS:
		return _too_large()
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0)
	if not (compiled["errors"] as Array).is_empty():
		return _failed(compiled["errors"])
	return build(parsed["ast"], compiled)


## The model of a compiled cue; `ast` gives the lines in the text.
static func build(ast: Dictionary, compiled: Dictionary) -> Dictionary:
	var states: Dictionary = compiled["states"]
	var nodes: Array[Dictionary] = []
	var index: Dictionary = {}
	var errors: Array[Dictionary] = []
	var transition_lines: Array[int] = []
	for item: Variant in ast.get("items", []):
		if not item is Dictionary:
			continue
		match String(item.get("type", "")):
			"transition":
				transition_lines.append(int(item.get("line", 0)))
			"state":
				var name := String(item.get("name", ""))
				if index.has(name):
					continue
				var sections: Dictionary = (compiled["sections"] as Dictionary).get(name, {})
				var layers := PackedStringArray()
				for layer: Dictionary in (compiled["layers"] as Dictionary).get(name, []):
					layers.append(layer["name"])
				var own_key: Variant = item.get("key")
				index[name] = nodes.size()
				nodes.append({
					"name": name,
					"line": int(item.get("line", 0)),
					"initial": nodes.is_empty(),
					"tempo": float((compiled["tempos"] as Dictionary).get(name, 0.0)),
					"key": "" if own_key == null else String(own_key["text"]),
					"intro": int(sections.get("intro", {}).get("bars", 0)),
					"outro": int(sections.get("outro", {}).get("bars", 0)),
					"hold": float((compiled["holds"] as Dictionary).get(name, 0.0)),
					"layers": layers,
				})

	var transitions: Array = compiled["transitions"]
	var pairs: Dictionary = {}   # Vector2i(from, to) -> edge
	var any: Dictionary = {}     # to -> entry
	for i: int in transitions.size():
		var rule: Dictionary = transitions[i]
		var from := String(rule["from"])
		var to := String(rule["to"])
		var line := transition_lines[i] if i < transition_lines.size() else 0
		if not states.has(to) or (from != "*" and not states.has(from)):
			errors.append({"line": line, "message": "unknown state in transition %s -> %s" % [from, to]})
		elif from == "*":
			_entry(any, index[to], -1, index[to])["game"] = line
		elif from != to:
			_entry(pairs, Vector2i(index[from], index[to]), index[from], index[to])["game"] = line

	for rule: Dictionary in compiled["rules"]:
		var from := String(rule["from"])
		var line := int(rule["line"])
		var targets: Array = rule.get("targets", [{"to": rule.get("to", ""), "weight": 1.0}])
		var total := 0.0
		var shares: Dictionary = {}   # to -> summed weight, in the order written
		for target: Dictionary in targets:
			total += float(target["weight"])
			shares[target["to"]] = float(shares.get(target["to"], 0.0)) + float(target["weight"])
		for to: String in shares:
			if not states.has(to) or (from != "*" and not states.has(from)):
				errors.append({"line": line, "message": "unknown state in a rule"})
				continue
			var reason := _after_reason(rule, line, shares.size(), float(shares[to]) / total) \
					if rule.has("after") else _when_reason(rule, line)
			if from == "*":
				_entry(any, index[to], -1, index[to])["reasons"].append(reason)
			# A "when" rule that leads where the music already is does nothing ("after" may not).
			elif from != to:
				_entry(pairs, Vector2i(index[from], index[to]), index[from], index[to])["reasons"].append(reason)

	if pairs.size() + any.size() > MAX_ARROWS or nodes.size() > MAX_STATES:
		return _too_large()

	var edges: Array[Dictionary] = []
	for key: Vector2i in pairs:
		var edge: Dictionary = pairs[key]
		var from: String = nodes[key.x]["name"]
		var to: String = nodes[key.y]["name"]
		var found := LibScript.find_rule(transitions, from, to)
		# A pair with its own transition is also the way of the "*" rules that lead to `to`: the
		# badge sends the reader here.
		if edge.has("game") and any.has(key.y) and not (any[key.y]["reasons"] as Array).is_empty():
			if (edge["reasons"] as Array).is_empty():
				edge["reasons"].append(_game_reason(edge["game"]))
			edge["reasons"].append_array(any[key.y]["reasons"])
		_finish(edge, found, int(nodes[key.x]["outro"]), false, nodes[key.y])
		if edge.has("game"):
			edge["line"] = edge["game"]
		elif not found.is_empty():
			edge["line"] = transition_lines[transitions.find(found)]
		edges.append(edge)

	var entries: Array[Dictionary] = []
	for to: int in any:
		var entry: Dictionary = any[to]
		var name: String = nodes[to]["name"]
		var found := LibScript.find_rule(transitions, "*", name)
		var except := PackedStringArray()
		for rule: Dictionary in transitions:
			if String(rule["to"]) == name and String(rule["from"]) != "*" and String(rule["from"]) != name:
				except.append(rule["from"])
		entry["except"] = except
		# The longest outro among the states that come this way, and whether only some have one.
		var outro := 0
		var without := false
		for node: Dictionary in nodes:
			if node["name"] != name and not node["name"] in except:
				outro = maxi(outro, int(node["outro"]))
				without = without or int(node["outro"]) == 0
		_finish(entry, found, outro, true, nodes[to], without)
		if entry.has("game"):
			entry["line"] = entry["game"]
		entries.append(entry)

	var named: Dictionary = {}   # [from, to] of the transitions
	for rule: Dictionary in transitions:
		named[[String(rule["from"]), String(rule["to"])]] = true
	var note := ""
	var outro_first := false
	for a: Dictionary in nodes:
		for b: Dictionary in nodes:
			if a["name"] != b["name"] and not named.has([a["name"], b["name"]]) and not named.has(["*", b["name"]]):
				note = DEFAULT_NOTE
				outro_first = outro_first or a["outro"] > 0
	if note != "":
		note += (OUTRO_NOTE if outro_first else "") + "."
	return {"nodes": nodes, "edges": edges, "any": entries, "note": note, "errors": errors}


## The full sentences of an edge or an "any" entry, one per reason.
static func edge_text(model: Dictionary, edge: Dictionary) -> String:
	var nodes: Array = model["nodes"]
	var to: String = nodes[edge["to"]]["name"]
	var head := ""
	if edge.has("from"):
		head = "%s to %s" % [nodes[edge["from"]]["name"], to]
	else:
		head = "Any state to %s" % to
		if not (edge["except"] as PackedStringArray).is_empty():
			head += " (%s: see the arrow)" % ", ".join(edge["except"])
	var lines := PackedStringArray()
	for reason: Dictionary in edge["reasons"]:
		lines.append("%s: %s, %s" % [head, reason["text"], edge["how"]["text"]])
	return "\n".join(lines)


## What a state's box says on hover.
static func node_text(node: Dictionary) -> String:
	var lines := PackedStringArray([String(node["name"])])
	if node["initial"]:
		lines.append("play() starts here.")
	if node["tempo"] > 0.0:
		lines.append("Its own tempo: %s BPM." % _number(node["tempo"]))
	if node["key"] != "":
		lines.append("Its own key: %s." % node["key"])
	if node["intro"] > 0:
		lines.append("An intro of %s." % _bars(node["intro"]))
	if node["outro"] > 0:
		lines.append("An outro of %s." % _bars(node["outro"]))
	if node["hold"] > 0.0:
		lines.append("Rules leave it after %s at the earliest (hold)." % _bars(node["hold"]))
	if not (node["layers"] as PackedStringArray).is_empty():
		lines.append("Layers: %s." % ", ".join(node["layers"]))
	return "\n".join(lines)


static func _failed(diagnostics: Array) -> Dictionary:
	return {"nodes": [], "edges": [], "any": [], "note": "", "errors": diagnostics}


static func _too_large() -> Dictionary:
	var out := _failed([])
	out["note"] = TOO_LARGE % [MAX_STATES, MAX_ARROWS]
	return out


static func _game_reason(line: int) -> Dictionary:
	return {"kind": "game", "line": line, "short": "set_state", "text": "when the game asks (set_state)"}


static func _entry(table: Dictionary, key: Variant, from: int, to: int) -> Dictionary:
	if not table.has(key):
		table[key] = {"to": to, "reasons": [], "line": 0}
		if from >= 0:
			table[key]["from"] = from
	return table[key]


# Adds how the switch goes, and the game's request where a transition is the only thing there is.
# `outro` is that of the state left, the longest where it may be one of several (`any_state`), of
# which some have none (`some_without`).
static func _finish(edge: Dictionary, rule: Dictionary, outro: int, any_state: bool, to: Dictionary, some_without: bool = false) -> void:
	edge["how"] = _how(rule, outro, any_state, to, some_without)
	var reasons: Array = edge["reasons"]
	if reasons.is_empty():
		reasons.append(_game_reason(edge["game"]))
	edge["line"] = reasons[0]["line"]


static func _when_reason(rule: Dictionary, line: int) -> Dictionary:
	var condition := "%s %s %s" % [rule["param"], ">" if rule["above"] else "<", _number(rule["threshold"])]
	var short := condition
	var text := "when " + condition
	if float(rule["for"]) > 0.0:
		short += " for %s" % _number(rule["for"])
		text += " for %s" % _bars(rule["for"])
	return {"kind": "when", "line": line, "short": short, "text": text}


static func _after_reason(rule: Dictionary, line: int, choices: int, share: float) -> Dictionary:
	var short := "after %s" % _number(rule["after"])
	var text := "after %s" % _bars(rule["after"])
	if choices > 1:
		var percent := "%d%%" % roundi(share * 100.0)
		short += " · " + percent
		text += " (drawn %s of the time)" % percent
	return {"kind": "after", "line": line, "short": short, "text": text}


# `rule` is the transition that applies, {} for none.
static func _how(rule: Dictionary, outro: int, any_state: bool, to: Dictionary, some_without: bool) -> Dictionary:
	var quant: Dictionary = rule.get("quant", {"kind": "bar", "count": 1})
	var count := int(quant["count"])
	var kind_of := String(quant["kind"])
	# "on 1 bars" is the next bar.
	if count == 1:
		kind_of = kind_of.trim_suffix("s")
	var short := PackedStringArray()
	var text := PackedStringArray()
	match kind_of:
		"now":
			short.append("now")
			text.append("at once")
		"beat":
			short.append("on beat")
			text.append("on the next beat")
		"bar":
			short.append("on bar")
			text.append("on the next bar")
		var kind:
			short.append("on %d %s" % [count, kind])
			text.append("on the next line of %d %s" % [count, kind])
	var sync: bool = rule.get("sync", false)
	if outro > 0:
		if rule.get("skip_outro", false):
			short.append("no outro")
			text.append("skipping the outro")
		elif any_state:
			short.append("outro first")
			text.append("after the outro of the state it leaves" + (", if it has one" if some_without else ""))
		else:
			text.append("after the outro of %s" % _bars(outro))
	if float(rule.get("stop", 0.0)) > 0.0:
		short.append("stop %s" % _number(rule["stop"]))
		text.append("winding down over the last %s" % _bars(rule["stop"]))
	if float(rule.get("stutter", 0.0)) > 0.0:
		short.append("stutter %s" % _number(rule["stutter"]))
		var into := int(rule.get("into", 0))
		text.append("stuttering over the last %s%s" % [_bars(rule["stutter"]), " in %d repeats" % into if into > 0 else ""])
	if float(rule.get("fade", 0.0)) > 0.0:
		short.append("fade %s" % _number(rule["fade"]))
		text.append("fading over %s" % _bars(rule["fade"]))
	if float(rule.get("glide", 0.0)) > 0.0:
		short.append("glide %s" % _number(rule["glide"]))
		text.append("the tempo gliding over %s" % _bars(rule["glide"]))
	if sync:
		short.append("sync")
		text.append("keeping the place in the music (sync)")
	elif int(to.get("intro", 0)) > 0:
		text.append("through the intro of %s" % _bars(to["intro"]))
	if rule.get("fill") != null:
		short.append("fill")
		text.append("with a fill")
	return {"short": " · ".join(short), "text": ", ".join(text)}


static func _bars(value: float) -> String:
	return "%s bar%s" % [_number(value), "" if is_equal_approx(value, 1.0) else "s"]


static func _number(value: float) -> String:
	return String.num(value, 3).trim_suffix(".0")
