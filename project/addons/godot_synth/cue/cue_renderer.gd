class_name CueRenderer
extends RefCounted
## Renders a cue plus a scripted scenario to frames and a WAV file without an audio device.
##
## The render uses the same CueConductor, CueScheduler and mixer path as live play:
## cue events are fanned out to a CueOfflineSink (which schedules the audio) and a
## CueRecordingSink (which records the events for inspection).

const WINDOW_CYCLES: float = 1.0 / 32.0
const MAX_FRAMES: int = 1 << 24
const MIX_PIECE: int = 1 << 14

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")
const MidiExportScript = preload("res://addons/godot_synth/cue/cue_midi_export.gd")
const RecordingSinkScript = preload("res://addons/godot_synth/cue/cue_recording_sink.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")
const FanoutScript = preload("res://addons/godot_synth/cue/cue_fanout_sink.gd")
const ResumeScript = preload("res://addons/godot_synth/cue/cue_resume.gd")
const CostScript = preload("res://addons/godot_synth/cue/cue_cost.gd")
const AnalysisReportScript = preload("res://addons/godot_synth/cue/cue_analysis_report.gd")
const EventAnalysisScript = preload("res://addons/godot_synth/cue/cue_event_analysis.gd")

## {duration_cycles: 8.0, sample_rate: 44100, tail_sec: 2.0, events: []}
## A scenario may also have "from", a position as [method CuePlayer.get_position_data] gives it:
## the render then starts there, as [method CuePlayer.play_from] does. "duration_cycles" and the
## "at" of the events count from that start.
static func default_scenario() -> Dictionary:
	return {
		"duration_cycles": 8.0,
		"sample_rate": 44100,
		"tail_sec": 2.0,
		"events": [],
	}

## Checks the scenario against the compiled cue and normalizes it.
## Returns {diagnostics: Array, scenario: Dictionary}. The normalized scenario is
## {duration_cycles: float, sample_rate: int, tail_sec: float,
##  events: Array of {at: float, kind: "set_state"|"stinger"|"set_param", name: String, value: float}}
## sorted by (at, original index). Defaults are filled in. If diagnostics is non-empty the
## scenario must not be used.
static func validate_scenario(scenario: Dictionary, compiled: Dictionary) -> Dictionary:
	var diagnostics: Array = []
	var defaults := default_scenario()
	var duration: float = float(defaults["duration_cycles"])
	var sample_rate: int = int(defaults["sample_rate"])
	var tail_sec: float = float(defaults["tail_sec"])
	var input_events: Array = []

	for key: Variant in scenario.keys():
		var name := String(key)
		match name:
			"duration_cycles", "sample_rate", "tail_sec", "events", "from":
				pass
			_:
				diagnostics.append(_diag("unknown scenario key '" + name + "'"))

	if scenario.has("duration_cycles"):
		var raw: Variant = scenario["duration_cycles"]
		if not _is_number(raw):
			diagnostics.append(_diag("duration_cycles must be a number (got " + _value_text(raw) + ")"))
		else:
			duration = float(raw)
			if duration <= 0.0:
				diagnostics.append(_diag("duration_cycles must be greater than 0 (got " + _value_text(raw) + ")"))
	if scenario.has("sample_rate"):
		var raw: Variant = scenario["sample_rate"]
		if not _is_number(raw) or not _is_whole_number(raw):
			diagnostics.append(_diag("sample_rate must be a whole number (got " + _value_text(raw) + ")"))
		else:
			sample_rate = int(raw)
			if sample_rate < 8000 or sample_rate > 192000:
				diagnostics.append(_diag("sample_rate must be between 8000 and 192000 (got " + _value_text(raw) + ")"))
	if scenario.has("tail_sec"):
		var raw: Variant = scenario["tail_sec"]
		if not _is_number(raw):
			diagnostics.append(_diag("tail_sec must be a number (got " + _value_text(raw) + ")"))
		else:
			tail_sec = float(raw)
			if tail_sec < 0.0 or tail_sec > 30.0:
				diagnostics.append(_diag("tail_sec must be between 0 and 30 (got " + _value_text(raw) + ")"))
	if scenario.has("events"):
		var raw: Variant = scenario["events"]
		if not raw is Array:
			diagnostics.append(_diag("events must be an array (got " + _value_text(raw) + ")"))
		else:
			input_events = raw

	var normalized: Array = []
	var actions: Array[String] = ["set_state", "stinger", "set_param"]
	for index: int in range(input_events.size()):
		var raw_event: Variant = input_events[index]
		if not raw_event is Dictionary:
			diagnostics.append(_diag("event %d: must be an object (got %s)" % [index, _value_text(raw_event)]))
			continue
		var event: Dictionary = raw_event
		var at: float = 0.0
		var at_ok := false
		if not event.has("at") or not _is_number(event["at"]):
			diagnostics.append(_diag("event %d: at must be a number (got %s)" % [index, _value_text(event.get("at"))]))
		else:
			at = float(event["at"])
			at_ok = true
			if at < 0.0 or at >= duration:
				diagnostics.append(_diag("event %d: at %s is outside 0 <= at < duration_cycles" % [index, _value_text(event["at"])]))
				at_ok = false
		for key: Variant in event.keys():
			var key_name := String(key)
			if key_name != "at" and key_name != "set_state" and key_name != "stinger" and key_name != "set_param" and key_name != "value":
				diagnostics.append(_diag("event %d: unknown key '%s'" % [index, key_name]))

		var found: Array[String] = []
		for action: String in actions:
			if event.has(action):
				found.append(action)
		if found.size() != 1:
			diagnostics.append(_diag("event %d: needs exactly one of set_state, stinger or set_param (got %d)" % [index, found.size()]))
			continue

		var kind := found[0]
		var raw_name: Variant = event[kind]
		if not raw_name is String or String(raw_name).is_empty():
			diagnostics.append(_diag("event %d: %s must be a non-empty string (got %s)" % [index, kind, _value_text(raw_name)]))
			continue
		var name := String(raw_name)
		if kind == "set_state" and not compiled["states"].has(name):
			diagnostics.append(_diag("event %d: unknown state '%s'" % [index, name]))
			continue
		if kind == "stinger" and not compiled["stingers"].has(name):
			diagnostics.append(_diag("event %d: unknown stinger '%s'" % [index, name]))
			continue

		var value := 0.0
		if kind == "set_param":
			if not compiled["params"].has(name):
				diagnostics.append(_diag("event %d: unknown param '%s'" % [index, name]))
				continue
			if not event.has("value"):
				diagnostics.append(_diag("event %d: set_param '%s' needs a value" % [index, name]))
				continue
			if not _is_number(event["value"]):
				diagnostics.append(_diag("event %d: set_param '%s' value must be a number (got %s)" % [index, name, _value_text(event["value"])]))
				continue
			value = float(event["value"])
		elif event.has("value"):
			diagnostics.append(_diag("event %d: value is only allowed with set_param" % index))
			continue

		if at_ok:
			normalized.append({"at": at, "kind": kind, "name": name, "value": value, "_index": index})

	normalized.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if float(a["at"]) != float(b["at"]):
			return float(a["at"]) < float(b["at"])
		return int(a["_index"]) < int(b["_index"])
	)
	var events: Array = []
	for entry: Dictionary in normalized:
		events.append({
			"at": float(entry["at"]),
			"kind": String(entry["kind"]),
			"name": String(entry["name"]),
			"value": float(entry["value"]),
		})

	var tempo: Dictionary = compiled["tempo"]
	var cps: float = float(tempo["bpm"]) / 60.0 / float(tempo["beats"])
	# With tempo changes this is the fastest they can make it; render() checks what it comes to.
	if cps > 0.0:
		var fastest := cps
		for bpm: Variant in (compiled.get("tempos", {}) as Dictionary).values():
			fastest = maxf(fastest, float(bpm) / 60.0 / float(tempo["beats"]))
		var bound: Variant = compiled.get("tempo_bind")
		if bound != null:
			fastest = maxf(float(bound["lo"]), float(bound["hi"])) / 60.0 / float(tempo["beats"])
		var total_frames: int = roundi(duration / fastest * float(sample_rate)) + roundi(tail_sec * float(sample_rate))
		if total_frames > MAX_FRAMES:
			diagnostics.append(_diag("render too long: %d frames exceeds the maximum of %d" % [total_frames, MAX_FRAMES]))

	return {
		"diagnostics": diagnostics,
		"scenario": {
			"duration_cycles": duration,
			"sample_rate": sample_rate,
			"tail_sec": tail_sec,
			"events": events,
		},
	}

## Renders. Result keys (always all present):
##   ok: bool
##   diagnostics: Array        parse/validate/compile/scenario diagnostics (warnings kept on success)
##   sample_rate: int          0 on failure
##   cps: float                bpm / 60 / beats of the cue (0.0 on failure)
##   duration_cycles: float
##   frames: PackedVector2Array   empty on failure
##   events: Array             the CueRecordingSink events (frames relative to cycle 0)
##   log: Array                the conductor log (get_log())
##   sections: Array           [{state, start_cycle, end_cycle, start_frame, end_frame}]; for a cue
##                             with intros or outros also divided at them, each with "part"
##   tempo_map: Array          [{start_frame, start_cycle, cps}] as SynthTransport.get_segments()
##   beats: int                beats in a cycle (one bar); 0 on failure
##   start_cycle: float        the cue's cycle the render starts on, 0 without "from"; the cycles
##                             and frames of the rest of the result count from there
## `cancelled`, when given, is asked now and then; once it says true the render stops and fails.
static func render(source: String, scenario: Dictionary, catalog: CueCatalog, cancelled := Callable()) -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not bool(parsed.get("ok", false)):
		return _failure(parsed.get("diagnostics", []))

	var diagnostics: Array = []
	for diagnostic: Dictionary in ValidatorScript.validate(parsed["ast"], catalog.validator_catalog()):
		diagnostics.append(diagnostic)
	for diagnostic: Dictionary in diagnostics:
		if String(diagnostic.get("severity", "")) == "error":
			return _failure(diagnostics)

	var seed_value: Variant = null
	if scenario.get("from") is Dictionary:
		seed_value = ResumeScript.seed_of(scenario["from"])
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0 if seed_value == null else int(seed_value), seed_value != null)
	var compile_errors: Array = compiled.get("errors", [])
	if not compile_errors.is_empty():
		for error: Dictionary in compile_errors:
			diagnostics.append({
				"code": String(error.get("code", "")),
				"message": String(error.get("message", "")),
				"line": int(error.get("line", 0)),
				"col": int(error.get("col", 0)),
				"severity": "error",
			})
		return _failure(diagnostics)

	var tempo: Dictionary = compiled["tempo"]
	var cps: float = float(tempo["bpm"]) / 60.0 / float(tempo["beats"])
	var validated: Dictionary = validate_scenario(scenario, compiled)
	var scenario_diagnostics: Array = validated["diagnostics"]
	if not scenario_diagnostics.is_empty():
		for diagnostic: Dictionary in scenario_diagnostics:
			diagnostics.append(diagnostic)
		return _failure(diagnostics)

	var from: Dictionary = {}
	if scenario.has("from"):
		if not scenario["from"] is Dictionary:
			diagnostics.append(_diag("from must be an object (got " + _value_text(scenario["from"]).left(80) + ")"))
			return _failure(diagnostics)
		from = ResumeScript.read(scenario["from"], compiled, source, CostScript.measure(parsed["ast"])["max_cps"])
		if from.has("error"):
			diagnostics.append(_diag("from: " + String(from["error"])))
			return _failure(diagnostics)
	var start_cycle: float = from.get("at", 0.0)

	var normalized: Dictionary = validated["scenario"]
	var duration: float = float(normalized["duration_cycles"])
	var sample_rate: int = int(normalized["sample_rate"])
	var tail_sec: float = float(normalized["tail_sec"])
	var events: Array = normalized["events"]

	var mixer := SynthOfflineMixer.new()
	if not mixer.init(sample_rate):
		diagnostics.append(_diag("cannot initialize the offline mixer at %d Hz" % sample_rate))
		return _failure(diagnostics)
	var scan: Dictionary = ScanScript.instruments(parsed["ast"])
	var offline := OfflineSinkScript.new(mixer)
	var group_keys: Array = scan.keys()
	group_keys.sort()
	for group_key: Variant in group_keys:
		var group := String(group_key)
		var instruments: PackedStringArray = scan[group_key]
		var names: Array = []
		for instrument: Variant in instruments:
			names.append(String(instrument))
		names.sort()
		offline.register_group(group)
		for instrument: String in names:
			if catalog.is_silent(instrument):
				continue
			var config: SynthConfiguration = catalog.create_configuration(instrument)
			if config == null:
				diagnostics.append(_diag("cannot create a configuration for '" + instrument + "': " + catalog.last_error))
				return _failure(diagnostics)
			var index: int = mixer.add_track(config, catalog.polyphony(instrument))
			offline.register_track(group, instrument, index)
	var played := PackedStringArray()
	for group: Variant in group_keys:
		played.append_array(scan[group])
	diagnostics.append_array(catalog.load_warnings(played))

	var beats := float(tempo["beats"])
	var file_bpm := float(tempo["bpm"])
	if from.get("tempo", 0.0) > 0.0:
		file_bpm = from["tempo"]
		cps = file_bpm / 60.0 / beats
		if roundi(duration / cps * float(sample_rate)) + roundi(tail_sec * float(sample_rate)) > MAX_FRAMES:
			diagnostics.append(_diag("render too long at the tempo of from"))
			return _failure(diagnostics)
	var transport := SynthTransport.new()
	transport.sample_rate = sample_rate
	transport.reset_tempo(cps, start_cycle)
	var recording := RecordingSinkScript.new()
	var sinks: Array[CueSink] = [offline, recording]
	var fanout := FanoutScript.new(sinks)
	var conductor := ConductorScript.new(compiled, catalog, fanout, transport.cycle_to_frame, scan)
	conductor.log_limit = 0   # the sections and the report need the whole log
	conductor.file_bpm = file_bpm
	var changes: bool = conductor.has_tempo_changes()
	if changes:
		conductor.set_cps_at = transport.set_cps_at
		conductor.cps_at = transport.get_cps_at
		cps = conductor.start_bpm(from.get("state", ""), from.get("params", {})) / 60.0 / beats
		transport.reset_tempo(cps, start_cycle)
	else:
		# As SynthTransport tells live players: beat 0 is cycle 0.
		var bpm := SynthTransport.player_tempo(cps * beats * 60.0)
		if bpm > 0.0:
			mixer.schedule_tempo(bpm, 0, start_cycle * beats)
	if from.is_empty():
		conductor.start()
	else:
		conductor.start_at(from)

	var n_windows: int = ceili(duration / WINDOW_CYCLES - 1e-9)
	var next_event: int = 0
	for k: int in range(n_windows):
		var from_c: float = start_cycle + float(k) * WINDOW_CYCLES
		var to_c: float = start_cycle + minf(float(k + 1) * WINDOW_CYCLES, duration)
		if cancelled.is_valid() and cancelled.call():
			transport.free()
			return _failure(diagnostics)
		while next_event < events.size() and start_cycle + float(events[next_event]["at"]) < to_c:
			var event: Dictionary = events[next_event]
			match String(event["kind"]):
				"set_state":
					conductor.set_state(String(event["name"]))
				"stinger":
					conductor.stinger(String(event["name"]))
				"set_param":
					conductor.set_param(String(event["name"]), float(event["value"]))
			next_event += 1
		conductor.process_window(from_c, to_c)
	conductor.finish_ducks()

	var total_frames: int = transport.cycle_to_frame(start_cycle + duration) + roundi(tail_sec * float(sample_rate))
	if changes:
		if total_frames > MAX_FRAMES:
			transport.free()
			diagnostics.append(_diag("render too long: %d frames exceeds the maximum of %d" % [total_frames, MAX_FRAMES]))
			return _failure(diagnostics)
		# The whole tempo map at once, the same tempos at the same frames as live players get.
		for segment: Dictionary in transport.get_segments():
			var bpm := SynthTransport.player_tempo(float(segment["cps"]) * beats * 60.0)
			if bpm > 0.0 and int(segment["start_frame"]) < total_frames:
				mixer.schedule_tempo(bpm, int(segment["start_frame"]), float(segment["start_cycle"]) * beats)
	if not scenario.has("tail_sec"):
		total_frames = mini(MAX_FRAMES, maxi(total_frames, _envelope_end(recording.events, sample_rate)))
	var frames := _mix(mixer, total_frames, cancelled)
	if cancelled.is_valid() and cancelled.call():
		transport.free()
		return _failure(diagnostics)
	var log: Array[Dictionary] = conductor.get_log()
	var sections: Array = _build_sections(compiled, log, start_cycle, from.get("state", ""), start_cycle + duration, total_frames, transport)
	var tempo_map: Array[Dictionary] = transport.get_segments()
	transport.free()
	# The result counts from where the render starts, so that its cycles and its frames agree.
	if start_cycle != 0.0:
		for entry: Dictionary in log:
			for field: String in ["cycle", "t_sw"]:
				if entry.has(field):
					entry[field] = float(entry[field]) - start_cycle
		for entry: Dictionary in sections + tempo_map:
			for field: String in ["start_cycle", "end_cycle"]:
				if entry.has(field):
					entry[field] = float(entry[field]) - start_cycle

	return {
		"ok": true,
		"diagnostics": diagnostics,
		"sample_rate": sample_rate,
		"cps": cps,
		"duration_cycles": duration,
		"frames": frames,
		"events": recording.events,
		"log": log,
		"sections": sections,
		"tempo_map": tempo_map,
		"beats": int(beats),
		"start_cycle": start_cycle,
	}

# In pieces, to look at `cancelled` between them. Whole mix chunks, so that the samples are those
# of one call. A cue with nothing to hear has no track to mix.
static func _mix(mixer: SynthOfflineMixer, total: int, cancelled: Callable) -> PackedVector2Array:
	if mixer.get_track_count() == 0:
		return PackedVector2Array()
	if not cancelled.is_valid():
		return mixer.render(total)
	var frames := PackedVector2Array()
	while frames.size() < total and not cancelled.call():
		frames.append_array(mixer.render(mini(MIX_PIECE, total - frames.size())))
	return frames

# The frame by which the notes are over whose release or ringing decay the cue has lengthened, so
# that the default tail does not cut them. 0 when the cue sets neither. A release starts when the
# note ends, or after that when a ringing attack and decay are not over yet.
static func _envelope_end(events: Array[Dictionary], sample_rate: int) -> int:
	# The longest attack, release and ringing decay a bind gave each track.
	var bound: Dictionary = {}  # track -> {target: seconds}
	for event: Dictionary in events:
		if String(event["type"]) == "param" and _envelope_stage(String(event["name"])) != "":
			var of_track: Dictionary = bound.get_or_add(event["track"], {})
			of_track[event["name"]] = maxf(float(of_track.get(event["name"], 0.0)), float(event["value"]))
	var end := 0
	for event: Dictionary in events:
		if String(event["type"]) != "note":
			continue
		var lengths: Dictionary = (bound.get(event["track"], {}) as Dictionary).duplicate()
		lengths.merge(event["controls"], true)
		var seconds := {"attack": 0.0, "ring": 0.0, "release": 0.0}
		for target: String in lengths:
			var stage := _envelope_stage(target)
			if stage != "":
				seconds[stage] = maxf(float(seconds[stage]), float(lengths[target]))
		if seconds["ring"] == 0.0 and seconds["release"] == 0.0:
			continue
		var released: int = event["off_frame"]
		if seconds["ring"] > 0.0:
			released = maxi(released, int(event["on_frame"]) + ceili((seconds["attack"] + seconds["ring"]) * sample_rate))
		end = maxi(end, released + ceili(seconds["release"] * sample_rate))
	return end

# "attack", "ring" or "release" for a target that sets how long that takes, else "".
static func _envelope_stage(target: String) -> String:
	if target.ends_with(".source.attack"):
		return "attack"
	if target.ends_with(".source.ring"):
		return "ring"
	if target.ends_with(".source.release") or target == "release.note":
		return "release"
	return ""

## 16-bit stereo AudioStreamWAV from the frames: per channel clampi(roundi(v * 32767.0), -32768, 32767)
## (NaN gives 0), little-endian via PackedByteArray.encode_s16, mix_rate = sample_rate.
static func to_wav(frames: PackedVector2Array, sample_rate: int) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(frames.size() * 4)
	for i: int in range(frames.size()):
		data.encode_s16(i * 4, _to_s16(frames[i].x))
		data.encode_s16(i * 4 + 2, _to_s16(frames[i].y))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = true
	wav.data = data
	return wav

## to_wav(...).save_to_wav(path); returns the Error.
static func save_wav(frames: PackedVector2Array, sample_rate: int, path: String) -> int:
	return to_wav(frames, sample_rate).save_to_wav(path)

## Full CLI logic without touching the engine. args = user args after "--".
## Returns {lines: Array[String], exit_code: int, error: String}.
static func run(args: PackedStringArray) -> Dictionary:
	var cue_path := ""
	var out_path := ""
	var scenario_path := ""
	var analysis_path := ""
	var midi_path := ""
	var catalog_path := ""
	var i := 0
	while i < args.size():
		var arg := String(args[i])
		if arg == "--scenario" or arg == "--out" or arg == "--analysis" or arg == "--catalog" or arg == "--midi":
			if i + 1 >= args.size() or String(args[i + 1]).begins_with("--"):
				return _usage_error()
			match arg:
				"--scenario":
					scenario_path = String(args[i + 1])
				"--out":
					out_path = String(args[i + 1])
				"--analysis":
					analysis_path = String(args[i + 1])
				"--catalog":
					catalog_path = String(args[i + 1])
				"--midi":
					midi_path = String(args[i + 1])
			i += 2
		elif arg.begins_with("--"):
			return _usage_error()
		else:
			if not cue_path.is_empty():
				return _usage_error()
			cue_path = arg
			i += 1
	if cue_path.is_empty() or (out_path.is_empty() and midi_path.is_empty()):
		return _usage_error()

	if not FileAccess.file_exists(cue_path):
		return _cli_error("cannot read " + cue_path)
	var cue_file := FileAccess.open(cue_path, FileAccess.READ)
	if cue_file == null:
		return _cli_error("cannot read " + cue_path)
	var source := cue_file.get_as_text()
	cue_file.close()

	var scenario: Dictionary = default_scenario()
	if not scenario_path.is_empty():
		if not FileAccess.file_exists(scenario_path):
			return _cli_error("cannot read " + scenario_path)
		var scenario_file := FileAccess.open(scenario_path, FileAccess.READ)
		if scenario_file == null:
			return _cli_error("cannot read " + scenario_path)
		var scenario_text := scenario_file.get_as_text()
		scenario_file.close()
		var parsed_scenario: Variant = JSON.parse_string(scenario_text)
		if not parsed_scenario is Dictionary:
			return _cli_error("scenario is not a JSON object: " + scenario_path)
		scenario = parsed_scenario

	var catalog: CueCatalog
	if catalog_path.is_empty():
		catalog = CatalogScript.load_project()
	if not catalog_path.is_empty():
		if not FileAccess.file_exists(catalog_path):
			return _cli_error("cannot read " + catalog_path)
		var catalog_file := FileAccess.open(catalog_path, FileAccess.READ)
		if catalog_file == null:
			return _cli_error("cannot read " + catalog_path)
		var catalog_text := catalog_file.get_as_text()
		catalog_file.close()
		var parsed_catalog: Variant = JSON.parse_string(catalog_text)
		if not parsed_catalog is Dictionary:
			return _cli_error("catalog is not a JSON object: " + catalog_path)
		catalog = CatalogScript.from_dict(parsed_catalog)
		if not catalog.errors.is_empty():
			return _cli_error("invalid catalog " + catalog_path + ": " + str(catalog.errors))
	elif not catalog.errors.is_empty():
		return _cli_error("cannot load the default instrument catalog: " + str(catalog.errors))

	var result: Dictionary = render(source, scenario, catalog)
	if not bool(result["ok"]):
		var bad_lines: Array[String] = [JSON.stringify({"ok": false, "diagnostics": result["diagnostics"]}, "", false)]
		return {"lines": bad_lines, "exit_code": 1, "error": ""}

	var sample_rate: int = int(result["sample_rate"])
	var frames: PackedVector2Array = result["frames"]
	if not out_path.is_empty() and save_wav(frames, sample_rate, out_path) != OK:
		return _cli_error("cannot write " + out_path)
	var midi: Dictionary = {}
	if not midi_path.is_empty():
		midi = MidiExportScript.build(result, catalog, cue_path.get_file().get_basename())
		if midi["file"].save(midi_path) != OK:
			return _cli_error("cannot write " + midi_path)
	if not analysis_path.is_empty():
		var roles: Dictionary = {}
		if not catalog_path.is_empty():
			roles = EventAnalysisScript.roles_from_catalog_file(catalog_path)
		else:
			for instrument: String in catalog.instrument_names():
				if not catalog.role(instrument).is_empty():
					roles[instrument] = catalog.role(instrument)
		var report: Dictionary = AnalysisReportScript.build(result, roles, cue_path)
		var analysis_file := FileAccess.open(analysis_path, FileAccess.WRITE)
		if analysis_file == null:
			return _cli_error("cannot write " + analysis_path)
		analysis_file.store_string(JSON.stringify(report, "\t", false))
		var write_error := analysis_file.get_error()
		analysis_file.close()
		if write_error != OK:
			return _cli_error("cannot write " + analysis_path)
	var frame_count := frames.size()
	var output := {
		"ok": true,
		"out": out_path,
		"sample_rate": sample_rate,
		"frames": frame_count,
		"seconds": float(frame_count) / float(sample_rate),
		"diagnostics": result["diagnostics"],
	}
	if out_path.is_empty():
		output.erase("out")
	if not analysis_path.is_empty():
		output["analysis"] = analysis_path
	if not midi_path.is_empty():
		output["midi"] = midi_path
		output["midi_notes"] = midi["notes"]
		if midi["skipped"] > 0:
			output["midi_skipped"] = midi["skipped"]
	var lines: Array[String] = [JSON.stringify(output, "", false)]
	return {"lines": lines, "exit_code": 0, "error": ""}

static func _build_sections(compiled: Dictionary, log: Array[Dictionary], start: float, state: String, end: float, total_frames: int, transport: SynthTransport) -> Array:
	var sections: Array = []
	var states: Dictionary = compiled["states"]
	if states.is_empty():
		return sections
	var current := {"state": state if state != "" else String(states.keys()[0])}
	var current_start := start
	# A cue with intros or outros is divided at them too, and each entry says which "part" it is.
	var parted: bool = not (compiled["sections"] as Dictionary).is_empty()
	for entry: Dictionary in log:
		if String(entry.get("type", "")) != ("section" if parted else "switch"):
			continue
		var cycle := float(entry["cycle"])
		if cycle > current_start:
			sections.append(_span(current, current_start, cycle, transport.cycle_to_frame(cycle), transport))
		current = {"state": String(entry["state" if parted else "to"])}
		if parted:
			current["part"] = String(entry["section"])
		current_start = cycle
	sections.append(_span(current, current_start, end, total_frames, transport))
	return sections

static func _span(what: Dictionary, start: float, end: float, end_frame: int, transport: SynthTransport) -> Dictionary:
	var span := what.duplicate()
	span.merge({
		"start_cycle": start,
		"end_cycle": end,
		"start_frame": transport.cycle_to_frame(start),
		"end_frame": end_frame,
	})
	return span

static func _failure(diagnostics: Array) -> Dictionary:
	return {
		"ok": false,
		"diagnostics": diagnostics,
		"sample_rate": 0,
		"cps": 0.0,
		"duration_cycles": 0.0,
		"frames": PackedVector2Array(),
		"events": [],
		"log": [],
		"sections": [],
		"tempo_map": [],
		"beats": 0,
		"start_cycle": 0.0,
	}

static func _diag(message: String) -> Dictionary:
	return {"code": "E_SCENARIO", "message": message, "line": 0, "col": 0, "severity": "error"}

static func _is_number(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		var number := float(value)
		return not is_nan(number) and not is_inf(number)
	return false

static func _is_whole_number(value: Variant) -> bool:
	if value is int:
		return true
	if not value is float:
		return false
	var number := float(value)
	return not is_nan(number) and not is_inf(number) and number == floorf(number)

static func _value_text(value: Variant) -> String:
	if value == null:
		return "null"
	return str(value)

static func _to_s16(value: float) -> int:
	if is_nan(value):
		return 0
	return clampi(roundi(value * 32767.0), -32768, 32767)

static func _usage_error() -> Dictionary:
	return {
		"lines": [],
		"exit_code": 2,
		"error": "usage: cue_render <cue-file> [--out <wav>] [--midi <mid>] [--scenario <json>] [--analysis <json>] [--catalog <instruments.json>] (at least one of --out and --midi)",
	}

static func _cli_error(message: String) -> Dictionary:
	return {"lines": [], "exit_code": 2, "error": message}
