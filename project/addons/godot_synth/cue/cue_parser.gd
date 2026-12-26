class_name CueParser
extends RefCounted

## Parses a .cue file into its AST, or reports the first syntax error.
##
## Every AST node is a Dictionary with a 1-based `line` and `col`.
## Syntax errors use the diagnostic shape
## {code, message, line, col, severity} and parsing stops at the first one.
##
## Returns {ok: bool, ast: Variant, diagnostics: Array[Dictionary]}.
## ok:  {ok = true,  ast = <program Dictionary>, diagnostics = []}
## err: {ok = false, ast = null, diagnostics = [<one E_SYNTAX diagnostic>]}
## A source past CueValidator's length or nesting limits fails the same way, with
## E_LIMIT_SOURCE or E_LIMIT_DEPTH, because parsing it could overflow the stack.
static func parse(source: String) -> Dictionary:
	if source.length() > CueValidator.MAX_SOURCE_LENGTH:
		var too_long: Array[Dictionary] = [{
			"code": "E_LIMIT_SOURCE",
			"message": "source is longer than %d characters" % CueValidator.MAX_SOURCE_LENGTH,
			"line": 1,
			"col": 1,
			"severity": "error",
		}]
		return {"ok": false, "ast": null, "diagnostics": too_long}
	var text := source.replace("\r", "")
	if text != "" and not text.ends_with("\n"):
		text += "\n"
	var parser := _Parser.new(text)
	var ast: Variant = parser.parse_program()
	if not parser.error.is_empty():
		var diagnostics: Array[Dictionary] = [parser.error]
		return {"ok": false, "ast": null, "diagnostics": diagnostics}
	var none: Array[Dictionary] = []
	return {"ok": true, "ast": ast, "diagnostics": none}


class _Parser:
	var text: String
	var pos: int = 0
	var error: Dictionary = {}
	var _line_starts: PackedInt32Array = []
	var _nesting: int = 0
	# AST height of the expression and of the argument list parsed last.
	var _height: int = 0
	var _args_height: int = 0

	func _init(p_text: String) -> void:
		text = p_text
		_line_starts.append(0)
		for i in range(text.length()):
			if text.unicode_at(i) == 10:
				_line_starts.append(i + 1)

	func parse_program() -> Variant:
		var program: Dictionary = _make_node("program", 0, {"items": []})
		while pos < text.length():
			var c := _peek()
			if c == "\n":
				pos += 1
				continue
			if c == " " or c == "\t":
				_sp()
				if _peek() == "/":
					_expect("//")
					if not error.is_empty():
						return null
					_skip_comment_after_marker()
					if not _consume_newline():
						return null
					continue
				if _peek() == "\n":
					pos += 1
					continue
				_fail(pos, "unexpected indentation")
				var line_start := _line_starts[_line_col(pos).x - 1]
				if _at_rule(line_start):
					error["message"] += ": a rule goes at the top of the file, not indented"
				var header := _nested_header(line_start)
				if header != "":
					error["message"] += ": %s starts a line of a state, indented by two spaces" % _a(header)
				return null
			if c == "/":
				_expect("//")
				if not error.is_empty():
					return null
				_skip_comment_after_marker()
				if not _consume_newline():
					return null
				continue
			var statement: Variant = _parse_statement()
			if statement == null:
				return null
			(program["items"] as Array).append(statement)
		return program

	func _parse_statement() -> Variant:
		var keyword := _match_word(["tempo", "seed", "let", "param", "transition", "stinger", "bind", "state", "key", "chords", "when", "after", "duck", "tuning"])
		if keyword == "":
			# A layer header at column 0: the likeliest way to get here with these letters.
			if not error.is_empty() and text.substr(pos, 6) == "layer ":
				error["message"] += ": a layer belongs inside a state, indented by two spaces"
			elif not error.is_empty() and (text.substr(pos, 6) == "intro " or text.substr(pos, 6) == "outro "):
				error["message"] += ": an %s belongs inside a state, indented by two spaces" % text.substr(pos, 5)
			return null
		var keyword_pos := pos - keyword.length()
		_sp1()
		if not error.is_empty():
			return null
		match keyword:
			"tempo":
				return _parse_tempo(keyword_pos)
			"seed":
				return _parse_seed(keyword_pos)
			"let":
				return _parse_let(keyword_pos)
			"param":
				return _parse_param(keyword_pos)
			"transition":
				return _parse_transition(keyword_pos)
			"stinger":
				return _parse_stinger(keyword_pos)
			"bind":
				return _parse_bind(keyword_pos)
			"state":
				return _parse_state(keyword_pos)
			"key":
				return _parse_key(keyword_pos)
			"chords":
				return _parse_chords(keyword_pos)
			"when":
				return _parse_rule(keyword_pos)
			"after":
				return _parse_after(keyword_pos)
			"duck":
				return _parse_duck(keyword_pos)
			"tuning":
				return _parse_tuning(keyword_pos)
		return null

	# key ROOT:MODE, without quotes. Whether it names a scale is CueValidator's to say.
	func _parse_key(keyword_pos: int) -> Variant:
		var start := pos
		if not _is_letter(_peek()):
			_fail(pos, "expected a key without quotes, as in key D:minor")
			return null
		while _is_letter(_peek()) or _is_digit(_peek()) or _peek() == "#":
			pos += 1
		_expect(":")
		if error.is_empty() and not _is_letter(_peek()):
			_fail(pos, "expected a mode, as in key D:minor")
		if not error.is_empty():
			return null
		while _is_letter(_peek()):
			pos += 1
		var value := text.substr(start, pos - start)
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("key", keyword_pos, {"text": value, "text_col": _col_at(start)})

	# tuning NAME [STEPS] [ROOT], or tuning "path". What the words mean is CueValidator's to say.
	func _parse_tuning(keyword_pos: int) -> Variant:
		var start := pos
		var extra := {"text_col": _col_at(start)}
		if _peek() == "\"":
			pos += 1
			while pos < text.length() and _peek() != "\"" and _peek() != "\n":
				pos += 1
			if _peek() != "\"":
				_fail(pos, "expected a closing quote")
				return null
			extra["path"] = text.substr(start + 1, pos - start - 1)
			pos += 1
		else:
			if not _is_letter(_peek()):
				_fail(pos, "expected a tuning, as in tuning just C or tuning \"res://slendro.tres\"")
				return null
			while _is_letter(_peek()):
				pos += 1
			extra["kind"] = text.substr(start, pos - start)
			var after := pos
			if _sp() > 0 and _is_digit(_peek()):
				var digits := pos
				while _is_digit(_peek()):
					pos += 1
				extra["steps"] = text.substr(digits, mini(pos - digits, 9)).to_int()
				after = pos
			pos = after
			if _sp() > 0 and _is_letter(_peek()):
				var root := pos
				while _is_letter(_peek()) or _is_digit(_peek()) or _peek() == "#":
					pos += 1
				extra["root"] = text.substr(root, pos - root)
				after = pos
			pos = after
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("tuning", keyword_pos, extra)

	func _parse_chords(keyword_pos: int) -> Variant:
		if _peek() != "\"":
			_fail(pos, "chords are written in quotes, as in chords \"<0 5 3 4>\"")
			return null
		var expr: Variant = _parse_string()
		if expr == null:
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("chords", keyword_pos, {"expr": expr})

	# "key" or "chords" when the line at `line_pos` is that setting of a state: the word, a space
	# and then what only a setting can be followed by. A let of that name still plays as a line.
	func _at_setting(line_pos: int) -> String:
		for word: String in ["key", "chords"]:
			if text.substr(line_pos, word.length() + 2) != "  " + word:
				continue
			var i := line_pos + word.length() + 2
			while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
				i += 1
			if i == line_pos + word.length() + 2 or i >= text.length():
				continue
			var next := text[i]
			if _is_letter(next) if word == "key" else (next == "\"" or next == "<" or _is_digit(next)):
				return word
		return ""

	func _parse_tempo(keyword_pos: int) -> Variant:
		var bpm := _number(true)
		if not error.is_empty():
			return null
		var beats := 4
		var unit := 4
		var had := _sp()
		if had > 0 and _is_digit(_peek()):
			beats = _int()
			if not error.is_empty():
				return null
			_expect("/")
			if not error.is_empty():
				return null
			unit = _int()
			if not error.is_empty():
				return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("tempo", keyword_pos, {
			"bpm": bpm["value"],
			"beats": beats,
			"unit": unit,
		})

	func _parse_seed(keyword_pos: int) -> Variant:
		var value := _int()
		if not error.is_empty():
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("seed", keyword_pos, {"value": value})

	func _parse_let(keyword_pos: int) -> Variant:
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		_sp()
		_expect("=")
		if not error.is_empty():
			return null
		_sp()
		var expr: Variant = parse_expr()
		if expr == null:
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("let", keyword_pos, {
			"name": name,
			"name_col": _col_at(name_pos),
			"expr": expr,
		})

	func _parse_param(keyword_pos: int) -> Variant:
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		var lo := 0.0
		var hi := 1.0
		if _sp() > 0 and (_is_digit(_peek()) or _peek() == "-"):
			var first := _number(true, true)
			if not error.is_empty():
				return null
			_expect("..")
			if not error.is_empty():
				return null
			var second := _number(true)
			if not error.is_empty():
				return null
			lo = first["value"]
			hi = second["value"]
		_sp()
		_expect("=")
		if not error.is_empty():
			return null
		_sp()
		var default_pos := pos
		var default_value := _number(true)
		if not error.is_empty():
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("param", keyword_pos, {
			"name": name,
			"name_col": _col_at(name_pos),
			"lo": lo,
			"hi": hi,
			"default": default_value["value"],
			"default_col": _col_at(default_pos),
		})

	func _parse_transition(keyword_pos: int) -> Variant:
		var from_pos := pos
		var from := "*"
		if _peek() == "*":
			pos += 1
		else:
			from = _ident()
			if not error.is_empty():
				return null
		_sp()
		_expect("->")
		if not error.is_empty():
			return null
		_sp()
		var to_pos := pos
		var to := _ident()
		if not error.is_empty():
			return null
		var quant_node: Variant = null
		var fade: Variant = null
		var glide: Variant = null
		var glide_col := 0
		var fill: Variant = null
		if _try_clause("on", ["fade", "tempo", "sync", "skip", "stop", "stutter", "fill"]):
			quant_node = _parse_quant()
			if quant_node == null:
				return null
		if _try_clause("fade", ["tempo", "sync", "skip", "stop", "stutter", "fill"]):
			var fade_number := _number(true)
			if not error.is_empty():
				return null
			fade = fade_number["value"]
		if _try_clause("tempo", ["sync", "skip", "stop", "stutter", "fill"]):
			glide_col = _col_at(pos)
			var glide_number := _number(true)
			if not error.is_empty():
				return null
			glide = glide_number["value"]
		var sync := _try_flag("sync", ["skip", "stop", "stutter", "fill"])
		if not error.is_empty():
			return null
		var skip := _try_clause("skip", ["stop", "stutter", "fill"])
		if skip:
			_expect("outro")
		if not error.is_empty():
			return null
		var stop: Variant = null
		var stop_col := 0
		if _try_clause("stop", ["stutter", "fill"]):
			stop_col = _col_at(pos)
			var stop_number := _number(true)
			if not error.is_empty():
				return null
			stop = stop_number["value"]
		if not error.is_empty():
			return null
		var stutter: Variant = null
		var stutter_col := 0
		var into: Variant = null
		var into_col := 0
		if _try_clause("stutter", ["fill"]):
			stutter_col = _col_at(pos)
			var stutter_number := _number(true)
			if not error.is_empty():
				return null
			stutter = stutter_number["value"]
			if _try_clause("into", ["fill"]):
				into_col = _col_at(pos)
				var into_number := _number(true)
				if not error.is_empty():
					return null
				into = into_number["value"]
		if not error.is_empty():
			return null
		if _try_clause("fill"):
			fill = parse_expr()
			if fill == null:
				return null
		_end_of_line()
		if not error.is_empty():
			return null
		var node := _make_node("transition", keyword_pos, {
			"from": from,
			"from_col": _col_at(from_pos),
			"to": to,
			"to_col": _col_at(to_pos),
			"quant": quant_node,
			"fade": fade,
			"sync": sync,
			"skip_outro": skip,
			"fill": fill,
		})
		if glide != null:
			node.merge({"glide": glide, "glide_col": glide_col})
		if stop != null:
			node.merge({"stop": stop, "stop_col": stop_col})
		if stutter != null:
			node.merge({"stutter": stutter, "stutter_col": stutter_col})
		if into != null:
			node.merge({"into": into, "into_col": into_col})
		return node

	func _parse_stinger(keyword_pos: int) -> Variant:
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		var quant_node: Variant = null
		var length := 1.0
		if _try_clause("on", ["len"]):
			quant_node = _parse_quant()
			if quant_node == null:
				return null
		if _try_clause("len"):
			var length_number := _number(true)
			if not error.is_empty():
				return null
			length = length_number["value"]
		_sp()
		_expect(":")
		if not error.is_empty():
			return null
		_sp()
		var expr: Variant = parse_expr()
		if expr == null:
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("stinger", keyword_pos, {
			"name": name,
			"name_col": _col_at(name_pos),
			"quant": quant_node,
			"len": length,
			"expr": expr,
		})

	func _parse_bind(keyword_pos: int) -> Variant:
		var inst_pos := pos
		var inst := _ident()
		if not error.is_empty():
			return null
		if inst == "tempo" and _peek() != ".":
			return _parse_tempo_bind(keyword_pos)
		_expect(".")
		if not error.is_empty():
			return null
		var control_pos := pos
		var control := _ident()
		if not error.is_empty():
			return null
		_sp()
		_expect("<-")
		if not error.is_empty():
			return null
		_sp()
		var param_pos := pos
		var param := _ident()
		if not error.is_empty():
			return null
		var lo: Variant = null
		var hi: Variant = null
		if _sp() > 0 and (_is_digit(_peek()) or _peek() == "-"):
			var first := _number(true, true)
			if not error.is_empty():
				return null
			_expect("..")
			if not error.is_empty():
				return null
			var second := _number(true)
			if not error.is_empty():
				return null
			lo = first["value"]
			hi = second["value"]
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("bind", keyword_pos, {
			"inst": inst,
			"inst_col": _col_at(inst_pos),
			"control": control,
			"control_col": _col_at(control_pos),
			"param": param,
			"param_col": _col_at(param_pos),
			"lo": lo,
			"hi": hi,
		})

	# bind tempo <- PARAM LO..HI, with the word "tempo" read.
	func _parse_tempo_bind(keyword_pos: int) -> Variant:
		_sp()
		_expect("<-")
		if not error.is_empty():
			return null
		_sp()
		var param_pos := pos
		var param := _ident()
		if not error.is_empty():
			return null
		if _sp() == 0 or not (_is_digit(_peek()) or _peek() == "-"):
			_fail(pos, "bind tempo needs the tempos to go between, as in bind tempo <- %s 90..140" % param)
			return null
		var range_col := _col_at(pos)
		var first := _number(true, true)
		if not error.is_empty():
			return null
		_expect("..")
		if not error.is_empty():
			return null
		var second := _number(true)
		if not error.is_empty():
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("tempo_bind", keyword_pos, {
			"param": param,
			"param_col": _col_at(param_pos),
			"lo": first["value"],
			"hi": second["value"],
			"range_col": range_col,
		})

	# when PARAM >|< NUMBER [for BARS]: FROM|* -> STATE
	func _parse_rule(keyword_pos: int) -> Variant:
		var condition := _parse_comparison("a rule")
		if condition.is_empty():
			return null
		var bars: Variant = null
		var bars_col := 0
		if _try_clause("for"):
			bars_col = _col_at(pos)
			var bars_number := _number(true)
			if not error.is_empty():
				return null
			bars = bars_number["value"]
		_sp()
		var rest := text.substr(pos, 4)
		_expect(":")
		if not error.is_empty():
			if rest.begins_with("and ") or rest.begins_with("or ") or rest.begins_with("&&") or rest.begins_with("||"):
				error["message"] += ": a rule has one condition, param > number or param < number"
			elif bars != null and (rest.begins_with("bar") or rest.begins_with("beat")):
				error["message"] += ": for takes a number of bars alone, as in for 2:"
			return null
		_sp()
		var from_pos := pos
		var from := "*"
		if _peek() == "*":
			pos += 1
		else:
			from = _ident()
			if not error.is_empty():
				return null
		_sp()
		_expect("->")
		if not error.is_empty():
			return null
		_sp()
		var to_pos := pos
		var to := _ident()
		if not error.is_empty():
			return null
		var tail := pos
		_end_of_line()
		if not error.is_empty():
			var word := text.substr(tail, text.find("\n", tail) - tail).strip_edges().replace("\t", " ").get_slice(" ", 0)
			if word == "for":
				error["message"] += ": for comes before the colon, as in when %s %s 0.5 for 2: %s -> %s" % [condition["param"], ">" if condition["above"] else "<", from, to]
			elif word == "hold":
				error["message"] += ": hold goes in the state's header, as in state %s hold 2:" % to
			elif word in ["on", "fade", "sync", "skip", "stop", "stutter", "fill"]:
				error["message"] += ": a rule takes no %s; the switch is that of the transition, as in transition %s -> %s on bar" % [word, from, to]
			return null
		condition.merge({
			"for": bars,
			"for_col": bars_col,
			"from": from,
			"from_col": _col_at(from_pos),
			"to": to,
			"to_col": _col_at(to_pos),
		})
		return _make_node("rule", keyword_pos, condition)

	# after BARS: FROM -> STATE [@W] [| STATE [@W]]... . A from of * is CueValidator's to refuse.
	func _parse_after(keyword_pos: int) -> Variant:
		var bars_col := _col_at(pos)
		var bars := _number(true)
		if not error.is_empty():
			return null
		_sp()
		var rest := text.substr(pos, 4)
		_expect(":")
		if not error.is_empty():
			if rest.begins_with("bar") or rest.begins_with("beat"):
				error["message"] += ": after takes a number of bars alone, as in after 8: intro -> verse"
			return null
		_sp()
		var from_pos := pos
		var from := "*"
		if _peek() == "*":
			pos += 1
		else:
			from = _ident()
			if not error.is_empty():
				return null
		_sp()
		_expect("->")
		if not error.is_empty():
			return null
		var targets: Array = []
		while true:
			_sp()
			var to_pos := pos
			var to := _ident()
			if not error.is_empty():
				return null
			var target := {"to": to, "to_col": _col_at(to_pos), "weight": null, "weight_col": 0}
			targets.append(target)
			_sp()
			if _peek() == "@":
				pos += 1
				_sp()
				target["weight_col"] = _col_at(pos)
				var weight := _number(true)
				if not error.is_empty():
					return null
				target["weight"] = weight["value"]
				_sp()
			if _peek() != "|":
				break
			pos += 1
		var tail := pos
		_end_of_line()
		if not error.is_empty():
			var word := text.substr(tail, text.find("\n", tail) - tail).strip_edges().replace("\t", " ").get_slice(" ", 0)
			if word.begins_with(","):
				error["message"] += ": alternatives are separated by |, as in a -> b | c"
			elif word in ["on", "fade", "sync", "skip", "stop", "stutter", "fill"]:
				error["message"] += ": a rule takes no %s; the switch is that of the transition, as in transition %s -> %s on bar" % [word, from, targets[0]["to"]]
			return null
		return _make_node("after", keyword_pos, {
			"bars": bars["value"],
			"bars_col": bars_col,
			"from": from,
			"from_col": _col_at(from_pos),
			"targets": targets,
		})

	# duck TARGET|* by TRIGGER [to LEVEL] [over BARS]
	func _parse_duck(keyword_pos: int) -> Variant:
		var target_pos := pos
		var target := "*"
		if _peek() == "*":
			pos += 1
		else:
			target = _ident()
			if not error.is_empty():
				return null
		_sp1()
		if not error.is_empty():
			return null
		_expect("by")
		if not error.is_empty():
			error["message"] += ": write duck %s by kick" % target
			return null
		_sp1()
		if not error.is_empty():
			return null
		var trigger_pos := pos
		var trigger := _ident()
		if not error.is_empty():
			return null
		var node := {"target": target, "target_col": _col_at(target_pos),
				"trigger": trigger, "trigger_col": _col_at(trigger_pos),
				"to": null, "to_col": 0, "over": null, "over_col": 0}
		for clause: Array in [["to", ["over"]], ["over", []]]:
			if _try_clause(clause[0], clause[1]):
				node[clause[0] + "_col"] = _col_at(pos)
				var number := _number(true)
				if not error.is_empty():
					return null
				node[clause[0]] = number["value"]
			if not error.is_empty():
				return null
		_end_of_line()
		if not error.is_empty():
			return null
		return _make_node("duck", keyword_pos, node)

	# PARAM >|< NUMBER, as layers and rules write their conditions; {} on an error.
	func _parse_comparison(what: String) -> Dictionary:
		var param_pos := pos
		var param := _ident()
		if not error.is_empty():
			return {}
		_sp()
		var op := _peek()
		if op != ">" and op != "<":
			_fail(pos, "expected '>' or '<'")
			return {}
		pos += 1
		var equals := _peek() == "="
		_sp()
		var threshold := _number(true)
		if not error.is_empty():
			if equals:
				error["message"] += ": %s compares with > or <, not with >= or <=" % what
			return {}
		return {
			"param": param,
			"param_col": _col_at(param_pos),
			"above": op == ">",
			"threshold": threshold["value"],
			"threshold_col": _col_at(threshold["start"]),
		}

	func _parse_state(keyword_pos: int) -> Variant:
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		var hold: Variant = null
		var hold_col := 0
		var tempo: Variant = null
		var tempo_col := 0
		while true:
			if hold == null and _try_clause("hold", ["tempo"] if tempo == null else []):
				hold_col = _col_at(pos)
				var hold_number := _number(true)
				if not error.is_empty():
					return null
				hold = hold_number["value"]
			elif error.is_empty() and tempo == null and _try_clause("tempo", ["hold"] if hold == null else []):
				tempo_col = _col_at(pos)
				var tempo_number := _number(true)
				if not error.is_empty():
					return null
				tempo = tempo_number["value"]
				var after := pos
				if _sp() > 0 and _is_digit(_peek()):
					_fail(pos, "a state's tempo takes no time signature: the meter is that of the file's tempo line, for every state")
					return null
				pos = after
			else:
				break
		if not error.is_empty():
			return null
		_sp()
		_expect(":")
		if not error.is_empty():
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		# "layers" are the state's own lines, "blocks" its named layers, "sections" its intro and
		# outro.
		var layers: Array = []
		var blocks: Array = []
		var sections: Array = []
		# Its key and then its chords, if it has its own, stand directly under the header.
		var settings: Dictionary = {}
		for word: String in ["key", "chords"]:
			if _at_setting(pos) != word:
				continue
			pos += 2
			var setting_pos := pos
			pos += word.length()
			_sp1()
			var setting: Variant = _parse_key(setting_pos) if word == "key" else _parse_chords(setting_pos)
			if setting == null:
				return null
			settings[word] = setting
		# The first line, layer or section must follow the header directly.
		if _at_block(pos):
			var first_block: Variant = _parse_block()
			if first_block == null:
				return null
			blocks.append(first_block)
		elif _at_section(pos) != "":
			var first_section: Variant = _parse_section(_at_section(pos))
			if first_section == null:
				return null
			sections.append(first_section)
		elif not _parse_state_line("  ", layers):
			return null
		while pos < text.length():
			if _skip_blank_line():
				continue
			if _at_block(pos):
				var block: Variant = _parse_block()
				if block == null:
					return null
				blocks.append(block)
			elif _at_section(pos) != "":
				var section: Variant = _parse_section(_at_section(pos))
				if section == null:
					return null
				sections.append(section)
			elif _at_line("  "):
				if not _parse_state_line("  ", layers):
					return null
			else:
				break
		var node := _make_node("state", keyword_pos, {
			"name": name,
			"name_col": _col_at(name_pos),
			"layers": layers,
			"blocks": blocks,
			"sections": sections,
		})
		node.merge(settings)   # only what is written, so that other states read as before
		if hold != null:
			node.merge({"hold": hold, "hold_col": hold_col})
		if tempo != null:
			node.merge({"tempo": tempo, "tempo_col": tempo_col})
		return node

	# Passes over an empty line or a comment line inside a state.
	func _skip_blank_line() -> bool:
		var i := pos
		while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
			i += 1
		if i < text.length() and text.unicode_at(i) == 10:
			pos = i + 1
			return true
		if i + 1 < text.length() and text.unicode_at(i) == 47 and text.unicode_at(i + 1) == 47:
			while i < text.length() and text.unicode_at(i) != 10:
				i += 1
			pos = i + 1
			return true
		return false

	# Whether the line at `pos` is `indent` and then an expression.
	func _at_line(indent: String) -> bool:
		var at := pos + indent.length()
		return text.substr(pos, indent.length()) == indent \
				and at < text.length() and _can_start_expr(text.unicode_at(at))

	# "  layer NAME": before layers existed this was a syntax error, so a let
	# named "layer" still plays as a line.
	func _at_block(line_pos: int) -> bool:
		if text.substr(line_pos, 7) != "  layer":
			return false
		var i := line_pos + 7
		while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
			i += 1
		return i > line_pos + 7 and i < text.length() and _is_ident_start(text[i])

	# "intro" or "outro" when the line at `line_pos` is the header of a section: the word and then
	# a length or a colon. A let of that name still plays as a line.
	func _at_section(line_pos: int) -> String:
		var word := text.substr(line_pos + 2, 5)
		if text.substr(line_pos, 2) != "  " or (word != "intro" and word != "outro"):
			return ""
		var i := line_pos + 7
		while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
			i += 1
		if i >= text.length():
			return ""
		var next := text[i]
		return word if next == ":" or (i > line_pos + 7 and (next == "-" or _is_digit(next))) else ""

	# The word of a header written where only an expression can stand, indented too far.
	func _nested_header(line_pos: int) -> String:
		var i := line_pos
		while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
			i += 1
		if i <= line_pos + 2:
			return ""
		var rest := text.substr(i - 2, text.find("\n", i) - i + 2)
		if _at_block(i - 2) and rest.strip_edges().contains(" when "):
			return "layer"
		return _at_section(i - 2)

	# Whether the line at `line_pos` reads as a rule, however far it is indented.
	func _at_rule(line_pos: int) -> bool:
		var words := text.substr(line_pos, text.find("\n", line_pos) - line_pos).strip_edges().replace("\t", " ")
		if words.begins_with("after "):
			var timed := words.substr(6).strip_edges()
			return timed.contains(":") and timed.contains("->") and timed.get_slice(":", 0).strip_edges().is_valid_float()
		if not words.begins_with("when "):
			return false
		words = words.substr(5).strip_edges()
		var i := 0
		while i < words.length() and _is_ident_char(words[i]):
			i += 1
		var rest := words.substr(i).strip_edges()
		return i > 0 and (rest.begins_with(">") or rest.begins_with("<"))

	func _a(header: String) -> String:
		return ("a " if header == "layer" else "an ") + header

	func _parse_state_line(indent: String, out: Array) -> bool:
		var header := _nested_header(pos) if indent == "    " else ""
		var setting := _at_setting(pos) if indent == "  " else ""
		var rule := _peek() in [" ", "\t"] and _at_rule(pos)   # at column 0 it is where it should be
		_expect(indent)
		var line: Variant = parse_expr() if error.is_empty() else null
		if line != null:
			_end_of_line()
		if not error.is_empty():
			if rule:
				error["message"] += ": a rule goes at the top of the file, not indented"
			elif header != "":
				error["message"] += ": %s cannot sit inside a layer, an intro or an outro; it starts a line of the state, indented by two spaces" % _a(header)
			elif setting != "":
				error["message"] += ": a state's key and then its chords stand directly under its header, once each"
			return false
		out.append(line)
		return true

	# intro N: or outro N: and its lines, indented by four spaces. N is checked by CueValidator.
	func _parse_section(kind: String) -> Variant:
		pos += 2
		var keyword_pos := pos
		pos += 5
		_sp()
		if _peek() == ":":
			_fail(pos, "%s needs its length in whole bars, as in %s 2:" % [_a(kind), kind])
			return null
		var bars_pos := pos
		var bars := _number(true)
		if not error.is_empty():
			return null
		_sp()
		_expect(":")
		if not error.is_empty():
			error["message"] += ": the length is a number of bars alone, as in %s 2:" % kind
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		var lines: Array = []
		# The first line must follow the header directly.
		var first := pos
		while first < text.length() and (text.unicode_at(first) == 32 or text.unicode_at(first) == 9):
			first += 1
		if text.substr(first, 2) == "//":
			_fail(first, "%s needs its first line directly under its header: a comment goes above the header or after that line" % _a(kind))
			return null
		if not _parse_state_line("    ", lines):
			if error["message"] == "expected '    '":
				error["message"] += ": %s needs at least one line, indented by four spaces" % _a(kind)
			return null
		while pos < text.length():
			if _skip_blank_line():
				continue
			if not _at_line("    "):
				break
			if not _parse_state_line("    ", lines):
				return null
		return _make_node("section", keyword_pos, {
			"kind": kind,
			"bars": bars["value"],
			"bars_col": _col_at(bars_pos),
			"lines": lines,
		})

	# layer NAME when PARAM >|< NUMBER [margin N] [fade N]:
	# and its lines, indented by four spaces.
	func _parse_block() -> Variant:
		pos += 2
		var keyword_pos := pos
		pos += 5 # layer
		_sp1()
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		_sp1()
		if not error.is_empty():
			return null
		_expect("when")
		if not error.is_empty():
			return null
		_sp1()
		if not error.is_empty():
			return null
		var condition := _parse_comparison("a layer")
		if condition.is_empty():
			return null
		var margin: Variant = null
		var fade: Variant = null
		var margin_col := 0
		var fade_col := 0
		if _try_clause("margin", ["fade"]):
			margin_col = _col_at(pos)
			var margin_number := _number(true)
			if not error.is_empty():
				return null
			margin = margin_number["value"]
		if _try_clause("fade"):
			fade_col = _col_at(pos)
			var fade_number := _number(true)
			if not error.is_empty():
				return null
			fade = fade_number["value"]
		_sp()
		var rest := text.substr(pos, 6)
		_expect(":")
		if not error.is_empty():
			if rest == "margin":
				error["message"] += ": margin comes before fade"
			elif rest.begins_with("and ") or rest.begins_with("or ") or rest.begins_with("&&") or rest.begins_with("||"):
				error["message"] += ": a layer has one condition, param > number or param < number"
			return null
		_end_of_line()
		if not error.is_empty():
			return null
		var lines: Array = []
		# The first line must follow the header directly.
		if not _parse_state_line("    ", lines):
			if error["message"] == "expected '    '":
				error["message"] += ": a layer's lines are indented by four spaces"
			return null
		while pos < text.length():
			if _skip_blank_line():
				continue
			if not _at_line("    "):
				break
			if not _parse_state_line("    ", lines):
				return null
		condition.merge({
			"name": name,
			"name_col": _col_at(name_pos),
			"margin": margin,
			"margin_col": margin_col,
			"fade": fade,
			"fade_col": fade_col,
			"lines": lines,
		})
		return _make_node("block", keyword_pos, condition)

	func _parse_quant() -> Variant:
		if _is_digit(_peek()):
			var start := pos
			var count := _int()
			if not error.is_empty():
				return null
			_sp1()
			if not error.is_empty():
				return null
			var kind := _match_word(["bars", "beats"])
			if kind == "":
				return null
			return _make_node("quant", start, {"kind": kind, "count": count})
		var word_pos := pos
		var kind := _match_word(["now", "beat", "bar"])
		if kind == "":
			return null
		return _make_node("quant", word_pos, {"kind": kind, "count": 1})

	func parse_expr() -> Variant:
		_nesting += 1
		if _nesting > CueValidator.MAX_NESTING:
			_fail_limit(pos, "expressions nest deeper than %d levels" % CueValidator.MAX_NESTING)
			return null
		var node: Variant = _parse_chain()
		_nesting -= 1
		return node

	func _parse_chain() -> Variant:
		var node: Variant = _parse_primary()
		if node == null:
			return null
		var height := _height
		while true:
			var c := _peek()
			if c == ".":
				pass
			elif c == "\n":
				var i := pos + 1
				var skipped := 0
				while i < text.length() and (text.unicode_at(i) == 32 or text.unicode_at(i) == 9):
					i += 1
					skipped += 1
				if skipped > 0 and i < text.length() and text.unicode_at(i) == 46:
					pos = i
				else:
					break
			else:
				break
			var link_pos := pos
			node = _parse_link(node)
			if node == null:
				return null
			height = maxi(height, _args_height) + 1
			if height > CueValidator.MAX_DEPTH:
				_fail_limit(link_pos, "nesting is deeper than %d levels" % CueValidator.MAX_DEPTH)
				return null
		_height = height
		return node

	func _parse_primary() -> Variant:
		if pos >= text.length():
			_fail(pos, "expected an expression")
			return null
		var c := _peek()
		_height = 1
		if _is_ident_start(c):
			var start := pos
			var name := _ident()
			if not error.is_empty():
				return null
			if _peek() == "(":
				var args: Variant = _parse_args()
				if args == null:
					return null
				_height = _args_height + 1
				return _make_node("call", start, {
					"name": name,
					"args": args,
					"receiver": null,
				})
			return _make_node("name", start, {"name": name})
		if c == "\"":
			return _parse_string()
		if _is_digit(c) or c == "-":
			var value := _number(false)
			if not error.is_empty():
				return null
			return _make_node("number", value["start"], {"value": value["value"]})
		if c == "(":
			pos += 1
			_ws()
			var inner: Variant = parse_expr()
			if inner == null:
				return null
			_ws()
			_expect(")")
			if not error.is_empty():
				return null
			return inner
		_fail(pos, "expected an expression")
		return null

	func _parse_link(receiver: Dictionary) -> Variant:
		pos += 1 # the dot
		var name_pos := pos
		var name := _ident()
		if not error.is_empty():
			return null
		if _peek() != "(":
			_fail(pos, "expected '('")
			return null
		var args: Variant = _parse_args()
		if args == null:
			return null
		return _make_node("call", name_pos, {
			"name": name,
			"args": args,
			"receiver": receiver,
		})

	func _parse_args() -> Variant:
		pos += 1 # (
		var args: Array = []
		var height := 0
		_args_height = 0
		if _peek() == ")":
			pos += 1
			return args
		_ws()
		var first: Variant = parse_expr()
		if first == null:
			return null
		args.append(first)
		height = _height
		while true:
			_ws()
			var c := _peek()
			if c == ",":
				pos += 1
				_ws()
				var next: Variant = parse_expr()
				if next == null:
					return null
				args.append(next)
				height = maxi(height, _height)
			elif c == ")":
				pos += 1
				_args_height = height
				return args
			else:
				_fail(pos, "expected ',' or ')'")
				return null
		return null

	func _parse_string() -> Variant:
		var quote_pos := pos
		pos += 1
		var start := pos
		while pos < text.length() and text.unicode_at(pos) != 34 and text.unicode_at(pos) != 10:
			pos += 1
		var content := text.substr(start, pos - start)
		var mini_result := CueMini.parse(content)
		if not mini_result["ok"]:
			var quote_lc := _line_col(quote_pos)
			var mini_error: Dictionary = mini_result["error"]
			_fail_at(quote_lc.x, quote_lc.y + 1 + int(mini_error["col"]), str(mini_error["message"]),
				str(mini_error.get("code", "E_SYNTAX")))
			return null
		if pos >= text.length() or text.unicode_at(pos) != 34:
			_fail(pos, "unterminated string")
			return null
		pos += 1
		return _make_node("string", quote_pos, {
			"text": content,
			"mini": mini_result["ast"],
		})

	func _sp() -> int:
		var start := pos
		while pos < text.length():
			var c := text.unicode_at(pos)
			if c == 32 or c == 9:
				pos += 1
			else:
				break
		return pos - start

	func _sp1() -> int:
		var count := _sp()
		if count == 0:
			_fail(pos, "expected whitespace")
		return count

	func _ws() -> void:
		while pos < text.length():
			var c := text.unicode_at(pos)
			if c == 32 or c == 9 or c == 10:
				pos += 1
			else:
				break

	func _ident() -> String:
		if not _is_ident_start(_peek_char()):
			_fail(pos, "expected an identifier")
			return ""
		var start := pos
		pos += 1
		while _is_ident_char(_peek_char()):
			pos += 1
		return text.substr(start, pos - start)

	func _number(strict: bool, range_start: bool = false) -> Dictionary:
		var start := pos
		if _peek() == "-":
			pos += 1
			if not _is_digit(_peek()):
				_fail(pos, "expected a digit")
				return {}
		if not _is_digit(_peek()):
			_fail(pos, "expected a number")
			return {}
		while _is_digit(_peek()):
			pos += 1
		if _peek() == ".":
			if _is_digit(_peek(1)):
				pos += 1
				while _is_digit(_peek()):
					pos += 1
			elif _peek(1) == ".":
				if not range_start:
					pos += 1
					_fail(pos, "expected a digit after '.'")
					return {}
			elif strict:
				pos += 1
				_fail(pos, "expected a digit after '.'")
				return {}
		return {"value": text.substr(start, pos - start).to_float(), "start": start}

	func _int() -> int:
		if not _is_digit(_peek()):
			_fail(pos, "expected an integer")
			return 0
		var start := pos
		while _is_digit(_peek()):
			pos += 1
		return CueMini.to_int_clamped(text.substr(start, pos - start))

	func _expect(literal: String) -> void:
		for i in range(literal.length()):
			if pos + i >= text.length() or text.unicode_at(pos + i) != literal.unicode_at(i):
				_fail(pos + i, "expected '%s'" % literal)
				return
		pos += literal.length()

	func _end_of_line() -> void:
		_sp()
		if _peek() == "/":
			_expect("//")
			if not error.is_empty():
				return
			_skip_comment_after_marker()
		if not _consume_newline():
			return

	## Tries an optional clause. `alternatives` are the clause keywords that
	## may still follow at this position; when none of them matches, the error
	## is reported past the longest shared prefix, like the grammar recognizer.
	func _try_clause(keyword: String, alternatives: Array = []) -> bool:
		var save := pos
		if _sp() <= 0:
			pos = save
			return false
		if _starts_with(keyword):
			pos += keyword.length()
			_sp1()
			if not error.is_empty():
				return false
			return true
		var candidates: Array = [keyword]
		candidates.append_array(alternatives)
		for candidate: String in candidates:
			if _starts_with(candidate):
				pos = save
				return false
		var best := 0
		for candidate: String in candidates:
			var matched := 0
			while matched < candidate.length() and _peek(matched) == candidate[matched]:
				matched += 1
			best = maxi(best, matched)
		if best > 0:
			_fail(pos + best, "unexpected input")
			return false
		pos = save
		return false

	## An optional word with no value after it. `alternatives` are the words that may stand here
	## instead.
	func _try_flag(keyword: String, alternatives: Array = []) -> bool:
		var save := pos
		if _sp() <= 0:
			pos = save
			return false
		var matched := 0
		while matched < keyword.length() and _peek(matched) == keyword[matched]:
			matched += 1
		if matched == keyword.length():
			pos += matched
			return true
		for other: String in alternatives:
			if _starts_with(other):
				pos = save
				return false
		for other: String in alternatives:
			var length := 0
			while length < other.length() and _peek(length) == other[length]:
				length += 1
			matched = maxi(matched, length)
		if matched > 0:
			_fail(pos + matched, "unexpected input")
		pos = save
		return false

	func _starts_with(literal: String) -> bool:
		if pos + literal.length() > text.length():
			return false
		return text.substr(pos, literal.length()) == literal

	func _match_word(candidates: Array) -> String:
		var best := ""
		var best_len := -1
		for candidate: String in candidates:
			var matched := 0
			while matched < candidate.length() and pos + matched < text.length() \
					and text.unicode_at(pos + matched) == candidate.unicode_at(matched):
				matched += 1
			if matched > best_len:
				best_len = matched
				best = candidate
		if best_len < best.length():
			_fail(pos + best_len, "unexpected input")
			return ""
		pos += best.length()
		return best

	func _skip_comment_after_marker() -> void:
		while pos < text.length() and text.unicode_at(pos) != 10:
			pos += 1

	func _consume_newline() -> bool:
		if _peek() != "\n":
			_fail(pos, "expected end of line")
			return false
		pos += 1
		return true

	func _col_at(offset: int) -> int:
		return _line_col(offset).y

	func _line_col(offset: int) -> Vector2i:
		var lo := 0
		var hi := _line_starts.size() - 1
		while lo < hi:
			var mid := (lo + hi + 1) >> 1
			if _line_starts[mid] <= offset:
				lo = mid
			else:
				hi = mid - 1
		return Vector2i(lo + 1, offset - _line_starts[lo] + 1)

	func _fail(offset: int, message: String) -> void:
		if not error.is_empty():
			return
		var lc := _line_col(offset)
		error = {
			"code": "E_SYNTAX",
			"message": message,
			"line": lc.x,
			"col": lc.y,
			"severity": "error",
		}

	func _fail_limit(offset: int, message: String) -> void:
		var lc := _line_col(offset)
		_fail_at(lc.x, lc.y, message, "E_LIMIT_DEPTH")

	func _fail_at(line: int, col: int, message: String, code: String = "E_SYNTAX") -> void:
		if not error.is_empty():
			return
		error = {
			"code": code,
			"message": message,
			"line": line,
			"col": col,
			"severity": "error",
		}

	func _make_node(node_type: String, offset: int, extra: Dictionary) -> Dictionary:
		var lc := _line_col(offset)
		var node: Dictionary = {"type": node_type, "line": lc.x, "col": lc.y}
		node.merge(extra)
		return node

	func _peek(offset: int = 0) -> String:
		var index := pos + offset
		if index >= 0 and index < text.length():
			return text[index]
		return ""

	func _peek_char() -> String:
		return _peek()

	func _is_digit(c: String) -> bool:
		return c >= "0" and c <= "9"

	func _is_letter(c: String) -> bool:
		return (c >= "a" and c <= "z") or (c >= "A" and c <= "Z")

	func _is_ident_start(c: String) -> bool:
		return _is_letter(c) or c == "_"

	func _is_ident_char(c: String) -> bool:
		return _is_letter(c) or _is_digit(c) or c == "_"

	func _can_start_expr(c: int) -> bool:
		return _is_ident_start(String.chr(c)) or c == 34 or (c >= 48 and c <= 57) or c == 45 or c == 40
