@tool
extends RefCounted
## What completion offers at a place of cue_context.gd, what accepting an entry
## inserts, the call hint and the hover help. The words and their descriptions
## come from the tables of the language: CueReference.KEYWORDS,
## CueLib.FUNCTIONS, CueTheory and the instrument catalog.

const ContextScript = preload("res://addons/godot_synth/cue/editor/cue_context.gd")

## The octaves note names are offered with.
const OCTAVES: PackedStringArray = ["", "2", "3", "4", "5"]
const WRAP: int = 72
## The words of a section and of the clause that skips one, which are no reserved names.
const SECTION_HELP: Dictionary = {
	"intro": ["intro bars:", "Played once when the state is entered, before its lines and layers. Its lines are indented by four spaces. A synced entry skips it.", "intro 2:"],
	"outro": ["outro bars:", "Played when the state is left, before the next one comes in. Its lines are indented by four spaces.", "outro 1:"],
	"stop": ["stop bars", "Winds the state that is left down, as a tape that is switched off, over this many bars before the switch. More than 0, at most 4.", "transition fight -> menu on bar stop 0.5"],
	"stutter": ["stutter bars", "The beat repeat before a drop: over this many bars before the switch the state that is left hangs on one slice and repeats it. More than 0, at most 4.", "transition calm -> fight on bar stutter 1 into 8"],
	"into": ["into n", "How many times a stutter plays its slice: the first n-th of its bars, 2 to 64. Without it, slices of an eighth of a bar.", "transition calm -> fight on bar stutter 2 into 8"],
	"skip": ["skip outro", "Leaves a state without playing its outro.", "transition fight -> menu on beat skip outro"],
}

var context := ContextScript.new()
var catalog: CueCatalog


func _init(p_catalog: CueCatalog) -> void:
	catalog = p_catalog


## The entries at a place: {label, insert, back, kind, name}. "back" is how far
## left of the inserted text's end the caret goes. Unless `explicit` (Ctrl+Space),
## nothing is offered for a word that is complete, or with no word typed except
## after a dot or a quote.
func entries(source: TextEdit, line: int, column: int, explicit: bool) -> Array:
	var at: Dictionary = context.analyze(source, line, column)
	var prefix: String = at["prefix"]
	if not explicit and prefix.is_empty():
		var left := source.get_line(line).substr(0, column)
		var opened: bool = at["place"] in ["method", "control"] and left.ends_with(".") \
				or at["place"] == "string" and (left.ends_with("\"") or at["of"] == "mode" and left.ends_with(":"))
		if not opened:
			return []
	if at["place"] == "nothing":
		return []
	var out: Array = []
	var lower := prefix.to_lower()
	# A note's letter may be either case: the one typed stays.
	var capital := prefix.left(1) if at["place"] == "string" and at["of"] in ["root", "note"] \
			and prefix.left(1) != lower.left(1) else ""
	for entry: Dictionary in _all(source, line, column, at):
		if String(entry["name"]).to_lower().begins_with(lower):
			if not capital.is_empty():
				for part: String in ["name", "insert", "label"]:
					entry[part] = capital + String(entry[part]).substr(1)
			if not explicit and entry["name"] == prefix:
				return []
			out.append(entry)
	return out


static func _entry(name: String, kind: int, insert: String = "", back: int = 0, label: String = "") -> Dictionary:
	return {"name": name, "kind": kind, "insert": name if insert.is_empty() else insert, "back": back,
			"label": name if label.is_empty() else label}


func _all(source: TextEdit, line: int, column: int, at: Dictionary) -> Array:
	var out: Array = []
	var text := source.get_line(line)
	var called := column < text.length() and text[column] == "("
	match String(at["place"]):
		"statement":
			var has: Dictionary = {}
			for i: int in source.get_line_count():
				if i != line:
					has[source.get_line(i).get_slice(" ", 0)] = true
			for word: String in CueReference.KEYWORDS.keys() + CueReference.SETTINGS.keys():
				if CueReference.KEYWORDS.get(word, CueReference.SETTINGS.get(word))["statement"] \
						and not (word in ["tempo", "seed", "key", "chords", "tuning"] and has.has(word)):
					out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, word + " "))
		"word":
			for word: String in at["words"]:
				if word == "skip":
					out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, "skip outro ", 0, "skip outro"))
					continue
				out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, word + ("" if word in ["now", "beat", "bar", "bars", "beats"] else " ")))
		"state":
			var declared: Dictionary = context.declarations(source)
			for name: String in declared["states"]:
				out.append(_entry(name, CodeEdit.KIND_CLASS))
			for word: String in at["words"]:
				out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT))
		"instrument":
			for name: String in catalog.instrument_names():
				out.append(_entry(name, CodeEdit.KIND_NODE_PATH))
			for word: String in at["words"]:   # bind tempo
				out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, word + (" <- " if word == "tempo" else " ")))
		"control":
			var controls: Dictionary = catalog.validator_catalog()
			if controls.has(at["of"]):
				for name: String in controls[at["of"]]["controls"]:
					out.append(_entry(name, CodeEdit.KIND_MEMBER))
		"param":
			for name: String in context.declarations(source)["params"]:
				out.append(_entry(name, CodeEdit.KIND_VARIABLE))
		"method":
			for name: String in _functions():
				var function: Dictionary = CueLib.FUNCTIONS[name]
				if function["kind"] == "method" or function.get("also_method", false):
					out.append(_function(name, called))
		"string":
			_string_entries(out, source, at)
		"expression":
			_expression_entries(out, source, line, at, called)
			if at.get("header", false):
				for word: String in ["intro", "outro"]:
					out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, word + " ", 0, word))
				for word: String in at.get("settings", []):
					out.append(_entry(word, CodeEdit.KIND_PLAIN_TEXT, word + " ", 0, word))
	return out


func _string_entries(out: Array, source: TextEdit, at: Dictionary) -> void:
	match String(at["of"]):
		"instrument":
			for name: String in catalog.instrument_names():
				out.append(_entry(name, CodeEdit.KIND_NODE_PATH))
		"param":
			for name: String in context.declarations(source)["params"]:
				out.append(_entry(name, CodeEdit.KIND_VARIABLE))
		"colour":
			for name: String in CueTheory.chord_colour_names():
				out.append(_entry(name, CodeEdit.KIND_ENUM))
		"mode":
			for name: String in CueTheory.SCALES:
				out.append(_entry(name, CodeEdit.KIND_ENUM))
		"root", "note":
			# A root is followed by its mode, so accepting one goes on to the colon.
			var root: bool = at["of"] == "root"
			for letter: String in CueTheory._PITCH_CLASSES:
				for accidental: String in ["", "#", "b"]:
					for octave: String in OCTAVES:
						var name := letter + accidental + octave
						if CueTheory.note_to_midi(name) >= 0:
							out.append(_entry(name, CodeEdit.KIND_CONSTANT, name + (":" if root else "")))


func _expression_entries(out: Array, source: TextEdit, line: int, at: Dictionary, called: bool) -> void:
	var wants: String = at["wants"]
	var declared: Dictionary = context.declarations(source)
	if wants == "string":
		var call: String = at["call"]
		if call == "s":
			for name: String in catalog.instrument_names():
				out.append(_entry(name, CodeEdit.KIND_NODE_PATH, "\"%s\"" % name, 0, "\"%s\"" % name))
		elif call == "game":
			for name: String in declared["params"]:
				out.append(_entry(name, CodeEdit.KIND_VARIABLE, "\"%s\"" % name, 0, "\"%s\"" % name))
		return
	# A let can only be used below its own line.
	for name: String in declared["lets"]:
		var entry: Dictionary = declared["lets"][name]
		if entry["line"] < line and (wants == "any" or (wants == "transform") == entry["transform"]):
			out.append(_entry(name, CodeEdit.KIND_VARIABLE))
	var groups: Array = []
	match wants:
		"transform":
			groups = ["method"]
		"numeric":
			groups = ["signal", "constructor"]
		"any":
			groups = ["constructor", "signal", "method"]
		_:
			groups = ["constructor", "signal"]
	for group: String in groups:
		for name: String in _functions():
			if CueLib.FUNCTIONS[name]["kind"] == group:
				out.append(_function(name, called))


static func _functions() -> Array:
	var names: Array = CueLib.FUNCTIONS.keys()
	names.sort()
	return names


static func _function(name: String, called: bool) -> Dictionary:
	var function: Dictionary = CueLib.FUNCTIONS[name]
	var kind := CodeEdit.KIND_FUNCTION if function["kind"] != "signal" else CodeEdit.KIND_SIGNAL
	var label := CueReference.signature(name, function)
	if called:
		return _entry(name, kind, name, 0, label)
	if function["max_args"] == 0:
		# A method is written with parentheses, a signal or "silence" without.
		return _entry(name, kind, name + ("()" if function["kind"] == "method" else ""), 0, label)
	# chord() is usually written without its argument, and an empty string would not parse.
	if function["arg_kinds"] == ["string"] and not name in CueLib.CHORD_METHODS:
		return _entry(name, kind, name + "(\"\")", 2, label)
	return _entry(name, kind, name + "()", 1, label)


## The arguments of the call around the place, the current one between two
## U+FFFF characters (CodeEdit's code hint highlights that), or "".
func hint(source: TextEdit, line: int, column: int) -> String:
	var at: Dictionary = context.analyze(source, line, column)
	var function: Variant = CueLib.FUNCTIONS.get(at["call"])
	if function == null or function["max_args"] == 0:
		return ""
	var signature := CueReference.signature(at["call"], function)
	var open := signature.find("(")
	var parts := signature.substr(open + 1, signature.length() - open - 2).split(", ")
	var index := mini(at["arg"], parts.size() - 1)
	parts[index] = String.chr(0xFFFF) + parts[index] + String.chr(0xFFFF)
	return signature.substr(0, open + 1) + ", ".join(parts) + ")"


## What the word at a place means, as a few lines of text, or "".
func help(source: TextEdit, line: int, column: int) -> String:
	if line < 0 or line >= source.get_line_count():
		return ""
	var text := source.get_line(line)
	var tokens: Array = context.lex(text)["tokens"]
	var index := -1
	for i: int in tokens.size():
		if tokens[i][2] <= column and column < tokens[i][3]:
			index = i
	if index < 0:
		return ""
	var token: Array = tokens[index]
	if token[0] == ContextScript.Tok.STRING:
		return _help_in_string(source, line, column, token)
	if token[0] != ContextScript.Tok.WORD:
		return ""
	var word: String = token[1]
	var previous := "" if index == 0 else String(tokens[index - 1][1])
	var next := "" if index + 1 >= tokens.size() else String(tokens[index + 1][1])
	var first := "" if text.begins_with(" ") or text.begins_with("\t") else String(tokens[0][1])
	var declared: Dictionary = context.declarations(source)
	var clause := first in ["transition", "stinger"]
	var section := index == 0 and first == "" and text.begins_with("  " + word) and (next == ":" or next.is_valid_int())
	if section and word in ["intro", "outro"]:
		return section_help(word)
	if CueReference.SETTINGS.has(word) and (first == word and index == 0 and tokens.size() > 1
			or word in ["key", "chords"] and index == 0 and text.begins_with("  " + word + " ") and next != ""):
		return keyword_help(word)
	if first == "when" and word == "for" or first == "state" and word in ["hold", "tempo"] and index >= 2 \
			or word == "tempo" and (first == "bind" and index == 1 or first == "transition" and index > 1) \
			or first == "duck" and (word == "by" and index == 2 or word in ["to", "over"] and index > 3):
		return keyword_help(word)
	if first == "duck" and (index == 1 or index == 3):
		return instrument_help(word)
	if first == "when" and index == 1:
		return param_help(word, declared)
	if first in ["when", "after"] and declared["states"].has(word):
		return state_help(source, word, declared)
	if first == "transition" and (word == "skip" and next == "outro" or word == "outro" and previous == "skip"):
		return section_help("skip")
	if first == "transition" and word == "stop" and not declared["states"].has(word):
		return section_help("stop")
	if first == "transition" and word in ["stutter", "into"] and not declared["states"].has(word):
		return section_help(word)
	if CueReference.KEYWORDS.has(word) and (index == 0 and first == word or clause and index > 0 and word != first
			and not CueReference.KEYWORDS[word]["statement"]):
		return keyword_help(word)
	if first == "transition" and declared["states"].has(word):
		return state_help(source, word, declared)
	if first == "bind" and index == 1:
		return instrument_help(word)
	if first == "bind" and previous == "<-":
		return param_help(word, declared)
	if first in ["state", "stinger", "param", "let"] and index == 1:
		match first:
			"state":
				return state_help(source, word, declared)
			"stinger":
				return _join(["stinger " + word, "A short phrase the game plays over the music.",
						"Example: $CuePlayer.stinger(\"%s\")" % word])
			"param":
				return param_help(word, declared)
	if CueLib.FUNCTIONS.has(word) and (previous == "." or next == "(" or not declared["lets"].has(word)):
		var out := function_help(word)
		if first == "bind" and index >= 3:
			var control_range := _range(String(tokens[1][1]), word)
			if not control_range.is_empty():
				out += "\nOn %s: %s" % [tokens[1][1], control_range]
		return out
	if declared["lets"].has(word):
		return source.get_line(declared["lets"][word]["line"]).strip_edges()
	if declared["params"].has(word):
		return param_help(word, declared)
	if declared["states"].has(word):
		return state_help(source, word, declared)
	return instrument_help(word)


func _help_in_string(source: TextEdit, line: int, column: int, token: Array) -> String:
	var inner: String = token[1]
	var at: int = column - token[2] - 1
	var from := at
	var to := at
	while from > 0 and from <= inner.length() and _in_name(inner, from - 1):
		from -= 1
	while to >= 0 and to < inner.length() and _in_name(inner, to):
		to += 1
	if from < 0 or to <= from:
		return ""
	var word := inner.substr(from, to - from)
	var place: Dictionary = context.analyze(source, line, token[2] + 1 + to)
	if word.contains(":"):
		var colour := word.get_slice(":", 1)
		if word.get_slice(":", 0).is_valid_int() and colour != "" and CueTheory.CHORD_COLOURS.has(colour):
			return colour_help(colour)
		if not CueTheory.parse_scale(word).get("ok", false):
			return instrument_help(word.get_slice(":", 0))
		return scale_help(word)
	match String(place["of"]):
		"instrument":
			return instrument_help(word)
		"param":
			return param_help(word, context.declarations(source))
		"mode":
			return scale_help("C:" + word)
		"note", "root":
			var midi := CueTheory.note_to_midi(word)
			if midi >= 0:
				return _join([word + ": note, MIDI %d" % midi, "Example: note(\"%s\")" % word])
	return ""


static func _in_name(text: String, at: int) -> bool:
	return ContextScript.is_word(text.unicode_at(at)) or text[at] == "#" or text[at] == ":"


static func function_help(name: String) -> String:
	var function: Dictionary = CueLib.FUNCTIONS[name]
	return _join([CueReference.signature(name, function), function["help"], "Example: " + function["example"]])


static func colour_help(colour: String) -> String:
	var shape: Dictionary = CueTheory.CHORD_COLOURS[colour]
	var steps := " ".join((shape.get("steps", shape.get("semitones")) as Array).map(
			func(step: int) -> String: return str(step)))
	var what := "Steps of the key from the degree: " if shape.has("steps") else "Semitones above the degree's note: "
	return _join([colour + ": chord colour", shape["help"], what + steps, "Example: chords \"<0 4:%s>\"" % colour])


static func section_help(word: String) -> String:
	var help_of: Array = SECTION_HELP[word]
	return _join([help_of[0], help_of[1], "Example: " + help_of[2]])


static func keyword_help(word: String) -> String:
	var keyword: Dictionary = CueReference.KEYWORDS.get(word, CueReference.SETTINGS.get(word))
	return _join([keyword["form"], keyword["help"], "Example: " + keyword["example"]])


static func scale_help(scale: String) -> String:
	var parsed := CueTheory.parse_scale(scale)
	if not parsed.get("ok", false):
		return ""
	const NAMES: PackedStringArray = ["c", "c#", "d", "eb", "e", "f", "f#", "g", "ab", "a", "bb", "b"]
	var notes := PackedStringArray()
	for step: int in parsed["steps"]:
		notes.append(NAMES[posmod(parsed["root_midi"] + step, 12)])
	return _join([scale + ": scale", "Notes: " + " ".join(notes), "Example: n(\"0 2 4\").scale(\"%s\")" % scale])


func instrument_help(name: String) -> String:
	if not catalog.has_instrument(name):
		return ""
	var controls := PackedStringArray()
	for control: String in catalog.validator_catalog()[name]["controls"]:
		var control_range := _range(name, control)
		controls.append(control if control_range.is_empty() else "%s %s" % [control, control_range])
	var path := catalog.config_path(name)
	var sound := "Patch: " + path if not path.is_empty() else "Preset: " + catalog.preset_name(name)
	if catalog.is_silent(name):
		sound = "Silent: no sound, a marker for the game"
	return _join([name + ": instrument, " + catalog.role(name), catalog.description(name),
			sound,
			"Controls: " + ", ".join(controls), "Example: s(\"%s\")" % name])


func _range(instrument: String, control: String) -> String:
	if not control in catalog.control_names(instrument):
		return ""
	var bounds := catalog.control_range(instrument, control)
	return "%s..%s" % [_number(bounds.x), _number(bounds.y)]


static func _number(value: float) -> String:
	return str(int(value)) if value == roundf(value) else str(value)


static func param_help(name: String, declared: Dictionary) -> String:
	if not declared["params"].has(name):
		return ""
	var param: Dictionary = declared["params"][name]
	var range_text := "Range %s..%s" % [param["lo"], param["hi"]]
	if not String(param["default"]).is_empty():
		range_text += ", default " + String(param["default"])
	return _join(["param " + name, range_text, "Example: game(\"%s\")" % name])


func state_help(source: TextEdit, name: String, declared: Dictionary) -> String:
	if not declared["states"].has(name):
		return ""
	var line: int = declared["states"][name]["line"]
	var layers := 0
	var sections := PackedStringArray()
	var previous: Array = []
	for i: int in range(line + 1, source.get_line_count()):
		var row := source.get_line(i)
		var tokens: Array = context.lex(row)["tokens"]
		if tokens.is_empty():
			continue
		# A state's own key and chords are no layers.
		if row.begins_with("  key ") or row.begins_with("  chords \""):
			previous = tokens
			continue
		# A line indented by two is a layer, unless the one above goes on into it.
		if row.begins_with("  ") and row.length() > 2 and row[2] != " " and row[2] != "." \
				and not ContextScript.continues(previous):
			if tokens.size() > 2 and tokens[0][1] in ["intro", "outro"] and tokens[1][0] == ContextScript.Tok.NUMBER:
				sections.append("%s of %s bar%s" % [tokens[0][1], tokens[1][1], "" if tokens[1][1] == "1" else "s"])
			else:
				layers += 1
		elif not row.begins_with(" ") and not ContextScript.continues(previous):
			break
		previous = tokens
	var has := "" if sections.is_empty() else " Has an %s." % " and an ".join(sections)
	return _join(["state " + name, "Declared on line %d, %d layer%s.%s" % [line + 1, layers, "" if layers == 1 else "s", has],
			"Example: transition * -> %s on bar" % name])


# The lines, the long ones wrapped: the tooltip does not wrap by itself.
static func _join(lines: Array) -> String:
	var out := PackedStringArray()
	for line: String in lines:
		out.append(wrap_text(line))
	return "\n".join(out)


static func wrap_text(line: String) -> String:
	var out := ""
	var width := 0
	for word: String in line.split(" "):
		if width > 0 and width + 1 + word.length() > WRAP:
			out += "\n"
			width = 0
		elif width > 0:
			out += " "
			width += 1
		out += word
		width += word.length()
	return out
