class_name CueMixCheck
extends RefCounted
## Plays every state of a cue into numbers, before anyone listens: does it clip, is a state silent,
## are notes cut off because the voices ran out, how loud is each state, what does each instrument
## cost. No editor or node access; the Cue dock and tools/cue_mix_check.gd both go through here.
##
## Each state is played alone from its start, "when" rules off, with the params at their defaults
## and again with the layers on (high values, and low ones for params some layer needs low). Each
## stinger is played once, at the start of the second bar, over the first state. Transition fills
## and outros are not played.
##
## A state is rendered for [code]bars[/code] bars after its intro, more when a line repeats less
## often (slow, every, <...>), at most [code]max_bars[/code].

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const RecordingSinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")
const AnalysisScript = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

const DEFAULTS := {
	"bars": 8,
	"max_bars": 32,
	"sample_rate": 44100,
	"cost": true,
	"max_spread_lu": null,      # a number: states further apart than this become a warning
	"target_lufs": null,        # a number: states further from it than the tolerance become a warning
	"target_tolerance_lu": 2.0,
}
## A sum this far over full scale is clipping; 1.0 itself is not.
const CLIP_LIMIT := 1.0005
## A single instrument this far over full scale (0.1 dB) is cut off by its own player.
const TRACK_LIMIT := 1.0116
## A state whose peak stays under this (-60 dBFS) is silent.
const SILENT_PEAK := 0.001
## The largest cut suggested for one instrument alone, or for two.
const MAX_CUT_DB := 12.0
const MIX_PIECE := 1 << 14
const STINGER_AT := 1.0

const USAGE := "usage: cue_mix_check <file|dir>... [--catalog <instruments.json>] [--json] [--bars <n>] [--sample-rate <hz>] [--no-cost] [--max-spread <lu>] [--target <lufs>]"


## The instruments of the cue, each as often as the check can ask for its configuration, in the
## shape of CueScan.instruments(). For a caller that has to make the configurations beforehand.
static func needed_instruments(source: String) -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not bool(parsed.get("ok", false)):
		return {}
	var stingers := 0
	for item: Dictionary in parsed["ast"].get("items", []):
		if item.get("type") == "stinger":
			stingers += 1
	var out: Dictionary = {}
	var scan: Dictionary = ScanScript.instruments(parsed["ast"])
	for group: String in scan:
		var names := PackedStringArray()
		# At most three variants of a state, and one render per stinger.
		for i: int in (stingers if group == "stingers" else 3):
			names.append_array(scan[group])
		out[group] = names
	return out


## Result: {ok: bool, cancelled: bool, diagnostics: Array, findings: Array[Dictionary],
## states: Array[Dictionary], instruments: Array[Dictionary]}.
## ok is false for a cue with errors (see diagnostics) or a cancelled check.
## A finding: {severity: "error"|"warning"|"info", code, line, state, instrument, message}.
## A state: {state, line, bars, lufs, lufs_layers (only with layers), peak_dbfs, silent}.
## An instrument: {instrument, peak_dbfs, polyphony, held, cut, cost_percent (with "cost")}.
## [param options]: see DEFAULTS, plus "progress": Callable(fraction: float), called now and then.
static func run(source: String, catalog: CueCatalog, options := {}, cancelled := Callable()) -> Dictionary:
	var check := _Check.new()
	check.options = DEFAULTS.duplicate()
	check.options.merge(options, true)
	check.catalog = catalog
	check.cancelled = cancelled
	return check.run(source)


## Full command line logic without touching the engine. [param args] are the user args (after "--").
## Returns {lines: Array[String], exit_code: int, error: String}: 0 no warnings, 1 warnings,
## 2 wrong usage or a cue with errors.
static func command(args: PackedStringArray) -> Dictionary:
	var paths: Array[String] = []
	var options := {}
	var catalog_path := ""
	var as_json := false
	var i := 0
	while i < args.size():
		var arg := String(args[i])
		match arg:
			"--json":
				as_json = true
			"--no-cost":
				options["cost"] = false
			"--catalog", "--bars", "--sample-rate", "--max-spread", "--target":
				if i + 1 >= args.size() or String(args[i + 1]).begins_with("--"):
					return _usage()
				var value := String(args[i + 1])
				i += 1
				if arg == "--catalog":
					catalog_path = value
				elif not value.is_valid_float():
					return _usage()
				elif arg == "--bars":
					if int(value) < 1:
						return _usage()
					options["bars"] = int(value)
				elif arg == "--sample-rate":
					if int(value) < 8000 or int(value) > 192000:
						return _usage()
					options["sample_rate"] = int(value)
				elif arg == "--max-spread":
					options["max_spread_lu"] = float(value)
				else:
					options["target_lufs"] = float(value)
			_:
				if arg.begins_with("--"):
					return _usage()
				paths.append(arg)
		i += 1
	if paths.is_empty():
		return _usage()

	var catalog: CueCatalog
	if catalog_path.is_empty():
		catalog = CatalogScript.load_project()
	else:
		catalog = CatalogScript.load_file(catalog_path)
	if not catalog.errors.is_empty():
		return {"lines": [], "exit_code": 2, "error": "cannot load the instrument catalog: " + "; ".join(catalog.errors)}

	var lines: Array[String] = []
	var exit_code := 0
	var files: Array[String] = CheckerScript.collect_files(paths)
	if files.is_empty():
		return {"lines": [], "exit_code": 2, "error": "no .cue file in " + " ".join(paths)}
	for file: String in files:
		var result: Dictionary
		var handle := FileAccess.open(file, FileAccess.READ)
		if handle == null:
			result = _failed([{"code": "E_IO", "message": "cannot read file", "line": 0, "col": 0, "severity": "error"}])
		else:
			var text := handle.get_as_text()
			handle.close()
			result = run(text, catalog, options)
		if not result["ok"]:
			exit_code = 2
		elif exit_code == 0 and has_warnings(result):
			exit_code = 1
		if as_json:
			var line := {"file": file}
			line.merge(result)
			line.erase("cancelled")
			lines.append(JSON.stringify(line, "", false))
		else:
			lines.append_array(report(result, file))
	return {"lines": lines, "exit_code": exit_code, "error": ""}


static func has_warnings(result: Dictionary) -> bool:
	for finding: Dictionary in result["findings"]:
		if finding["severity"] != "info":
			return true
	return false


## The result in plain lines.
static func report(result: Dictionary, file: String) -> Array[String]:
	var lines: Array[String] = []
	if not result["ok"]:
		for d: Dictionary in result["diagnostics"]:
			lines.append("%s:%d: %s: %s" % [file, d.get("line", 0), d.get("severity", "error"), d.get("message", "")])
		return lines
	var warnings := 0
	for finding: Dictionary in result["findings"]:
		if finding["severity"] != "info":
			warnings += 1
	lines.append("%s: %s" % [file, "no warnings" if warnings == 0 else "%d warning%s" % [warnings, "" if warnings == 1 else "s"]])
	for finding: Dictionary in result["findings"]:
		var where := "line %d: " % finding["line"] if int(finding["line"]) > 0 else ""
		lines.append("  %s: %s%s" % [finding["severity"], where, finding["message"]])
	for state: Dictionary in result["states"]:
		var text := "  state %s: %s, peak %.1f dBFS" % [state["state"], _loudness_text(state["lufs"]), state["peak_dbfs"]]
		if state.has("lufs_layers"):
			text += ", with layers on %s" % _loudness_text(state["lufs_layers"])
		lines.append(text + " (%d bars)" % state["bars"])
	for entry: Dictionary in result["instruments"]:
		var text := "  instrument %s: peak %.1f dBFS, %d of %d voices held at once, %d notes cut" % [
				entry["instrument"], entry["peak_dbfs"], entry["held"], entry["polyphony"], entry["cut"]]
		if entry.has("cost_percent"):
			text += ", about %.1f %% of real time on this machine" % entry["cost_percent"]
		lines.append(text)
	return lines


static func _loudness_text(lufs: float) -> String:
	return "too short or quiet for LUFS" if lufs <= AnalysisScript.LUFS_FLOOR else "%.1f LUFS" % lufs


static func _usage() -> Dictionary:
	return {"lines": [], "exit_code": 2, "error": USAGE}


static func _failed(diagnostics: Array, was_cancelled: bool = false) -> Dictionary:
	return {"ok": false, "cancelled": was_cancelled, "diagnostics": diagnostics, "findings": [], "states": [], "instruments": []}


# One player: its raw output (before its own limit) and what the mixer counted.
class _Track:
	extends RefCounted
	var group: String
	var instrument: String
	var raw := PackedVector2Array()
	var soft: bool = false
	var limited := PackedVector2Array()   # as the player puts it on the bus
	var peak: float = 0.0                 # of raw
	var stolen: int = 0
	var bad: int = 0
	var held: int = 0                     # most notes held at once
	var render_usec: int = 0


class _Check:
	extends RefCounted

	var options: Dictionary
	var catalog: CueCatalog
	var cancelled: Callable
	var ast: Dictionary
	var compiled: Dictionary
	var scan: Dictionary
	var sample_rate: int
	var findings: Array[Dictionary] = []
	var states: Array[Dictionary] = []
	var instruments: Dictionary = {}   # name -> {peak, polyphony, held, cut, usec, frames}
	var worst: Dictionary = {}         # "code/instrument" or "code/state" -> {by, finding}
	var lines: Dictionary = {}         # state -> {instrument: line}; "" for stingers
	var error: String = ""
	var done: int = 0
	var total: int = 1

	func run(source: String) -> Dictionary:
		var parsed: Dictionary = ParserScript.parse(source)
		if not bool(parsed.get("ok", false)):
			return CueMixCheck._failed(parsed.get("diagnostics", []))
		ast = parsed["ast"]
		var diagnostics: Array = []
		diagnostics.append_array(ValidatorScript.validate(ast, catalog.validator_catalog()))
		for d: Dictionary in diagnostics:
			if String(d.get("severity", "")) == "error":
				return CueMixCheck._failed(diagnostics)
		compiled = LibScript.compile(ast, 0)
		for e: Dictionary in compiled.get("errors", []):
			diagnostics.append({"code": e.get("code", ""), "message": e.get("message", ""),
					"line": e.get("line", 0), "col": e.get("col", 0), "severity": "error"})
		if not (compiled.get("errors", []) as Array).is_empty():
			return CueMixCheck._failed(diagnostics)
		scan = ScanScript.instruments(ast)
		sample_rate = int(options["sample_rate"])
		_find_lines()

		var state_nodes: Array = []
		var let_periods := {}
		for item: Dictionary in ast.get("items", []):
			if item.get("type") == "state":
				state_nodes.append(item)
			elif item.get("type") == "let":
				let_periods[item.get("name")] = _period(item.get("expr"), let_periods)
		total = state_nodes.size() + (compiled["stingers"] as Dictionary).size()
		var first_mix := PackedVector2Array()   # the first state with its params at their defaults
		for node: Dictionary in state_nodes:
			var mix := _check_state(node, let_periods)
			if _stopped():
				return _stop_result(diagnostics)
			if first_mix.is_empty():
				first_mix = mix
			_step()
		for name: String in compiled["stingers"]:
			_check_stinger(name, first_mix)
			if _stopped():
				return _stop_result(diagnostics)
			_step()

		for key: String in worst:
			findings.append(worst[key]["finding"])
		_judge_loudness()
		var order := {"error": 0, "warning": 1, "info": 2}
		findings.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if a["severity"] != b["severity"]:
				return order[a["severity"]] < order[b["severity"]]
			if a["line"] != b["line"]:
				return a["line"] < b["line"]
			return a["message"] < b["message"])
		return {"ok": true, "cancelled": false, "diagnostics": diagnostics, "findings": findings,
				"states": states, "instruments": _instrument_list()}

	func _stopped() -> bool:
		return error != "" or (cancelled.is_valid() and bool(cancelled.call()))

	func _stop_result(diagnostics: Array) -> Dictionary:
		if error == "":
			return CueMixCheck._failed(diagnostics, true)
		diagnostics.append({"code": "E_RENDER", "message": error, "line": 0, "col": 0, "severity": "error"})
		return CueMixCheck._failed(diagnostics)

	func _step() -> void:
		done += 1
		if options.has("progress"):
			(options["progress"] as Callable).call(float(done) / float(total))

	# --- What to play ---

	# The param values of each variant: the defaults, then the layers on.
	func _variants(state: String) -> Array[Dictionary]:
		var high := {}
		var low := {}
		var needs_low := {}
		var needs_high := {}
		for layer: Dictionary in (compiled.get("layers", {}) as Dictionary).get(state, []):
			(needs_high if layer["above"] else needs_low)[layer["param"]] = true
		var params: Dictionary = compiled["params"]
		for name: String in params:
			high[name] = float(params[name]["hi"])
			if needs_low.has(name) and not needs_high.has(name):
				high[name] = float(params[name]["lo"])
			if needs_low.has(name) and needs_high.has(name):
				low[name] = float(params[name]["lo"])
		var out: Array[Dictionary] = [{}]
		if not params.is_empty():
			out.append(high)
		if not low.is_empty():
			var other := high.duplicate()
			other.merge(low, true)
			out.append(other)
		return out

	# Bars after which every line of the state has come round, at least options.bars.
	func _bars_of(node: Dictionary, let_periods: Dictionary) -> int:
		var period := 1.0
		var all: Array = (node.get("layers", []) as Array).duplicate()
		for block: Dictionary in node.get("blocks", []):
			all.append_array(block.get("lines", []))
		for line: Variant in all:
			period = maxf(period, _period(line, let_periods))
		return clampi(maxi(int(options["bars"]), ceili(period)), 1, maxi(int(options["bars"]), int(options["max_bars"])))

	# An estimate of the bars a piece of the program takes to repeat: what slow, every, iter, cat
	# and <...> say, when written as numbers.
	static func _period(node: Variant, lets: Dictionary) -> float:
		if node is Array:
			var most := 1.0
			for item: Variant in node:
				most = maxf(most, _period(item, lets))
			return most
		if not node is Dictionary:
			return 1.0
		var entry: Dictionary = node
		var type := String(entry.get("type", ""))
		if type == "name":
			return float(lets.get(entry.get("name"), 1.0))
		var inner := 1.0
		for value: Variant in entry.values():
			if value is Dictionary or value is Array:
				inner = maxf(inner, _period(value, lets))
		if type == "cat":
			# <a b c> is one sequence of its alternatives, or several of them side by side.
			var longest := 1
			for item: Dictionary in entry.get("items", []):
				if item.get("type") == "seq":
					longest = maxi(longest, (item.get("steps", []) as Array).size())
			return inner * longest
		if type == "step":
			for mod: Dictionary in entry.get("mods", []):
				if mod.get("op") == "slow":
					inner *= _number(mod.get("arg"))
		if type == "call":
			var args: Array = entry.get("args", [])
			match String(entry.get("name", "")):
				"slow":
					if not args.is_empty():
						return _period(entry.get("receiver"), lets) * _number(args[0])
				"every", "iter":
					if not args.is_empty():
						return maxf(inner, _number(args[0]))
				"cat":
					var sum := 0.0
					for arg: Variant in args:
						sum += _period(arg, lets)
					return maxf(1.0, sum)
		return inner

	static func _number(node: Variant) -> float:
		if node is Dictionary and node.get("type") == "number":
			return maxf(1.0, float(node.get("value", 1.0)))
		return 1.0

	# Runs the conductor from the start of `state` and records what it sends.
	# Returns {events, frames, body_frame, tempo (SynthTransport segments)}.
	func _perform(state: String, params: Dictionary, bars: int, stinger: String = "") -> Dictionary:
		var tempo: Dictionary = compiled["tempo"]
		var beats := float(tempo["beats"])
		var file_bpm := float(tempo["bpm"])
		var cps := file_bpm / 60.0 / beats
		var transport := SynthTransport.new()
		transport.sample_rate = sample_rate
		transport.reset_tempo(cps, 0.0)
		var recording := RecordingSinkScript.new()
		var conductor := ConductorScript.new(compiled, catalog, recording, transport.cycle_to_frame, scan)
		conductor.log_limit = 1
		conductor.rules_enabled = false
		conductor.file_bpm = file_bpm
		var changes: bool = conductor.has_tempo_changes()
		if changes:
			conductor.set_cps_at = transport.set_cps_at
			conductor.cps_at = transport.get_cps_at
			transport.reset_tempo(conductor.start_bpm(state, params) / 60.0 / beats, 0.0)
		conductor.start(state)
		for name: String in params:
			conductor.set_param(name, params[name])
		var intro: Dictionary = (compiled.get("sections", {}) as Dictionary).get(state, {}).get("intro", {})
		var intro_bars := int(intro.get("bars", 0))
		var end := float(intro_bars + bars)
		var at := 0.0
		if stinger != "":
			conductor.process_window(0.0, STINGER_AT)
			conductor.stinger(stinger)
			at = STINGER_AT
			end = STINGER_AT + ceilf(float(compiled["stingers"][stinger]["len"])) + 1.0
		conductor.process_window(at, end)
		conductor.finish_ducks()
		var segments: Array = transport.get_segments()
		var out := {
			"events": recording.events,
			"frames": transport.cycle_to_frame(end),
			"body_frame": transport.cycle_to_frame(float(intro_bars)),
			"tempo": segments,
		}
		transport.free()
		return out

	# The player of one group and instrument, rendered by itself. Its own output limit is left out,
	# so that how far over full scale it goes can be seen.
	func _render_track(group: String, instrument: String, events: Array, performance: Dictionary) -> _Track:
		var config: SynthConfiguration = catalog.create_configuration(instrument)
		if config == null:
			error = "cannot create a configuration for '" + instrument + "': " + catalog.last_error
			return null
		var track := _Track.new()
		track.group = group
		track.instrument = instrument
		track.soft = config.soft_clip
		# The most headroom a configuration can have, undone below.
		var own := config.headroom_db
		config.headroom_db = 24.0
		var scale := db_to_linear(config.headroom_db - own)
		var mixer := SynthOfflineMixer.new()
		if not mixer.init(sample_rate):
			error = "cannot initialize the offline mixer at %d Hz" % sample_rate
			return null
		mixer.add_track(config, catalog.polyphony(instrument))
		config.headroom_db = own
		var sink := OfflineSinkScript.new(mixer)
		sink.register_track(group, instrument, 0)
		var beats := float(compiled["tempo"]["beats"])
		for segment: Dictionary in performance["tempo"]:
			var bpm := SynthTransport.player_tempo(float(segment["cps"]) * beats * 60.0)
			if bpm > 0.0:
				mixer.schedule_tempo(bpm, int(segment["start_frame"]), float(segment["start_cycle"]) * beats)
		var changes: Array = []   # [frame, +1 or -1]
		for e: Dictionary in events:
			match String(e["type"]):
				"note":
					sink.note(e["track"], e["note"], e["velocity"], e["on_frame"], e["off_frame"], e["controls"])
					changes.append(Vector2i(e["on_frame"], 1))
					changes.append(Vector2i(e["off_frame"], -1))
				"param":
					if e.has("ramp_frames"):
						sink.param_ramp(e["track"], e["name"], e["value"], e["frame"], e["ramp_frames"])
					else:
						sink.param(e["track"], e["name"], e["value"], e["frame"])
				"gain_ramp":
					sink.gain_ramp(e["group"], e["gain"], e["frame"], e["ramp_frames"])
				"layer_gain_ramp":
					sink.layer_gain_ramp(e["group"], e["gain"], e["frame"], e["ramp_frames"])
				"level_gain_ramp":
					sink.level_gain_ramp(e["track"], e["gain"], e["frame"], e["ramp_frames"])
				"duck_gain_ramp":
					sink.duck_gain_ramp(e["track"], e["gain"], e["frame"], e["ramp_frames"])
		# Ends before starts at the same frame.
		changes.sort()
		var held := 0
		for change: Vector2i in changes:
			held += change.y
			track.held = maxi(track.held, held)

		var frames := int(performance["frames"])
		var started := Time.get_ticks_usec()
		var raw := PackedVector2Array()
		while raw.size() < frames and not _stopped():
			raw.append_array(mixer.render(mini(MIX_PIECE, frames - raw.size())))
		track.render_usec = Time.get_ticks_usec() - started
		track.stolen = mixer.get_stolen_note_count()
		track.bad = mixer.get_non_finite_sample_count()

		var peak := 0.0
		var limited := PackedVector2Array()
		limited.resize(raw.size())
		var one := Vector2.ONE
		for i: int in raw.size():
			var v := raw[i] * scale
			raw[i] = v
			var a := v.abs()
			if a.x > peak:
				peak = a.x
			if a.y > peak:
				peak = a.y
			limited[i] = _limit(v, track.soft) if track.soft else v.clamp(-one, one)
		track.raw = raw
		track.limited = limited
		track.peak = peak
		return track

	static func _limit(v: Vector2, soft: bool) -> Vector2:
		if not soft:
			return v.clamp(-Vector2.ONE, Vector2.ONE)
		return Vector2(_soft(v.x), _soft(v.y))

	# As the output stage's soft clip: untouched up to 0.75, then a tanh curve towards 1.
	static func _soft(x: float) -> float:
		var magnitude := absf(x)
		if magnitude <= 0.75:
			return x
		return signf(x) * (0.75 + 0.25 * tanh((magnitude - 0.75) / 0.25))

	# The tracks of the groups that belong to `owner` (a state and its layers, or "stingers").
	# `cache` keeps a track whose events are those of an earlier variant.
	func _tracks(owner: String, performance: Dictionary, cache: Dictionary) -> Array[_Track]:
		var out: Array[_Track] = []
		for group: String in scan:
			if group != owner and not group.begins_with(owner + "#"):
				continue
			for instrument: String in scan[group]:
				if catalog.is_silent(instrument) or _stopped():
					continue
				var key := group + "/" + instrument
				var events: Array = (performance["events"] as Array).filter(func(e: Dictionary) -> bool:
					return e.get("track", "") == key or e.get("group", "") == group)
				if not events.any(func(e: Dictionary) -> bool: return e["type"] == "note"):
					continue
				var signature := var_to_str([events, performance["frames"], performance["tempo"]])
				var track: _Track = cache.get(key + signature)
				if track == null:
					track = _render_track(group, instrument, events, performance)
					if track == null:
						return out
					cache[key + signature] = track
					_count(track)
				out.append(track)
		return out

	func _count(track: _Track) -> void:
		var entry: Dictionary = instruments.get_or_add(track.instrument, {
				"peak": 0.0, "polyphony": catalog.polyphony(track.instrument), "held": 0, "cut": 0,
				"usec": 0, "frames": 0})
		entry["peak"] = maxf(entry["peak"], track.peak)
		entry["held"] = maxi(entry["held"], track.held)
		entry["cut"] = maxi(entry["cut"], track.stolen)
		entry["usec"] += track.render_usec
		entry["frames"] += track.raw.size()

	static func _sum(tracks: Array[_Track], frames: int) -> PackedVector2Array:
		var out := PackedVector2Array()
		out.resize(frames)
		for track: _Track in tracks:
			var part := track.limited
			for i: int in mini(frames, part.size()):
				out[i] += part[i]
		return out

	static func _peak(frames: PackedVector2Array) -> float:
		var peak := 0.0
		for v: Vector2 in frames:
			var a := v.abs()
			if a.x > peak:
				peak = a.x
			if a.y > peak:
				peak = a.y
		return peak

	func _lufs(frames: PackedVector2Array) -> float:
		return AnalysisScript.analyze(frames, sample_rate, [])["total"]["lufs"]

	# --- What to say ---

	# Returns the sum of the state with its params at their defaults.
	func _check_state(node: Dictionary, let_periods: Dictionary) -> PackedVector2Array:
		var state := String(node["name"])
		var bars := _bars_of(node, let_periods)
		var variants := _variants(state)
		var has_layers: bool = (compiled.get("layers", {}) as Dictionary).has(state)
		var entry := {"state": state, "line": int(node.get("line", 0)), "bars": bars,
				"lufs": AnalysisScript.LUFS_FLOOR, "peak_dbfs": AnalysisScript.PEAK_FLOOR_DBFS, "silent": true}
		var cache := {}
		var first := PackedVector2Array()
		var loudest := 0.0
		var played := false
		for i: int in variants.size():
			var performance := _perform(state, variants[i], bars)
			var tracks := _tracks(state, performance, cache)
			if _stopped():
				return first
			played = played or not tracks.is_empty()
			var mix := _sum(tracks, int(performance["frames"]))
			var peak := _peak(mix)
			var body := mix.slice(int(performance["body_frame"]))
			if i == 0:
				first = mix
				entry["lufs"] = _lufs(body)
			elif i == 1 and has_layers:
				entry["lufs_layers"] = _lufs(body)
			loudest = maxf(loudest, peak)
			var label := 'State "%s"' % state
			if i > 0:
				label += " with its layers on" if has_layers else " with its params up"
			_judge_tracks(tracks, state, label)
			if peak > CLIP_LIMIT:
				_judge_clipping("clipping/" + state, tracks, mix, peak, state, label)
		if loudest > 0.0:
			entry["peak_dbfs"] = linear_to_db(loudest)
		entry["silent"] = loudest < SILENT_PEAK
		states.append(entry)
		# A state of silent markers only, or written as silence, is meant to make no sound.
		var meant := _is_silence(node) or (not played and _only_markers(state))
		if entry["silent"] and not meant:
			_add("silent/" + state, 0.0, "warning", "silent_state", entry["line"], state, "",
					'State "%s" is silent: it has lines, but nothing is heard with its params at their defaults or turned up. Look for a gain of 0, a mask or a pattern of rests.' % state)
		return first

	static func _is_silence(node: Dictionary) -> bool:
		var all: Array = (node.get("layers", []) as Array).duplicate()
		for block: Dictionary in node.get("blocks", []):
			all.append_array(block.get("lines", []))
		for line: Dictionary in all:
			if not (line.get("type") in ["call", "name"] and line.get("name") == "silence"):
				return false
		return true

	func _only_markers(state: String) -> bool:
		var any := false
		for group: String in scan:
			if group == state or group.begins_with(state + "#"):
				for instrument: String in scan[group]:
					if not catalog.is_silent(instrument):
						return false
					any = true
		return any

	func _check_stinger(name: String, base: PackedVector2Array) -> void:
		var all: Array = (compiled["states"] as Dictionary).keys()
		if all.is_empty():
			return
		var performance := _perform(String(all[0]), {}, int(options["bars"]), name)
		# Only this stinger is called, so of the stingers' players only its notes sound.
		var tracks := _tracks("stingers", performance, {})
		if _stopped():
			return
		var label := 'Stinger "%s"' % name
		_judge_tracks(tracks, "", label)
		var alone := _sum(tracks, int(performance["frames"]))
		if _peak(alone) < SILENT_PEAK:
			if not tracks.is_empty():
				_add("silent/stinger/" + name, 0.0, "warning", "silent_stinger", _stinger_line(name), "", "",
						label + " is silent: it has notes, but nothing is heard.")
			return
		var under := base.slice(0, alone.size())
		var under_peak := _peak(under)
		var mix := alone.duplicate()
		for i: int in under.size():
			mix[i] += under[i]
		var peak := _peak(mix)
		# A state that clips by itself has its own finding.
		if peak > CLIP_LIMIT and peak > maxf(1.0, under_peak) * 1.06:
			var bed := _Track.new()
			bed.instrument = ""
			under.resize(alone.size())
			bed.raw = under
			bed.limited = under
			var every: Array[_Track] = tracks.duplicate()
			every.append(bed)
			_judge_clipping("clipping/stinger/" + name, every, mix, peak, "",
					'%s over state "%s"' % [label, all[0]], _stinger_line(name))

	func _judge_tracks(tracks: Array[_Track], state: String, label: String) -> void:
		for track: _Track in tracks:
			var line: int = (lines.get(state, {}) as Dictionary).get(track.instrument, 0)
			if track.peak > TRACK_LIMIT and not track.soft:
				var over := linear_to_db(track.peak)
				_add("instrument_clip/" + track.instrument, over, "warning", "instrument_clip", line, state, track.instrument,
						'%s: "%s" alone goes %.1f dB over full scale, and its player cuts that off. Turn "%s" down by %.1f dB ("trim_db" in the instrument catalog), or play fewer or quieter notes at once.' % [
								label, track.instrument, over, track.instrument, _round_up(over)])
			if track.stolen > 0:
				var voices := catalog.polyphony(track.instrument)
				_add("voices/" + track.instrument, track.stolen, "warning", "voices", line, state, track.instrument,
						'%s: %d note%s of "%s" cut off, as all its %d voices were busy. Raise its "polyphony" in the instrument catalog, shorten its release, or play fewer notes at once.' % [
								label, track.stolen, "" if track.stolen == 1 else "s", track.instrument, voices])
			if track.bad > 0:
				_add("bad/" + track.instrument, track.bad, "warning", "bad_samples", line, state, track.instrument,
						'%s: "%s" produced %d samples that are not numbers, which were silenced.' % [label, track.instrument, track.bad])

	static func _round_up(db: float) -> float:
		return ceilf((db + 0.05) * 10.0) / 10.0

	func _judge_clipping(key: String, tracks: Array[_Track], mix: PackedVector2Array, peak: float,
			state: String, label: String, line: int = 0) -> void:
		var over := linear_to_db(peak)
		if worst.has(key) and worst[key]["by"] >= over:
			return
		# Who is loudest where the sum is over: what each instrument adds in the direction of the sum.
		var at := PackedInt32Array()
		for i: int in mix.size():
			var a := mix[i].abs()
			if a.x > CLIP_LIMIT or a.y > CLIP_LIMIT:
				at.append(i)
		var share := {}   # instrument -> sum
		for track: _Track in tracks:
			if track.instrument == "":
				continue
			var sum := 0.0
			var part := track.limited
			for i: int in at:
				if i < part.size():
					var m := mix[i]
					var p := part[i]
					if absf(m.x) > CLIP_LIMIT:
						sum += p.x * signf(m.x)
					if absf(m.y) > CLIP_LIMIT:
						sum += p.y * signf(m.y)
			share[track.instrument] = share.get(track.instrument, 0.0) + sum
		var names: Array = share.keys()
		names.sort_custom(func(a: String, b: String) -> bool: return share[a] > share[b])
		if names.is_empty():
			return

		var remedy := ""
		var named: Array = [names[0]]
		var cut := _cut_for(tracks, mix, named)
		if (cut < 0.0 or cut > MAX_CUT_DB) and names.size() > 1:
			named = [names[0], names[1]]
			cut = _cut_for(tracks, mix, named)
		if cut >= 0.0 and cut <= MAX_CUT_DB:
			var quoted := " and ".join(named.map(func(n: String) -> String: return '"%s"' % n))
			remedy = 'Turn %s down by %.1f dB%s ("trim_db" in the instrument catalog), or the whole music bus by %.1f dB.' % [
					quoted, cut, " each" if named.size() > 1 else "", _round_up(over)]
		else:
			remedy = "Turn the music bus, or every instrument, down by %.1f dB." % _round_up(over)
		var most := " and ".join(names.slice(0, 2).map(func(n: String) -> String: return '"%s"' % n))
		if line == 0:
			line = (lines.get(state, {}) as Dictionary).get(names[0], 0)
		worst[key] = {"by": over, "finding": {"severity": "warning", "code": "clipping", "line": line,
				"state": state, "instrument": names[0],
				"message": "%s: the instruments add up to %.1f dB over full scale, so a bus at volume 0 dB clips. Most of it comes from %s. %s" % [
						label, over, most, remedy]}}

	# The dB by which the named instruments have to be turned down for the sum to fit, or -1 when
	# no cut of theirs is enough.
	static func _cut_for(tracks: Array[_Track], mix: PackedVector2Array, names: Array) -> float:
		var chosen: Array[_Track] = []
		for track: _Track in tracks:
			if track.instrument in names:
				chosen.append(track)
		# What the others add up to, and the chosen ones before their limit, where it can matter.
		var others := PackedVector2Array()
		var raws: Array[PackedVector2Array] = []
		for track: _Track in chosen:
			raws.append(PackedVector2Array())
		for i: int in mix.size():
			var rest := mix[i]
			var reach := Vector2.ZERO
			for track: _Track in chosen:
				if i < track.limited.size():
					rest -= track.limited[i]
					reach += track.raw[i].abs()
			var most := rest.abs() + reach
			if most.x > 1.0 or most.y > 1.0:
				others.append(rest)
				for c: int in chosen.size():
					raws[c].append(chosen[c].raw[i] if i < chosen[c].raw.size() else Vector2.ZERO)
		var fits := func(db: float) -> bool:
			var gain := db_to_linear(-db)
			for i: int in others.size():
				var sum := others[i]
				for c: int in chosen.size():
					sum += _limit(raws[c][i] * gain, chosen[c].soft)
				if absf(sum.x) > 1.0 or absf(sum.y) > 1.0:
					return false
			return true
		# In tenths of a dB.
		var low := 0
		var high := int(MAX_CUT_DB * 10.0)
		if not fits.call(high / 10.0):
			return -1.0
		while high - low > 1:
			var middle := (low + high) / 2
			if fits.call(middle / 10.0):
				high = middle
			else:
				low = middle
		return high / 10.0

	# One finding per key: the worst one.
	func _add(key: String, by: float, severity: String, code: String, line: int, state: String,
			instrument: String, message: String) -> void:
		if worst.has(key) and worst[key]["by"] >= by:
			return
		worst[key] = {"by": by, "finding": {"severity": severity, "code": code, "line": line,
				"state": state, "instrument": instrument, "message": message}}

	func _judge_loudness() -> void:
		var heard: Array[Dictionary] = []
		for entry: Dictionary in states:
			if entry["lufs"] > AnalysisScript.LUFS_FLOOR:
				heard.append(entry)
		if heard.is_empty():
			return
		var quietest: Dictionary = heard[0]
		var loudest: Dictionary = heard[0]
		for entry: Dictionary in heard:
			if entry["lufs"] < quietest["lufs"]:
				quietest = entry
			if entry["lufs"] > loudest["lufs"]:
				loudest = entry
		if heard.size() > 1:
			var spread: float = loudest["lufs"] - quietest["lufs"]
			var limit: Variant = options["max_spread_lu"]
			var over: bool = limit != null and spread > float(limit)
			var message := 'The states are %.1f LU apart, from "%s" at %.1f LUFS to "%s" at %.1f LUFS.' % [
					spread, quietest["state"], quietest["lufs"], loudest["state"], loudest["lufs"]]
			if over:
				message += " The most asked for is %.1f LU." % float(limit)
			findings.append({"severity": "warning" if over else "info", "code": "spread",
					"line": quietest["line"], "state": quietest["state"], "instrument": "", "message": message})
		var target: Variant = options["target_lufs"]
		if target == null:
			return
		for entry: Dictionary in heard:
			var off: float = entry["lufs"] - float(target)
			if absf(off) > float(options["target_tolerance_lu"]):
				findings.append({"severity": "warning", "code": "target", "line": entry["line"],
						"state": entry["state"], "instrument": "",
						"message": 'State "%s" is at %.1f LUFS, %.1f LU %s the target of %.1f LUFS.' % [
								entry["state"], entry["lufs"], absf(off), "over" if off > 0.0 else "under", float(target)]})

	func _instrument_list() -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var names: Array = instruments.keys()
		names.sort()
		for name: String in names:
			var from: Dictionary = instruments[name]
			var entry := {"instrument": name,
					"peak_dbfs": linear_to_db(from["peak"]) if from["peak"] > 0.0 else AnalysisScript.PEAK_FLOOR_DBFS,
					"polyphony": from["polyphony"], "held": from["held"], "cut": from["cut"]}
			if options["cost"] and from["frames"] > 0:
				var seconds := float(from["frames"]) / float(sample_rate)
				entry["cost_percent"] = maxf(float(from["usec"]), 1.0) / 1.0e4 / seconds
			out.append(entry)
		return out

	# --- Where in the text ---

	# The first line of each state that plays each instrument; under "" those of the stingers.
	func _find_lines() -> void:
		var walk := ScanScript._Run.new()
		lines[""] = {}
		for item: Dictionary in ast.get("items", []):
			match String(item.get("type", "")):
				"let":
					var found := {}
					walk.walk(item.get("expr"), found)
					walk.lets[String(item.get("name", ""))] = found
				"state":
					var of_state: Dictionary = {}
					var all: Array = (item.get("layers", []) as Array).duplicate()
					for section: Dictionary in item.get("sections", []):
						all.append_array(section.get("lines", []))
					for block: Dictionary in item.get("blocks", []):
						all.append_array(block.get("lines", []))
					for line: Dictionary in all:
						var found := {}
						walk.walk(line, found)
						for name: String in found:
							of_state.get_or_add(name, int(line.get("line", 0)))
					lines[String(item["name"])] = of_state
				"stinger":
					var found := {}
					walk.walk(item.get("expr"), found)
					for name: String in found:
						(lines[""] as Dictionary).get_or_add(name, int(item.get("line", 0)))

	func _stinger_line(name: String) -> int:
		for item: Dictionary in ast.get("items", []):
			if item.get("type") == "stinger" and item.get("name") == name:
				return int(item.get("line", 0))
		return 0
