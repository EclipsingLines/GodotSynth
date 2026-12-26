@tool
extends SyntaxHighlighter
## Highlighting for .cue text. A cue has no construct that spans lines (strings
## end at the newline and there are no block comments), so every line is
## coloured on its own and TextEdit only asks for the lines it draws.
##
## The words come from the tables of the language: CueValidator's keywords,
## CueLib.FUNCTIONS, CueTheory.SCALES and the instrument catalog.

## The colour names set_colors() takes.
const KINDS: PackedStringArray = ["text", "symbol", "keyword", "function", "instrument", "scale",
		"number", "comment", "string", "rest", "bracket", "repeat", "alternation", "probability"]
## Longer lines are left in one colour: nobody reads them, and colouring one
## would slow down every key.
const LONG_LINE: int = 4000

var _colors: Dictionary = {}
var _keywords: Dictionary = {}
var _scales: Dictionary = {}
var _instruments: Dictionary = {}


func _init(instruments: PackedStringArray = PackedStringArray()) -> void:
	for word: String in CueValidator._Run.KEYWORDS:
		_keywords[word] = true
	for word: String in CueTheory.SCALES:
		_scales[word] = true
	set_instruments(instruments)


func set_instruments(names: PackedStringArray) -> void:
	_instruments.clear()
	for word: String in names:
		_instruments[word] = true
	clear_highlighting_cache()


## Replaces the colours. Names that are left out get the colour of "text".
func set_colors(colors: Dictionary) -> void:
	_colors = colors.duplicate()
	clear_highlighting_cache()


func get_color(kind: String) -> Color:
	return _colors.get(kind, _colors.get("text", Color.WHITE))


func _get_line_syntax_highlighting(line: int) -> Dictionary:
	var out: Dictionary = {}
	var last := ""
	var text := get_text_edit().get_line(line)
	if text.length() > LONG_LINE:
		return out
	for span: Array in scan(text):
		# TextEdit wants {column: {"color": Color}} in ascending column order.
		if span[1] != last:
			last = span[1]
			out[span[0]] = {"color": get_color(last)}
	return out


## The line as [start column, colour name] spans, each running to the next one.
func scan(line: String) -> Array:
	var spans: Array = []
	var length := line.length()
	var i := 0
	var in_bind := false
	# Words that are keywords only where the language reads them.
	var words := _words_here(line)
	while i < length:
		var c := line.unicode_at(i)
		var start := i
		if c == 47 and i + 1 < length and line.unicode_at(i + 1) == 47:   # //
			spans.append([i, "comment"])
			break
		if c == 34:   # "
			var end := line.find("\"", i + 1)
			spans.append([i, "string"])
			_scan_mini(line, i + 1, length if end < 0 else end, spans)
			if end < 0:
				break
			spans.append([end, "string"])
			i = end + 1
		elif _is_word_start(c):
			i += 1
			while i < length and _is_word(line.unicode_at(i)):
				i += 1
			var word := line.substr(start, i - start)
			var kind := "text"
			if _keywords.has(word) or words.has(word) and _is_clause(line, start, word):
				kind = "keyword"
				in_bind = in_bind or word == "bind"
			elif in_bind and _instruments.has(word) and i < length and line[i] == ".":
				kind = "instrument"
			elif CueLib.FUNCTIONS.has(word):
				kind = "function"
			spans.append([start, kind])
		elif _is_digit(c) or (c == 45 and i + 1 < length and _is_digit(line.unicode_at(i + 1))):
			spans.append([i, "number"])
			i = _number_end(line, i, length)
		else:
			spans.append([i, "text" if c == 32 or c == 9 else "symbol"])
			i += 1
	return spans


# "when", "after", "for" and "hold" may also be names: the statement starts its line, and a clause has a
# number after it.
static func _is_clause(line: String, start: int, word: String) -> bool:
	if word in ["when", "after"] and line.begins_with(word):
		return start == 0
	if word != "for" and word != "hold":
		return true
	var after := line.substr(start + word.length())
	var rest := after.strip_edges(true, false)
	return rest.length() < after.length() and rest != "" \
			and (_is_digit(rest.unicode_at(0)) or rest.length() > 1 and rest[0] == "-" and _is_digit(rest.unicode_at(1)))


static func _words_here(line: String) -> PackedStringArray:
	var first := line.replace("\t", " ").get_slice(" ", 0)
	if first == "when":
		return ["when", "for"]
	if first == "after":
		return ["after"]
	if first == "state":
		return ["hold"]
	if first == "tuning":
		return ["tuning"]
	if first == "duck":
		return ["duck", "by", "to", "over"]
	for word: String in ["key", "chords"]:
		var after_word := line.trim_prefix("  ").trim_prefix(word)
		# The setting, at the top of a file or in a state, not a let of that name.
		if (line.begins_with(word + " ") or line.begins_with("  " + word + " ")) \
				and after_word.strip_edges() != "" and not after_word.strip_edges().begins_with("//"):
			return [word]
	if line.begins_with("transition "):
		return ["sync", "skip", "outro", "stop", "stutter", "into"]
	for word: String in ["intro", "outro"]:
		var rest := line.substr(7).strip_edges(true, false)
		# The header of a section, not a let of that name: the word, then a length or a colon.
		if line.begins_with("  " + word) and rest != "" and (rest[0] == ":" \
				or line.length() > 7 and (line[7] == " " or line[7] == "\t") and (rest[0] == "-" or _is_digit(rest.unicode_at(0)))):
			return [word]
	if not line.begins_with("  layer"):
		return []
	var after := line.substr(7)
	var name := after.strip_edges(true, false)
	return ["layer", "when", "margin"] if name.length() < after.length() and name != "" \
			and _is_word_start(name.unicode_at(0)) else []


# The mini-notation between two quotes: columns from..to-1.
func _scan_mini(line: String, from: int, to: int, spans: Array) -> void:
	var i := from
	var parens := 0
	while i < to:
		var c := line.unicode_at(i)
		var start := i
		if _is_word_start(c):
			i = _mini_word_end(line, i, to)
			var word := line.substr(start, i - start)
			# root:mode colours as a scale, when the mode is one.
			if i < to and line[i] == ":":
				var end := _mini_word_end(line, i + 1, to)
				if _scales.has(line.substr(i + 1, end - i - 1)):
					spans.append([start, "scale"])
					i = end
					continue
			spans.append([start, "instrument" if _instruments.has(word) else "string"])
			continue
		if _is_digit(c) or (c == 45 and i + 1 < to and _is_digit(line.unicode_at(i + 1))):
			spans.append([i, "number"])
			i = _number_end(line, i, to)
			continue
		var kind := "string"
		match c:
			126:   # ~
				kind = "rest"
			91, 93:   # [ ]
				kind = "bracket"
			60, 62, 124:   # < > |
				kind = "alternation"
			44:   # ,
				kind = "repeat" if parens > 0 else "alternation"
			42, 47, 33, 64:   # * / ! @
				kind = "repeat"
			40:
				kind = "repeat"
				parens += 1
			41:
				kind = "repeat"
				parens -= 1
			63:   # ?
				kind = "probability"
		spans.append([i, kind])
		i += 1
		if c == 63 and i < to and _is_digit(line.unicode_at(i)):
			i = _number_end(line, i, to)


static func _mini_word_end(line: String, from: int, to: int) -> int:
	var i := from
	while i < to and (_is_word(line.unicode_at(i)) or line.unicode_at(i) == 35):   # #
		i += 1
	return i


static func _number_end(line: String, from: int, to: int) -> int:
	var i := from + 1
	while i < to and _is_digit(line.unicode_at(i)):
		i += 1
	if i + 1 < to and line.unicode_at(i) == 46 and _is_digit(line.unicode_at(i + 1)):
		i += 2
		while i < to and _is_digit(line.unicode_at(i)):
			i += 1
	return i


static func _is_digit(c: int) -> bool:
	return c >= 48 and c <= 57


static func _is_word_start(c: int) -> bool:
	return (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95


static func _is_word(c: int) -> bool:
	return _is_word_start(c) or _is_digit(c)
