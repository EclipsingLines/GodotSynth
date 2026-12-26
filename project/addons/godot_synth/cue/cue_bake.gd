class_name CueBake
extends RefCounted
## Bakes a cue for devices that are too slow to play it live: every state, layer, intro, outro,
## fill and stinger is rendered once, and a new cue with the same states, rules and transitions
## plays those recordings through the sample engine. The game code stays as it is, and only the
## path of the cue changes.
##
## A recording is cut into slices of a beat, and the baked cue plays one note per slice. A state
## can so be left on any beat, and one entered part way through sounds from its next beat.
## A slice is followed in the file by the start of the next one, fading as the next note fades in,
## so that the two add up to the recording.
##
## [codeblock]
## var result := CueBake.bake_file("res://music.cue", "res://music_baked", CueCatalog.load_project())
## if not result["ok"]:
##     push_error(result["error"])
## [/codeblock]

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

## The longest loop of a state or layer, in bars, unless "bars" says otherwise.
const DEFAULT_BARS := 8
const DEFAULT_RATE := 44100
## The file that lists what a bake wrote into its folder, and may so write again or remove.
const MANIFEST_SUFFIX := ".bake.json"
## Voices of a baked instrument for each copy it plays: a slice, the one fading, and one spare.
const VOICES := 3
## The most notes a bar of one recording is cut into, where a "stutter" asks for more than a beat.
const MAX_GRID := 48

# The sound of a sample sound fades in over FADE_IN when it starts inside its file, and a note
# that ends without an envelope fades out over FADE_OUT. In seconds, as the sample engine has them.
const FADE_IN := 0.001
const FADE_OUT := 0.008

const USAGE := "usage: cue_bake <cue-file> [--out <res:// folder>] [--bars <most bars of a loop>] [--sample-rate <hz>] [--param <name>=<value>]... [--catalog <instruments.json>]"


# Keeps the notes of one group and drops those of all others.
class GroupSink extends CueOfflineSink:
	func _warn_unknown(_name: String) -> void:
		pass


## Renders the parts of a cue. Writes nothing, so it can run on a thread when [param catalog] can
## make its configurations there. [param options]: "bars" (the longest loop, default
## [constant DEFAULT_BARS]), "sample_rate" (default 44100), "params" ({name: value}, the values the
## cue is baked at, default those it declares), "name" (of the baked cue and its instruments).
## [param progress] is called as (done, total); [param cancelled] is asked now and then.
## Returns {ok, error, diagnostics, name, pieces, cue: the parts of the new cue, notes: Array of
## what the baked cue does not do as the live one does, sample_rate}.
static func render(source: String, catalog: CueCatalog, options := {}, cancelled := Callable(), progress := Callable()) -> Dictionary:
	var bake := Bake.new()
	bake.catalog = catalog
	bake.options = options
	bake.cancelled = cancelled
	bake.progress = progress
	return bake.run(source)


## One entry for every part a bake of [param source] renders, with its instruments, in the form of
## CueScan.instruments(): as many sounds as [method render] asks the catalog for, so that they can
## be made beforehand for a render on a thread. {} for a cue that cannot be read.
static func parts(source: String) -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not parsed.get("ok", false):
		return {}
	var scan: Dictionary = ScanScript.instruments(parsed["ast"])
	var out := {}
	for item: Dictionary in parsed["ast"]["items"]:
		var groups: Array[String] = []
		match String(item.get("type", "")):
			"state":
				for i: int in 1 + (item.get("sections", []) as Array).size():
					groups.append(String(item["name"]))
				for block: Dictionary in item.get("blocks", []):
					groups.append("%s#%s" % [item["name"], block["name"]])
			"stinger":
				groups.append("stingers")
			"transition":
				if item.get("fill") != null:
					groups.append("transitions")
		for group: String in groups:
			out["part%d" % out.size()] = scan.get(group, PackedStringArray())
	return out


## The instrument names and the files of a bake are made from this: [param text] as a name a cue
## can write.
static func safe_name(text: String) -> String:
	var out := ""
	for c: String in text:
		out += c if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9") else "_"
	if out.is_empty() or not (out[0].to_lower() >= "a" and out[0].to_lower() <= "z"):
		out = "cue_" + out
	return out


## Writes what [method render] made into [param dir]: <name>.cue, a .res sound for every part and
## <name>.bake.json, which lists them. A file that is there already is only replaced if that list
## of an earlier bake names it, and those it names that are no longer made are removed. Else
## nothing is written. Call it on the main thread.
## [br][br]The cue finds its sounds only under res://. With another folder (user://), give the
## returned "catalog" to [member CuePlayer.catalog].
## [br][br]Returns {ok, error, cue_path, files, removed, catalog, notes, bytes}.
static func write(rendered: Dictionary, dir: String) -> Dictionary:
	var out := {"ok": false, "error": "", "cue_path": "", "files": [] as Array[String],
			"removed": [] as Array[String], "catalog": null, "notes": rendered.get("notes", []), "bytes": 0}
	if not rendered.get("ok", false):
		out["error"] = String(rendered.get("error", "nothing was rendered"))
		return out
	var name: String = rendered["name"]
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		out["error"] = "cannot make " + dir
		return out
	var manifest_path := dir.path_join(name + MANIFEST_SUFFIX)
	var old: Array = []
	if FileAccess.file_exists(manifest_path):
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
		if not data is Dictionary or not (data as Dictionary).get("files") is Array:
			out["error"] = manifest_path + " is not the list of a bake"
			return out
		var from := str((data as Dictionary).get("source", ""))
		var now := String(rendered.get("source_path", ""))
		if from != "" and now != "" and from != now:
			out["error"] = "%s holds the bake of %s, whose name is the same: bake %s into another folder" % [dir, from, now]
			return out
		# Plain file names only: a list that was edited cannot reach outside the folder.
		old = (data["files"] as Array).filter(func(entry: Variant) -> bool:
				return entry is String and entry != "" and entry == (entry as String).get_file())
	var files: Array[String] = [name + ".cue"]
	for piece: Dictionary in rendered["pieces"]:
		files.append(String(piece["instrument"]) + ".res")
	for file: String in files:
		if FileAccess.file_exists(dir.path_join(file)) and not file in old:
			out["error"] = "%s is there and no bake of this cue made it: nothing was written" % dir.path_join(file)
			return out
	# The list first, so that a bake that is broken off can be made again.
	var listed: Array = old.duplicate()
	for file: String in files:
		if not file in listed:
			listed.append(file)
	var source_path := String(rendered.get("source_path", ""))
	if not _write_manifest(manifest_path, listed, source_path):
		out["error"] = "cannot write " + manifest_path
		return out

	for piece: Dictionary in rendered["pieces"]:
		var path := dir.path_join(String(piece["instrument"]) + ".res")
		var error := ResourceSaver.save(_configuration(piece, rendered["sample_rate"]), path, ResourceSaver.FLAG_COMPRESS)
		if error != OK:
			out["error"] = "cannot write %s: %s" % [path, error_string(error)]
			return out
		out["bytes"] += (piece["data"] as PackedByteArray).size()
	var data := _instruments(rendered["pieces"], dir)
	var instruments: Dictionary = data["instruments"]
	var cue_path := dir.path_join(name + ".cue")
	var file := FileAccess.open(cue_path, FileAccess.WRITE)
	if file == null:
		out["error"] = "cannot write " + cue_path
		return out
	var lines: PackedStringArray = rendered["cue"]
	file.store_string(_text(lines, data))
	file.close()
	for stale: Variant in old:
		var was := String(stale)
		if not was in files and FileAccess.file_exists(dir.path_join(was)):
			if DirAccess.remove_absolute(dir.path_join(was)) == OK:
				out["removed"].append(was)
	if not _write_manifest(manifest_path, files, source_path):
		out["error"] = "cannot write " + manifest_path
		return out

	# user:// paths are refused in a cue's text, so the catalog is made here with res:// in their
	# place and the real paths put back.
	var stand_in := data.duplicate(true)
	for instrument: String in stand_in["instruments"]:
		stand_in["instruments"][instrument]["config"] = "res://" + instrument
	var made: CueCatalog = CatalogScript.from_dict(stand_in)
	for instrument: String in instruments:
		made._inst[instrument]["config"] = instruments[instrument]["config"]
	out["catalog"] = made
	out["cue_path"] = cue_path
	out["files"] = files
	out["ok"] = true
	return out


## [method render] and [method write] for a cue file. [param dir] "" is <cue>_baked beside it.
static func bake_file(cue_path: String, dir: String, catalog: CueCatalog, options := {}) -> Dictionary:
	if not FileAccess.file_exists(cue_path):
		return {"ok": false, "error": "cannot read " + cue_path, "diagnostics": [], "notes": []}
	var base := cue_path.get_file().get_basename()
	if dir.is_empty():
		dir = cue_path.get_base_dir().path_join(base + "_baked")
	# A relative path is one in the project, and the cue needs it written so.
	if dir.is_relative_path():
		dir = "res://".path_join(dir).simplify_path()
	if ".." in dir.split("/"):
		return {"ok": false, "error": "the folder must be inside the project, without \"..\"", "diagnostics": [], "notes": []}
	var given := options.duplicate()
	given["source_path"] = ProjectSettings.localize_path(cue_path) if not cue_path.is_relative_path() else "res://".path_join(cue_path).simplify_path()
	if not given.has("name"):
		given["name"] = base
	if dir.path_join(safe_name(given["name"]) + ".cue").simplify_path() == cue_path.simplify_path():
		return {"ok": false, "error": "the baked cue would replace the cue itself: bake into another folder", "diagnostics": [], "notes": []}
	var rendered := render(FileAccess.get_file_as_string(cue_path), catalog, given)
	if not rendered["ok"]:
		return rendered
	var out := write(rendered, dir)
	out["diagnostics"] = rendered["diagnostics"]
	return out


## The command line, without touching the engine. args = user args after "--".
## Returns {lines: Array[String], exit_code: int, error: String}.
static func run(args: PackedStringArray) -> Dictionary:
	var cue_path := ""
	var dir := ""
	var catalog_path := ""
	var options := {"params": {}}
	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg in ["--out", "--bars", "--sample-rate", "--param", "--catalog"]:
			if i + 1 >= args.size() or args[i + 1].begins_with("--"):
				return {"lines": [], "exit_code": 2, "error": USAGE}
			var value := args[i + 1]
			match arg:
				"--out":
					dir = value
				"--catalog":
					catalog_path = value
				"--bars", "--sample-rate":
					if not value.is_valid_int():
						return {"lines": [], "exit_code": 2, "error": USAGE}
					options["bars" if arg == "--bars" else "sample_rate"] = value.to_int()
				"--param":
					var pair := value.split("=")
					if pair.size() != 2 or not pair[1].is_valid_float():
						return {"lines": [], "exit_code": 2, "error": USAGE}
					options["params"][pair[0]] = pair[1].to_float()
			i += 2
		elif arg.begins_with("--") or not cue_path.is_empty():
			return {"lines": [], "exit_code": 2, "error": USAGE}
		else:
			cue_path = arg
			i += 1
	if cue_path.is_empty():
		return {"lines": [], "exit_code": 2, "error": USAGE}
	var target := dir if not dir.is_empty() else cue_path.get_base_dir()
	if ".." in dir.split("/") or not target.begins_with("res://") and not target.is_relative_path():
		return {"lines": [], "exit_code": 2, "error": "bake into a folder under res:// (--out), as the baked cue names its sounds by path"}
	var catalog: CueCatalog = CatalogScript.load_project() if catalog_path.is_empty() else CatalogScript.load_file(catalog_path)
	if not catalog.errors.is_empty():
		return {"lines": [], "exit_code": 2, "error": "cannot load the instrument catalog: " + "; ".join(catalog.errors)}
	var result := bake_file(cue_path, dir, catalog, options)
	if not result["ok"]:
		var bad := {"ok": false, "error": result["error"], "diagnostics": result.get("diagnostics", [])}
		return {"lines": [JSON.stringify(bad, "", false)], "exit_code": 1, "error": ""}
	var output := {"ok": true, "cue": result["cue_path"], "files": result["files"].size(),
			"removed": result["removed"], "megabytes": snappedf(result["bytes"] / 1048576.0, 0.01),
			"notes": result["notes"], "diagnostics": result["diagnostics"]}
	return {"lines": [JSON.stringify(output, "", false)], "exit_code": 0, "error": ""}


static func _instruments(pieces: Array, dir: String) -> Dictionary:
	var instruments: Dictionary = {}
	for piece: Dictionary in pieces:
		instruments[piece["instrument"]] = {
			"config": dir.path_join(String(piece["instrument"]) + ".res"),
			"role": "drums",   # never tuned again, and a layer that is off costs nothing
			"polyphony": VOICES * int(piece["copies"]),
			# No note outlasts its slice, whatever the tempo does.
			"slice_sec": piece["slice_sec"],
			"controls": {"vowel": {"target": "start", "lo": 0.0, "hi": piece["last"],
					"out_lo": piece["from"], "out_hi": piece["to"]}},
		}
	return {"version": 1, "instruments": instruments}


static func _text(lines: PackedStringArray, data: Dictionary) -> String:
	return "\n".join(PackedStringArray([lines[0], CatalogScript.EMBEDDED_PREFIX + JSON.stringify(data, "", false, true)])
			+ lines.slice(1)) + "\n"


static func _write_manifest(path: String, files: Array, source_path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify({"source": source_path, "files": files}, "\t") + "\n")
	file.close()
	return true


static func _configuration(piece: Dictionary, sample_rate: int) -> SynthSampleConfiguration:
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = piece["stereo"]
	wav.data = piece["data"]
	var config := SynthSampleConfiguration.new()
	config.sample = wav
	config.loop_mode = SynthSampleConfiguration.LOOP_OFF
	config.soft_clip = false   # the recording has been through it
	config.headroom_db = 0.0
	# No envelope: a note that ends fades over FADE_OUT, which the file is made for.
	config.get_parameter("amplitude").set_mod_source(null)
	return config


## One bake in work. See [method CueBake.render].
class Bake extends RefCounted:
	var catalog: CueCatalog
	var options: Dictionary
	var cancelled: Callable
	var progress: Callable

	var ast: Dictionary
	var compiled: Dictionary
	var scan: Dictionary
	var sample_rate: int
	var max_bars: int
	var params: Dictionary
	var name: String
	var source_lines: PackedStringArray
	var diagnostics: Array = []
	var notes: Array[String] = []
	var pieces: Array[Dictionary] = []
	var names: Dictionary = {}
	var grid: Dictionary = {}      # state -> notes in a bar of its recordings
	var stutter_kept: bool = false
	var used_lets: Dictionary = {}   # names of the lets that the lines of markers use
	var markers: Array[Dictionary] = []   # {text, instead, expr, line, group, loop, cycles, cut, kept}
	var recorded: Dictionary = {}   # of the last part: {loop, cycles, cut}
	var cut_states: Dictionary = {}   # states of which a loop, of the lines or a layer, was cut
	var done: int = 0
	var total: int = 1

	func run(source: String) -> Dictionary:
		var loaded: Dictionary = RendererScript._load(source, catalog, null)
		diagnostics = loaded["diagnostics"]
		if not loaded["ok"]:
			var messages := PackedStringArray()
			for d: Dictionary in diagnostics:
				if String(d.get("severity", "")) == "error":
					messages.append("line %d: %s" % [d.get("line", 0), d.get("message", "")])
			return _failure("; ".join(messages))
		if CatalogScript.embedded_in(source) != null:
			return _failure("this cue is baked already")
		ast = loaded["parsed"]["ast"]
		compiled = loaded["compiled"]
		scan = ScanScript.instruments(ast)
		source_lines = source.replace("\r", "").split("\n")
		sample_rate = int(options.get("sample_rate", DEFAULT_RATE))
		if sample_rate < 8000 or sample_rate > 192000:
			return _failure("sample_rate must be from 8000 to 192000")
		max_bars = int(options.get("bars", DEFAULT_BARS))
		if max_bars < 1 or max_bars > RendererScript.MAX_REPEAT_BARS:
			return _failure("bars must be from 1 to %d" % RendererScript.MAX_REPEAT_BARS)
		params = options.get("params", {})
		for param: Variant in params:
			if not compiled["params"].has(param):
				return _failure("'%s' is not a param of the cue" % param)
		name = CueBake.safe_name(String(options.get("name", "baked")))
		if (compiled["states"] as Dictionary).is_empty():
			return _failure("the cue has no state")
		_plan_grid()
		var cue := _checked_markers(_cue())
		if cancelled.is_valid() and cancelled.call():
			return _failure("cancelled")
		if pieces.is_empty():
			return _failure("nothing to bake: no part of the cue makes a sound with its params as they are")
		# Nothing is written for a cue that would not load.
		var checked: Dictionary = CheckerScript.check_source(CueBake._text(cue, CueBake._instruments(pieces, "res://")),
				name + ".cue", catalog.validator_catalog())
		if not checked["ok"]:
			for d: Dictionary in checked["diagnostics"]:
				if d["severity"] == "error":
					return _failure("the baked cue would not load (%s: %s): try fewer \"bars\", or fewer layers" % [d["code"], d["message"]])
		return {"ok": true, "error": "", "source_path": options.get("source_path", ""), "diagnostics": diagnostics, "name": name, "pieces": pieces,
				"cue": cue, "notes": notes, "sample_rate": sample_rate}

	func _failure(message: String) -> Dictionary:
		return {"ok": false, "error": message, "diagnostics": diagnostics, "notes": notes}

	func _note(text: String) -> void:
		if not text in notes:
			notes.append(text)

	# A "stutter" repeats the notes that start in a slice, so the state it leaves needs a note at
	# every place a slice can start: a grid that divides both the beat and the slice.
	func _plan_grid() -> void:
		var beats := int(compiled["tempo"]["beats"])
		for state: String in compiled["states"]:
			grid[state] = beats
		for rule: Dictionary in compiled["transitions"]:
			if float(rule.get("stutter", 0.0)) <= 0.0:
				continue
			for state: String in compiled["states"]:
				if rule["from"] == "*" and state != rule["to"] or rule["from"] == state:
					var finer := _fine_enough(int(grid[state]), _stutter_slice(rule))
					if finer > 0:
						grid[state] = finer

	func _stutter_slice(rule: Dictionary) -> float:
		var bars := float(rule["stutter"])
		var into := int(rule.get("into", 0))
		return bars / float(into if into > 0 else ConductorScript.default_into(bars))

	# The least multiple of `notes` in a bar that has a place at every `slice`, 0 above MAX_GRID.
	func _fine_enough(notes: int, slice: float) -> int:
		var count := notes
		while count <= MAX_GRID:
			if absf(slice * count - roundf(slice * count)) < 1.0e-4:
				return count
			count += notes
		return 0

	func _stutter_fits(rule: Dictionary) -> bool:
		for state: String in compiled["states"]:
			if rule["from"] == "*" and state != rule["to"] or rule["from"] == state:
				var count := float(grid[state]) * _stutter_slice(rule)
				if count < 0.5 or absf(count - roundf(count)) >= 1.0e-4:
					return false
		return true

	# The first line of a node: a chain written over several lines is placed at its last.
	func _first_line(node: Variant) -> int:
		var first := 1 << 30
		if node is Dictionary:
			if node.has("line"):
				first = int(node["line"])
			for key: Variant in node:
				first = mini(first, _first_line(node[key]))
		elif node is Array:
			for child: Variant in node:
				first = mini(first, _first_line(child))
		return first

	# The source of the statement that starts on `line`: the lines that open brackets or a
	# following "." carry on belong to it.
	func _statement(line: int) -> PackedStringArray:
		var out := PackedStringArray()
		var depth := 0
		var at := line - 1
		while at < source_lines.size():
			var text := source_lines[at]
			out.append(text)
			var quoted := false
			for i: int in text.length():
				if text[i] == "\"":
					quoted = not quoted
				elif not quoted and text.substr(i, 2) == "//":
					break
				elif not quoted and text[i] in ["(", "["]:
					depth += 1
				elif not quoted and text[i] in [")", "]"]:
					depth -= 1
			at += 1
			if depth <= 0 and not (at < source_lines.size() and source_lines[at].strip_edges().begins_with(".")):
				break
		return out

	# Whether an expression plays markers only, markers among other things, or none: 2, 1 or 0.
	func _markers(expr: Dictionary) -> int:
		var items: Array = (ast["items"] as Array).filter(func(i: Dictionary) -> bool: return i["type"] == "let")
		items.append({"type": "state", "name": "x", "layers": [expr], "blocks": [], "sections": []})
		var found: PackedStringArray = ScanScript.instruments({"items": items}).get("x", PackedStringArray())
		var silent := 0
		for instrument: String in found:
			silent += int(catalog.is_silent(instrument))
		return 0 if silent == 0 else (2 if silent == found.size() else 1)

	# The lines of markers go into the new cue as they are: they cost nothing, and the game hears
	# of their notes as before.
	func _keep_markers(lines: Array, out: PackedStringArray, group: Array) -> void:
		for expr: Dictionary in lines:
			match _markers(expr):
				2:
					out.append(_marker(_statement(_first_line(expr)), "", expr, _first_line(expr), group, recorded))
				1:
					_note("line %d: this line plays markers together with sounds, so its markers are not in the baked cue: give them a line of their own" % _first_line(expr))

	# A statement of markers and its place among the lines: whether it stays is decided at the end.
	# `instead` is written where it does not.
	func _marker(text: PackedStringArray, instead: String, expr: Dictionary, line: int, group: Array, part: Dictionary) -> String:
		markers.append({"text": "\n".join(text), "instead": instead, "expr": expr, "line": line, "group": group,
				"loop": part["loop"], "cycles": part["cycles"], "cut": part.get("cut", false), "kept": true})
		return "\u0002%d" % (markers.size() - 1)

	# The new cue with the markers that are still kept, and the lets they use.
	func _assemble(lines: PackedStringArray) -> PackedStringArray:
		used_lets = {}
		for marker: Dictionary in markers:
			if marker["kept"]:
				_use(marker["expr"])
		var out := PackedStringArray()
		for line: String in lines:
			if line.begins_with("\u0002"):
				var marker: Dictionary = markers[line.substr(1).to_int()]
				var text: String = marker["text"] if marker["kept"] else marker["instead"]
				if text != "":
					out.append(text)
			else:
				out.append(line)
		return _with_lets(out)

	# A copied line must give the game the notes it gave live, where the recording is now: random
	# choices are numbered by their place in the text, which the new cue changes, and a loop that was
	# cut at its longest starts over where the line goes on. What does not compare is left out.
	func _checked_markers(lines: PackedStringArray) -> PackedStringArray:
		# Plain rules first, for what a comparison at the defaults and group by group cannot see.
		for marker: Dictionary in markers:
			var group: Array = marker["group"]
			if group[0] in ["states", "layers"] and cut_states.has(group[1]):
				marker["kept"] = false
				_note("line %d: these markers are left out: a loop of \"%s\", in its lines or a layer, is cut shorter than it repeats and starts over" % [marker["line"], group[1]])
			elif _reads_game(marker["expr"], {}):
				marker["kept"] = false
				_note("line %d: these markers are left out: they read game(), and the recording stays as the params were when it was baked" % marker["line"])
		while true:
			var cue := _assemble(lines)
			var parsed: Dictionary = ParserScript.parse(CueBake._text(cue, CueBake._instruments(pieces, "res://")))
			if not parsed.get("ok", false):
				return cue   # the checker says why
			var made: Dictionary = LibScript.compile(parsed["ast"], 0)
			var differing: Array = []
			for marker: Dictionary in markers:
				if marker["kept"] and not marker["group"] in differing and not _same_notes(made, marker):
					differing.append(marker["group"])
			if differing.is_empty():
				return cue
			for marker: Dictionary in markers:
				if marker["kept"] and marker["group"] in differing:
					marker["kept"] = false
					_note("line %d: these markers are left out: in the baked cue they would not come as they do live, with the recording (random choices are numbered anew, or the loop was cut shorter than the line)" % marker["line"])
		return lines

	# Whether an expression reads game(), itself or through a let.
	func _reads_game(node: Variant, seen: Dictionary) -> bool:
		if node is Array:
			return node.any(func(child: Variant) -> bool: return _reads_game(child, seen))
		if not node is Dictionary:
			return false
		if node.get("name") == "game" and node.get("type") in ["call", "name"]:
			return true
		if node.get("type") == "name" and not seen.has(node.get("name")):
			seen[node.get("name")] = true
			for item: Dictionary in ast["items"]:
				if item["type"] == "let" and item["name"] == node.get("name") and _reads_game(item["expr"], seen):
					return true
		return node.values().any(func(child: Variant) -> bool: return _reads_game(child, seen))

	func _group_pattern(of: Dictionary, group: Array) -> CuePattern:
		match group[0]:
			"states":
				return of["states"].get(group[1])
			"sections":
				return of["sections"].get(group[1], {}).get(group[2], {}).get("pattern")
			"layers":
				return of["layers"][group[1]][group[2]]["pattern"]
			"stingers":
				return of["stingers"][group[1]]["pattern"]
		return of["transitions"][group[1]]["fill"]

	# The markers' notes that start in [0, to), as text.
	func _marker_notes(pattern: CuePattern, to: int) -> PackedStringArray:
		var out := PackedStringArray()
		if pattern == null:
			return out
		var defaults: Dictionary = {}
		for param: String in compiled["params"]:
			defaults[param] = float(compiled["params"][param]["default"])
		for k: int in to:
			for hap: CueHap in pattern.onsets_in(CueFrac.new(k), CueFrac.new(k + 1), {"params": defaults, "t0": 0.0, "count": []}):
				if not hap.value is Dictionary or not catalog.is_silent(String(hap.value.get("s", ""))):
					continue
				var values := PackedStringArray()
				var keys: Array = hap.value.keys()
				keys.sort()
				for key: String in keys:
					var value: Variant = hap.value[key]
					values.append("%s=%s" % [key, snappedf(value, 0.0001) if value is float else value])
				out.append("%.5f %.5f %s" % [hap.whole.begin.to_float(), hap.whole.end.to_float(), ",".join(values)])
		return out

	func _same_notes(made: Dictionary, marker: Dictionary) -> bool:
		var cycles := float(marker["cycles"])
		var span := ceili(cycles)
		if marker["loop"]:
			span = maxi(2 * span, 64)
		var live := _group_pattern(compiled, marker["group"])
		var expected := _marker_notes(live, span)
		if marker["loop"] and marker["cut"]:
			var first := _marker_notes(live, int(cycles))
			expected = PackedStringArray()
			for k: int in ceili(span / cycles):
				for note: String in first:
					var begin := note.get_slice(" ", 0).to_float() + k * cycles
					if begin < span - 1.0e-4:
						expected.append("%.5f %.5f %s" % [begin, note.get_slice(" ", 1).to_float() + k * cycles, note.get_slice(" ", 2)])
		var baked := _marker_notes(_group_pattern(made, marker["group"]), span)
		expected.sort()
		baked.sort()
		return expected == baked

	# Notes the lets an expression uses, and those they use.
	func _use(node: Variant) -> void:
		if node is Array:
			for child: Variant in node:
				_use(child)
		elif node is Dictionary:
			if node.get("type") == "name":
				for item: Dictionary in ast["items"]:
					if item["type"] == "let" and item["name"] == node.get("name") and not used_lets.has(item["name"]):
						used_lets[item["name"]] = int(item["line"])
						_use(item["expr"])
			for key: Variant in node:
				_use(node[key])

	func _with_lets(lines: PackedStringArray) -> PackedStringArray:
		var out := PackedStringArray()
		for line: String in lines:
			if not line.begins_with("\u0001"):
				out.append(line)
			elif used_lets.has(line.substr(1)):
				out.append_array(_statement(used_lets[line.substr(1)]))
		return out

	# The text of the new cue, line by line, rendering each part where it is written. The first
	# line is a comment, under which the instruments go.
	func _cue() -> PackedStringArray:
		var out := PackedStringArray(["// Baked by CueBake: change the cue it was made from and bake again."])
		var items: Array = ast["items"]
		for item: Dictionary in items:
			match String(item.get("type", "")):
				"state":
					total += 1 + (item.get("blocks", []) as Array).size() + (item.get("sections", []) as Array).size()
				"stinger":
					total += 1
				"transition":
					total += 1 if item.get("fill") != null else 0
		total -= 1
		var bound: Variant = compiled.get("tempo_bind")
		var bound_bpm := 0.0
		if bound != null:
			var param: Dictionary = compiled["params"][bound["param"]]
			var value := float(params.get(bound["param"], param["default"]))
			var t := 0.0 if param["hi"] == param["lo"] else inverse_lerp(float(param["lo"]), float(param["hi"]), value)
			bound_bpm = lerpf(float(bound["lo"]), float(bound["hi"]), t)
			out.append("tempo %s %d/%d" % [_number(bound_bpm), compiled["tempo"]["beats"], compiled["tempo"]["unit"]])
		var fills := 0
		var transitions := 0
		for item: Dictionary in items:
			if cancelled.is_valid() and cancelled.call():
				break
			var line := int(item.get("line", 0))
			match String(item.get("type", "")):
				"let":
					out.append("\u0001" + String(item["name"]))   # its place, if a marker line uses it
				"tempo":
					if bound == null:
						out.append(source_lines[line - 1])
				"seed", "param", "key", "chords", "tuning", "rule", "after":
					out.append(source_lines[line - 1])
				"tempo_bind":
					_note("line %d: the tempo does not follow its param: it stays at %s BPM" % [line, _number(bound_bpm)])
				"bind":
					_note("line %d: bind %s.%s is frozen at the value of %s it was baked at" % [line, item.get("inst"), item.get("control"), item.get("param")])
				"state":
					_state(item, out, bound_bpm)
				"stinger":
					var stinger: Dictionary = compiled["stingers"][item["name"]]
					var header := source_lines[line - 1].get_slice(":", 0)
					if not compiled["tempos"].is_empty():
						_note("line %d: the stinger is baked at the file's tempo, and is cut or has gaps in a state with another" % line)
					var first: String = compiled["states"].keys()[0]
					var markers := _markers(item["expr"])
					if markers == 2:
						out.append(_marker(_statement(line), "%s: silence" % header, item["expr"], line,
								["stingers", item["name"]], {"loop": false, "cycles": float(stinger["len"])}))
						continue
					if markers == 1:
						_note("line %d: this stinger plays markers together with sounds, so its markers are not in the baked cue" % line)
					var expr := _piece("sting_" + String(item["name"]), "stingers", first, stinger["pattern"],
							float(stinger["len"]), _tempo(first, bound_bpm), false, line)
					out.append("%s: %s" % [header, expr])
				"transition":
					var rule: Dictionary = compiled["transitions"][transitions]
					transitions += 1
					var fill: Variant = item.get("fill")
					var text := "\n".join(_statement(line))
					var markers := 0
					var bare := ""
					if fill != null:
						fills += 1
						markers = _markers(fill)
						# The word "fill" before the expression, wherever its lines break.
						var offset := 0
						for i: int in int(fill.get("line", line)) - 1:
							offset += source_lines[i].length() + 1
						offset += int(fill.get("col", 1)) - 1
						var whole := "\n".join(source_lines)
						var from := 0
						for i: int in line - 1:
							from += source_lines[i].length() + 1
						var at := whole.rfind("fill", mini(offset, whole.length()))
						if at > from:
							var cut_text := whole.substr(from, at - from).strip_edges(false, true)
							if markers == 2:
								bare = cut_text
							else:
								text = cut_text
					if float(rule.get("glide", 0.0)) > 0.0:
						_note("line %d: while the tempo glides, a slower tempo leaves gaps between the beats of a recording and a faster one cuts them short" % line)
					if float(rule.get("stutter", 0.0)) > 0.0:
						if _stutter_fits(rule):
							stutter_kept = true
						else:
							var stutter := RegEx.create_from_string("\\s+stutter\\s+[0-9.]+(\\s+into\\s+[0-9]+)?")
							text = stutter.sub(text, "")
							bare = stutter.sub(bare, "")
							_note("line %d: the stutter is left out, the switch is plain: a bar cut to fit both the beats and its slices would take more than %d notes" % [line, MAX_GRID])
					if fill != null and markers != 2:
						if markers == 1:
							_note("line %d: this fill plays markers together with sounds, so its markers are not in the baked cue" % line)
						var to: String = rule["to"]
						var expr := _piece("fill%d" % fills, "transitions", to, rule["fill"],
								maxf(1.0, float(rule["fade"])), _tempo(to, bound_bpm), false, line)
						if expr != "silence":
							text += " fill " + expr
					if markers == 2:
						var rule_at := transitions - 1
						text = _marker(PackedStringArray([text]), bare, fill, _first_line(fill),
								["transitions", rule_at], {"loop": false, "cycles": maxf(1.0, float(rule["fade"]))})
					out.append(text)
		# A slice of a stutter must start where a note does, which a state entered between two
		# beats would not have.
		if stutter_kept:
			var on_now := RegEx.create_from_string("\\bon\\s+now\\b")
			for i: int in out.size():
				if out[i].begins_with("transition ") and on_now.search(out[i]) != null:
					out[i] = on_now.sub(out[i], "on beat")
					_note("\"%s\": \"on now\" is \"on beat\" in the baked cue, so that its stutters are heard" % out[i].get_slice(" fill ", 0))
			# A transition with a fill of markers is still to be put in its place.
			for marker: Dictionary in markers:
				if marker["group"][0] == "transitions" and on_now.search(marker["text"]) != null:
					marker["text"] = on_now.sub(marker["text"], "on beat")
					marker["instead"] = on_now.sub(marker["instead"], "on beat")
					_note("\"%s\": \"on now\" is \"on beat\" in the baked cue, so that its stutters are heard" % marker["instead"])
		_review()
		return out

	func _state(item: Dictionary, out: PackedStringArray, bound_bpm: float) -> void:
		var state: String = item["name"]
		var bpm := _tempo(state, bound_bpm)
		out.append("")
		out.append(source_lines[int(item["line"]) - 1])
		for setting: String in ["key", "chords"]:
			if item.has(setting):
				out.append(source_lines[int(item[setting]["line"]) - 1])
		var sections: Dictionary = compiled["sections"].get(state, {})
		var written: Array = item.get("sections", [])
		for kind: String in ["intro", "", "outro"]:
			if kind == "":
				var expr := _piece(state, state, state, compiled["states"][state], 0.0, bpm, true, int(item["line"]), int(grid[state]))
				out.append("  " + expr)
				_keep_markers(item.get("layers", []), out, ["states", state])
				continue
			for section: Dictionary in written:
				if section["kind"] != kind:
					continue
				out.append(source_lines[int(section["line"]) - 1])
				out.append("    " + _piece(state + "_" + kind, state, state, sections[kind]["pattern"],
						float(sections[kind]["bars"]), bpm, false, int(section["line"]), int(grid[state])))
				_keep_markers(section["lines"], out, ["sections", state, kind])
		var blocks: Array = compiled["layers"].get(state, [])
		var nodes: Array = item.get("blocks", [])
		for i: int in blocks.size():
			var block: Dictionary = blocks[i]
			var line := int(nodes[i]["line"])
			out.append(source_lines[line - 1])
			# The layer alone, over the state's lines so that they duck it as they do live.
			out.append("    " + _piece("%s_%s" % [state, block["name"]], block["group"], state,
					block["pattern"], 0.0, bpm, true, line, int(grid[state]), block))
			_keep_markers(nodes[i]["lines"], out, ["layers", state, i])

	func _tempo(state: String, bound_bpm: float) -> float:
		if bound_bpm > 0.0:
			return bound_bpm
		return float(compiled["tempos"].get(state, compiled["tempo"]["bpm"]))

	# The compiled cue with `state` alone in it, playing `pattern` and no layer but `block`, and
	# nothing that would change the state or the tempo by itself.
	func _variant(state: String, pattern: CuePattern, bpm: float, block: Dictionary) -> Dictionary:
		var variant := compiled.duplicate()
		var states: Dictionary = (compiled["states"] as Dictionary).duplicate()
		states[state] = pattern
		variant["states"] = states
		variant["sections"] = {}
		variant["rules"] = []
		variant["tempos"] = {}
		variant["tempo_bind"] = null
		variant["tempo"] = {"bpm": bpm, "beats": compiled["tempo"]["beats"], "unit": compiled["tempo"]["unit"]}
		variant["layers"] = {}
		if not block.is_empty():
			var forced := block.duplicate()
			forced.merge({"above": true, "threshold": -1.0e18, "margin": 0.0, "fade": 0.0}, true)
			variant["layers"] = {state: [forced]}
		return variant

	# Renders one part and returns the expression that plays it, "silence" for a part without a
	# sound. A loop finds its length; else it is `cycles` long and its tail goes with it.
	# `scan_group` names its instruments, and `state` is the one it is played in.
	func _piece(label: String, scan_group: String, state: String, pattern: CuePattern, cycles: float, bpm: float, loop: bool, line: int, notes_a_bar: int = 0, block: Dictionary = {}) -> String:
		done += 1
		if progress.is_valid():
			progress.call(done, total)
		recorded = {"loop": false, "cycles": cycles, "cut": false}
		var group := state if block.is_empty() else String(block["group"])
		var instruments: PackedStringArray = scan.get(scan_group, PackedStringArray())
		if instruments.is_empty():
			recorded = {"loop": loop, "cycles": 1.0 if loop else cycles, "cut": false}
			return "silence"
		var pairs := {group: instruments}
		if not block.is_empty():
			pairs[state] = scan.get(state, PackedStringArray())
		if loop:
			var alone := _variant(state, pattern, bpm, {})
			var repeat: Dictionary = RendererScript._repeat_of(alone, catalog, {state: instruments}, state, params, 1, cancelled)
			var bars := int(repeat["repeat_bars"])
			recorded = {"loop": true, "cycles": float(bars if bars >= 1 and bars <= max_bars else max_bars),
					"cut": bars < 1 or bars > max_bars}
			if recorded["cut"]:
				cut_states[state] = true
			if bars < 1 or bars > max_bars:
				_note("line %d: the notes of \"%s\" do not repeat within %d bars (random choices, or a longer pattern): the loop is %d bars of it, over and over" % [line, label, max_bars, max_bars])
				bars = max_bars
			cycles = float(bars)
		var variant := _variant(state, compiled["states"][state] if not block.is_empty() else pattern, bpm, block)
		var frames := _record(variant, state, group, instruments, pairs, cycles, loop, line)
		var peak: float = RendererScript._peak(frames)
		if peak < RendererScript.QUIET or cancelled.is_valid() and cancelled.call():
			if loop:
				recorded = {"loop": true, "cycles": 1.0, "cut": false}   # nothing to be in step with
			return "silence"
		return _slices(label, frames, cycles, bpm, loop, peak, line,
				notes_a_bar if notes_a_bar > 0 else int(compiled["tempo"]["beats"]))

	func _record(variant: Dictionary, state: String, group: String, instruments: PackedStringArray, pairs: Dictionary, cycles: float, loop: bool, line: int) -> PackedVector2Array:
		var mixer := SynthOfflineMixer.new()
		if not mixer.init(sample_rate):
			return PackedVector2Array()
		var sink := GroupSink.new(mixer)
		sink.register_group(group)
		var tuning: SynthTuning = variant.get("tuning")
		for instrument: String in instruments:
			if catalog.is_silent(instrument):
				continue
			var config := catalog.create_configuration(instrument)
			if config == null:
				_note("line %d: \"%s\" is missing from the recording: %s" % [line, instrument, catalog.last_error])
				continue
			var index := mixer.add_track(config, catalog.polyphony(instrument))
			if tuning != null and catalog.role(instrument) != CueTuning.UNTUNED_ROLE:
				mixer.set_track_tuning(index, tuning)
			sink.register_track(group, instrument, index)
		if mixer.get_track_count() == 0:
			return PackedVector2Array()
		var beats := float(variant["tempo"]["beats"])
		var bpm := float(variant["tempo"]["bpm"])
		var transport := SynthTransport.new()
		transport.sample_rate = sample_rate
		transport.reset_tempo(bpm / 60.0 / beats, 0.0)
		var player_bpm := SynthTransport.player_tempo(bpm)
		if player_bpm > 0.0:
			mixer.schedule_tempo(player_bpm, 0, 0.0)
		var conductor := ConductorScript.new(variant, catalog, sink, transport.cycle_to_frame, pairs)
		conductor.log_limit = 0
		conductor.file_bpm = bpm
		conductor.rules_enabled = false
		conductor.start(state)
		for param: String in params:
			conductor.set_param(param, float(params[param]))
		var window: float = RendererScript.WINDOW_CYCLES
		for k: int in ceili(cycles / window - 1.0e-9):
			if cancelled.is_valid() and cancelled.call():
				break
			conductor.process_window(float(k) * window, minf(float(k + 1) * window, cycles))
		conductor.finish_ducks()
		var length: int = transport.cycle_to_frame(cycles)
		transport.free()
		var room := length if loop else mini(RendererScript.MAX_FRAMES, length + roundi(RendererScript.MAX_LOOP_TAIL_SEC * sample_rate))
		var mixed: Dictionary = RendererScript._mix_loop(mixer, room, length, sample_rate, PackedStringArray(), cancelled)
		if mixed["tail_cut"]:
			_note("line %d: a sound had not died after %d s and is cut off" % [line, roundi(RendererScript.MAX_LOOP_TAIL_SEC)])
		var frames: PackedVector2Array = mixed["frames"]
		if not loop:
			var end := frames.size()
			while end > length and absf(frames[end - 1].x) < RendererScript.QUIET and absf(frames[end - 1].y) < RendererScript.QUIET:
				end -= 1
			frames.resize(end)
		return frames

	# Cuts a recording into slices of a beat (finer where a stutter needs it), lays them out in a
	# file and returns the expression that plays one note for each.
	func _slices(label: String, frames: PackedVector2Array, cycles: float, bpm: float, loop: bool, peak: float, line: int, notes_a_bar: int) -> String:
		var beats := int(compiled["tempo"]["beats"])
		var steps := maxi(1, ceili(cycles * notes_a_bar - 1.0e-6))
		var frames_per_cycle := float(sample_rate) * 60.0 * beats / bpm
		var length := roundi(cycles * frames_per_cycle)
		# A sum above full scale does not fit in the file: it is written quieter and played twice
		# or more at once.
		var copies := maxi(1, ceili(peak / 1.0 - 1.0e-6))
		var scale := 1.0 / float(copies)
		if copies > 1:
			_note("line %d: \"%s\" reaches %.2f of full scale, so it is stored quieter and played %d times at once" % [line, label, peak, copies])
		var fade_in := maxi(1, int(FADE_IN * sample_rate))
		var fade_out := maxi(1, int(FADE_OUT * sample_rate))
		var pad := fade_out + 4
		var file := PackedVector2Array()
		# A loop's slices all start inside the file, so that all fade in; the first slice of
		# anything else starts it, and keeps its attack.
		if loop:
			file.append(Vector2.ZERO)
		# Every slice gets the same room, so that the cue can name a slice by its number.
		var room := 0
		for k: int in steps:
			room = maxi(room, roundi(float(k + 1) / notes_a_bar * frames_per_cycle) - roundi(float(k) / notes_a_bar * frames_per_cycle))
		room += pad
		var lead := file.size()
		var durations := PackedFloat64Array()
		for k: int in steps:
			var from := roundi(float(k) / notes_a_bar * frames_per_cycle)
			var to := roundi(float(k + 1) / notes_a_bar * frames_per_cycle)
			var last := k == steps - 1 and not loop
			if last:
				to = maxi(to, frames.size())
			var at := lead + k * room
			file.resize(at + (to - from + pad if last else room))
			for i: int in to - from:
				if from + i < frames.size():
					file[at + i] = frames[from + i] * scale
			if not last:
				at += to - from
				# What the released note plays while the next one fades in: the two add up.
				for j: int in mini(fade_in, fade_out - 1):
					var rising := float(j) / float(fade_in)
					var falling := float(fade_out - 1 - j) / float(fade_out)
					var index := (to + j) % length if loop else to + j
					if index < frames.size():
						file[at + j] = frames[index] * scale * minf(1.0, (1.0 - rising) / falling)
			durations.append(1.0)
		if not loop:
			var from := roundi(float(steps - 1) / notes_a_bar * frames_per_cycle)
			durations[steps - 1] = maxf(1.0, (frames.size() - from) / (frames_per_cycle / notes_a_bar))

		var stereo := false
		for value: Vector2 in file:
			if absf(value.x - value.y) >= RendererScript.QUIET:
				stereo = true
				break
		var data := PackedByteArray()
		data.resize(file.size() * (4 if stereo else 2))
		for i: int in file.size():
			if stereo:
				data.encode_s16(i * 4, RendererScript._to_s16(file[i].x))
				data.encode_s16(i * 4 + 2, RendererScript._to_s16(file[i].y))
			else:
				data.encode_s16(i * 2, RendererScript._to_s16(file[i].x))

		var instrument := "%s_%s" % [name, CueBake.safe_name(label)]
		var number := 2
		while names.has(instrument.to_lower()):
			instrument = "%s_%s_%d" % [name, CueBake.safe_name(label), number]
			number += 1
		names[instrument.to_lower()] = true
		pieces.append({"instrument": instrument, "label": label, "data": data, "stereo": stereo,
				"copies": copies, "slice_sec": frames_per_cycle / notes_a_bar / sample_rate,
				# The control's value is the slice's number; these are where slice 0 and the last start,
				# half a frame in, so that rounding cannot land on the frame before.
				"last": maxi(1, steps - 1), "from": (lead + 0.5) / file.size() if lead > 0 else 0.0,
				"to": (lead + maxi(1, steps - 1) * room + 0.5) / file.size()})

		var numbers := PackedStringArray()
		for k: int in steps:
			numbers.append(str(k))
		# One in turn of the list at a time, so that a bar costs what it plays, however long the list.
		var each := "<%s>*" + str(notes_a_bar)
		var expr := "s(\"%s\").vowel(\"%s\").velocity(1)" % [each % (instrument if steps == 1 else "%s!%d" % [instrument, steps]), each % " ".join(numbers)]
		if not loop and durations[steps - 1] > 1.0:
			var longer := "%.4f" % durations[steps - 1]
			if steps > 1:
				longer = ("1 " if steps == 2 else "1!%d " % (steps - 1)) + longer
			expr += ".legato(\"%s\")" % (each % longer)
		if copies > 1:
			var all := PackedStringArray()
			all.resize(copies)
			all.fill(expr)
			expr = "stack(%s)" % ", ".join(all)
		return expr

	# What holds for the whole cue.
	func _review() -> void:
		_walk(ast["items"])
		for duck: Dictionary in compiled.get("ducks", []):
			for state: String in compiled["states"]:
				var lines: PackedStringArray = scan.get(state, PackedStringArray())
				for block: Dictionary in compiled["layers"].get(state, []):
					var layer: PackedStringArray = scan.get(block["group"], PackedStringArray())
					if duck["trigger"] in layer and (duck["target"] == "*" or duck["target"] in lines):
						_note("duck %s by %s: the lines of \"%s\" are not ducked by its layer \"%s\"" % [duck["target"], duck["trigger"], state, block["name"]])
			for group: String in ["stingers", "transitions"]:
				if duck["trigger"] in scan.get(group, PackedStringArray()) or duck["target"] in scan.get(group, PackedStringArray()):
					_note("duck %s by %s: nothing ducks between the %s and the states" % [duck["target"], duck["trigger"], group])
		_note("note_played, get_upcoming_notes() and CueReactive report the recordings, one note a beat, not the notes of the instruments (markers are kept where they come as they do live)")
		_note("set_track_emitter(), set_track_volume(), set_track_muted(), set_track_bus(), get_level() and get_band_level() do not know the cue's instruments: each recording is an instrument of its own, named in the baked cue")
		_note("CuePlayer.tuning and tuning_amount change nothing: the tuning the cue was baked with stays")
		if not (compiled["stingers"] as Dictionary).is_empty():
			_note("a stinger that is started again ends what still rings of the one before")
		_note("a switch without fade ends the old state's echoes and release tails with its notes")
		_note("set_tempo() does not stretch the recordings: slower leaves gaps between their beats, faster cuts them short")

	# game() calls, with their lines.
	func _walk(node: Variant) -> void:
		if node is Array:
			for child: Variant in node:
				_walk(child)
		elif node is Dictionary:
			if node.get("type") == "call" and node.get("name") == "game":
				_note("line %d: game() is frozen at the value it was baked at" % int(node.get("line", 0)))
			for key: Variant in node:
				_walk(node[key])

	static func _number(value: float) -> String:
		var text := "%.6f" % value
		return text.rstrip("0").rstrip(".") if text.contains(".") else text
