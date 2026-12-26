class_name CueMixCheck
extends RefCounted
## Plays every state of a cue into numbers, before anyone listens: does it clip, is a state silent,
## are notes cut off because the voices ran out, how loud is each state, what does each instrument
## cost. No editor or node access; the Cue dock and tools/cue_mix_check.gd both go through here.
##
## Each state is played alone from its start, "when" rules off, with the params at their defaults
## and again with the layers on (high values, and low ones for params some layer needs low). Each
## stinger is asked for once, at the start of the second bar, over the first state, and rendered from
## where its quant starts it. Transition fills and outros are not played.
##
## A state is rendered for [code]bars[/code] bars after its intro, more when its notes of the first
## [code]max_bars[/code] bars have something that those bars lack, and less when it is too long or
## slow to keep in memory (that is said).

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
## Room a suggested cut leaves when a sound has noise, which differs in every render: the peaks of
## 30 renders of the built-in drums were up to 1.7 dB apart (hat alone; kick, snare and hat 1.1).
const NOISE_MARGIN_DB := 2.0
## With noise in the mix, an overshoot smaller than the room for noise may come and go from one
## render to the next: then the players with noise are rendered this many times more.
const DOUBT_RENDERS := 3
## Peaks of renders closer together than this do not depend on the noise.
const SAME_PEAK_DB := 0.05
## Most frames of one state (about 3 minutes at 44.1 kHz), and most frames of all its players
## together (about 270 MB of audio).
const MAX_STATE_FRAMES := 1 << 23
const MAX_TRACK_FRAMES := 1 << 25
## How far a silent state is searched for a later note.
const LOOK_BARS := 256
## Frames between two looks at "cancelled".
const CHUNK := 1 << 14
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
		# And one more under the stingers.
		for i: int in (stingers if group == "stingers" else 4):
			names.append_array(scan[group])
		out[group] = names
	return out


## Result: {ok: bool, cancelled: bool, diagnostics: Array, findings: Array[Dictionary],
## states: Array[Dictionary], instruments: Array[Dictionary]}.
## ok is false for a cue with errors (see diagnostics) or a cancelled check.
## A finding: {severity: "error"|"warning"|"info", code, line, state, instrument, message}.
## A state: {state, line, bars, lufs, lufs_layers (only with layers), peak_dbfs, silent, notes (with
## the params at their defaults)}.
## An instrument: {instrument, peak_dbfs, polyphony, held, cut, cost_percent (with "cost")}.
## [param options]: see DEFAULTS, plus "progress": Callable(fraction: float), called now and then.
## [param cancelled] is asked often, also in the middle of a state.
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
				elif not value.is_valid_float() or ((arg == "--bars" or arg == "--sample-rate") and not value.is_valid_int()):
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


## How many warnings, and what was left out: "no warnings in what was checked; 1 state not checked".
static func summary(result: Dictionary) -> String:
	var warnings := 0
	var counts := {}
	for finding: Dictionary in result["findings"]:
		if finding["severity"] != "info":
			warnings += 1
		counts[finding["code"]] = int(counts.get(finding["code"], 0)) + 1
	var left_out := PackedStringArray()
	for kind: Array in [["state_not_checked", "state", "not checked"], ["state_partly_checked", "state", "only partly checked"],
			["stinger_not_checked", "stinger", "not checked"], ["stinger_partly_checked", "stinger", "only partly checked"]]:
		var count: int = counts.get(kind[0], 0)
		if count > 0:
			left_out.append("%d %s%s %s" % [count, kind[1], "" if count == 1 else "s", kind[2]])
	var text := "no warnings" if warnings == 0 else "%d warning%s" % [warnings, "" if warnings == 1 else "s"]
	if left_out.is_empty():
		return text
	if warnings == 0:
		text += " in what was checked"
	return text + "; " + ", ".join(left_out)


## The result in plain lines.
static func report(result: Dictionary, file: String) -> Array[String]:
	var lines: Array[String] = []
	if not result["ok"]:
		for d: Dictionary in result["diagnostics"]:
			lines.append("%s:%d: %s: %s" % [file, d.get("line", 0), d.get("severity", "error"), d.get("message", "")])
		return lines
	lines.append("%s: %s" % [file, summary(result)])
	for finding: Dictionary in result["findings"]:
		var where := "line %d: " % finding["line"] if int(finding["line"]) > 0 else ""
		lines.append("  %s: %s%s" % [finding["severity"], where, finding["message"]])
	for state: Dictionary in result["states"]:
		var text := "  state %s: %s, peak %.1f dBFS" % [state["state"], _loudness_text(state["lufs"]), state["peak_dbfs"]]
		if state.has("lufs_layers"):
			text += ", with layers on %s" % _loudness_text(state["lufs_layers"])
		lines.append(text + " (%d bars)" % state["bars"])
	for entry: Dictionary in result["instruments"]:
		var text := "  instrument %s: peak %.1f dBFS, voices %d, most notes held at once %d, notes cut %d" % [
				entry["instrument"], entry["peak_dbfs"], entry["polyphony"], entry["held"], entry["cut"]]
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


# One player: its output before its own limit, and what the mixer counted.
class _Track:
	extends RefCounted
	var group: String
	var instrument: String
	var raw := PackedVector2Array()
	var soft: bool = false
	var noisy: bool = false               # renders differently every time
	var bed: bool = false                 # of the state under a stinger
	var peak: float = 0.0
	var stolen: int = 0
	var bad: int = 0
	var held: int = 0                     # most notes held at once
	var render_usec: int = 0
	# What it takes to render it again.
	var config: SynthConfiguration
	var events: Array
	var performance: Dictionary
	var scale: float = 1.0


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
	var worst: Dictionary = {}         # key -> {by, finding}
	var lines: Dictionary = {}         # group -> {instrument: line}
	var noisy: Dictionary = {}         # "group/instrument" -> bool
	var error: String = ""
	var done: int = 0
	var total: int = 1
	var within: float = 0.0            # how much of the state or stinger in work is done
	var span := Vector2(0.0, 1.0)      # the part of it that the tracks in work are

	func run(source: String) -> Dictionary:
		var parsed: Dictionary = ParserScript.parse(source)
		if not bool(parsed.get("ok", false)):
			return CueMixCheck._failed(parsed.get("diagnostics", []))
		ast = parsed["ast"]
		var diagnostics: Array = []
		catalog = catalog.with_source(source)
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
		for item: Dictionary in ast.get("items", []):
			if item.get("type") == "state":
				state_nodes.append(item)
		total = state_nodes.size() + (0 if (compiled["stingers"] as Dictionary).is_empty() else 1)
		for node: Dictionary in state_nodes:
			_check_state(node)
			if _stopped():
				return _stop_result(diagnostics)
			_step()
		if not (compiled["stingers"] as Dictionary).is_empty() and not state_nodes.is_empty():
			_check_stingers(String(state_nodes[0]["name"]))
			if _stopped():
				return _stop_result(diagnostics)
			_step()
		var played := PackedStringArray()
		for name: String in instruments:
			played.append(name)
		diagnostics.append_array(catalog.load_warnings(played))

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
		within = 0.0
		_report(0.0)

	# `fraction` of the tracks in work.
	func _report(fraction: float) -> void:
		within = maxf(within, lerpf(span.x, span.y, fraction))
		if options.has("progress"):
			(options["progress"] as Callable).call(minf(1.0, (float(done) + within) / float(total)))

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

	# "danger = 1": the values a variant gives the params that the layers of the state go by.
	func _setting(state: String, params: Dictionary) -> String:
		var parts := PackedStringArray()
		for layer: Dictionary in (compiled.get("layers", {}) as Dictionary).get(state, []):
			var part := "%s = %s" % [layer["param"], String.num(params[layer["param"]]).trim_suffix(".0")]
			if not part in parts:
				parts.append(part)
		return ", ".join(parts)

	func _intro_bars(state: String) -> int:
		return int((compiled.get("sections", {}) as Dictionary).get(state, {}).get("intro", {}).get("bars", 0))

	func _most_bars() -> int:
		return maxi(int(options["bars"]), int(options["max_bars"]))

	# Runs the conductor from the start of `state` for `bars` after its intro and records what it
	# sends; with `stinger`, asks for it at STINGER_AT and runs to where it is over. Returns {events,
	# bar_frames (frame of each cycle), intro, tempo (SynthTransport segments), start (the stinger's)}.
	# With `until_audible` it stops at the first bar that has a note to hear.
	func _perform(state: String, params: Dictionary, bars: int, stinger: String = "", until_audible: bool = false) -> Dictionary:
		var tempo: Dictionary = compiled["tempo"]
		var beats := float(tempo["beats"])
		var file_bpm := float(tempo["bpm"])
		var transport := SynthTransport.new()
		transport.sample_rate = sample_rate
		transport.reset_tempo(file_bpm / 60.0 / beats, 0.0)
		var recording := RecordingSinkScript.new()
		var conductor := ConductorScript.new(compiled, catalog, recording, transport.cycle_to_frame, scan)
		conductor.log_limit = 0
		conductor.rules_enabled = false
		conductor.file_bpm = file_bpm
		if conductor.has_tempo_changes():
			conductor.set_cps_at = transport.set_cps_at
			conductor.cps_at = transport.get_cps_at
			transport.reset_tempo(conductor.start_bpm(state, params) / 60.0 / beats, 0.0)
		conductor.start(state)
		for name: String in params:
			conductor.set_param(name, params[name])
		var intro := _intro_bars(state)
		var end := intro + bars
		var at := 0.0
		var start := -1.0
		if stinger != "":
			conductor.process_window(0.0, STINGER_AT)
			conductor.stinger(stinger)
			at = STINGER_AT
			for entry: Dictionary in conductor.get_log():
				if entry["type"] == "stinger":
					start = float(entry["cycle"])
			var over := start + float(compiled["stingers"][stinger]["len"])
			end = mini(ceili(over) + 1, int(STINGER_AT) + _most_bars())
		var seen := 0
		while at < end and not _stopped():
			var to := minf(floorf(at) + 1.0, float(end))
			conductor.process_window(at, to)
			at = to
			if until_audible:
				var found := false
				while seen < recording.events.size():
					var e: Dictionary = recording.events[seen]
					seen += 1
					found = found or (e["type"] == "note" and float(e["velocity"]) > 0.0)
				if found:
					end = int(ceilf(at))
					break
		conductor.finish_ducks()
		var bar_frames := PackedInt64Array()
		for i: int in end + 1:
			bar_frames.append(transport.cycle_to_frame(float(i)))
		var out := {"events": recording.events, "bar_frames": bar_frames, "intro": intro,
				"tempo": transport.get_segments(), "start": start}
		transport.free()
		return out

	# The bars after the intro that hold everything the recorded notes hold: each set of notes a
	# player starts together, at its place in the bar, has come at least once, and so have each set of
	# players that start together there and the most notes started there.
	func _bars_needed(performance: Dictionary) -> int:
		var bar_frames: PackedInt64Array = performance["bar_frames"]
		var onsets := {}   # frame -> {track: what it starts there}
		for e: Dictionary in performance["events"]:
			if e["type"] == "note" and float(e["velocity"]) > 0.0:
				var what := "%d %d" % [roundi(e["note"]), roundi(float(e["velocity"]) * 10.0)]
				var controls: Dictionary = e["controls"]
				for key: String in controls:
					what += " %s=%s" % [key, _roughly(float(controls[key]))]
				((onsets.get_or_add(int(e["on_frame"]), {}) as Dictionary).get_or_add(e["track"], []) as Array).append(what)
		var seen := {}
		var most := {}   # place in the bar -> most notes started there
		var needed := 0
		var intro: int = performance["intro"]
		var bar := intro
		var frames := onsets.keys()
		frames.sort()
		for frame: int in frames:
			if frame >= bar_frames[bar_frames.size() - 1]:
				break
			if frame < bar_frames[intro]:
				continue
			while frame >= bar_frames[bar + 1]:
				bar += 1
			var length := maxi(1, bar_frames[bar + 1] - bar_frames[bar])
			var place := roundi(96.0 * float(frame - bar_frames[bar]) / float(length))
			var count := 0
			var players: Array = (onsets[frame] as Dictionary).keys()
			players.sort()
			var group_key := "%d %s" % [place, ",".join(players)]
			if not seen.has(group_key):
				seen[group_key] = true
				needed = bar - intro + 1
			for track: String in onsets[frame]:
				var together: Array = onsets[frame][track]
				together.sort()
				count += together.size()
				var key := "%d %s %s" % [place, track, ",".join(together)]
				if not seen.has(key):
					seen[key] = true
					needed = bar - intro + 1
			if count > int(most.get(place, 0)):
				most[place] = count
				needed = bar - intro + 1
		return needed

	# To one leading digit, so that a value that glides or is random does not make every bar new.
	static func _roughly(value: float) -> String:
		if value == 0.0:
			return "0"
		var step := pow(10.0, floorf(log(absf(value)) / log(10.0)))
		return str(snappedf(value, step))

	# The player of one group and instrument, rendered by itself. Its own output limit is left out,
	# so that how far over full scale it goes can be seen.
	func _render_track(group: String, instrument: String, events: Array, performance: Dictionary, frames: int) -> _Track:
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
		var mixer := _mixer(config, group, instrument, events, performance)
		var key := group + "/" + instrument
		# A second player of the same notes, up to where something is heard: noise shows there.
		var other: SynthOfflineMixer = null
		if mixer != null and not noisy.has(key):
			other = _mixer(config, group, instrument, events, performance)
		config.headroom_db = own
		if mixer == null:
			error = "cannot initialize the offline mixer at %d Hz" % sample_rate
			return null
		track.held = _held(events)
		track.config = config
		track.events = events
		track.performance = performance
		track.scale = scale

		var raw := PackedVector2Array()
		var usec := 0
		while raw.size() < frames and not _stopped():
			var started := Time.get_ticks_usec()
			var piece := mixer.render(mini(CHUNK, frames - raw.size()))
			usec += Time.get_ticks_usec() - started
			if other != null:
				var again := other.render(piece.size())
				if again != piece:
					noisy[key] = true
					other = null
				elif _peak(piece, 0) > 0.0:
					noisy[key] = false
					other = null
			raw.append_array(piece)
			_report(0.8 * float(raw.size()) / float(frames))
		track.render_usec = usec
		track.stolen = mixer.get_stolen_note_count()
		track.bad = mixer.get_non_finite_sample_count()
		track.noisy = noisy.get(key, false)

		var peak := 0.0
		for from: int in range(0, raw.size(), CHUNK):
			if _stopped():
				break
			for i: int in range(from, mini(from + CHUNK, raw.size())):
				var v := raw[i] * scale
				raw[i] = v
				var a := v.abs()
				if a.x > peak:
					peak = a.x
				if a.y > peak:
					peak = a.y
		track.raw = raw
		track.peak = peak
		return track

	static func _copy(track: _Track) -> _Track:
		var copy := _Track.new()
		for property: Dictionary in copy.get_property_list():
			if property["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE:
				copy.set(property["name"], track.get(property["name"]))
		return copy

	# The track rendered once more, with new noise.
	func _render_again(track: _Track, frames: int) -> _Track:
		var length := mini(frames, track.raw.size())
		var own := track.config.headroom_db
		track.config.headroom_db = 24.0
		var mixer := _mixer(track.config, track.group, track.instrument, track.events, track.performance)
		track.config.headroom_db = own
		var again := _Track.new()
		again.soft = track.soft
		var raw := PackedVector2Array()
		while raw.size() < length and not _stopped():
			raw.append_array(mixer.render(mini(CHUNK, length - raw.size())))
		for from: int in range(0, raw.size(), CHUNK):
			if _stopped():
				break
			for i: int in range(from, mini(from + CHUNK, raw.size())):
				raw[i] *= track.scale
		again.raw = raw
		return again

	# The peaks of the sum in further renders, up to the first that is not over full scale.
	func _peaks_again(tracks: Array[_Track], frames: int) -> PackedFloat64Array:
		var peaks := PackedFloat64Array()
		for n: int in DOUBT_RENDERS:
			var renewed: Array[_Track] = []
			for track: _Track in tracks:
				renewed.append(_render_again(track, frames) if track.noisy else track)
				if _stopped():
					return peaks
			peaks.append(_peak(_sum(renewed, frames), 0))
			if peaks[-1] <= CLIP_LIMIT:
				break
		return peaks

	# A mixer with one player that has the events scheduled.
	func _mixer(config: SynthConfiguration, group: String, instrument: String, events: Array, performance: Dictionary) -> SynthOfflineMixer:
		var mixer := SynthOfflineMixer.new()
		if not mixer.init(sample_rate):
			return null
		mixer.add_track(config, catalog.polyphony(instrument))
		var tuning: SynthTuning = compiled.get("tuning")
		if tuning != null and catalog.role(instrument) != CueTuning.UNTUNED_ROLE:
			mixer.set_track_tuning(0, tuning)
		var sink := OfflineSinkScript.new(mixer)
		sink.register_track(group, instrument, 0)
		var beats := float(compiled["tempo"]["beats"])
		for segment: Dictionary in performance["tempo"]:
			var bpm := SynthTransport.player_tempo(float(segment["cps"]) * beats * 60.0)
			if bpm > 0.0:
				mixer.schedule_tempo(bpm, int(segment["start_frame"]), float(segment["start_cycle"]) * beats)
		for e: Dictionary in events:
			match String(e["type"]):
				"note":
					sink.note(e["track"], e["note"], e["velocity"], e["on_frame"], e["off_frame"], e["controls"])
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
		return mixer

	static func _held(events: Array) -> int:
		var changes: Array = []   # [frame, +1 or -1]; ends before starts at the same frame
		for e: Dictionary in events:
			if e["type"] == "note":
				changes.append(Vector2i(e["on_frame"], 1))
				changes.append(Vector2i(e["off_frame"], -1))
		changes.sort()
		var held := 0
		var most := 0
		for change: Vector2i in changes:
			held += change.y
			most = maxi(most, held)
		return most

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

	# The players of the state and its layers, or of "stingers".
	func _players(owner: String) -> Array[PackedStringArray]:
		var out: Array[PackedStringArray] = []
		for group: String in scan:
			if group == owner or group.begins_with(owner + "#"):
				for instrument: String in scan[group]:
					if not catalog.is_silent(instrument):
						out.append(PackedStringArray([group, instrument]))
		return out

	# The tracks of `owner` for the first `frames` of the performance. A track whose events are
	# those of one in `earlier` is that one; the tracks are put into `keep`.
	func _tracks(owner: String, performance: Dictionary, frames: int, earlier: Dictionary, keep: Dictionary) -> Array[_Track]:
		var out: Array[_Track] = []
		var players := _players(owner)
		var whole := span
		for i: int in players.size():
			if _stopped():
				break
			span = Vector2(lerpf(whole.x, whole.y, float(i) / players.size()), lerpf(whole.x, whole.y, float(i + 1) / players.size()))
			var group := players[i][0]
			var instrument := players[i][1]
			var key := group + "/" + instrument
			var events: Array = []
			var notes := false
			for e: Dictionary in performance["events"]:
				if e.get("track", "") != key and e.get("group", "") != group:
					continue
				if int(e.get("on_frame", e.get("frame", 0))) < frames:
					events.append(e)
					notes = notes or e["type"] == "note"
			if not notes:
				continue
			var signature := "%s %d %d %d" % [key, events.hash(), frames, (performance["tempo"] as Array).hash()]
			var track: _Track = earlier.get(signature)
			if track == null:
				track = _render_track(group, instrument, events, performance, frames)
				if track == null:
					break
				_count(track)
			keep[signature] = track
			out.append(track)
		span = whole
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

	# What the players put on the bus, each limited as its own output does it.
	func _sum(tracks: Array[_Track], frames: int) -> PackedVector2Array:
		var out := PackedVector2Array()
		out.resize(frames)
		var one := Vector2.ONE
		for track: _Track in tracks:
			var raw := track.raw
			var soft := track.soft
			var size := mini(frames, raw.size())
			for from: int in range(0, size, CHUNK):
				if _stopped():
					return out
				for i: int in range(from, mini(from + CHUNK, size)):
					out[i] += _limit(raw[i], soft) if soft else raw[i].clamp(-one, one)
		return out

	func _peak(frames: PackedVector2Array, first: int) -> float:
		var peak := 0.0
		for from: int in range(first, frames.size(), CHUNK):
			if _stopped():
				break
			for i: int in range(from, mini(from + CHUNK, frames.size())):
				var a := frames[i].abs()
				if a.x > peak:
					peak = a.x
				if a.y > peak:
					peak = a.y
		return peak

	# Integrated loudness of the frames from `first` on, as CueAudioAnalysis measures it, in pieces
	# that leave room to cancel.
	func _lufs(frames: PackedVector2Array, first: int) -> float:
		var c: Dictionary = AnalysisScript.k_weighting_coefficients(sample_rate)
		var pb: PackedFloat64Array = c["pre"]["b"]
		var pa: PackedFloat64Array = c["pre"]["a"]
		var rb: PackedFloat64Array = c["rlb"]["b"]
		var ra: PackedFloat64Array = c["rlb"]["a"]
		var hop := roundi(AnalysisScript.HOP_SEC * sample_rate)
		var hops := PackedFloat64Array()   # energy of each 100 ms, both channels
		var energy := 0.0
		var count := 0
		var state := PackedFloat64Array()
		state.resize(8)   # two filters of two values, per channel
		for from: int in range(first, frames.size(), CHUNK):
			if _stopped():
				break
			for i: int in range(from, mini(from + CHUNK, frames.size())):
				for channel: int in 2:
					var x: float = frames[i][channel]
					var z := channel * 4
					var pre := pb[0] * x + state[z]
					state[z] = pb[1] * x - pa[1] * pre + state[z + 1]
					state[z + 1] = pb[2] * x - pa[2] * pre
					var y := rb[0] * pre + state[z + 2]
					state[z + 2] = rb[1] * pre - ra[1] * y + state[z + 3]
					state[z + 3] = rb[2] * pre - ra[2] * y
					energy += y * y
				count += 1
				if count == hop:
					hops.append(energy)
					energy = 0.0
					count = 0
		# Blocks of 400 ms, one every 100 ms, past the absolute gate and then the relative one.
		var blocks := PackedFloat64Array()
		for i: int in hops.size() - 3:
			var z := (hops[i] + hops[i + 1] + hops[i + 2] + hops[i + 3]) / float(4 * hop)
			if z > 0.0 and _loudness(z) > AnalysisScript.ABSOLUTE_GATE_LUFS:
				blocks.append(z)
		if blocks.is_empty():
			return AnalysisScript.LUFS_FLOOR
		var gate := _loudness(_mean(blocks)) + AnalysisScript.RELATIVE_GATE_LU
		var kept := PackedFloat64Array()
		for z: float in blocks:
			if _loudness(z) > gate:
				kept.append(z)
		return AnalysisScript.LUFS_FLOOR if kept.is_empty() else _loudness(_mean(kept))

	static func _loudness(energy: float) -> float:
		return -0.691 + 10.0 * log(energy) / log(10.0)

	static func _mean(values: PackedFloat64Array) -> float:
		var sum := 0.0
		for value: float in values:
			sum += value
		return sum / values.size()

	# --- What to say ---

	func _check_state(node: Dictionary) -> void:
		var state := String(node["name"])
		var variants := _variants(state)
		var has_layers: bool = (compiled.get("layers", {}) as Dictionary).has(state)
		var intro := _intro_bars(state)
		var performances: Array[Dictionary] = []
		var bars := int(options["bars"])
		for params: Dictionary in variants:
			var performance := _perform(state, params, _most_bars())
			if _stopped():
				return
			bars = maxi(bars, _bars_needed(performance))
			performances.append(performance)

		# As many bars as fit in memory.
		var players := maxi(1, _players(state).size())
		var room := mini(MAX_STATE_FRAMES, MAX_TRACK_FRAMES / players)
		var wanted := bars
		for performance: Dictionary in performances:
			var bar_frames: PackedInt64Array = performance["bar_frames"]
			while bars > 0 and bar_frames[intro + bars] > room:
				bars -= 1
		var line := int(node.get("line", 0))
		if bars < wanted:
			var message := 'State "%s" is too long to check as a whole (a slow tempo, a long intro or many instruments): ' % state
			message += "not checked at all." if bars == 0 else "only its first %d of %d bars are checked." % [bars, wanted]
			_add("long/" + state, 0.0, "warning" if bars == 0 else "info",
					"state_not_checked" if bars == 0 else "state_partly_checked", line, state, "", message)
			if bars == 0:
				return

		var entry := {"state": state, "line": line, "bars": bars, "lufs": AnalysisScript.LUFS_FLOOR,
				"peak_dbfs": AnalysisScript.PEAK_FLOOR_DBFS, "silent": true, "notes": 0}
		var first := {}   # the tracks of the first variant, which the others may share
		var loudest := 0.0
		var played := false
		for i: int in variants.size():
			var performance := performances[i]
			var frames: int = performance["bar_frames"][intro + bars]
			var body: int = performance["bar_frames"][intro]
			span = Vector2(float(i) / variants.size(), float(i + 1) / variants.size())
			var keep := {}
			var tracks := _tracks(state, performance, frames, first, keep)
			if i == 0:
				first = keep
				for e: Dictionary in performance["events"]:
					if e["type"] == "note" and float(e["velocity"]) > 0.0 and int(e["on_frame"]) < frames:
						entry["notes"] += 1
			played = played or not tracks.is_empty()
			var mix := _sum(tracks, frames)
			var peak := _peak(mix, 0)
			if i == 0:
				entry["lufs"] = _lufs(mix, body)
			elif i == 1 and has_layers:
				entry["lufs_layers"] = _lufs(mix, body)
			loudest = maxf(loudest, peak)
			var label := 'State "%s"' % state
			if i > 0:
				label += " with its layers on (%s)" % _setting(state, variants[i]) if has_layers else " with its params up"
			_judge_tracks(tracks, state, label)
			if peak > CLIP_LIMIT:
				_judge_clipping("clipping/%s/%d" % [state, maxi(0, i - 1)], tracks, mix, peak, state, label)
			if _stopped():
				return
			_report(1.0)
		if loudest > 0.0:
			entry["peak_dbfs"] = linear_to_db(loudest)
		entry["silent"] = loudest < SILENT_PEAK
		states.append(entry)
		# A state of silent markers only, or written as silence, is meant to make no sound.
		if entry["silent"] and not _is_silence(node) and not (not played and _only_markers(state)):
			_judge_silence(state, line, variants, bars)

	# Silent in what was rendered: is there a note to hear later?
	func _judge_silence(state: String, line: int, variants: Array[Dictionary], bars: int) -> void:
		var intro := _intro_bars(state)
		var first := -1   # the bar after the intro with the first note to hear
		for params: Dictionary in variants:
			var performance := _perform(state, params, LOOK_BARS, "", true)
			var bar_frames: PackedInt64Array = performance["bar_frames"]
			var from: int = bar_frames[mini(intro + bars, bar_frames.size() - 1)]
			for e: Dictionary in performance["events"]:
				if e["type"] != "note" or float(e["velocity"]) <= 0.0 or int(e["on_frame"]) < from \
						or catalog.is_silent(String(e["track"]).get_slice("/", 1)):
					continue
				var bar := bar_frames.bsearch(int(e["on_frame"]), false) - 1 - intro
				first = bar if first < 0 else mini(first, bar)
			if _stopped():
				return
		if first >= 0:
			_add("silent/" + state, 0.0, "info", "silent_start", line, state, "",
					'State "%s" is silent for the first %d bars.' % [state, first])
		else:
			_add("silent/" + state, 0.0, "warning", "silent_state", line, state, "",
					'State "%s" is silent: it has lines, but nothing is heard with its params at their defaults or turned up. Look for a gain of 0, a mask or a pattern of rests.' % state)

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

	# Each stinger over the first state, from where it starts.
	func _check_stingers(state: String) -> void:
		var names: Array = (compiled["stingers"] as Dictionary).keys()
		var performances: Array[Dictionary] = []
		var longest := 0
		var most := -1
		for i: int in names.size():
			var performance := _perform(state, {}, 0, names[i])
			if _stopped():
				return
			performances.append(performance)
			var bar_frames: PackedInt64Array = performance["bar_frames"]
			if bar_frames[bar_frames.size() - 1] > longest:
				longest = bar_frames[bar_frames.size() - 1]
				most = i
		if most < 0:
			return
		var players := maxi(1, maxi(_players(state).size(), _players("stingers").size()))
		var room := mini(MAX_STATE_FRAMES, MAX_TRACK_FRAMES / players)
		span = Vector2(0.0, 0.5)
		var under_tracks := _tracks(state, performances[most], mini(longest, room), {}, {})
		var base := _sum(under_tracks, mini(longest, room))
		for i: int in names.size():
			if _stopped():
				return
			span = Vector2(0.5 + 0.5 * i / names.size(), 0.5 + 0.5 * (i + 1) / names.size())
			_check_stinger(names[i], state, performances[i], under_tracks, base, room)

	func _check_stinger(name: String, state: String, performance: Dictionary,
			under_tracks: Array[_Track], base: PackedVector2Array, room: int) -> void:
		var bar_frames: PackedInt64Array = performance["bar_frames"]
		var start: float = performance["start"]
		var frames := mini(bar_frames[bar_frames.size() - 1], room)
		var label := 'Stinger "%s"' % name
		var over := start + float(compiled["stingers"][name]["len"])
		var start_frame := room + 1
		if start >= 0.0 and int(start) < bar_frames.size() - 1:
			start_frame = bar_frames[int(start)]
		if start_frame >= frames:
			var why := "it starts too late, the check renders stingers up to bar %d at most." % [int(STINGER_AT) + _most_bars()]
			if start >= 0.0 and start < STINGER_AT + _most_bars():
				why = "it starts after more audio than the check keeps in memory (a slow tempo or many instruments)."
			_add("long/stinger/" + name, 0.0, "warning", "stinger_not_checked", _stinger_line(name), "", "",
					"%s is not checked: %s" % [label, why])
			return
		if ceili(over) > bar_frames.size() - 1 or bar_frames[ceili(over)] > room:
			_add("long/stinger/" + name, 0.0, "info", "stinger_partly_checked", _stinger_line(name), "", "",
					"%s is only partly checked: it is too long." % label)
		# Only this stinger is called, so of the stingers' players only its notes sound.
		var tracks := _tracks("stingers", performance, frames, {}, {})
		if _stopped():
			return
		_judge_tracks(tracks, "", label)
		var alone := _sum(tracks, frames)
		if _peak(alone, 0) < SILENT_PEAK:
			if not _only_markers("stingers"):
				_add("silent/stinger/" + name, 0.0, "warning", "silent_stinger", _stinger_line(name), "", "",
						label + " is silent: nothing of it is heard.")
			return
		var under := base.slice(0, frames)
		under.resize(frames)
		var under_peak := _peak(under, 0)
		var mix := alone.duplicate()
		for from: int in range(0, frames, CHUNK):
			if _stopped():
				return
			for i: int in range(from, mini(from + CHUNK, frames)):
				mix[i] += under[i]
		var peak := _peak(mix, 0)
		# A state that clips by itself has its own finding, unless the stinger adds to it.
		if peak > CLIP_LIMIT and (under_peak <= CLIP_LIMIT or peak > under_peak * 1.06):
			# The tracks of the state under it count, but are not the ones to name.
			var every: Array[_Track] = tracks.duplicate()
			for track: _Track in under_tracks:
				var bed: _Track = _copy(track)
				bed.bed = true
				every.append(bed)
			_judge_clipping("clipping/stinger/" + name, every, mix, peak, "",
					'%s over state "%s"' % [label, state], _stinger_line(name))

	func _judge_tracks(tracks: Array[_Track], state: String, label: String) -> void:
		for track: _Track in tracks:
			var line := _line_of(track.group, track.instrument)
			if track.peak > TRACK_LIMIT and not track.soft:
				var over := linear_to_db(track.peak)
				_add("instrument_clip/" + track.instrument, over, "warning", "instrument_clip", line, state, track.instrument,
						'%s: "%s" alone goes %.1f dB over full scale, and its player cuts that off. Turn "%s" down by %.1f dB ("trim_db" in the instrument catalog), or play fewer or quieter notes at once.' % [
								label, track.instrument, over, track.instrument,
								_round_up(over + (NOISE_MARGIN_DB if track.noisy else 0.0))])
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
		# A warning ranks over any information about the same thing.
		if worst.has(key) and worst[key]["by"] >= over + 1000.0:
			return
		# Who is loudest where the sum is over: what each player adds in the direction of the sum.
		var at := PackedInt32Array()
		for from: int in range(0, mix.size(), CHUNK):
			if _stopped():
				return
			for i: int in range(from, mini(from + CHUNK, mix.size())):
				var a := mix[i].abs()
				if a.x > CLIP_LIMIT or a.y > CLIP_LIMIT:
					at.append(i)
		var share := {}    # instrument -> sum
		var groups := {}   # instrument -> [group, sum] of its player that adds most
		var margin := 0.0
		for track: _Track in tracks:
			if track.noisy:
				margin = NOISE_MARGIN_DB
			if track.bed:
				continue
			var sum := 0.0
			var raw := track.raw
			for n: int in at.size():
				if n % CHUNK == 0 and _stopped():
					return
				var i := at[n]
				if i < raw.size():
					var m := mix[i]
					var p := _limit(raw[i], track.soft)
					if absf(m.x) > CLIP_LIMIT:
						sum += p.x * signf(m.x)
					if absf(m.y) > CLIP_LIMIT:
						sum += p.y * signf(m.y)
			share[track.instrument] = share.get(track.instrument, 0.0) + sum
			if not groups.has(track.instrument) or sum > groups[track.instrument][1]:
				groups[track.instrument] = [track.group, sum]
		var names: Array = share.keys()
		names.sort_custom(func(a: String, b: String) -> bool: return share[a] > share[b])
		if names.is_empty():
			return
		# A small overshoot with noise in the mix: is it there in other renders too?
		var doubt := false
		var seen := ""
		if margin > 0.0 and over < NOISE_MARGIN_DB:
			var peaks := _peaks_again(tracks, mix.size())
			if _stopped():
				return
			var over_in := 1
			var apart := 0.0
			for other: float in peaks:
				if other > CLIP_LIMIT:
					over_in += 1
				apart = maxf(apart, absf(linear_to_db(maxf(other, 1.0e-6)) - over))
			doubt = over_in <= peaks.size()
			if doubt:
				seen = " (%d of %d renders were over)" % [over_in, peaks.size() + 1]
			elif apart < SAME_PEAK_DB:
				margin = 0.0
		var rank := over + (0.0 if doubt else 1000.0)
		if worst.has(key) and worst[key]["by"] >= rank:
			return

		var remedy := ""
		var named: Array = [names[0]]
		var cut := _cut_for(tracks, mix, named, margin)
		if (cut < 0.0 or cut > MAX_CUT_DB) and names.size() > 1:
			named = [names[0], names[1]]
			cut = _cut_for(tracks, mix, named, margin)
		if _stopped():
			return
		var bus := _round_up(over + margin)
		if cut >= 0.0 and cut <= MAX_CUT_DB:
			var quoted := " and ".join(named.map(func(n: String) -> String: return '"%s"' % n))
			remedy = 'Turn %s down by %.1f dB%s ("trim_db" in the instrument catalog), or the whole music bus by %.1f dB.' % [
					quoted, cut, " each" if named.size() > 1 else "", bus]
		else:
			remedy = "Turn the music bus, or every instrument, down by %.1f dB." % bus
		if margin > 0.0:
			remedy += " That leaves room for noise, which differs every time."
		var most := " and ".join(names.slice(0, 2).map(func(n: String) -> String: return '"%s"' % n))
		if line == 0:
			line = _line_of(groups[names[0]][0], names[0])
		var verdict := "so a bus at volume 0 dB clips"
		if doubt:
			verdict = "but with the noise in the mix a bus at volume 0 dB clips only now and then" + seen
		worst[key] = {"by": rank, "finding": {"severity": "info" if doubt else "warning", "code": "clipping",
				"line": line, "state": state, "instrument": names[0],
				"message": "%s: the instruments add up to %.1f dB over full scale, %s. Most of it comes from %s. %s" % [
						label, over, verdict, most, remedy]}}

	# The dB by which the named instruments have to be turned down for the sum to stay `margin` dB
	# under full scale, or -1 when no cut of theirs is enough.
	func _cut_for(tracks: Array[_Track], mix: PackedVector2Array, names: Array, margin: float) -> float:
		var chosen: Array[_Track] = []
		for track: _Track in tracks:
			if track.instrument in names:
				chosen.append(track)
		var top := db_to_linear(-margin)
		# What the others add up to, and the chosen ones before their limit, where it can matter.
		var others := PackedVector2Array()
		var raws: Array[PackedVector2Array] = []
		for track: _Track in chosen:
			raws.append(PackedVector2Array())
		for from: int in range(0, mix.size(), CHUNK):
			if _stopped():
				return -1.0
			for i: int in range(from, mini(from + CHUNK, mix.size())):
				var rest := mix[i]
				var reach := Vector2.ZERO
				for track: _Track in chosen:
					if i < track.raw.size():
						rest -= _limit(track.raw[i], track.soft)
						reach += track.raw[i].abs()
				var reachable := rest.abs() + reach
				if reachable.x > top or reachable.y > top:
					others.append(rest)
					for c: int in chosen.size():
						raws[c].append(chosen[c].raw[i] if i < chosen[c].raw.size() else Vector2.ZERO)
		var fits := func(db: float) -> bool:
			var gain := db_to_linear(-db)
			for i: int in others.size():
				if i % CHUNK == 0 and _stopped():
					return false
				var sum := others[i]
				for c: int in chosen.size():
					sum += _limit(raws[c][i] * gain, chosen[c].soft)
				if absf(sum.x) > top or absf(sum.y) > top:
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

	# The first line of each group (a state, a layer of one, or "stingers") that plays each
	# instrument.
	func _find_lines() -> void:
		var walk := ScanScript._Run.new()
		for item: Dictionary in ast.get("items", []):
			match String(item.get("type", "")):
				"let":
					var found := {}
					walk.walk(item.get("expr"), found)
					walk.lets[String(item.get("name", ""))] = found
				"state":
					var all: Array = (item.get("layers", []) as Array).duplicate()
					for section: Dictionary in item.get("sections", []):
						all.append_array(section.get("lines", []))
					var state := String(item["name"])
					_note_lines(walk, state, all)
					for block: Dictionary in item.get("blocks", []):
						_note_lines(walk, state + "#" + String(block.get("name", "")), block.get("lines", []))
				"stinger":
					var found := {}
					walk.walk(item.get("expr"), found)
					for name: String in found:
						(lines.get_or_add("stingers", {}) as Dictionary).get_or_add(name, int(item.get("line", 0)))

	func _note_lines(walk: ScanScript._Run, group: String, of_group: Array) -> void:
		for line: Dictionary in of_group:
			var found := {}
			walk.walk(line, found)
			for name: String in found:
				(lines.get_or_add(group, {}) as Dictionary).get_or_add(name, int(line.get("line", 0)))

	func _line_of(group: String, instrument: String) -> int:
		return (lines.get(group, {}) as Dictionary).get(instrument, 0)

	func _stinger_line(name: String) -> int:
		for item: Dictionary in ast.get("items", []):
			if item.get("type") == "stinger" and item.get("name") == name:
				return int(item.get("line", 0))
		return 0
