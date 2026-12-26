@tool
extends RefCounted
## What a place in a cue's text is, for completion, the call hint and hover.
##
## The parser stops at the first error and the text is half-typed most of the
## time, so this reads tokens: the lines of the statement around the place, and
## the declarations of the whole text. It never fails; a place it cannot make
## sense of is "nothing".

enum Tok { WORD, NUMBER, STRING, PUNCT }

## Longer lines are not read: nothing is offered or explained on them.
const LONG_LINE: int = 4000
## A statement longer than this is read from here on only.
const MAX_STATEMENT_LINES: int = 1500
const CACHE_SIZE: int = 4000

# Line text -> {tokens: Array, comment: int}. A token is
# [Tok, text, first column, column after it, string closed].
var _cache: Dictionary = {}
# What analyze() and declarations() found in the text as it is: a key asks for
# the same place several times, and a long statement takes a while to read.
var _source: int = 0             # instance id of the TextEdit they were asked about
var _places: Dictionary = {}     # Vector2i(column, line) -> analyze()
var _declared: Dictionary = {}


## Drops everything remembered about lines and texts.
func clear_cache() -> void:
	_cache.clear()
	_forget()


func _forget() -> void:
	_places.clear()
	_declared = {}


func _on_edit(_from_line: int, _to_line: int) -> void:
	_forget()


func _follow(source: TextEdit) -> void:
	if source.get_instance_id() == _source:
		return
	_source = source.get_instance_id()
	_forget()
	if not source.lines_edited_from.is_connected(_on_edit):
		source.lines_edited_from.connect(_on_edit)


func lex(line: String) -> Dictionary:
	var known: Variant = _cache.get(line)
	if known != null:
		return known
	var tokens: Array = []
	var comment := -1
	var length := line.length() if line.length() <= LONG_LINE else 0
	var i := 0
	while i < length:
		var c := line.unicode_at(i)
		var start := i
		if c == 32 or c == 9 or c == 13:
			i += 1
		elif c == 47 and i + 1 < length and line.unicode_at(i + 1) == 47:   # //
			comment = i
			break
		elif c == 34:   # "
			var end := line.find("\"", i + 1)
			i = length if end < 0 else end + 1
			tokens.append([Tok.STRING, line.substr(start + 1, (i if end < 0 else end) - start - 1), start, i, end >= 0])
		elif is_word_start(c):
			while i < length and is_word(line.unicode_at(i)):
				i += 1
			tokens.append([Tok.WORD, line.substr(start, i - start), start, i, true])
		elif is_digit(c) or (c == 45 and i + 1 < length and is_digit(line.unicode_at(i + 1))):
			i += 1
			while i < length and (is_digit(line.unicode_at(i)) \
					or (line.unicode_at(i) == 46 and i + 1 < length and is_digit(line.unicode_at(i + 1)))):
				i += 1
			tokens.append([Tok.NUMBER, line.substr(start, i - start), start, i, true])
		else:
			var two := line.substr(i, 2)
			i += 2 if two == "->" or two == "<-" or two == ".." else 1
			tokens.append([Tok.PUNCT, line.substr(start, i - start), start, i, true])
	var out := {"tokens": tokens, "comment": comment}
	if _cache.size() >= CACHE_SIZE:
		_cache.clear()
	_cache[line] = out
	return out


## The names the text declares: {states, stingers, params, lets}, each a
## dictionary by name. It reads the lines that start a statement, so a broken
## line elsewhere does not hide them.
func declarations(source: TextEdit) -> Dictionary:
	_follow(source)
	if _declared.is_empty():
		_declared = _read_declarations(source)
	return _declared


func _read_declarations(source: TextEdit) -> Dictionary:
	var states: Dictionary = {}
	var stingers: Dictionary = {}
	var params: Dictionary = {}
	var lets: Dictionary = {}
	for i: int in source.get_line_count():
		var line := source.get_line(i)
		if not _starts_statement(line):
			continue
		var tokens: Array = lex(line)["tokens"]
		if tokens.size() < 2 or tokens[1][0] != Tok.WORD:
			continue
		var name: String = tokens[1][1]
		match String(tokens[0][1]):
			"state":
				states[name] = {"line": i}
			"stinger":
				stingers[name] = {"line": i}
			"param":
				var entry := {"line": i, "lo": "0", "hi": "1", "default": ""}
				if tokens.size() > 4 and tokens[2][0] == Tok.NUMBER and tokens[3][1] == "..":
					entry["lo"] = tokens[2][1]
					entry["hi"] = tokens[4][1]
				for t: int in range(2, tokens.size() - 1):
					if tokens[t][1] == "=":
						entry["default"] = tokens[t + 1][1]
				params[name] = entry
			"let":
				var transform := false
				var at := 3
				while at < tokens.size() and tokens[at][1] == "(":
					at += 1
				if at < tokens.size() and tokens[at][0] == Tok.WORD:
					var first: String = tokens[at][1]
					if lets.has(first):
						transform = lets[first]["transform"]
					elif CueLib.FUNCTIONS.has(first):
						transform = CueLib.FUNCTIONS[first]["kind"] == "method" and not CueLib.FUNCTIONS[first].get("also_method", false)
				lets[name] = {"line": i, "transform": transform}
	return {"states": states, "stingers": stingers, "params": params, "lets": lets}


## The place at a line and column (both from 0): {place, prefix, start, call, arg, ...}.
## "prefix" is the part of a word left of the caret and "start" its column.
## "place" is one of:
##   nothing     a comment, a new name, a number, after a finished expression
##   statement   the start of a line that takes a statement
##   expression  where an expression starts; "wants" is pattern, numeric,
##               transform, string or any
##   method      after a dot
##   string      in a string; "of" is instrument, root, mode, note, param
##               or colour (of a chord)
##   word        one of "words" (keywords, "*")
##   state, instrument, control, param    a name of that kind; "of" is the
##               instrument of a control
## "call" and "arg" name the function whose parentheses hold the place, if any.
## The result is kept until the text changes: do not write to it.
func analyze(source: TextEdit, line: int, column: int) -> Dictionary:
	_follow(source)
	var key := Vector2i(column, line)
	var known: Variant = _places.get(key)
	if known == null:
		known = _read_place(source, line, column)
		_places[key] = known
	return known


func _read_place(source: TextEdit, line: int, column: int) -> Dictionary:
	var out := {"place": "nothing", "prefix": "", "start": column, "call": "", "arg": 0, "wants": "",
			"of": "", "words": PackedStringArray()}
	if line < 0 or line >= source.get_line_count():
		return out
	var text := source.get_line(line)
	if text.length() > LONG_LINE:
		return out
	column = clampi(column, 0, text.length())
	var lexed := lex(text)
	if lexed["comment"] >= 0 and column > lexed["comment"]:
		return out

	var head: Array = []
	var string: Array = []
	for token: Array in lexed["tokens"]:
		if token[2] >= column:
			break
		if token[0] == Tok.STRING and (column < token[3] or not token[4]):
			string = token
			break
		if token[0] == Tok.WORD and column <= token[3]:
			out["prefix"] = text.substr(token[2], column - token[2])
			out["start"] = token[2]
			break
		if token[0] == Tok.NUMBER and column <= token[3]:
			return out
		head.append(token)

	var indent := text.length() - text.lstrip(" \t").length()
	var first_on_line := head.is_empty() and string.is_empty()
	if first_on_line and column < indent:
		return out   # in front of the text of a line
	# A key, at the top of the file or under a state's header: its root and then its mode.
	var opener := 2 if indent == 2 else 0
	if not head.is_empty() and head[0][1] == "key" and head[0][2] == opener and string.is_empty():
		if head.size() == 1:
			out["place"] = "string"
			out["of"] = "root"
		elif head.size() == 3 and head[2][1] == ":":
			out["place"] = "string"
			out["of"] = "mode"
		return out
	# A chords line is no call: the colour after a chord's colon is what to complete there.
	if not head.is_empty() and head[0][1] == "chords" and head[0][2] == opener and head.size() == 1 \
			and not string.is_empty():
		_colour_string(out, string, column)
		return out
	# The statement around the place: it starts at a keyword in column 0.
	var from := line
	while from > 0 and line - from < MAX_STATEMENT_LINES and not _starts_statement(source.get_line(from)):
		from -= 1
	# A line in column 0 that starts no statement may still be in open parentheses.
	var before: Array = []
	var statement := ""
	var nested := false   # under the header of a layer, an intro or an outro
	for i: int in range(from, line):
		var tokens: Array = lex(source.get_line(i))["tokens"]
		if tokens.is_empty():
			continue
		var row := source.get_line(i)
		if i == from and _starts_statement(row):
			statement = tokens[0][1]
		# A new layer of a state starts over, whatever the lines above left open.
		if statement == "state" and i > from and row.begins_with("  ") and row.length() > 2 \
				and row[2] != " " and row[2] != "." and not continues(before):
			before.clear()
		if row.begins_with("  ") and row.length() > 2 and row[2] != " " and row[2] != ".":
			nested = tokens.size() > 1 and tokens[0][1] in ["layer", "intro", "outro"] \
					and tokens[tokens.size() - 1][1] == ":"
		before.append_array(tokens)
	if first_on_line and indent == 0 and not continues(before):
		out["place"] = "statement"
		return out
	if from == line and _starts_statement(text):
		statement = head[0][1] if not head.is_empty() else ""
	elif statement == "state" and (indent == 2 or indent == 4 and nested) and first_on_line and not continues(before):
		# Indented by two: a line of the state, or the header of a section. By four: a line of a
		# layer or a section.
		out["place"] = "expression"
		out["wants"] = "pattern"
		out["header"] = indent == 2
		# What may still stand directly under the header of the state.
		var above := source.get_line(line - 1) if line > 0 else ""
		out["settings"] = []
		if indent == 2 and above.begins_with("state "):
			out["settings"] = ["key", "chords"]
		elif indent == 2 and above.begins_with("  key "):
			out["settings"] = ["chords"]
		return out
	elif statement == "state" and (indent == 2 or indent == 4 and nested) and not first_on_line and text[indent] != "." and not continues(before):
		before.clear()
	elif indent == 0 and not continues(before) and not head.is_empty():
		return out
	var tokens: Array = before + head
	if tokens.is_empty():
		return out

	# The clauses of the statement, up to where its expression starts.
	var expression_at := 0
	if not statement.is_empty() and not before.is_empty() and before[0][1] == "state":
		# The header is still in the list: the place is in the first layer or on it.
		expression_at = _find(tokens, ":") + 1
		if expression_at == 0 or first_on_line and indent != 2:
			return out
	elif not statement.is_empty() and tokens[0][1] == statement:
		match statement:
			"let":
				expression_at = _find(tokens, "=") + 1
			"stinger":
				expression_at = _find(tokens, ":") + 1
				if expression_at == 0:
					if string.is_empty():
						_clauses(out, tokens, 2, ["on", "len"])
					return out
			"transition":
				expression_at = _find(tokens, "fill") + 1
				if expression_at == 0:
					if string.is_empty():
						_transition(out, tokens)
					return out
			"bind":
				if string.is_empty():
					_bind(out, tokens)
				return out
			"when":
				_rule(out, tokens)
				return out
			"after":
				_after(out, tokens)
				return out
			"duck":
				_duck(out, tokens)
				return out
			"tuning":
				if tokens.size() == 1 and string.is_empty():
					_words(out, CueTuning.NAMES)
				return out
			"state":
				if tokens.size() == 2:
					_words(out, ["hold", "tempo"])
				elif tokens.size() == 4 and tokens[3][0] == Tok.NUMBER and tokens[2][1] in ["hold", "tempo"]:
					_words(out, ["tempo" if tokens[2][1] == "hold" else "hold"])
				return out
			_:
				return out
		if expression_at == 0:
			return out

	_expression(out, tokens, expression_at, statement == "let")
	if not string.is_empty():
		_in_string(out, string, tokens, column)
	return out


# Whether the next line goes on with the expression of the tokens.
static func continues(tokens: Array) -> bool:
	if tokens.is_empty():
		return false
	var last: String = tokens[tokens.size() - 1][1]
	return tokens[tokens.size() - 1][0] == Tok.PUNCT and (last == "(" or last == ",")


static func _starts_statement(row: String) -> bool:
	var end := 0
	while end < row.length() and is_word(row.unicode_at(end)):
		end += 1
	if end == 0 or end == row.length() or row[end] != " " and row[end] != "\t":
		return false
	var entry: Variant = CueReference.KEYWORDS.get(row.substr(0, end), CueReference.SETTINGS.get(row.substr(0, end)))
	return entry != null and entry["statement"]


static func _find(tokens: Array, text: String) -> int:
	for i: int in tokens.size():
		if tokens[i][0] != Tok.STRING and tokens[i][1] == text:
			return i
	return -1


static func _words(out: Dictionary, words: Array) -> void:
	out["place"] = "word"
	out["words"] = PackedStringArray(words)


# "on quant" and the clauses that may follow, after the first `used` tokens.
static func _clauses(out: Dictionary, tokens: Array, used: int, order: Array) -> void:
	if tokens.size() < used:
		return
	var last: String = tokens[tokens.size() - 1][1]
	if last == "on":
		_words(out, ["now", "beat", "bar"])
	elif tokens[tokens.size() - 1][0] == Tok.NUMBER and tokens.size() > 1 and tokens[tokens.size() - 2][1] == "on":
		_words(out, ["bars", "beats"])
	elif not last in ["fade", "len", "tempo", "stop", "stutter", "into"]:
		var left: Array = order.duplicate()
		for i: int in range(used, tokens.size()):
			var at := left.find(tokens[i][1])
			if at >= 0:
				left = left.slice(at + 1)
		# "into" belongs to "stutter", and a transition has that or "stop".
		var said := tokens.map(func(token: Array) -> Variant: return token[1])
		if not "stutter" in said:
			left.erase("into")
		if "stop" in said:
			left.erase("stutter")
		_words(out, left)


static func _transition(out: Dictionary, tokens: Array) -> void:
	var arrow := _find(tokens, "->")
	if tokens.size() == 1:
		out["place"] = "state"
		out["words"] = PackedStringArray(["*"])
	elif arrow == tokens.size() - 1:
		out["place"] = "state"
	elif arrow > 0:
		if tokens[tokens.size() - 1][1] == "skip":
			_words(out, ["outro"])
		else:
			_clauses(out, tokens, arrow + 2, ["on", "fade", "tempo", "sync", "skip", "stop", "stutter", "into", "fill"])


static func _rule(out: Dictionary, tokens: Array) -> void:
	var size := tokens.size()
	var last: String = tokens[size - 1][1]
	if size == 1:
		out["place"] = "param"
	elif size == 4 and tokens[3][0] == Tok.NUMBER:
		_words(out, ["for"])
	elif last == ":":
		out["place"] = "state"
		out["words"] = PackedStringArray(["*"])
	elif last == "->":
		out["place"] = "state"


static func _after(out: Dictionary, tokens: Array) -> void:
	var last: String = tokens[tokens.size() - 1][1]
	if tokens.size() > 1 and last in [":", "->", "|"]:
		out["place"] = "state"


static func _duck(out: Dictionary, tokens: Array) -> void:
	var size := tokens.size()
	var last: String = tokens[size - 1][1]
	if size == 1:
		out["place"] = "instrument"
		out["words"] = PackedStringArray(["*"])
	elif size == 2:
		_words(out, ["by"])
	elif size == 3 and last == "by":
		out["place"] = "instrument"
	elif size == 4:
		_words(out, ["to", "over"])
	elif size == 6 and tokens[4][1] == "to":
		_words(out, ["over"])


static func _bind(out: Dictionary, tokens: Array) -> void:
	var size := tokens.size()
	if size == 1:
		out["place"] = "instrument"
		out["words"] = PackedStringArray(["tempo"])
	elif size == 3 and tokens[1][1] == "tempo" and tokens[2][1] == "<-":
		out["place"] = "param"
	elif size == 3 and tokens[2][1] == ".":
		out["place"] = "control"
		out["of"] = tokens[1][1]
	elif size > 3 and tokens[size - 1][1] == "<-":
		out["place"] = "param"


static func _expression(out: Dictionary, tokens: Array, from: int, in_let: bool) -> void:
	var stack: Array = []   # [function name, argument index]
	for i: int in range(from, tokens.size()):
		if tokens[i][0] != Tok.PUNCT:
			continue
		match String(tokens[i][1]):
			"(":
				var name := ""
				if i > from and tokens[i - 1][0] == Tok.WORD:
					name = tokens[i - 1][1]
				stack.append([name, 0])
			")":
				stack.pop_back()
			",":
				if not stack.is_empty():
					stack[stack.size() - 1][1] += 1
	for i: int in range(stack.size() - 1, -1, -1):
		# Parentheses of their own, and calls such as rev() that take nothing,
		# leave the call around them.
		var known: Variant = CueLib.FUNCTIONS.get(stack[i][0])
		if known != null and known["max_args"] != 0:
			out["call"] = stack[i][0]
			out["arg"] = stack[i][1]
			break
	var last := "" if tokens.size() <= from else String(tokens[tokens.size() - 1][1])
	var kind := Tok.PUNCT if tokens.size() <= from else int(tokens[tokens.size() - 1][0])
	if kind == Tok.PUNCT and last == ".":
		var receiver := tokens.size() - 2
		if receiver >= from and (tokens[receiver][0] == Tok.WORD or tokens[receiver][0] == Tok.STRING
				or tokens[receiver][1] == ")"):
			out["place"] = "method"
	elif kind == Tok.PUNCT and (last.is_empty() or last == "(" or last == ","):
		out["place"] = "expression"
		out["wants"] = "any" if in_let else "pattern"
		if not stack.is_empty():
			var entry: Variant = CueLib.FUNCTIONS.get(stack[stack.size() - 1][0])
			if entry != null and not (entry["arg_kinds"] as Array).is_empty():
				var kinds: Array = entry["arg_kinds"]
				out["wants"] = kinds[mini(stack[stack.size() - 1][1], kinds.size() - 1)]
			else:
				out["wants"] = "pattern"


# The call a string is the first argument of, and the mini word left of the caret.
static func _in_string(out: Dictionary, string: Array, tokens: Array, column: int) -> void:
	var before: String = String(string[1]).substr(0, column - string[2] - 1)
	var at := before.length()
	while at > 0 and (is_word(before.unicode_at(at - 1)) or before[at - 1] == "#"):
		at -= 1
	out["prefix"] = before.substr(at)
	out["start"] = column - out["prefix"].length()
	out["place"] = "nothing"
	var size := tokens.size()
	if size < 2 or tokens[size - 1][1] != "(" or tokens[size - 2][0] != Tok.WORD:
		return
	var previous := "" if at == 0 else before[at - 1]
	# Colours may be digits, as in "4:7".
	if String(tokens[size - 2][1]) in CueLib.CHORD_METHODS:
		_colour_string(out, string, column)
		return
	if not out["prefix"].is_empty() and is_digit(out["prefix"].unicode_at(0)):
		return
	var of := ""
	match String(tokens[size - 2][1]):
		"s":
			of = "" if previous == ":" else "instrument"
		"game":
			of = "param"
		"note":
			of = "note"
		"scale":
			of = "mode" if previous == ":" else "root"
	if not of.is_empty():
		out["place"] = "string"
		out["of"] = of


# In a string of chords: after "degree:", the colour.
static func _colour_string(out: Dictionary, string: Array, column: int) -> void:
	var before: String = String(string[1]).substr(0, column - string[2] - 1)
	var at := before.length()
	while at > 0 and is_word(before.unicode_at(at - 1)):
		at -= 1
	out["prefix"] = before.substr(at)
	out["start"] = column - out["prefix"].length()
	out["place"] = "nothing"
	if at > 0 and before[at - 1] == ":":
		out["place"] = "string"
		out["of"] = "colour"


static func is_digit(c: int) -> bool:
	return c >= 48 and c <= 57


static func is_word_start(c: int) -> bool:
	return (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95


static func is_word(c: int) -> bool:
	return is_word_start(c) or is_digit(c)
