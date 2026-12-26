@tool
extends RefCounted
## Where the lines of a recorded take go in a cue: after the last line of a state, as lines of the
## state itself. That is between statements whatever the caret is in, and after a layer, an intro
## or an outro a line indented by two spaces belongs to the state again.

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")


## [param lines] are pattern lines without indentation, [param caret_line] is 0 based,
## [param playing] the state that plays ("" for none). The state is the one that holds the caret,
## else the playing one, else the only one.
##
## Returns {ok, error, state, line, block, source}: block is inserted as whole lines before line
## [code]line[/code] (0 based; the number of lines where it goes after the last), source is the text
## that results.
static func insert(source: String, lines: PackedStringArray, caret_line: int, playing: String = "") -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not parsed["ok"]:
		var first: Dictionary = parsed["diagnostics"][0]
		return _failed("the cue has a syntax error on line %d; fix it, then insert" % first["line"])
	var items: Array = parsed["ast"]["items"]
	var text := source.split("\n")
	var states: Array[Dictionary] = []
	for i in items.size():
		var item: Dictionary = items[i]
		if item.get("type", "") != "state":
			continue
		var header: int = item["line"] - 1
		var next: int = items[i + 1]["line"] - 1 if i + 1 < items.size() else text.size()
		var last := header
		for k in range(header + 1, next):
			var code := text[k].strip_edges()
			if code != "" and not code.begins_with("//"):
				last = k
		# The indented and empty lines below still count as the state for the caret.
		var end := last
		while end + 1 < next and (text[end + 1].strip_edges() == "" or text[end + 1][0] in [" ", "\t"]):
			end += 1
		states.append({"name": item["name"], "from": header, "last": last, "to": end})
	if states.is_empty():
		return _failed("the cue has no state to put the notes in")
	var target := {}
	for state: Dictionary in states:
		if caret_line >= state["from"] and caret_line <= state["to"]:
			target = state
	if target.is_empty():
		for state: Dictionary in states:
			if state["name"] == playing:
				target = state
	if target.is_empty() and states.size() == 1:
		target = states[0]
	if target.is_empty():
		return _failed("put the caret in the state that should get the notes")

	var cr := "\r" if source.contains("\r\n") else ""
	var block := PackedStringArray()
	for line: String in lines:
		for part: String in ("  " + line).split("\n"):
			block.append(part + cr)
	var at: int = target["last"] + 1
	var result := text.duplicate()
	for k in block.size():
		result.insert(at + k, block[k])
	# After a last line that had no line break.
	if at == text.size():
		result[at - 1] = result[at - 1].trim_suffix("\r") + cr
		result[result.size() - 1] = result[result.size() - 1].trim_suffix("\r")
		block[block.size() - 1] = block[block.size() - 1].trim_suffix("\r")
	return {"ok": true, "error": "", "state": target["name"], "line": at, "block": "\n".join(block),
			"source": "\n".join(result)}


static func _failed(message: String) -> Dictionary:
	return {"ok": false, "error": message, "state": "", "line": -1, "block": "", "source": ""}
