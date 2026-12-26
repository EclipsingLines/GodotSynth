class_name CueValidator
extends RefCounted

## Semantic checks for a parsed cue program.
##
## The parser only guarantees syntax. This walks its AST and reports every
## unknown name, wrong arity or kind, out-of-range value, duplicate declaration,
## bind conflict and invalid mini-notation modifier as a diagnostic with a stable
## code and a 1-based file position.

# Safety limits: a cue past one of them is rejected instead of freezing or
# crashing the game. docs/cue-language.md says what each one counts and why it
# has this value.
const MAX_SOURCE_LENGTH: int = 32768
const MAX_NESTING: int = 32
const MAX_DEPTH: int = 128
const MAX_REPEAT: int = 1024
const MAX_NUMBER: int = 1000000000
const MAX_EVENTS_PER_CYCLE: int = 512
const MAX_QUERY_WORK: int = 8000
const MAX_WORK_PER_SECOND: int = 15000
## The work per second is computed at the cue's tempo, or at this many cycles per
## second if the cue is slower, so that a game can speed a slow cue up.
const MIN_CHARGED_CPS: float = 1.0
## Scheduler windows per second (one per process frame).
const WINDOWS_PER_SECOND: int = 60
## AudioSynthPlayer nodes a loaded cue creates.
const MAX_PLAYERS: int = 128
## Named layers in one state.
const MAX_LAYERS: int = 16
## "when" and "after" rules in one cue. The conductor looks at each of them once a window.
const MAX_RULES: int = 64
## States one "after" chooses between.
const MAX_ALTERNATIVES: int = 16
## The largest weight of an alternative.
const MAX_WEIGHT: float = 1000000.0
## "duck" statements in one cue.
const MAX_DUCKS: int = 32
## The longest way back up of a "duck", in bars.
const MAX_DUCK_OVER: int = 16
const MAX_STOP := 4   # bars a transition's "stop" may take
const MAX_STUTTER := 4   # bars a transition's "stutter" may take
const MAX_STUTTER_INTO := 64   # and the most repeats of its "into"
const MAX_PATTERN_SIZE: int = 20000
const MAX_TIME_RESOLUTION: int = 32000000
## The parts a cycle may be cut into when a signal or game() value is also used
## as a time factor.
const MAX_SIGNAL_GRID: int = 1024
const MAX_BPM: int = 1000
const MAX_BEATS: int = 64

## Returns diagnostics sorted by (line, col, code). Empty when the file is clean.
static func validate(ast: Dictionary, catalog: Dictionary) -> Array[Dictionary]:
	var run := _Run.new(catalog)
	run.run(ast)
	# Cost is only defined for a program that means something.
	if not run.diags.any(func(d: Dictionary) -> bool: return d["severity"] == "error"):
		run.diags.append_array(CueCost.check(ast))
	var sorted: Array[Dictionary] = []
	for diagnostic: Dictionary in run.diags:
		sorted.append(diagnostic)
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["line"]) != int(b["line"]):
			return int(a["line"]) < int(b["line"])
		if int(a["col"]) != int(b["col"]):
			return int(a["col"]) < int(b["col"])
		return String(a["code"]) < String(b["code"])
	)
	return sorted


class _Run:
	const KEYWORDS: Array[String] = [
		"tempo", "seed", "let", "param", "state", "transition", "stinger",
		"bind", "on", "fade", "fill", "len", "now", "beat", "bar", "bars",
		"beats",
	]

	const SCALES: Array[String] = [
		"major", "minor", "dorian", "phrygian", "lydian", "mixolydian",
		"locrian", "harmonicMinor", "melodicMinor", "majPent", "minPent",
		"blues", "chromatic",
	]

	var diags: Array[Dictionary] = []
	var lets: Dictionary = {}
	var let_uses: Dictionary = {}
	var let_cols: Dictionary = {}
	var let_lines: Dictionary = {}
	var let_info: Dictionary = {}
	var states: Dictionary = {}
	var params: Dictionary = {}
	var stingers: Dictionary = {}
	var catalog: Dictionary = {}
	var control_names: Dictionary = {}
	var _scale_root_re: RegEx

	func _init(p_catalog: Dictionary) -> void:
		catalog = p_catalog
		_scale_root_re = RegEx.new()
		_scale_root_re.compile("^[A-Ga-g][#bs]*[0-9]*$")
		for inst: Variant in catalog.keys():
			var entry: Variant = catalog[inst]
			if not (entry is Dictionary):
				continue
			var controls: Variant = (entry as Dictionary).get("controls", [])
			if controls is Array:
				for control: Variant in controls:
					control_names[String(control)] = true

	func _check_tunings(items: Array) -> void:
		var key_text := ""
		for item: Variant in items:
			if item is Dictionary and String(item.get("type", "")) == "key":
				key_text = String(item["text"])
		for item: Variant in items:
			if not (item is Dictionary) or String(item.get("type", "")) != "tuning":
				continue
			var error := String(CueTuning.build(item, key_text)["error"])
			if error != "":
				_err("E_TUNING", error, _node_line(item), int(item.get("text_col", _node_col(item))))

	func run(ast: Dictionary) -> void:
		var items: Array = ast.get("items", [])
		_check_tunings(items)

		# Pass 1: declarations. Names are global, so states and params declared
		# later are still visible to earlier references.
		var has_state := false
		var seen_tempo := false
		var seen_seed := false
		var seen_settings: Dictionary = {}
		var seen_states: Dictionary = {}
		var seen_params: Dictionary = {}
		var seen_stingers: Dictionary = {}
		var seen_lets: Dictionary = {}
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			var node: Dictionary = item
			match String(node.get("type", "")):
				"key", "chords", "tuning":
					var word := String(node["type"])
					if seen_settings.has(word):
						_err("E_DUPLICATE", "%s is declared more than once" % word, _node_line(node), _node_col(node))
					seen_settings[word] = true
				"state":
					has_state = true
					_declare(node, seen_states, states)
				"param":
					_declare(node, seen_params, params)
				"stinger":
					_declare(node, seen_stingers, stingers)
				"let":
					_declare(node, seen_lets, {})
				"tempo":
					if seen_tempo:
						_err("E_DUPLICATE", "tempo is declared more than once",
							_node_line(node), _node_col(node))
					seen_tempo = true
				"seed":
					if seen_seed:
						_err("E_DUPLICATE", "seed is declared more than once",
							_node_line(node), _node_col(node))
					seen_seed = true
		if not has_state:
			_err("E_NO_STATE", "program has no state", 1, 1)

		# Pass 2: walk in file order, resolving lets only after their own value.
		var playing: Array[Dictionary] = []
		var binds: Array[Dictionary] = []
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			var node: Dictionary = item
			match String(node.get("type", "")):
				"tempo":
					var bpm := float(node.get("bpm", 0.0))
					var beats := int(node.get("beats", 0))
					var unit := int(node.get("unit", 0))
					if bpm <= 0.0 or beats < 1 or unit < 1:
						_err("E_RANGE", "tempo must have a positive bpm, beats and unit",
							_node_line(node), _node_col(node))
				"param":
					_check_param(node)
				"let":
					_check_let(node)
				"state":
					if node.has("hold") and not float(node["hold"]) > 0.0:
						_err("E_RANGE", "hold is a number of bars above 0", _node_line(node), int(node["hold_col"]))
					if node.has("tempo") and not float(node["tempo"]) > 0.0:
						_err("E_RANGE", "a state's tempo is a number of bpm above 0", _node_line(node), int(node["tempo_col"]))
					var layers: Array = node.get("layers", [])
					for layer: Variant in layers:
						_check_playing_expr(layer, playing)
					_check_blocks(node.get("blocks", []), playing)
					_check_sections(node.get("sections", []), playing)
				"transition":
					_check_transition(node, playing)
				"stinger":
					var expr: Variant = node.get("expr")
					if expr is Dictionary:
						_check_playing_expr(expr, playing)
				"bind":
					_check_bind(node)
					binds.append(node)
				"tempo_bind":
					_check_tempo_bind(node)

		_check_tempo_owners(items)
		_check_rules(items)
		_check_after(items)
		_check_ducks(ast)
		_check_outros_play(items)
		_check_keys(items)
		_check_bind_conflicts(playing, binds)
		_check_unmapped_controls(items)

		for name: Variant in lets.keys():
			if int(let_uses.get(name, 0)) == 0:
				_warn("W_UNUSED_LET", "let '%s' is never used" % String(name),
					int(let_lines.get(name, 1)), int(let_cols.get(name, 1)))

	# W_UNKNOWN_CONTROL: a pattern sets a control that an instrument it plays does not have, where
	# it would do nothing. A bind to one is E_UNKNOWN_CONTROL. "gain velocity legato" work
	# everywhere, and a silent instrument hands its events to the game as they are.
	#
	# A pattern is followed as {"inst": {name: true}, "calls": {node key: {"node", "on": {name}}}}:
	# the instruments it plays, and for each control call the instruments it lands on. Sets only,
	# so that lets that stack each other stay as small as the text.
	func _check_unmapped_controls(items: Array) -> void:
		var bound: Dictionary = {}
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			var node: Dictionary = item
			var roots: Array = []
			match String(node.get("type", "")):
				"let":
					bound[String(node.get("name", ""))] = _reach(node.get("expr"), bound)
				"state":
					roots = (node.get("layers", []) as Array).duplicate()
					for part: Dictionary in node.get("blocks", []) + node.get("sections", []):
						roots.append_array(part.get("lines", []))
				"stinger":
					roots = [node.get("expr")]
				"transition":
					roots = [node.get("fill")]
			for root: Variant in roots:
				var calls: Dictionary = _reach(root, bound)["calls"]
				for key: String in calls:
					var found: Dictionary = calls[key]
					for inst: String in found["on"]:
						_report_unmapped(inst, found["node"])

	func _reach(node: Variant, bound: Dictionary) -> Dictionary:
		var out := {"inst": {}, "calls": {}}
		if not (node is Dictionary):
			return out
		var expr: Dictionary = node
		var name := String(expr.get("name", ""))
		if String(expr.get("type", "")) == "name":
			if bound.has(name):
				_merge(out, bound[name])
			return out
		if String(expr.get("type", "")) != "call":
			return out
		var args: Array = expr.get("args", [])
		_merge(out, _reach(expr.get("receiver"), bound))
		if name == "s":
			var instruments: Dictionary = {}
			if not args.is_empty() and args[0] is Dictionary:
				var atoms: Array[Dictionary] = []
				_pattern_atoms((args[0] as Dictionary).get("mini"), atoms)
				for atom: Dictionary in atoms:
					instruments[String(atom.get("text", ""))] = true
			out["inst"] = instruments
			# Whatever was set before now lands on these.
			for key: String in out["calls"]:
				out["calls"][key]["on"] = instruments.duplicate()
			return out
		for arg: Variant in args:
			var from := _reach(arg, bound)
			# A transform, as in every(4, decay(0.5)), lands on what it is applied to.
			if (from["inst"] as Dictionary).is_empty():
				for key: String in from["calls"]:
					(from["calls"][key]["on"] as Dictionary).merge(out["inst"])
			_merge(out, from)
		if CueLib.CONTROL_METHODS.has(name) and not CueCatalog.BASE_CONTROLS.has(name):
			# Without an instrument yet, it waits for s().
			var key := "%s:%d:%d" % [name, _node_line(expr), _node_col(expr)]
			if not (out["calls"] as Dictionary).has(key):
				out["calls"][key] = {"node": expr, "on": {}}
			(out["calls"][key]["on"] as Dictionary).merge(out["inst"])
		return out

	static func _merge(into: Dictionary, from: Dictionary) -> void:
		(into["inst"] as Dictionary).merge(from["inst"])
		for key: String in from["calls"]:
			if not (into["calls"] as Dictionary).has(key):
				into["calls"][key] = {"node": from["calls"][key]["node"], "on": {}}
			(into["calls"][key]["on"] as Dictionary).merge(from["calls"][key]["on"])

	func _report_unmapped(inst: String, call: Dictionary) -> void:
		var entry: Variant = catalog.get(inst)
		if not (entry is Dictionary) or (entry as Dictionary).get("silent", false):
			return
		var controls: Variant = (entry as Dictionary).get("controls", [])
		var control := String(call.get("name", ""))
		if not (controls is Array) or (controls as Array).has(control):
			return
		_warn("W_UNKNOWN_CONTROL", "instrument '%s' has no '%s' control, so it does nothing there; it has: %s" % [
				inst, control, ", ".join(PackedStringArray(controls as Array))], _node_line(call), _node_col(call))

	func _declare(node: Dictionary, seen: Dictionary, target: Dictionary) -> void:
		var name := String(node.get("name", ""))
		var line := _node_line(node)
		var col := int(node.get("name_col", _node_col(node)))
		if not _valid_user_name(name):
			_err("E_RESERVED", "'%s' is reserved and cannot be a user name" % name, line, col)
			target[name] = node
			return
		if seen.has(name):
			_err("E_DUPLICATE", "'%s' is declared more than once" % name, line, col)
			return
		seen[name] = true
		target[name] = node

	func _check_param(node: Dictionary) -> void:
		var lo := float(node.get("lo", 0.0))
		var hi := float(node.get("hi", 1.0))
		var line := _node_line(node)
		var name_col := int(node.get("name_col", _node_col(node)))
		if lo >= hi:
			_err("E_RANGE", "param range must be increasing", line, name_col)
			return
		var default_value := float(node.get("default", 0.0))
		if default_value < lo or default_value > hi:
			_err("E_RANGE", "param default is outside its range", line,
				int(node.get("default_col", name_col)))

	func _check_let(node: Dictionary) -> void:
		var name := String(node.get("name", ""))
		var expr: Variant = node.get("expr", {})
		var kind := _expr(expr)
		lets[name] = kind
		let_uses[name] = 0
		let_cols[name] = int(node.get("name_col", _node_col(node)))
		let_lines[name] = _node_line(node)
		let_info[name] = _info(expr)
		_warn_n_without_scale(expr)

	func _check_playing_expr(node: Variant, playing: Array[Dictionary]) -> void:
		if not (node is Dictionary):
			return
		var expr: Dictionary = node
		var kind := _expr(expr)
		if kind == "transform":
			var start := _start(expr)
			_err("E_KIND", "expected a pattern, got a transform", start.x, start.y)
		_warn_n_without_scale(expr)
		playing.append(expr)

	func _check_transition(node: Dictionary, playing: Array[Dictionary]) -> void:
		var line := _node_line(node)
		var from := String(node.get("from", "*"))
		if from != "*" and not states.has(from):
			_err("E_UNKNOWN_STATE", "unknown state '%s'" % from, line,
				int(node.get("from_col", _node_col(node))))
		var to := String(node.get("to", ""))
		if not states.has(to):
			_err("E_UNKNOWN_STATE", "unknown state '%s'" % to, line,
				int(node.get("to_col", _node_col(node))))
		if node.has("glide") and float(node["glide"]) < 0.0:
			_err("E_RANGE", "a tempo glide is a number of cycles, 0 or more", line, int(node["glide_col"]))
		if node.has("stop"):
			var bars := float(node["stop"])
			if not (bars > 0.0 and bars <= MAX_STOP):
				_err("E_RANGE", "stop is a number of bars above 0, at most %d" % MAX_STOP, line, int(node["stop_col"]))
			if node.get("fade") != null:
				_err("E_CLAUSE_CONFLICT", "stop winds the old state down to silence before the switch, so there is nothing for fade to cross: remove one of the two",
						line, int(node["stop_col"]))
		if node.has("stutter"):
			var bars := float(node["stutter"])
			if not (bars > 0.0 and bars <= MAX_STUTTER):
				_err("E_RANGE", "stutter is a number of bars above 0, at most %d" % MAX_STUTTER, line, int(node["stutter_col"]))
			if node.has("stop"):
				_err("E_CLAUSE_CONFLICT", "stop and stutter both say what the old state does before the switch: remove one of the two",
						line, int(node["stutter_col"]))
		if node.has("into"):
			var into := float(node["into"])
			if not (into >= 2 and into <= MAX_STUTTER_INTO and into == floorf(into)):
				_err("E_RANGE", "into is a whole number of repeats, 2 to %d" % MAX_STUTTER_INTO, line, int(node["into_col"]))
		var fill: Variant = node.get("fill")
		if fill is Dictionary:
			_check_playing_expr(fill, playing)

	func _check_blocks(blocks: Array, playing: Array[Dictionary]) -> void:
		var seen: Dictionary = {}
		for i: int in range(blocks.size()):
			var block: Dictionary = blocks[i]
			var line := _node_line(block)
			if i == MAX_LAYERS:
				_err("E_LIMIT_LAYERS", "a state has at most %d layers" % MAX_LAYERS, line, _node_col(block))
			var name := String(block.get("name", ""))
			var name_col := int(block.get("name_col", 1))
			if not _valid_user_name(name):
				_err("E_RESERVED", "'%s' is reserved and cannot be a user name" % name, line, name_col)
			elif seen.has(name):
				_err("E_DUPLICATE", "layer '%s' is declared more than once in this state" % name, line, name_col)
			seen[name] = true
			_check_condition(block)
			for expr: Variant in block.get("lines", []):
				_check_playing_expr(expr, playing)

	func _check_sections(sections: Array, playing: Array[Dictionary]) -> void:
		var seen: Dictionary = {}
		for section: Dictionary in sections:
			var kind := String(section.get("kind", ""))
			if seen.has(kind):
				_err("E_DUPLICATE", "a state has one %s; this is its second" % kind,
					_node_line(section), _node_col(section))
			seen[kind] = true
			var bars := float(section.get("bars", 0.0))
			if bars < 1.0 or bars != floorf(bars):
				_err("E_RANGE", "the length of an %s is a whole number of bars, 1 or more, not %s" % [
						kind, str(int(bars)) if bars == floorf(bars) else String.num(bars)],
					_node_line(section), int(section.get("bars_col", 1)))
			for expr: Variant in section.get("lines", []):
				_check_playing_expr(expr, playing)

	# The keys and chords: each a scale or whole numbers, and a key wherever chords or a scale()
	# without one need it.
	func _check_keys(items: Array) -> void:
		var file_key := false
		var file_chords: Variant = null
		var keyed_states: Dictionary = {}
		var any_key := false
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			match String(item.get("type", "")):
				"key":
					file_key = true
					_check_key(item)
				"chords":
					file_chords = item
					_check_chords(item)
				"state":
					keyed_states[String(item.get("name", ""))] = item.has("key")
					any_key = any_key or item.has("key")
					if item.has("key"):
						_check_key(item["key"])
					if item.has("chords"):
						_check_chords(item["chords"])
		any_key = any_key or file_key

		var any_chords := file_chords != null
		var state_chords: Dictionary = {}   # state -> whether it has chords of its own
		for item: Variant in items:
			if item is Dictionary and String(item.get("type", "")) == "state":
				state_chords[String(item.get("name", ""))] = item.has("chords")
				any_chords = any_chords or item.has("chords")

		# Per need, let -> the first use of it that the let reads, or {}: "scale" is scale() without
		# a scale, which needs a key; "chord" is chord() or voiced(), which needs a key too; "song"
		# is one of those without a progression, which needs chords.
		var uses := {"scale": {}, "chord": {}, "song": {}}
		var reported: Dictionary = {}
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			var node: Dictionary = item
			var roots: Array = []
			var keyed := file_key
			var chorded := file_chords != null
			var where := "add key D:minor at the top of the file or under the state's header"
			var chords_where := "add chords \"<0 5 3 4>\" at the top of the file or under the state's header"
			match String(node.get("type", "")):
				"let":
					for need: String in uses:
						uses[need][String(node.get("name", ""))] = _first_use(node.get("expr"), uses[need], need)
					# With none in the file at all, a let that nothing plays is wrong too.
					keyed = any_key
					chorded = any_chords
					roots = [node.get("expr")]
				"state":
					var name := String(node.get("name", ""))
					keyed = file_key or bool(keyed_states[name])
					chorded = chorded or bool(state_chords[name])
					roots = (node.get("layers", []) as Array).duplicate()
					for block: Dictionary in node.get("blocks", []):
						roots.append_array(block.get("lines", []))
					for section: Dictionary in node.get("sections", []):
						roots.append_array(section.get("lines", []))
					var own: Variant = node.get("chords", file_chords)
					if own != null and not keyed and not reported.has(own):
						reported[own] = true
						_err("E_NO_KEY", "chords needs a key: add key D:minor at the top of the file or under the header of state '%s'" % name,
							_node_line(own), _node_col(own))
				"stinger":
					where = "a stinger plays in the file's key: add key D:minor at the top of the file"
					chords_where = "a stinger needs the file's chords: add chords \"<0 5 3 4>\" at the top of the file"
					roots = [node.get("expr")]
				"transition":
					var to := String(node.get("to", ""))
					keyed = file_key or bool(keyed_states.get(to, false))
					chorded = chorded or bool(state_chords.get(to, false))
					roots = [node.get("fill")]
			for root: Variant in roots:
				if not keyed:
					var bare := _first_use(root, uses["scale"], "scale")
					if not bare.is_empty() and not reported.has(bare):
						reported[bare] = true
						_err("E_NO_KEY", "scale() without a scale needs a key: %s, or name the scale, as in scale(\"C:minor\")" % where,
							_node_line(bare), _node_col(bare))
				if not chorded:
					var song := _first_use(root, uses["song"], "song")
					if not song.is_empty() and not reported.has(song):
						reported[song] = true
						var called := String(song.get("name", ""))
						_err("E_NO_CHORDS", "%s() without a progression needs chords: %s, or give one, as in %s(\"<0 3 4>\")" % [called, chords_where, called],
							_node_line(song), _node_col(song))
				# Where there are chords without a key, the chords have said so already.
				if not keyed:
					var chord := _first_use(root, uses["chord"], "chord")
					if not chord.is_empty() and not reported.has(chord) \
							and not (chorded and (chord.get("args", []) as Array).is_empty()):
						reported[chord] = true
						_err("E_NO_KEY", "%s() needs a key: %s" % [chord.get("name", ""), where],
							_node_line(chord), _node_col(chord))

	# The first call in an expression, itself or through a let, that needs what `need` names (see
	# _check_keys), or {}.
	func _first_use(node: Variant, lets_found: Dictionary, need: String) -> Dictionary:
		if not (node is Dictionary):
			return {}
		var expr: Dictionary = node
		var name := String(expr.get("name", ""))
		var is_name := String(expr.get("type", "")) == "name"
		if is_name and lets_found.has(name):
			return lets_found[name]
		if not is_name and String(expr.get("type", "")) != "call":
			return {}
		var args: Array = expr.get("args", [])
		var wanted := name == "scale" and args.is_empty() if need == "scale" \
				else CueLib.CHORD_METHODS.has(name) and (need == "chord" or args.is_empty())
		if wanted:
			return expr
		for part: Variant in [expr.get("receiver")] + args:
			var found := _first_use(part, lets_found, need)
			if not found.is_empty():
				return found
		return {}

	func _check_key(node: Dictionary) -> void:
		var text := String(node.get("text", ""))
		if not _valid_scale(text.get_slice(":", 0), text.get_slice(":", 1)) \
				or not bool(CueTheory.parse_scale(text)["ok"]):
			_err("E_UNKNOWN_SCALE", "unknown scale '%s'" % text, _node_line(node),
				int(node.get("text_col", _node_col(node))))

	func _check_chords(node: Dictionary) -> void:
		var string_node: Dictionary = node["expr"]
		_mini_checks(string_node)
		_check_chord(string_node.get("mini"), string_node)

	func _check_chord(node: Variant, string_node: Dictionary) -> void:
		if not (node is Dictionary):
			return
		var mini: Dictionary = node
		var col := _node_col(string_node) + 1 + int(mini.get("col", 0))
		match String(mini.get("type", "")):
			"seq":
				for step: Variant in mini.get("steps", []):
					_check_chord(step, string_node)
			"stack":
				_err("E_CHORD", "one chord at a time: ',' plays two at once", _node_line(string_node), col)
			"choice", "cat":
				for item: Variant in mini.get("items", []):
					_check_chord(item, string_node)
			"step":
				_check_chord(mini.get("term"), string_node)
			"sub":
				_check_chord(mini.get("item"), string_node)
			"atom":
				var text := String(mini.get("text", ""))
				var colour := String(mini.get("suffix", ""))
				if not text.is_valid_int() or absi(CueMini.to_int_clamped(text)) > MAX_NUMBER:
					_err("E_CHORD", "a chord is written as a degree of the key, a whole number, not '%s'" % text,
						_node_line(string_node), col)
				elif not CueTheory.CHORD_COLOURS.has(colour):
					_err("E_CHORD", "unknown chord colour '%s': the colours are %s" % [colour,
						", ".join(CueTheory.chord_colour_names())], _node_line(string_node), col)

	func _check_rules(items: Array) -> void:
		var seen: Array[Dictionary] = []   # the rules above that are sound
		var held: Dictionary = {}   # state -> it has a hold
		var count := 0
		for item: Variant in items:
			if item is Dictionary and item.get("type") == "state":
				held[String(item.get("name", ""))] = item.has("hold")
		for item: Variant in items:
			if not (item is Dictionary) or not item.get("type") in ["rule", "after"]:
				continue
			var rule: Dictionary = item
			var line := _node_line(rule)
			count += 1
			if count == MAX_RULES + 1:
				_err("E_LIMIT_RULES", "a cue has at most %d rules" % MAX_RULES, line, _node_col(rule))
				return   # comparing every pair of a long list is the work the limit is there to stop
			if rule["type"] == "after":
				continue   # _check_after()
			var from := String(rule["from"])
			var to := String(rule["to"])
			var sound := true
			if from != "*" and not states.has(from):
				_err("E_UNKNOWN_STATE", "unknown state '%s'" % from, line, int(rule["from_col"]))
				sound = false
			if not states.has(to):
				_err("E_UNKNOWN_STATE", "unknown state '%s'" % to, line, int(rule["to_col"]))
				sound = false
			if rule["for"] != null and not float(rule["for"]) > 0.0:
				_err("E_RANGE", "for is a number of bars above 0; leave it out to switch at once", line, int(rule["for_col"]))
				sound = false
			var name := String(rule["param"])
			if not params.has(name):
				_err("E_UNKNOWN_PARAM", "unknown param '%s'" % name, line, int(rule["param_col"]))
				continue
			var lo := float(params[name].get("lo", 0.0))
			var hi := float(params[name].get("hi", 1.0))
			var above: bool = rule["above"]
			var threshold := float(rule["threshold"])
			var col := int(rule["threshold_col"])
			if (threshold >= hi) if above else (threshold <= lo):
				_warn("W_RULE_NEVER", "this rule never applies: '%s' stays within %s..%s" % [name, lo, hi], line, col)
				continue
			if (threshold < lo) if above else (threshold > hi):
				_warn("W_RULE_ALWAYS", "this condition always holds: '%s' stays within %s..%s" % [name, lo, hi], line, col)
			if not sound:
				continue
			if from == to:
				_warn("W_RULE_SELF", "this rule never switches: it only keeps '%s' from the rules below; write * -> %s to switch there from other states" % [to, to],
						line, int(rule["from_col"]))
			for earlier: Dictionary in seen:
				if _covers(earlier, rule):
					_warn("W_RULE_NEVER", "this rule never applies: the rule on line %d decides whenever it would" % _node_line(earlier),
							line, _node_col(rule))
					break
				if _flaps(earlier, rule, held):
					_warn("W_RULE_FLAPS", "this rule and the one on line %d lead back and forth with no gap: set their limits apart, or add for or hold" % _node_line(earlier),
							line, col)
					break
			seen.append(rule)

	func _check_after(items: Array) -> void:
		var held: Dictionary = {}   # state -> its hold in bars
		var transitions: Array = []
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			if item.get("type") == "state" and item.has("hold"):
				held[String(item.get("name", ""))] = float(item["hold"])
			elif item.get("type") == "transition":
				transitions.append(item)
		var beats := 4
		for item: Variant in items:
			if item is Dictionary and item.get("type") == "tempo":
				beats = int(item.get("beats", 4))
		var first: Dictionary = {}   # from -> the sound "after" above with the shortest time
		var count := 0
		for item: Variant in items:
			if not (item is Dictionary) or not item.get("type") in ["rule", "after"]:
				continue
			count += 1
			if count > MAX_RULES:
				return   # E_LIMIT_RULES
			if item["type"] != "after":
				continue
			var line := _node_line(item)
			var from := String(item["from"])
			var bars := float(item["bars"])
			var targets: Array = item["targets"]
			var sound := true
			if from == "*":
				_err("E_AFTER_FROM", "after counts from where one state was entered, so it names that state, not *: write a line for each state", line, int(item["from_col"]))
				sound = false
			elif not states.has(from):
				_err("E_UNKNOWN_STATE", "unknown state '%s'" % from, line, int(item["from_col"]))
				sound = false
			if not bars > 0.0:
				_err("E_RANGE", "after takes a number of bars above 0", line, int(item["bars_col"]))
				sound = false
			if targets.size() > MAX_ALTERNATIVES:
				_err("E_LIMIT_ALTERNATIVES", "after chooses between at most %d states" % MAX_ALTERNATIVES, line, int(targets[MAX_ALTERNATIVES]["to_col"]))
				continue
			for target: Dictionary in targets:
				var to := String(target["to"])
				if target["weight"] != null and not (float(target["weight"]) > 0.0 and float(target["weight"]) <= MAX_WEIGHT):
					_err("E_RANGE", "a weight is a number above 0, at most %d" % int(MAX_WEIGHT), line, int(target["weight_col"]))
					sound = false
				if not states.has(to):
					_err("E_UNKNOWN_STATE", "unknown state '%s'" % to, line, int(target["to_col"]))
					sound = false
				elif to == from:
					_err("E_AFTER_SELF", "'%s' cannot lead to itself: without this rule it stays" % to, line, int(target["to_col"]))
					sound = false
			if not sound:
				continue
			var time := maxf(bars, float(held.get(from, 0.0)))
			var gesture := false
			for target: Dictionary in targets:
				var transition := CueLib.find_rule(transitions, from, String(target["to"]))
				var kind := "stop" if transition.has("stop") else "stutter"
				if not transition.has(kind):
					continue
				gesture = true
				var outro := 0
				for section: Dictionary in (states[from] as Dictionary).get("sections", []):
					if section["kind"] == "outro" and not transition.get("skip_outro", false):
						outro = int(section["bars"])
				var length := float(transition[kind].get("value", 0.0) if transition[kind] is Dictionary else transition[kind])
				# Where the switch is for a state entered at the start of the cue: the quant can put
				# it past the time.
				var at := CueScheduler.next_boundary(time, CueLib._quant(transition.get("quant"), "bar", 1), beats)
				if outro == 0 and length > at:
					_warn("W_AFTER_CUT", "the %s of %s bars into '%s' does not fit before the switch out of '%s' at %s bars: it is cut short" % [
							kind, length, target["to"], from, at], line, int(item["bars_col"]))
					break
			if first.has(from) and bars >= float(first[from]["bars"]) and not gesture:
				_warn("W_RULE_NEVER", "this rule never applies: the after on line %d leaves '%s' first" % [_node_line(first[from]), from],
						line, _node_col(item))
			elif not first.has(from) or bars < float(first[from]["bars"]):
				first[from] = item

	func _check_ducks(ast: Dictionary) -> void:
		var ducks: Array = (ast.get("items", []) as Array).filter(func(item: Variant) -> bool:
			return item is Dictionary and item.get("type") == "duck")
		if ducks.is_empty():
			return
		if ducks.size() > MAX_DUCKS:
			var extra: Dictionary = ducks[MAX_DUCKS]
			_err("E_LIMIT_DUCKS", "a cue has at most %d duck statements" % MAX_DUCKS, _node_line(extra), _node_col(extra))
			return
		var played: Dictionary = {}
		var scan := CueScan.instruments(ast)
		for group: String in scan:
			for inst: String in scan[group]:
				played[inst] = true
		var seen: Dictionary = {}
		for duck: Dictionary in ducks:
			var line := _node_line(duck)
			var target := String(duck["target"])
			var trigger := String(duck["trigger"])
			for part: String in ["target", "trigger"]:
				var inst := String(duck[part])
				var col := int(duck[part + "_col"])
				if inst == "*":
					if not played.keys().any(func(name: String) -> bool: return name != trigger and not _is_silent(name)):
						_warn("W_DUCK_UNUSED", "the cue plays nothing that '%s' could duck" % trigger, line, col)
				elif not catalog.has(inst):
					_err("E_UNKNOWN_INSTRUMENT", "unknown instrument '%s'" % inst, line, col)
				elif part == "target" and _is_silent(inst):
					_err("E_DUCK_SILENT", "'%s' makes no sound: it can trigger a duck but not be ducked" % inst, line, col)
				elif not played.has(inst):
					_warn("W_DUCK_UNUSED", "the cue never plays '%s'" % inst, line, col)
			if target == trigger:
				_err("E_DUCK_SELF", "'%s' cannot duck itself" % trigger, line, int(duck["trigger_col"]))
			if seen.has(target + " " + trigger):
				_err("E_DUPLICATE", "duck %s by %s is declared more than once" % [target, trigger], line, _node_col(duck))
			seen[target + " " + trigger] = true
			if duck["to"] != null and not (float(duck["to"]) >= 0.0 and float(duck["to"]) <= 1.0):
				_err("E_RANGE", "a duck goes to a gain between 0 and 1", line, int(duck["to_col"]))
			if duck["over"] != null and not (float(duck["over"]) > 0.0 and float(duck["over"]) <= MAX_DUCK_OVER):
				_err("E_RANGE", "over is a number of bars above 0, at most %d" % MAX_DUCK_OVER, line, int(duck["over_col"]))

	func _is_silent(inst: String) -> bool:
		return catalog.get(inst) is Dictionary and bool((catalog[inst] as Dictionary).get("silent", false))

	# Whether `later` holds only when `earlier` does, so long enough for it, in every state it names.
	func _covers(earlier: Dictionary, later: Dictionary) -> bool:
		if earlier["param"] != later["param"] or earlier["above"] != later["above"]:
			return false
		if earlier["from"] != "*" and earlier["from"] != later["from"]:
			return false
		if float(0.0 if earlier["for"] == null else earlier["for"]) > float(0.0 if later["for"] == null else later["for"]):
			return false
		var a := float(earlier["threshold"])
		var b := float(later["threshold"])
		return a <= b if earlier["above"] else a >= b

	# Two rules that undo each other with nothing to slow them down: the same limit from both
	# sides, or limits that overlap where the first rule does not stay on to block the second.
	func _flaps(first: Dictionary, second: Dictionary, held: Dictionary) -> bool:
		if first["param"] != second["param"] or first["above"] == second["above"] \
				or first["for"] != null or second["for"] != null or first["to"] == second["to"]:
			return false
		if not (second["from"] in ["*", first["to"]] and first["from"] in ["*", second["to"]]):
			return false
		if held.get(first["to"], false) or held.get(second["to"], false):
			return false
		var up := float(first["threshold"] if first["above"] else second["threshold"])
		var down := float(second["threshold"] if first["above"] else first["threshold"])
		# The first rule, where it applies in its own target, keeps the second from deciding.
		return down == up or down > up and first["from"] != "*"

	# An outro is played on the way to another state, by a transition that does not skip it.
	func _check_outros_play(items: Array) -> void:
		var transitions: Array = items.filter(func(item: Variant) -> bool:
			return item is Dictionary and item.get("type") == "transition")
		for name: String in states:
			for section: Dictionary in (states[name] as Dictionary).get("sections", []):
				if section["kind"] != "outro":
					continue
				var others := states.keys().filter(func(other: String) -> bool: return other != name)
				if others.is_empty():
					_warn("W_OUTRO_NEVER", "this outro never plays: there is no other state to leave '%s' for" % name,
						_node_line(section), _node_col(section))
				elif others.all(func(other: String) -> bool:
						return CueLib.find_rule(transitions, name, other).get("skip_outro", false)):
					_warn("W_OUTRO_NEVER", "this outro never plays: every transition out of '%s' skips it" % name,
						_node_line(section), _node_col(section))

	func _check_condition(block: Dictionary) -> void:
		var line := _node_line(block)
		var margin: Variant = block.get("margin")
		if margin != null and float(margin) < 0.0:
			_err("E_RANGE", "a layer's margin cannot be negative", line, int(block.get("margin_col", 1)))
		if block.get("fade") != null and float(block["fade"]) < 0.0:
			_err("E_RANGE", "a layer's fade cannot be negative", line, int(block.get("fade_col", 1)))
		var name := String(block.get("param", ""))
		if not params.has(name):
			_err("E_UNKNOWN_PARAM", "unknown param '%s'" % name, line, int(block.get("param_col", 1)))
			return
		var declared: Dictionary = params[name]
		var lo := float(declared.get("lo", 0.0))
		var hi := float(declared.get("hi", 1.0))
		if lo >= hi:
			return # reported at the param
		var above := bool(block.get("above", true))
		var threshold := float(block.get("threshold", 0.0))
		var back := float(margin) if margin != null else CueLib.default_margin(lo, hi, threshold, above)
		var col := int(block.get("threshold_col", 1))
		if threshold >= hi if above else threshold <= lo:
			_warn("W_LAYER_NEVER", "this layer is never on: '%s' stays within %s..%s" % [name, lo, hi], line, col)
		elif CueLib.layer_is_on(above, threshold, back, lo if above else hi, true):
			_warn("W_LAYER_STAYS", "once on, this layer never goes off: '%s' cannot get %s back past %s" % [
					name, back, threshold], line, col)

	func _check_bind(node: Dictionary) -> void:
		var inst := String(node.get("inst", ""))
		var control := String(node.get("control", ""))
		var param := String(node.get("param", ""))
		var line := _node_line(node)
		if not catalog.has(inst):
			_err("E_UNKNOWN_INSTRUMENT", "unknown instrument '%s'" % inst, line,
				int(node.get("inst_col", _node_col(node))))
		else:
			var entry: Variant = catalog.get(inst)
			var controls: Variant = {}
			if entry is Dictionary:
				controls = (entry as Dictionary).get("controls", [])
			var known := controls is Array and (controls as Array).has(control)
			if not known:
				var has := ", ".join(PackedStringArray(controls as Array)) if controls is Array else ""
				_err("E_UNKNOWN_CONTROL", "instrument '%s' has no '%s' control; it has: %s" % [inst, control, has],
					line, int(node.get("control_col", _node_col(node))))
			elif control == "velocity" or control == "legato":
				_err("E_BIND_CONTROL", "bind cannot drive '%s', which is set when a note starts: write .%s(game(\"%s\")) on the pattern" % [
						control, control, param], line, int(node.get("control_col", _node_col(node))))
		if not params.has(param):
			_err("E_UNKNOWN_PARAM", "unknown param '%s'" % param, line,
				int(node.get("param_col", _node_col(node))))

	func _check_tempo_bind(node: Dictionary) -> void:
		var line := _node_line(node)
		var param := String(node["param"])
		if not params.has(param):
			_err("E_UNKNOWN_PARAM", "unknown param '%s'" % param, line, int(node["param_col"]))
		if not (float(node["lo"]) > 0.0 and float(node["hi"]) > 0.0):
			_err("E_RANGE", "a bound tempo goes between two numbers of bpm above 0", line, int(node["range_col"]))

	# The tempo has one owner: the states and their transitions, or one bind.
	func _check_tempo_owners(items: Array) -> void:
		var bound := 0   # the line of the first bind tempo
		for item: Variant in items:
			if item is Dictionary and item.get("type") == "tempo_bind":
				if bound > 0:
					_err("E_DUPLICATE", "tempo is bound more than once", _node_line(item), _node_col(item))
				else:
					bound = _node_line(item)
		if bound == 0:
			return
		for item: Variant in items:
			if not (item is Dictionary):
				continue
			if item.get("type") == "state" and item.has("tempo"):
				_err("E_BIND_CONFLICT", "state '%s' has a tempo, but the bind on line %d drives the tempo: remove one of the two" % [
						item.get("name", ""), bound], _node_line(item), int(item["tempo_col"]))
			elif item.get("type") == "transition" and item.has("glide"):
				_err("E_BIND_CONFLICT", "a transition's tempo glide does nothing where the bind on line %d drives the tempo: remove one of the two" % bound,
						_node_line(item), int(item["glide_col"]))

	func _expr(node: Variant) -> String:
		if not (node is Dictionary):
			return "unknown"
		var expr: Dictionary = node
		match String(expr.get("type", "")):
			"number":
				return "number"
			"string":
				_mini_checks(expr)
				return "pattern"
			"name":
				return _expr_name(expr)
			"call":
				return _expr_call(expr)
		return "unknown"

	func _expr_name(node: Dictionary) -> String:
		var name := String(node.get("name", ""))
		if lets.has(name):
			let_uses[name] = int(let_uses.get(name, 0)) + 1
			return String(lets[name])
		if CueLib.FUNCTIONS.has(name):
			var entry: Dictionary = CueLib.FUNCTIONS[name]
			if int(entry.get("min_args", 0)) == 0:
				var kind := String(entry.get("kind", ""))
				if kind == "constructor" or kind == "signal":
					return "pattern"
				if kind == "method":
					return "transform"
			_err("E_ARITY", "'%s' needs arguments" % name,
				_node_line(node), _node_col(node))
			return "unknown"
		var hint := " (a layer is written: layer NAME when PARAM > 0.5 fade 2:)" if name == "layer" else ""
		_err("E_UNKNOWN_IDENT", "unknown name '%s'%s" % [name, hint],
			_node_line(node), _node_col(node))
		return "unknown"

	func _expr_call(node: Dictionary) -> String:
		var name := String(node.get("name", ""))
		var args: Array = node.get("args", [])
		var receiver: Variant = node.get("receiver")
		var line := _node_line(node)
		var col := _node_col(node)

		if not CueLib.FUNCTIONS.has(name):
			_err("E_UNKNOWN_FUNCTION", "unknown function '%s'" % name, line, col)
			if receiver is Dictionary:
				_expr(receiver)
			for arg: Variant in args:
				_expr(arg)
			return "unknown"

		var entry: Dictionary = CueLib.FUNCTIONS[name]
		var function_kind := String(entry.get("kind", ""))
		var has_receiver := receiver is Dictionary
		var receiver_kind := ""
		if has_receiver:
			receiver_kind = _expr(receiver)

		var also_method := bool(entry.get("also_method", false))
		if has_receiver and not also_method \
				and (function_kind == "constructor" or function_kind == "signal"):
			_err("E_KIND", "'%s' cannot be used as a chain link" % name, line, col)
			for arg: Variant in args:
				_expr(arg)
			return "unknown"

		var min_args := int(entry.get("min_args", 0))
		var max_args := int(entry.get("max_args", 0))
		if args.size() < min_args or (max_args >= 0 and args.size() > max_args):
			_err("E_ARITY", "'%s' takes %s argument(s), got %d" % [
				name,
				str(max_args) if max_args >= 0 else "at least %d" % min_args,
				args.size(),
			], line, col)

		var arg_kinds: Array = entry.get("arg_kinds", [])
		for i: int in range(args.size()):
			var arg: Variant = args[i]
			var actual := _expr(arg)
			if arg_kinds.is_empty():
				continue
			var expected := String(arg_kinds[min(i, arg_kinds.size() - 1)])
			var start := _start(arg)
			if expected == "string":
				var is_string := arg is Dictionary \
						and String((arg as Dictionary).get("type", "")) == "string"
				if not is_string and actual != "unknown":
					_err("E_ARG_TYPE", "expected a string", start.x, start.y)
			elif expected == "numeric" or expected == "pattern":
				if actual == "transform":
					_err("E_KIND", "expected a pattern or number, got a transform",
						start.x, start.y)
			elif expected == "transform":
				if actual == "pattern":
					_err("E_KIND", "expected a transform, got a pattern", start.x, start.y)
				elif actual == "number":
					_err("E_ARG_TYPE", "expected a transform, got a number", start.x, start.y)

		_check_string_call(name, args)

		if not has_receiver:
			if function_kind == "constructor" or function_kind == "signal":
				return "pattern"
			return "transform"

		if function_kind == "constructor" or function_kind == "signal" or function_kind == "method":
			if receiver_kind == "number":
				var start := _start(receiver)
				_err("E_KIND", "cannot call '%s' on a number" % name, start.x, start.y)
				return "unknown"
			return receiver_kind
		return "unknown"

	func _check_string_call(name: String, args: Array) -> void:
		var chords := CueLib.CHORD_METHODS.has(name)
		if name != "s" and name != "scale" and name != "game" and not chords:
			return
		for arg: Variant in args:
			if not (arg is Dictionary):
				continue
			var string_node: Dictionary = arg
			if String(string_node.get("type", "")) != "string":
				continue
			if chords:
				_check_chord(string_node.get("mini"), string_node)
				continue
			var atoms: Array[Dictionary] = []
			_pattern_atoms(string_node.get("mini"), atoms)
			for atom: Dictionary in atoms:
				var text := String(atom.get("text", ""))
				var line := _node_line(string_node)
				var col := _node_col(string_node) + 1 + int(atom.get("col", 0))
				if name == "s":
					if not catalog.has(text):
						_err("E_UNKNOWN_INSTRUMENT", "unknown instrument '%s'" % text,
							line, col)
				elif name == "scale":
					var suffix := String(atom.get("suffix", ""))
					if not _valid_scale(text, suffix):
						_err("E_UNKNOWN_SCALE", "unknown scale '%s:%s'" % [text, suffix],
							line, col)
				elif name == "game":
					if not params.has(text):
						_err("E_UNKNOWN_PARAM", "unknown param '%s'" % text, line, col)

	func _mini_checks(string_node: Dictionary) -> void:
		_walk_mini(string_node.get("mini"), string_node)

	func _walk_mini(node: Variant, string_node: Dictionary) -> void:
		if not (node is Dictionary):
			return
		var mini: Dictionary = node
		match String(mini.get("type", "")):
			"seq":
				var steps: Array = mini.get("steps", [])
				for step: Variant in steps:
					_walk_mini(step, string_node)
			"choice", "stack":
				var items: Array = mini.get("items", [])
				for item: Variant in items:
					_walk_mini(item, string_node)
			"step":
				_walk_mini(mini.get("term"), string_node)
				var mods: Array = mini.get("mods", [])
				for mod: Variant in mods:
					_walk_mini(mod, string_node)
			"sub":
				_walk_mini(mini.get("item"), string_node)
			"cat":
				var cat_items: Array = mini.get("items", [])
				for item: Variant in cat_items:
					_walk_mini(item, string_node)
			"mod":
				_check_mod(mini, string_node)
				var op := String(mini.get("op", ""))
				var arg: Variant = mini.get("arg")
				if (op == "fast" or op == "slow") and arg is Dictionary \
						and String((arg as Dictionary).get("type", "")) == "cat":
					_walk_mini(arg, string_node)

	func _check_mod(mod: Dictionary, string_node: Dictionary) -> void:
		var bad := false
		match String(mod.get("op", "")):
			"euclid":
				bad = int(mod.get("n", 0)) == 0
			"weight":
				bad = float(mod.get("value", 0.0)) <= 0.0
			"rep":
				bad = int(mod.get("count", 0)) < 1
			"fast", "slow":
				var arg: Variant = mod.get("arg")
				bad = arg is Dictionary and String((arg as Dictionary).get("type", "")) == "number" \
						and float((arg as Dictionary).get("value", 0.0)) <= 0.0
			"degrade":
				var prob := float(mod.get("prob", 0.0))
				bad = prob < 0.0 or prob > 1.0
		if bad:
			_err("E_MINI", "invalid mini-notation modifier '%s'" % String(mod.get("op", "")),
				_node_line(string_node),
				_node_col(string_node) + 1 + int(mod.get("col", 0)))

	func _pattern_atoms(node: Variant, out: Array[Dictionary]) -> void:
		if not (node is Dictionary):
			return
		var mini: Dictionary = node
		match String(mini.get("type", "")):
			"seq":
				var steps: Array = mini.get("steps", [])
				for step: Variant in steps:
					_pattern_atoms(step, out)
			"choice", "stack", "cat":
				var items: Array = mini.get("items", [])
				for item: Variant in items:
					_pattern_atoms(item, out)
			"step":
				_pattern_atoms(mini.get("term"), out)
			"sub":
				_pattern_atoms(mini.get("item"), out)
			"atom":
				out.append(mini)

	func _warn_n_without_scale(node: Variant) -> void:
		var scan := {"first": {}, "scale": false}
		_scan_n_scale(node, scan)
		var first: Dictionary = scan["first"]
		if not first.is_empty() and not bool(scan["scale"]):
			_warn("W_N_WITHOUT_SCALE", "n() is used without scale() or chord()",
				_node_line(first), _node_col(first))

	func _scan_n_scale(node: Variant, scan: Dictionary) -> void:
		if not (node is Dictionary):
			return
		var expr: Dictionary = node
		if String(expr.get("type", "")) != "call":
			return
		var name := String(expr.get("name", ""))
		if name == "scale" or CueLib.CHORD_METHODS.has(name):
			scan["scale"] = true
		if name == "n" and (scan["first"] as Dictionary).is_empty():
			scan["first"] = expr
		var receiver: Variant = expr.get("receiver")
		if receiver is Dictionary:
			_scan_n_scale(receiver, scan)
		var args: Array = expr.get("args", [])
		for arg: Variant in args:
			_scan_n_scale(arg, scan)

	func _check_bind_conflicts(playing: Array[Dictionary], binds: Array[Dictionary]) -> void:
		if playing.is_empty() or binds.is_empty():
			return
		var infos: Array[Dictionary] = []
		for expr: Dictionary in playing:
			infos.append(_info(expr))
		for bind: Dictionary in binds:
			var inst := String(bind.get("inst", ""))
			var control := String(bind.get("control", ""))
			var conflict := false
			for info: Dictionary in infos:
				var insts: Dictionary = info["insts"]
				var controls: Dictionary = info["controls"]
				if insts.has(inst) and controls.has(control):
					conflict = true
					break
			if conflict:
				_err("E_BIND_CONFLICT", "bind '%s.%s' conflicts with a played control" % [
					inst, control,
				], _node_line(bind), _node_col(bind))

	## The instruments and controls an expression plays. Lets are looked up, not
	## walked again: each was summarised when it was declared.
	func _info(node: Variant) -> Dictionary:
		var info := {"insts": {}, "controls": {}}
		if not (node is Dictionary):
			return info
		var expr: Dictionary = node
		match String(expr.get("type", "")):
			"name":
				var name := String(expr.get("name", ""))
				if let_info.has(name):
					return let_info[name]
				return info
			"call":
				var call_name := String(expr.get("name", ""))
				var args: Array = expr.get("args", [])
				if call_name == "s":
					var receiver: Variant = expr.get("receiver")
					if receiver is Dictionary:
						_merge_info(info, _info(receiver))
					for arg: Variant in args:
						if arg is Dictionary \
								and String((arg as Dictionary).get("type", "")) == "string":
							var atoms: Array[Dictionary] = []
							_pattern_atoms((arg as Dictionary).get("mini"), atoms)
							for atom: Dictionary in atoms:
								(info["insts"] as Dictionary)[String(atom.get("text", ""))] = true
					return info
				if call_name == "stack" or call_name == "cat" or call_name == "seq":
					for arg: Variant in args:
						_merge_info(info, _info(arg))
					return info
				var receiver: Variant = expr.get("receiver")
				if receiver is Dictionary:
					_merge_info(info, _info(receiver))
				if control_names.has(call_name):
					(info["controls"] as Dictionary)[call_name] = true
				if CueLib.FUNCTIONS.has(call_name):
					var entry: Dictionary = CueLib.FUNCTIONS[call_name]
					var arg_kinds: Array = entry.get("arg_kinds", [])
					for i: int in range(args.size()):
						if arg_kinds.is_empty():
							break
						if String(arg_kinds[min(i, arg_kinds.size() - 1)]) == "transform":
							var transform_info := _info(args[i])
							_merge_controls(info, transform_info)
				return info
		return info

	func _merge_info(target: Dictionary, source: Dictionary) -> void:
		for name: Variant in (source["insts"] as Dictionary).keys():
			(target["insts"] as Dictionary)[name] = true
		_merge_controls(target, source)

	func _merge_controls(target: Dictionary, source: Dictionary) -> void:
		for name: Variant in (source["controls"] as Dictionary).keys():
			(target["controls"] as Dictionary)[name] = true

	func _start(node: Variant) -> Vector2i:
		var current: Variant = node
		while current is Dictionary:
			var current_node: Dictionary = current
			var receiver: Variant = current_node.get("receiver")
			if receiver is Dictionary:
				current = receiver
			else:
				return Vector2i(_node_line(current_node), _node_col(current_node))
		return Vector2i(1, 1)

	func _valid_user_name(name: String) -> bool:
		if name.is_empty():
			return false
		var first := name.unicode_at(0)
		if not ((first >= 97 and first <= 122) or first == 95):
			return false
		for i: int in range(1, name.length()):
			var c := name.unicode_at(i)
			var lower := c >= 97 and c <= 122
			var digit := c >= 48 and c <= 57
			if not (lower or digit or c == 95):
				return false
		return not KEYWORDS.has(name) and (CueLib.FREE_NAMES.has(name) or not CueLib.FUNCTIONS.has(name))

	func _valid_scale(root: String, suffix: String) -> bool:
		if not SCALES.has(suffix):
			return false
		return _scale_root_re.search(root) != null

	func _node_line(node: Dictionary) -> int:
		return max(1, int(node.get("line", 1)))

	func _node_col(node: Dictionary) -> int:
		return max(1, int(node.get("col", 1)))

	func _err(code: String, message: String, line: int, col: int) -> void:
		diags.append({
			"code": code,
			"message": message,
			"line": line,
			"col": col,
			"severity": "error",
		})

	func _warn(code: String, message: String, line: int, col: int) -> void:
		diags.append({
			"code": code,
			"message": message,
			"line": line,
			"col": col,
			"severity": "warning",
		})
