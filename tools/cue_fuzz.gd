extends SceneTree
# Usage: godot --headless --path project -s ../tools/cue_fuzz.gd -- [--seed N] [--count N] [--budget-ms N]
#        ... -- --seed N --case I     prints case I of seed N and checks it in this process
#        ... -- --file <path>         checks one .cue file in this process
# (relative paths resolve against project/; exit 1 on any failure, 2 on bad usage)
# Godot prints every script error of the failing cases to stderr, so 2>/dev/null
# leaves only the report.
#
# Cases run in a child Godot process, so that a hang or a crash is one failure
# and not the end of the run: the child reports each case as it starts, and the
# parent kills it when it stops making progress. Script errors are caught inside
# the child with an engine Logger. Every failure is printed with its seed, case
# number and a minimised source.

const BATCH := 100
const HANG_FLOOR_MS := 30000
const HANG_MINIMISE_TRIALS := 40
## One minimised report per reason; repeats are only counted.
const MAX_REPORTS := 40

var _options := {"seed": 1, "count": 1000, "budget-ms": 5000}
var _scratch := ""
var _seen: Dictionary = {}
var _totals := {"cases": 0, "failed": 0}
var _per_kind: Dictionary = {}


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var name := args[i].trim_prefix("--")
		if name == "worker":
			_options[name] = true
			i += 1
			continue
		if not args[i].begins_with("--") or i + 1 >= args.size() \
				or not ["seed", "count", "budget-ms", "case", "file", "from", "to", "out"].has(name):
			printerr("usage: cue_fuzz [--seed N] [--count N] [--budget-ms N] [--case I | --file path]")
			quit(2)
			return
		_options[name] = args[i + 1] if name in ["file", "out"] else int(args[i + 1])
		i += 2
	if _options.has("worker"):
		quit(_work())
	elif _options.has("case") or _options.has("file"):
		quit(_single())
	else:
		quit(_drive())


func _single() -> int:
	var fuzzer := CueFuzzer.new()
	fuzzer.budget_ms = _options["budget-ms"]
	var source := ""
	var must_parse := false
	if _options.has("file"):
		source = FileAccess.get_file_as_string(_options["file"])
	else:
		source = fuzzer.case_source(_options["seed"], _options["case"])
		must_parse = CueFuzzer.kind_of(_options["case"]) == "grammar"
		print("--- seed %d case %d (%s)" % [_options["seed"], _options["case"], CueFuzzer.kind_of(_options["case"])])
		print(source)
		print("---")
	var result := fuzzer.run_case(source, must_parse)
	fuzzer.close()
	print("valid: %s" % result["valid"])
	print("OK" if result["failure"] == "" else "FAIL %s\n%s" % [result["failure"], result["detail"]])
	return 0 if result["failure"] == "" else 1


## Child process: runs cases [from, to) or the one source in --file, appending
## one JSON record per event to --out.
func _work() -> int:
	var fuzzer := CueFuzzer.new()
	fuzzer.budget_ms = _options["budget-ms"]
	var out := FileAccess.open(_options["out"], FileAccess.WRITE)
	var emit := func(record: Dictionary) -> void:
		out.store_line(JSON.stringify(record))
		out.flush()
	if _options.has("file"):
		var result := fuzzer.run_case(FileAccess.get_file_as_string(_options["file"]), _options.has("case"))
		emit.call({"t": "one", "failure": result["failure"]})
	else:
		# Reasons the parent has already printed are not minimised again.
		var reported: Dictionary = {}
		for line: String in FileAccess.get_file_as_string(String(_options["out"]) + ".known").split("\n", false):
			reported[line] = true
		for index: int in range(_options["from"], _options["to"]):
			emit.call({"t": "begin", "i": index})
			var source := fuzzer.case_source(_options["seed"], index)
			var must_parse := CueFuzzer.kind_of(index) == "grammar"
			var result := fuzzer.run_case(source, must_parse)
			var record := {"t": "end", "i": index, "valid": result["valid"], "failure": result["failure"]}
			if result["failure"] != "" and not reported.has(result["failure"]):
				reported[result["failure"]] = true
				var failure: String = result["failure"]
				record["detail"] = result["detail"]
				record["source"] = source
				var still_fails := func(candidate: String) -> bool:
					emit.call({"t": "trial"})
					return fuzzer.run_case(candidate, must_parse)["failure"] == failure
				# The time budget depends on the machine, so it cannot be minimised against.
				record["min"] = source if failure.ends_with("time budget") else CueFuzzer.minimise(source, still_fails)
			emit.call(record)
	emit.call({"t": "done"})
	fuzzer.close()
	return 0


func _hang_ms() -> int:
	return maxi(HANG_FLOOR_MS, 3 * int(_options["budget-ms"]))


## Runs a child with `extra` arguments until it finishes, dies or stops writing.
## Returns {records: Array, end: "done" | "hang" | "crash"}.
func _spawn(extra: PackedStringArray) -> Dictionary:
	var out_path := _scratch.path_join("worker.jsonl")
	DirAccess.remove_absolute(out_path)
	var known := FileAccess.open(out_path + ".known", FileAccess.WRITE)
	known.store_string("\n".join(PackedStringArray(_seen.keys())))
	known.close()
	var args := PackedStringArray(["--headless", "--audio-driver", "Dummy", "--no-header",
		"--path", ProjectSettings.globalize_path("res://"), "--log-file", _scratch.path_join("worker.log"),
		"-s", "../tools/cue_fuzz.gd", "--", "--worker", "--out", out_path,
		"--budget-ms", str(_options["budget-ms"])])
	args.append_array(extra)
	var pid := OS.create_process(OS.get_executable_path(), args)
	var size := 0
	var progressed := Time.get_ticks_msec()
	var end := ""
	while end == "":
		OS.delay_msec(20)
		var running := OS.is_process_running(pid)
		var now_size := size
		var file := FileAccess.open(out_path, FileAccess.READ)
		if file != null:
			now_size = file.get_length()
			file.close()
		if now_size != size:
			size = now_size
			progressed = Time.get_ticks_msec()
		if not running:
			end = "exit"
		elif Time.get_ticks_msec() - progressed > _hang_ms():
			OS.kill(pid)
			end = "hang"
	var records: Array = []
	for line: String in FileAccess.get_file_as_string(out_path).split("\n", false):
		var parsed: Variant = JSON.parse_string(line)
		if parsed is Dictionary:
			records.append(parsed)
			if parsed["t"] == "done":
				end = "done"
	if end == "exit":
		end = "crash"
	return {"records": records, "end": end}


func _drive() -> int:
	_scratch = OS.get_temp_dir().path_join("cue_fuzz_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(_scratch)
	var seed: int = _options["seed"]
	var count: int = _options["count"]
	var next := 0
	var fuzzer := CueFuzzer.new()
	var started := Time.get_ticks_msec()
	while next < count:
		var to := mini(next + BATCH, count)
		var run := _spawn(PackedStringArray(["--seed", str(seed), "--from", str(next), "--to", str(to)]))
		var open := -1
		for record: Dictionary in run["records"]:
			if record["t"] == "begin":
				open = int(record["i"])
			elif record["t"] == "end":
				_count(record)
				open = -1
		if run["end"] == "done":
			next = to
			continue
		if open < 0:
			printerr("cue_fuzz: the worker %s between cases (from %d)" % [run["end"], next])
			return 2
		# The open case hung or killed the worker.
		var failure := "%s: the worker stopped" % run["end"]
		var source := fuzzer.case_source(seed, open)
		var record := {"i": open, "valid": false, "failure": failure, "source": source, "detail": "", "min": source}
		if not _seen.has(failure + str(_bucket(source))):
			record["min"] = _minimise_outside(source, run["end"], CueFuzzer.kind_of(open) == "grammar")
		_count(record)
		next = open + 1
	fuzzer.close()
	var seconds := (Time.get_ticks_msec() - started) / 1000.0
	for kind: String in _per_kind:
		var stats: Dictionary = _per_kind[kind]
		print("kind %-8s %6d cases, %6d valid (%.1f%%)" % [kind, stats["cases"], stats["valid"], 100.0 * stats["valid"] / stats["cases"]])
	for failure: String in _seen:
		print("reason x%d: %s" % [_seen[failure], failure])
	print("seed %d: %d cases, %d failures, %.0f s" % [seed, _totals["cases"], _totals["failed"], seconds])
	for name: String in DirAccess.get_files_at(_scratch):
		DirAccess.remove_absolute(_scratch.path_join(name))
	DirAccess.remove_absolute(_scratch)
	return 1 if int(_totals["failed"]) > 0 else 0


## Hangs are told apart by the functions their source calls.
func _bucket(source: String) -> int:
	var names: Dictionary = {}
	for found: RegExMatch in RegEx.create_from_string("[a-zA-Z]+\\(|\\*|!|\\[\\[").search_all(source):
		names[found.get_string()] = true
	var sorted := names.keys()
	sorted.sort()
	return hash(sorted)


func _minimise_outside(source: String, end: String, must_parse: bool) -> String:
	var case_path := _scratch.path_join("case.cue")
	var still_fails := func(candidate: String) -> bool:
		var file := FileAccess.open(case_path, FileAccess.WRITE)
		file.store_string(candidate)
		file.close()
		var extra := PackedStringArray(["--file", case_path])
		if must_parse:
			extra.append_array(["--case", "0"])
		return _spawn(extra)["end"] == end
	return CueFuzzer.minimise(source, still_fails, HANG_MINIMISE_TRIALS)


func _count(record: Dictionary) -> void:
	var kind := CueFuzzer.kind_of(int(record["i"]))
	var stats: Dictionary = _per_kind.get_or_add(kind, {"cases": 0, "valid": 0})
	stats["cases"] += 1
	stats["valid"] += 1 if record["valid"] else 0
	_totals["cases"] += 1
	var failure: String = record["failure"]
	if failure == "":
		return
	_totals["failed"] += 1
	var key := failure
	if failure.ends_with("the worker stopped"):
		key = failure + str(_bucket(record["source"]))
	_seen[key] = int(_seen.get(key, 0)) + 1
	if _seen[key] == 1 and record.has("source") and _seen.size() <= MAX_REPORTS:
		print("FAIL seed %d case %d (%s): %s" % [_options["seed"], record["i"], kind, failure])
		print("  " + String(record.get("detail", "")).replace("\n", "\n  "))
		print("  minimised: " + JSON.stringify(record.get("min", record["source"])))
