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
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")

## The longest loop of a state or layer, in bars, unless "bars" says otherwise.
const DEFAULT_BARS := 8
const DEFAULT_RATE := 44100
## The file that lists what a bake wrote into its folder, and may so write again or remove.
const MANIFEST_SUFFIX := ".bake.json"
## Voices of a baked instrument for each copy it plays: a slice, the one fading, and one spare.
const VOICES := 3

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
		old = data["files"]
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
	if not _write_manifest(manifest_path, listed):
		out["error"] = "cannot write " + manifest_path
		return out

	var instruments: Dictionary = {}
	for piece: Dictionary in rendered["pieces"]:
		var path := dir.path_join(String(piece["instrument"]) + ".res")
		var error := ResourceSaver.save(_configuration(piece, rendered["sample_rate"]), path, ResourceSaver.FLAG_COMPRESS)
		if error != OK:
			out["error"] = "cannot write %s: %s" % [path, error_string(error)]
			return out
		out["bytes"] += (piece["data"] as PackedByteArray).size()
		instruments[piece["instrument"]] = {
			"config": path,
			"role": "drums",   # never tuned again, and a layer that is off costs nothing
			"polyphony": VOICES * int(piece["copies"]),
			"controls": {"vowel": {"target": "start", "lo": 0.0, "hi": 1.0}},
		}
	var data := {"version": 1, "instruments": instruments}
	var cue_path := dir.path_join(name + ".cue")
	var file := FileAccess.open(cue_path, FileAccess.WRITE)
	if file == null:
		out["error"] = "cannot write " + cue_path
		return out
	var lines: PackedStringArray = rendered["cue"]
	file.store_string("\n".join(PackedStringArray([lines[0], CatalogScript.EMBEDDED_PREFIX + JSON.stringify(data, "", false)])
			+ lines.slice(1)) + "\n")
	file.close()
	for stale: Variant in old:
		var was := String(stale)
		# Only plain file names: a list that was edited cannot reach outside the folder.
		if not was in files and was == was.get_file() and FileAccess.file_exists(dir.path_join(was)):
			if DirAccess.remove_absolute(dir.path_join(was)) == OK:
				out["removed"].append(was)
	if not _write_manifest(manifest_path, files):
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
	var given := options.duplicate()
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
	if not target.begins_with("res://") and not target.is_relative_path():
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


static func _write_manifest(path: String, files: Array) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify({"files": files}, "\t") + "\n")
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
	var done: int = 0
	var total: int = 1

	func run(source: String) -> Dictionary:
		catalog.add_embedded(source)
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
		var cue := _cue()
		if cancelled.is_valid() and cancelled.call():
			return _failure("cancelled")
		if pieces.is_empty():
			return _failure("nothing to bake: no part of the cue makes a sound with its params as they are")
		return {"ok": true, "error": "", "diagnostics": diagnostics, "name": name, "pieces": pieces,
				"cue": cue, "notes": notes, "sample_rate": sample_rate}

	func _failure(message: String) -> Dictionary:
		return {"ok": false, "error": message, "diagnostics": diagnostics, "notes": notes}

	func _note(text: String) -> void:
		if not text in notes:
			notes.append(text)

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
					var expr := _piece("sting_" + String(item["name"]), "stingers", first, stinger["pattern"],
							float(stinger["len"]), _tempo(first, bound_bpm), false, line)
					out.append("%s: %s" % [header, expr])
				"transition":
					var rule: Dictionary = compiled["transitions"][transitions]
					transitions += 1
					var text := source_lines[line - 1]
					if float(rule.get("glide", 0.0)) > 0.0:
						_note("line %d: while the tempo glides, the slices of a loop are cut short or overlap" % line)
					var fill: Variant = item.get("fill")
					if fill != null:
						fills += 1
						var at := text.rfind("fill", int(fill.get("col", text.length())) - 1)
						text = text.substr(0, at).rstrip(" \t")
						var to: String = rule["to"]
						var expr := _piece("fill%d" % fills, "transitions", to, rule["fill"],
								maxf(1.0, float(rule["fade"])), _tempo(to, bound_bpm), false, line)
						if expr != "silence":
							text += " fill " + expr
					out.append(text)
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
		for section: Dictionary in item.get("sections", []):
			if section["kind"] == "intro":
				out.append(source_lines[int(section["line"]) - 1])
				out.append("    " + _piece(state + "_intro", state, state, sections["intro"]["pattern"],
						float(sections["intro"]["bars"]), bpm, false, int(section["line"])))
		out.append("  " + _piece(state, state, state, compiled["states"][state], 0.0, bpm, true, int(item["line"])))
		for section: Dictionary in item.get("sections", []):
			if section["kind"] == "outro":
				out.append(source_lines[int(section["line"]) - 1])
				out.append("    " + _piece(state + "_outro", state, state, sections["outro"]["pattern"],
						float(sections["outro"]["bars"]), bpm, false, int(section["line"])))
		var blocks: Array = compiled["layers"].get(state, [])
		var nodes: Array = item.get("blocks", [])
		for i: int in blocks.size():
			var block: Dictionary = blocks[i]
			var line := int(nodes[i]["line"])
			out.append(source_lines[line - 1])
			# The layer alone, over the state's lines so that they duck it as they do live.
			out.append("    " + _piece("%s_%s" % [state, block["name"]], block["group"], state,
					block["pattern"], 0.0, bpm, true, line, block))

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
	func _piece(label: String, scan_group: String, state: String, pattern: CuePattern, cycles: float, bpm: float, loop: bool, line: int, block: Dictionary = {}) -> String:
		done += 1
		if progress.is_valid():
			progress.call(done, total)
		var group := state if block.is_empty() else String(block["group"])
		var instruments: PackedStringArray = scan.get(scan_group, PackedStringArray())
		if instruments.is_empty():
			return "silence"
		var pairs := {group: instruments}
		if not block.is_empty():
			pairs[state] = scan.get(state, PackedStringArray())
		if loop:
			var alone := _variant(state, pattern, bpm, {})
			var repeat: Dictionary = RendererScript._repeat_of(alone, catalog, {state: instruments}, state, params, 1, cancelled)
			var bars := int(repeat["repeat_bars"])
			if bars < 1 or bars > max_bars:
				_note("line %d: the notes of \"%s\" do not repeat within %d bars (random choices, or a longer pattern): the loop is %d bars of it, over and over" % [line, label, max_bars, max_bars])
				bars = max_bars
			cycles = float(bars)
		var variant := _variant(state, compiled["states"][state] if not block.is_empty() else pattern, bpm, block)
		var frames := _record(variant, state, group, instruments, pairs, cycles, loop, line)
		var peak: float = RendererScript._peak(frames)
		if peak < RendererScript.QUIET or cancelled.is_valid() and cancelled.call():
			return "silence"
		return _slices(label, frames, cycles, bpm, loop, peak, line)

	func _record(variant: Dictionary, state: String, group: String, instruments: PackedStringArray, pairs: Dictionary, cycles: float, loop: bool, line: int) -> PackedVector2Array:
		var mixer := SynthOfflineMixer.new()
		if not mixer.init(sample_rate):
			return PackedVector2Array()
		var sink := GroupSink.new(mixer)
		sink.register_group(group)
		var tuning: SynthTuning = variant.get("tuning")
		for instrument: String in instruments:
			if catalog.is_silent(instrument):
				_note("line %d: the notes of \"%s\", which makes no sound, are not in the baked cue" % [line, instrument])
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

	# Cuts a recording into slices of a beat, lays them out in a file and returns the expression
	# that plays one note for each.
	func _slices(label: String, frames: PackedVector2Array, cycles: float, bpm: float, loop: bool, peak: float, line: int) -> String:
		var beats := int(compiled["tempo"]["beats"])
		var steps := maxi(1, ceili(cycles * beats - 1.0e-6))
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
		var offsets := PackedInt32Array()
		var durations := PackedFloat64Array()
		for k: int in steps:
			var from := roundi(cycles * k / steps * frames_per_cycle)
			var to := roundi(cycles * (k + 1) / steps * frames_per_cycle)
			var last := k == steps - 1 and not loop
			if last:
				to = maxi(to, frames.size())
			offsets.append(file.size())
			var at := file.size()
			file.resize(at + to - from + pad)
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
			var from := roundi(cycles * (steps - 1) / steps * frames_per_cycle)
			durations[steps - 1] = maxf(1.0, (frames.size() - from) / (cycles / steps * frames_per_cycle))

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
				"copies": copies, "offsets": offsets, "frames": file.size(), "cycles": cycles, "loop": loop})

		var hits := PackedStringArray()
		var starts := PackedStringArray()
		var longer := PackedStringArray()
		for k: int in steps:
			hits.append(instrument)
			# Half a frame in, so that rounding cannot land on the frame before.
			starts.append("0" if offsets[k] == 0 else "%.10f" % ((offsets[k] + 0.5) / file.size()))
			longer.append("%.4f" % durations[k])
		var expr := "s(\"%s\").vowel(\"%s\").velocity(1)" % [" ".join(hits), " ".join(starts)]
		if not loop and durations[steps - 1] > 1.0:
			expr += ".legato(\"%s\")" % " ".join(longer)
		if not is_equal_approx(cycles, 1.0):
			expr += ".slow(%s)" % _number(cycles)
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
		_note("note_played and get_upcoming_notes() report one note a beat for each recording, not the notes of the music")
		_note("a switch without fade ends the old state's echoes and release tails with its notes")
		_note("set_tempo() cuts the slices short or leaves gaps: do not use it with a baked cue")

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
