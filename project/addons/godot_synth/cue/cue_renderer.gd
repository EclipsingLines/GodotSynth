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
## Frames of all stems together that one render holds (8 bytes each).
const MAX_STEM_FRAMES: int = 1 << 26
## Longest tail a loop renders while waiting for the sound to die, in seconds.
const MAX_LOOP_TAIL_SEC := 30.0
## How long the sound has to stay below QUIET before a loop's tail counts as over, in seconds, at
## least. Where the effects can leave a longer gap between echoes, ECHO_MARGIN_SEC more than that.
const QUIET_SEC := 2.0
const ECHO_MARGIN_SEC := 1.0
## Below half a 16-bit step.
const QUIET := 0.5 / 32767.0
## The longest repeat of a cue's notes that render_loop() looks for, in bars.
const MAX_REPEAT_BARS := 64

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
##  events: Array of {at: float, kind: "set_state"|"stinger"|"set_param"|"stutter", name: String, value: float}}
## A "stutter" event is {"at", "stutter": bars, "into": n ("into" optional)}, as CuePlayer.stutter(); its
## normalized form has the bars in "value" and "into" besides.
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
	var actions: Array[String] = ["set_state", "stinger", "set_param", "stutter"]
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
			if key_name != "at" and key_name != "set_state" and key_name != "stinger" and key_name != "set_param" and key_name != "stutter" and key_name != "value" \
					and not (key_name == "into" and event.has("stutter")):
				diagnostics.append(_diag("event %d: unknown key '%s'" % [index, key_name]))

		var found: Array[String] = []
		for action: String in actions:
			if event.has(action):
				found.append(action)
		if found.size() != 1:
			diagnostics.append(_diag("event %d: needs exactly one of set_state, stinger, set_param or stutter (got %d)" % [index, found.size()]))
			continue

		var kind := found[0]
		if kind == "stutter":
			var bars: Variant = event[kind]
			var into: Variant = event.get("into", 0)
			if not (_is_number(bars) and float(bars) > 0.0 and float(bars) <= ConductorScript.MAX_STUTTER_BARS):
				diagnostics.append(_diag("event %d: stutter is a number of bars above 0, at most 4 (got %s)" % [index, _value_text(bars)]))
			elif not (_is_number(into) and float(into) == floorf(float(into))
					and (float(into) == 0.0 or float(into) >= 2.0 and float(into) <= ConductorScript.MAX_STUTTER_INTO)):
				diagnostics.append(_diag("event %d: into is a whole number, 2 to 64 (got %s)" % [index, _value_text(into)]))
			elif event.has("value"):
				diagnostics.append(_diag("event %d: value is only allowed with set_param" % index))
			elif at_ok:
				normalized.append({"at": at, "kind": kind, "name": "", "value": float(bars), "into": int(into), "_index": index})
			continue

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
		if entry.has("into"):
			events.back()["into"] = entry["into"]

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
##
## [param options]: {"stems": true} adds the result key "stems", {instrument: PackedVector2Array}: what
## each instrument adds to "frames" (its states and layers together), all of the same length. Their
## sum is "frames" up to float rounding. An instrument that never sounds is all zeros.
## {"sources": true} adds the result key "sources", an Array of {frame, track, pitch, from}: where in
## the text each note of "events" comes from (CueHap.from), for the notes that come from a string.
static func render(source: String, scenario: Dictionary, catalog: CueCatalog, cancelled := Callable(), options := {}) -> Dictionary:
	var seed_value: Variant = null
	if scenario.get("from") is Dictionary:
		seed_value = ResumeScript.seed_of(scenario["from"])
	var loaded := _load(source, catalog, seed_value, options.get("sources", false))
	var diagnostics: Array = loaded["diagnostics"]
	if not loaded["ok"]:
		return _failure(diagnostics)
	var parsed: Dictionary = loaded["parsed"]
	var compiled: Dictionary = loaded["compiled"]
	catalog = loaded["catalog"]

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
	var offline := OfflineSinkScript.new(mixer)
	var added := _add_tracks(parsed["ast"], compiled.get("tuning"), catalog, mixer, offline, diagnostics)
	if not added["ok"]:
		return _failure(diagnostics)
	var scan: Dictionary = added["scan"]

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
	var sources: Array[Dictionary] = []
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
	if options.get("sources", false):
		conductor.scheduler.on_window = _keep_sources.bind(sources, catalog, transport.cycle_to_frame)   # start() made the scheduler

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
				"stutter":
					conductor.stutter(float(event["value"]), int(event["into"]), start_cycle + float(event["at"]))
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
	var stems: Dictionary = {}
	var frames: PackedVector2Array
	if options.get("stems", false):
		var instruments: PackedStringArray = added["instruments"]
		var distinct: Dictionary = {}
		for instrument: String in instruments:
			distinct[instrument] = true
		if distinct.size() * total_frames > MAX_STEM_FRAMES:
			transport.free()
			diagnostics.append(_diag("stems too long: %d instruments of %d frames exceed the maximum of %d frames together; render fewer bars or a lower sample_rate" % [distinct.size(), total_frames, MAX_STEM_FRAMES]))
			return _failure(diagnostics)
		frames = _mix_stems(mixer, total_frames, instruments, stems, cancelled)
	else:
		frames = _mix(mixer, total_frames, cancelled)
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

	var out := {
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
	if options.get("stems", false):
		out["stems"] = stems
	if options.get("sources", false):
		out["sources"] = sources
	return out

# For CueScheduler.on_window: the notes of a window that say where they come from.
static func _keep_sources(entries: Array[Dictionary], _to_c: float, into: Array[Dictionary], catalog: CueCatalog, cycle_to_frame: Callable) -> void:
	for entry: Dictionary in entries:
		var hap: CueHap = entry["hap"]
		if hap.from == null or not hap.value is Dictionary:
			continue
		var instrument := String((hap.value as Dictionary).get("s", ""))
		if instrument == "" or not catalog.has_instrument(instrument):
			continue
		into.append({"frame": int(cycle_to_frame.call(entry["on"])), "track": String(entry["src"]["group"]) + "/" + instrument,
				"pitch": CueScheduler.pitch_of(catalog, instrument, hap.value), "from": hap.from})

# Parses, validates and compiles. {ok, diagnostics, parsed, compiled}
static func _load(source: String, catalog: CueCatalog, seed_value: Variant, sources: bool = false) -> Dictionary:
	var parsed: Dictionary = ParserScript.parse(source)
	if not bool(parsed.get("ok", false)):
		return {"ok": false, "diagnostics": parsed.get("diagnostics", [])}
	var diagnostics: Array = []
	catalog = catalog.with_source(source)
	for diagnostic: Dictionary in ValidatorScript.validate(parsed["ast"], catalog.validator_catalog()):
		diagnostics.append(diagnostic)
	for diagnostic: Dictionary in diagnostics:
		if String(diagnostic.get("severity", "")) == "error":
			return {"ok": false, "diagnostics": diagnostics}
	var compiled: Dictionary = LibScript.compile(parsed["ast"], 0 if seed_value == null else int(seed_value), seed_value != null, sources)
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
		return {"ok": false, "diagnostics": diagnostics}
	return {"ok": true, "diagnostics": diagnostics, "parsed": parsed, "compiled": compiled, "catalog": catalog}

# One mixer track per group and audible instrument. {ok, scan, instruments: the name per track}
static func _add_tracks(ast: Dictionary, tuning: SynthTuning, catalog: CueCatalog, mixer: SynthOfflineMixer, offline: CueOfflineSink, diagnostics: Array) -> Dictionary:
	var scan: Dictionary = ScanScript.instruments(ast)
	var of_track := PackedStringArray()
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
				return {"ok": false}
			var index: int = mixer.add_track(config, catalog.polyphony(instrument))
			if tuning != null and catalog.role(instrument) != CueTuning.UNTUNED_ROLE:
				mixer.set_track_tuning(index, tuning)
			offline.register_track(group, instrument, index)
			of_track.append(instrument)
	var played := PackedStringArray()
	for group: Variant in group_keys:
		played.append_array(scan[group])
	diagnostics.append_array(catalog.load_warnings(played))
	return {"ok": true, "scan": scan, "instruments": of_track}

# As _mix(), and fills `stems` with what each instrument adds. The mix is the tracks summed in
# their order, as render() does it.
static func _mix_stems(mixer: SynthOfflineMixer, total: int, instruments: PackedStringArray, stems: Dictionary, cancelled: Callable) -> PackedVector2Array:
	var frames := PackedVector2Array()
	if instruments.is_empty():
		return frames
	frames.resize(total)
	for instrument: String in instruments:
		if not stems.has(instrument):
			var silence := PackedVector2Array()
			silence.resize(total)
			stems[instrument] = silence
	var done := 0
	while done < total and not (cancelled.is_valid() and cancelled.call()):
		var count := mini(MIX_PIECE, total - done)
		var parts: Array[PackedVector2Array] = mixer.render_stems(count)
		for track: int in parts.size():
			var part := parts[track]
			# Taken out and put back, so that writing does not copy the whole array.
			var stem: PackedVector2Array = stems[instruments[track]]
			stems[instruments[track]] = null
			for i: int in count:
				stem[done + i] += part[i]
				frames[done + i] += part[i]
			stems[instruments[track]] = stem
		done += count
	return frames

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

## Renders a state of a cue as a loop: [code]bars[/code] of its body (no intro, no outro, no
## rules), with what still sounds after the last bar added onto the beginning, so that the end
## leads into the start. Every part of [param options] has a default:
##   state: String = the first state
##   bars: int = 4
##   params: Dictionary = {}    values of the cue's params; they decide the layers
##   sample_rate: int = 44100
##   stems: bool = false        adds "stems", {instrument: loop}, as render() does
## Result: ok, diagnostics, sample_rate, frames (empty on failure), state, bars, exact_frames (the
## length before rounding to whole frames), repeats (whether the notes of the next [code]bars[/code]
## are the same), repeat_bars (the fewest bars after which they repeat, 0 if not within
## MAX_REPEAT_BARS), tail_frames (rendered past the end and folded back), tail_cut (the sound had
## not died by the longest tail there is). Compressors, ducking and voice stealing are nonlinear, so
## with them the loop is close to a second pass of the music but not the same.
static func render_loop(source: String, options: Dictionary, catalog: CueCatalog, cancelled := Callable()) -> Dictionary:
	var loaded := _load(source, catalog, null)
	var diagnostics: Array = loaded["diagnostics"]
	if not loaded["ok"]:
		return _loop_failure(diagnostics)
	var parsed: Dictionary = loaded["parsed"]
	var compiled: Dictionary = (loaded["compiled"] as Dictionary).duplicate()
	catalog = loaded["catalog"]
	compiled["sections"] = {}
	for key: Variant in options.keys():
		if not String(key) in ["state", "bars", "params", "sample_rate", "stems"]:
			diagnostics.append(_diag("unknown loop option '" + String(key) + "'"))
			return _loop_failure(diagnostics)

	var states: Dictionary = compiled["states"]
	if states.is_empty():
		diagnostics.append(_diag("the cue has no state to loop"))
		return _loop_failure(diagnostics)
	var state := String(options.get("state", ""))
	if state.is_empty():
		state = String(states.keys()[0])
	if not states.has(state):
		diagnostics.append(_diag("unknown state '%s'" % state))
		return _loop_failure(diagnostics)
	var raw_bars: Variant = options.get("bars", 4)
	if not _is_whole_number(raw_bars) or float(raw_bars) < 1.0 or float(raw_bars) > 1024.0:
		diagnostics.append(_diag("bars must be a whole number from 1 to 1024 (got " + _value_text(raw_bars) + ")"))
		return _loop_failure(diagnostics)
	var bars := int(raw_bars)
	var raw_rate: Variant = options.get("sample_rate", 44100)
	if not _is_whole_number(raw_rate) or float(raw_rate) < 8000.0 or float(raw_rate) > 192000.0:
		diagnostics.append(_diag("sample_rate must be a whole number from 8000 to 192000 (got " + _value_text(raw_rate) + ")"))
		return _loop_failure(diagnostics)
	var sample_rate := int(raw_rate)
	var params: Dictionary = options.get("params", {})
	for name: Variant in params:
		if not compiled["params"].has(name) or not _is_number(params[name]):
			diagnostics.append(_diag("params: '%s' is not a param of the cue with a number" % String(name)))
			return _loop_failure(diagnostics)

	var mixer := SynthOfflineMixer.new()
	if not mixer.init(sample_rate):
		diagnostics.append(_diag("cannot initialize the offline mixer at %d Hz" % sample_rate))
		return _loop_failure(diagnostics)
	var offline := OfflineSinkScript.new(mixer)
	var added := _add_tracks(parsed["ast"], compiled.get("tuning"), catalog, mixer, offline, diagnostics)
	if not added["ok"]:
		return _loop_failure(diagnostics)
	var scan: Dictionary = added["scan"]

	var beats := float(compiled["tempo"]["beats"])
	var file_bpm := float(compiled["tempo"]["bpm"])
	var transport := SynthTransport.new()
	transport.sample_rate = sample_rate
	transport.reset_tempo(file_bpm / 60.0 / beats, 0.0)
	var recording := RecordingSinkScript.new()
	var sinks: Array[CueSink] = [offline, recording]
	var conductor := ConductorScript.new(compiled, catalog, FanoutScript.new(sinks), transport.cycle_to_frame, scan)
	conductor.log_limit = 0
	conductor.file_bpm = file_bpm
	conductor.rules_enabled = false
	var changes: bool = conductor.has_tempo_changes()
	if changes:
		conductor.set_cps_at = transport.set_cps_at
		conductor.cps_at = transport.get_cps_at
		transport.reset_tempo(conductor.start_bpm(state, params) / 60.0 / beats, 0.0)
	_start_loop(conductor, state, params)
	for k: int in range(roundi(bars / WINDOW_CYCLES)):
		if cancelled.is_valid() and cancelled.call():
			transport.free()
			return _loop_failure(diagnostics)
		conductor.process_window(float(k) * WINDOW_CYCLES, float(k + 1) * WINDOW_CYCLES)
	conductor.finish_ducks()

	var length: int = transport.cycle_to_frame(float(bars))
	var exact: float = float(bars) / transport.get_cps_at(0.0) * sample_rate
	if length > MAX_FRAMES:
		transport.free()
		diagnostics.append(_diag("loop too long: %d frames exceeds the maximum of %d" % [length, MAX_FRAMES]))
		return _loop_failure(diagnostics)
	var instruments: PackedStringArray = added["instruments"]
	var want_stems: bool = options.get("stems", false)
	var names: Dictionary = {}
	for instrument: String in instruments:
		names[instrument] = true
	if want_stems and names.size() * length > MAX_STEM_FRAMES:
		transport.free()
		diagnostics.append(_diag("stems too long: %d instruments of %d frames exceed the maximum of %d frames together; loop fewer bars" % [names.size(), length, MAX_STEM_FRAMES]))
		return _loop_failure(diagnostics)
	if changes:
		for segment: Dictionary in transport.get_segments():
			var bpm := SynthTransport.player_tempo(float(segment["cps"]) * beats * 60.0)
			if bpm > 0.0:
				mixer.schedule_tempo(bpm, int(segment["start_frame"]), float(segment["start_cycle"]) * beats)
	else:
		var bpm := SynthTransport.player_tempo(file_bpm)
		if bpm > 0.0:
			mixer.schedule_tempo(bpm, 0, 0.0)
	transport.free()

	# The tail is not over before the last note has been let go.
	var notes_end := maxi(length, _envelope_end(recording.events, sample_rate))
	for event: Dictionary in recording.events:
		if event["type"] == "note":
			notes_end = maxi(notes_end, int(event["off_frame"]))
	var looped := _mix_loop(mixer, length, notes_end, sample_rate, instruments if want_stems else PackedStringArray(), cancelled)
	if cancelled.is_valid() and cancelled.call():
		return _loop_failure(diagnostics)
	var repeat := _repeat_of(compiled, catalog, scan, state, params, bars, cancelled)

	var out := {
		"ok": true,
		"diagnostics": diagnostics,
		"sample_rate": sample_rate,
		"frames": looped["frames"],
		"state": state,
		"bars": bars,
		"exact_frames": exact,
		"repeats": repeat["repeats"],
		"repeat_bars": repeat["repeat_bars"],
		"tail_frames": looped["tail_frames"],
		"tail_cut": looped["tail_cut"],
		"peak": _peak(looped["frames"]),
	}
	if want_stems:
		out["stems"] = looped["stems"]
	return out

static func _loop_failure(diagnostics: Array) -> Dictionary:
	return {"ok": false, "diagnostics": diagnostics, "sample_rate": 0, "frames": PackedVector2Array(), "state": "",
			"bars": 0, "exact_frames": 0.0, "repeats": false, "repeat_bars": 0, "tail_frames": 0, "tail_cut": false, "peak": 0.0}

static func _start_loop(conductor: CueConductor, state: String, params: Dictionary) -> void:
	conductor.start(state)
	for name: String in params:
		conductor.set_param(name, float(params[name]))

# Renders until the sound has died and adds each frame at its place in the loop. With `instruments`
# (the name per track) the stems are folded too. {frames, stems, tail_frames, tail_cut}
static func _mix_loop(mixer: SynthOfflineMixer, length: int, notes_end: int, sample_rate: int, instruments: PackedStringArray, cancelled: Callable) -> Dictionary:
	var frames := PackedVector2Array()
	frames.resize(length)
	var stems: Dictionary = {}
	for instrument: String in instruments:
		if not stems.has(instrument):
			stems[instrument] = frames.duplicate()
	var done := 0
	var last_loud := 0
	var limit := mini(MAX_FRAMES, length + roundi(MAX_LOOP_TAIL_SEC * sample_rate))
	var quiet := roundi(QUIET_SEC * sample_rate)
	var over := false
	while mixer.get_track_count() > 0 and done < limit and not (cancelled.is_valid() and cancelled.call()):
		if done >= maxi(notes_end, last_loud) + quiet:
			# Asked here, where the sounds have their tempo and the cue's settings.
			quiet = maxi(quiet, roundi((mixer.get_echo_gap() + ECHO_MARGIN_SEC) * sample_rate))
			if done >= maxi(notes_end, last_loud) + quiet:
				over = true
				break
		var count := mini(MIX_PIECE, limit - done)
		var parts: Array[PackedVector2Array] = []
		if instruments.is_empty():
			parts.append(mixer.render(count))
		else:
			parts = mixer.render_stems(count)
		for track: int in parts.size():
			var part := parts[track]
			var stem := PackedVector2Array()
			if not instruments.is_empty():
				stem = stems[instruments[track]]
				stems[instruments[track]] = null
			for i: int in count:
				var value := part[i]
				if absf(value.x) >= QUIET or absf(value.y) >= QUIET:
					last_loud = maxi(last_loud, done + i + 1)
				var at := (done + i) % length
				frames[at] += value
				if not stem.is_empty():
					stem[at] += value
			if not instruments.is_empty():
				stems[instruments[track]] = stem
		done += count
	if not over and done >= limit:
		quiet = maxi(quiet, roundi((mixer.get_echo_gap() + ECHO_MARGIN_SEC) * sample_rate)) if mixer.get_track_count() > 0 else quiet
		over = done >= maxi(notes_end, last_loud) + quiet
	return {"frames": frames, "stems": stems, "tail_frames": maxi(0, done - length),
			"tail_cut": not over and done >= limit and last_loud > done - quiet}

# Whether the notes come round again after `bars` bars. Only the notes are compared: an LFO or the
# noise of a sound is not seen. {repeats, repeat_bars}
static func _repeat_of(compiled: Dictionary, catalog: CueCatalog, scan: Dictionary, state: String, params: Dictionary, bars: int, cancelled: Callable) -> Dictionary:
	const UNIT := 1 << 20   # "frames" of a bar, so that bars compare without a sample rate
	var recording := RecordingSinkScript.new()
	var conductor := ConductorScript.new(compiled, catalog, recording,
			func(cycle: float) -> int: return roundi(cycle * UNIT), scan)
	conductor.log_limit = 0
	conductor.rules_enabled = false
	_start_loop(conductor, state, params)
	var horizon := maxi(2 * bars, bars + 2 * MAX_REPEAT_BARS)
	for k: int in range(roundi(horizon / WINDOW_CYCLES)):
		if cancelled.is_valid() and cancelled.call():
			return {"repeats": false, "repeat_bars": 0}
		conductor.process_window(float(k) * WINDOW_CYCLES, float(k + 1) * WINDOW_CYCLES)
	var of_bar: Array[Array] = []
	of_bar.resize(horizon)
	for i: int in horizon:
		of_bar[i] = []
	for event: Dictionary in recording.events:
		if event["type"] != "note":
			continue
		var on: int = event["on_frame"]
		@warning_ignore("integer_division")
		var bar := (on + 8) / UNIT
		if bar >= 0 and bar < horizon:
			of_bar[bar].append([String(event["track"]), roundi((on - bar * UNIT) / 16.0), float(event["note"]),
					float(event["velocity"]), roundi((int(event["off_frame"]) - on) / 16.0),
					# To sort notes that differ in their controls only; compared as numbers below.
					_rounded(event["controls"]), event["controls"]])
	for notes: Array in of_bar:
		notes.sort()
	if _repeats_after(of_bar, bars):
		return {"repeats": true, "repeat_bars": _smallest_repeat(of_bar)}
	return {"repeats": false, "repeat_bars": _smallest_repeat(of_bar)}

static func _rounded(controls: Dictionary) -> String:
	var keys: Array = controls.keys()
	keys.sort()
	var parts := PackedStringArray()
	for key: Variant in keys:
		var value: Variant = controls[key]
		parts.append("%s=%s" % [key, snappedf(value, 0.001) if value is float else value])
	return ",".join(parts)

# A signal gives a value that differs in its last bits from one cycle to the next.
static func _same_controls(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for key: Variant in a:
		if not b.has(key):
			return false
		var x: Variant = a[key]
		var y: Variant = b[key]
		if (x is float or x is int) and (y is float or y is int):
			if absf(float(x) - float(y)) > 1.0e-6:
				return false
		elif x != y:
			return false
	return true

static func _smallest_repeat(of_bar: Array[Array]) -> int:
	for period: int in range(1, MAX_REPEAT_BARS + 1):
		if _repeats_after(of_bar, period):
			return period
	return 0

static func _repeats_after(of_bar: Array[Array], period: int) -> bool:
	for bar: int in range(of_bar.size() - period):
		var a: Array = of_bar[bar]
		var b: Array = of_bar[bar + period]
		if a.size() != b.size():
			return false
		for i: int in a.size():
			var x: Array = a[i]
			var y: Array = b[i]
			if x[0] != y[0] or not _same_controls(x[6], y[6]) or absi(x[1] - y[1]) > 1 or absi(x[4] - y[4]) > 1 \
					or not is_equal_approx(x[2], y[2]) or not is_equal_approx(x[3], y[3]):
				return false
	return true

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

## A loop as an AudioStreamWAV that plays round without a gap. It has one frame more than the loop,
## a copy of the first, and loop_end on it: Godot goes from loop_end straight on to the frame after
## loop_begin, so that each pass is exactly as long as [param frames].
static func to_loop_wav(frames: PackedVector2Array, sample_rate: int) -> AudioStreamWAV:
	var guarded := frames.duplicate()
	if not frames.is_empty():
		guarded.append(frames[0])
	var wav := to_wav(guarded, sample_rate)
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = frames.size()
	return wav

## Writes to_loop_wav() with a "smpl" chunk that carries the loop, which Godot's WAV import reads
## ("Detect From WAV"). The file is wav_path([param path]). Returns the Error.
static func save_loop_wav(frames: PackedVector2Array, sample_rate: int, path: String) -> int:
	path = wav_path(path)
	var error := to_loop_wav(frames, sample_rate).save_to_wav(path)
	if error != OK:
		return error
	var file := FileAccess.open(path, FileAccess.READ_WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.seek_end()
	file.store_buffer("smpl".to_ascii_buffer())
	# The chunk's size; then manufacturer, product, ns per frame, MIDI note, pitch fraction, SMPTE
	# format and offset, one loop, no extra data; then the loop: id, forward, start, end (its last
	# frame), fraction, and 0 for "for ever".
	for value: int in [60, 0, 0, roundi(1.0e9 / sample_rate), 60, 0, 0, 0, 1, 0, 0, 0, 0, frames.size(), 0, 0]:
		file.store_32(value)
	var size := file.get_length()
	file.seek(4)
	file.store_32(size - 8)
	error = file.get_error()
	file.close()
	return error

static func _peak(frames: PackedVector2Array) -> float:
	var peak := 0.0
	for value: Vector2 in frames:
		peak = maxf(peak, maxf(absf(value.x), absf(value.y)))
	return peak

## The file that [method AudioStreamWAV.save_to_wav] writes for [param path]: it adds ".wav".
static func wav_path(path: String) -> String:
	return path if path.to_lower().ends_with(".wav") else path + ".wav"

## Writes each stem of [param stems] as <prefix>_<instrument>.wav in [param dir], which is made if
## it is not there; with [param loop] as save_loop_wav() does. A stem that is silent is left out.
## [param mix], when given, is written first as <prefix>_mix.wav; a stem never takes that name.
## Returns {files: Array[String] (the stems), mix: String, silent: Array[String],
## clipped: {path: peak above full scale}, error: String}.
static func save_stems(stems: Dictionary, sample_rate: int, dir: String, prefix: String, loop: bool = false, cancelled := Callable(), mix := PackedVector2Array()) -> Dictionary:
	var out := {"files": [] as Array[String], "mix": "", "silent": [] as Array[String], "clipped": {}, "error": ""}
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		out["error"] = "cannot make " + dir
		return out
	var names: Array = stems.keys()
	names.sort()
	var taken: Dictionary = {}
	if not mix.is_empty():
		var mix_name := (prefix + "_mix").validate_filename()
		taken[mix_name.to_lower()] = true
		var mix_path := dir.path_join(mix_name + ".wav")
		if save_wav(mix, sample_rate, mix_path) != OK:
			out["error"] = "cannot write " + mix_path
			return out
		out["mix"] = mix_path
		if _peak(mix) > 1.0:
			out["clipped"][mix_path] = snappedf(_peak(mix), 0.001)
	for instrument: String in names:
		if cancelled.is_valid() and cancelled.call():
			break
		var frames: PackedVector2Array = stems[instrument]
		var peak := _peak(frames)
		if peak < QUIET:
			out["silent"].append(instrument)
			continue
		var base := (prefix + "_" + instrument).validate_filename()
		var file_name := base
		var number := 2
		# Names that differ only in case are one file on some systems.
		while taken.has(file_name.to_lower()):
			file_name = "%s_%d" % [base, number]
			number += 1
		taken[file_name.to_lower()] = true
		var path := dir.path_join(file_name + ".wav")
		var error := save_loop_wav(frames, sample_rate, path) if loop else save_wav(frames, sample_rate, path)
		if error != OK:
			out["error"] = "cannot write " + path
			return out
		out["files"].append(path)
		if peak > 1.0:
			out["clipped"][path] = snappedf(peak, 0.001)
	return out

## What to tell the user about a result of render_loop(), one line per point.
static func loop_notes(result: Dictionary) -> Array[String]:
	var notes: Array[String] = []
	if not result["repeats"]:
		var again := "No length up to %d bars repeats" % MAX_REPEAT_BARS
		if result["repeat_bars"] > 0:
			again = "They repeat every %d bars: loop a multiple of that" % result["repeat_bars"]
		notes.append("The notes do not repeat after %d bars, so the loop differs from the cue. %s." % [result["bars"], again])
	if absf(result["exact_frames"] - roundf(result["exact_frames"])) > 0.001:   # not is_equal_approx: it is relative
		notes.append("%d bars are %.3f frames, rounded to %d." % [result["bars"], result["exact_frames"], (result["frames"] as PackedVector2Array).size()])
	if result["tail_cut"]:
		notes.append("The sound had not died %d s after the last bar; the rest is cut off." % roundi(float(result["tail_frames"]) / result["sample_rate"]))
	if result["peak"] > 1.0:
		notes.append("The loop reaches %.3f of full scale, so its WAV is clipped. Turn instruments down." % result["peak"])
	return notes

## Full CLI logic without touching the engine. args = user args after "--".
## Returns {lines: Array[String], exit_code: int, error: String}.
static func run(args: PackedStringArray) -> Dictionary:
	var cue_path := ""
	var out_path := ""
	var scenario_path := ""
	var analysis_path := ""
	var midi_path := ""
	var catalog_path := ""
	var stems_dir := ""
	var loop_state := ""
	var bars_text := ""
	var params: Dictionary = {}
	var i := 0
	while i < args.size():
		var arg := String(args[i])
		if arg in ["--scenario", "--out", "--analysis", "--catalog", "--midi", "--stems", "--loop", "--bars", "--param"]:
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
				"--stems":
					stems_dir = String(args[i + 1])
				"--loop":
					if String(args[i + 1]).is_empty():
						return _usage_error()
					loop_state = String(args[i + 1])
				"--bars":
					bars_text = String(args[i + 1])
				"--param":
					var pair := String(args[i + 1]).split("=")
					if pair.size() != 2 or not pair[1].is_valid_float():
						return _usage_error()
					params[pair[0]] = pair[1].to_float()
			i += 2
		elif arg.begins_with("--"):
			return _usage_error()
		else:
			if not cue_path.is_empty():
				return _usage_error()
			cue_path = arg
			i += 1
	if cue_path.is_empty():
		return _usage_error()
	if loop_state.is_empty():
		if (out_path.is_empty() and midi_path.is_empty() and stems_dir.is_empty()) or not bars_text.is_empty() or not params.is_empty():
			return _usage_error()
	elif (out_path.is_empty() and stems_dir.is_empty()) or not (scenario_path + midi_path + analysis_path).is_empty() \
			or not (bars_text.is_empty() or bars_text.is_valid_int()):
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

	if not loop_state.is_empty():
		var options := {"state": loop_state, "params": params, "stems": not stems_dir.is_empty()}
		if not bars_text.is_empty():
			options["bars"] = bars_text.to_int()
		return _run_loop(source, options, catalog, cue_path, out_path, stems_dir)

	var result: Dictionary = render(source, scenario, catalog, Callable(), {"stems": not stems_dir.is_empty()})
	if not bool(result["ok"]):
		var bad_lines: Array[String] = [JSON.stringify({"ok": false, "diagnostics": result["diagnostics"]}, "", false)]
		return {"lines": bad_lines, "exit_code": 1, "error": ""}

	var sample_rate: int = int(result["sample_rate"])
	var frames: PackedVector2Array = result["frames"]
	if not out_path.is_empty() and save_wav(frames, sample_rate, out_path) != OK:
		return _cli_error("cannot write " + out_path)
	var saved: Dictionary = {}
	if not stems_dir.is_empty():
		saved = save_stems(result["stems"], sample_rate, stems_dir, cue_path.get_file().get_basename())
		if saved["error"] != "":
			return _cli_error(saved["error"])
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
	_add_saved(output, saved)
	if not midi_path.is_empty():
		output["midi"] = midi_path
		output["midi_notes"] = midi["notes"]
		if midi["skipped"] > 0:
			output["midi_skipped"] = midi["skipped"]
	var lines: Array[String] = [JSON.stringify(output, "", false)]
	return {"lines": lines, "exit_code": 0, "error": ""}

static func _run_loop(source: String, options: Dictionary, catalog: CueCatalog, cue_path: String, out_path: String, stems_dir: String) -> Dictionary:
	var result := render_loop(source, options, catalog)
	if not result["ok"]:
		var bad_lines: Array[String] = [JSON.stringify({"ok": false, "diagnostics": result["diagnostics"]}, "", false)]
		return {"lines": bad_lines, "exit_code": 1, "error": ""}
	var sample_rate: int = result["sample_rate"]
	var frames: PackedVector2Array = result["frames"]
	if not out_path.is_empty():
		out_path = wav_path(out_path)
	if not out_path.is_empty() and save_loop_wav(frames, sample_rate, out_path) != OK:
		return _cli_error("cannot write " + out_path)
	var output := {
		"ok": true,
		"out": out_path,
		"sample_rate": sample_rate,
		"frames": frames.size(),
		"seconds": float(frames.size()) / float(sample_rate),
		"state": result["state"],
		"bars": result["bars"],
		"repeats": result["repeats"],
		"repeat_bars": result["repeat_bars"],
		"notes": loop_notes(result),
		"diagnostics": result["diagnostics"],
	}
	if out_path.is_empty():
		output.erase("out")
	if not stems_dir.is_empty():
		var saved := save_stems(result["stems"], sample_rate, stems_dir, cue_path.get_file().get_basename() + "_" + String(result["state"]), true)
		if saved["error"] != "":
			return _cli_error(saved["error"])
		_add_saved(output, saved)
	var lines: Array[String] = [JSON.stringify(output, "", false)]
	return {"lines": lines, "exit_code": 0, "error": ""}

static func _add_saved(output: Dictionary, saved: Dictionary) -> void:
	if saved.is_empty():
		return
	output["files"] = saved["files"]
	output["silent"] = saved["silent"]
	if not (saved["clipped"] as Dictionary).is_empty():
		output["clipped"] = saved["clipped"]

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
		"error": "usage: cue_render <cue-file> [--out <wav>] [--stems <dir>] [--midi <mid>] [--scenario <json>] [--analysis <json>] [--catalog <instruments.json>] (at least one of --out, --stems and --midi)\n"
				+ "       cue_render <cue-file> --loop <state> [--bars <n>] [--param <name>=<value>]... [--out <wav>] [--stems <dir>] [--catalog <instruments.json>] (at least one of --out and --stems)",
	}

static func _cli_error(message: String) -> Dictionary:
	return {"lines": [], "exit_code": 2, "error": message}
