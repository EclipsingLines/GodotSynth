class_name CuePlayer
extends Node
## Plays an adaptive cue (.cue file): loads it, creates the players, drives the conductor from the audio clock.

## Emitted when the audio clock passes a state switch point (not when set_state was called).
signal state_changed(from_state: String, to_state: String)

@export_file("*.cue") var cue_path: String = ""
@export var autoplay: bool = false
## Use seed_override for the cue's random choices instead of the file's seed line.
## Read when a cue is loaded: set it before load_cue(), or load again.
@export var override_seed: bool = false
## The seed used when override_seed is on.
@export var seed_override: int = 0
## Audio bus of every player of the cue. Empty: each instrument's configuration decides.
@export var bus: StringName = &"":
	set(value):
		bus = value
		for key: Variant in players:
			_apply_bus(players[key])
## Volume of every player of the cue, on top of the cue's own gains and fades.
@export_range(-80.0, 24.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = value
		for key: Variant in players:
			(players[key] as AudioSynthPlayer).volume_db = value
## Keep the music running while the SceneTree is paused. Sets process_mode to ALWAYS, and puts the
## previous mode back when turned off. Off: the cue freezes with the tree and resumes where it was.
@export var keep_playing_when_paused: bool = false:
	set(value):
		if value == keep_playing_when_paused:
			return
		keep_playing_when_paused = value
		if value:
			_process_mode_before = process_mode
			process_mode = Node.PROCESS_MODE_ALWAYS
		else:
			process_mode = _process_mode_before

var catalog: CueCatalog
var transport: SynthTransport
var conductor: CueConductor
var players: Dictionary = {}          # "group/instrument" -> AudioSynthPlayer
var pairs: Dictionary = {}            # CueScan result: {group: PackedStringArray}
var diagnostics: Array[Dictionary] = []   # of the last load (errors and warnings)

var _sink: CueLiveSink
var _loaded: bool = false
var _playing: bool = false
var _log_seen: int = 0
var _process_mode_before: ProcessMode = Node.PROCESS_MODE_INHERIT
var _announce: Array[Dictionary] = []    # {cycle, from, to}: switches the clock has not passed yet

func load_cue(path: String) -> Array[Dictionary]:
	_unload()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		var diagnostic: Dictionary = {"code": "E_IO", "message": "cannot read " + path, "line": 0, "col": 0, "severity": "error"}
		diagnostics = [diagnostic]
		return diagnostics
	var source := file.get_as_text()
	file.close()
	return load_source(source)

func load_source(source: String) -> Array[Dictionary]:
	_unload()
	if catalog == null:
		catalog = CueCatalog.load_default()
	if not catalog.errors.is_empty():
		var cat_diag: Dictionary = {"code": "E_CATALOG", "message": String(catalog.errors[0]), "line": 0, "col": 0, "severity": "error"}
		diagnostics = [cat_diag]
		return diagnostics
	var parsed: Dictionary = CueParser.parse(source)
	if not bool(parsed["ok"]):
		diagnostics.assign(parsed["diagnostics"])
		return diagnostics
	var validated: Array[Dictionary] = CueValidator.validate(parsed["ast"], catalog.validator_catalog())
	for d: Dictionary in validated:
		if String(d["severity"]) == "error":
			diagnostics = validated
			return diagnostics
	var compiled: Dictionary = CueLib.compile(parsed["ast"], seed_override if override_seed else 0, override_seed)
	if not (compiled["errors"] as Array).is_empty():
		var errs: Array[Dictionary] = []
		for e: Variant in compiled["errors"]:
			var entry: Dictionary = e
			errs.append({
				"code": String(entry["code"]),
				"message": String(entry["message"]),
				"line": int(entry["line"]),
				"col": int(entry["col"]),
				"severity": "error",
			})
		diagnostics = errs
		return diagnostics
	var scan: Dictionary = CueScan.instruments(parsed["ast"])
	pairs = scan
	_sink = CueLiveSink.new()
	for group: Variant in scan:
		var g := String(group)
		var instruments: PackedStringArray = scan[group]
		for inst: String in instruments:
			var p := AudioSynthPlayer.new()
			var cfg := catalog.create_configuration(inst)
			if cfg == null:
				var cfg_diag: Dictionary = {"code": "E_CATALOG", "message": "cannot create configuration for '" + inst + "'", "line": 0, "col": 0, "severity": "error"}
				_unload()
				diagnostics = [cfg_diag]
				return diagnostics
			p.configuration = cfg
			p.volume_db = volume_db
			if bus != &"":
				p.bus = bus   # after the configuration, so that an explicit "Master" wins too
			p.polyphony = catalog.polyphony(inst)
			p.name = "%s_%s" % [g, inst]
			add_child(p)
			players[g + "/" + inst] = p
			_sink.register_player(g, inst, p)
	transport = SynthTransport.new()
	add_child(transport)
	for key: Variant in players:
		transport.players.append(players[key])
	var tempo: Dictionary = compiled["tempo"]
	transport.reset_tempo(float(tempo["bpm"]) / 60.0 / float(tempo["beats"]))
	conductor = CueConductor.new(compiled, catalog, _sink, transport.cycle_to_frame, pairs)
	_loaded = true
	diagnostics = validated
	return diagnostics

func _apply_bus(player: AudioSynthPlayer) -> void:
	player.bus = bus if bus != &"" else StringName(player.configuration.output_bus)

func is_loaded() -> bool:
	return _loaded

func is_playing() -> bool:
	return _playing

func play() -> bool:
	if not _loaded or transport == null or conductor == null:
		push_warning("CuePlayer: play() before load")
		return false
	if not is_inside_tree():
		push_warning("CuePlayer: play() requires the node in the scene tree")
		return false
	transport.start()
	if not can_process():
		_set_players_paused(true)   # started under a paused tree: restart_stream() made them run
	_sink.origin_frame = transport.origin_frame
	_sink.clock = transport.now_frame
	_sink.skipped_notes = 0
	conductor.start()
	_log_seen = 0
	_announce.clear()
	_playing = true
	return true

func stop() -> void:
	var was_running := _playing or (transport != null and transport.running)
	_playing = false
	if transport != null:
		transport.stop()
	if was_running:
		_wait_for_reaped_playbacks()

func set_state(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_state before play")
		return false
	return conductor.set_state(name)

func get_state() -> String:
	if _loaded and _playing and conductor != null:
		return conductor.get_state()
	return ""

func get_pending_state() -> String:
	if _loaded and conductor != null:
		return conductor.get_pending_state()
	return ""

func stinger(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: stinger before play")
		return false
	return conductor.stinger(name)

func set_param(name: String, value: float) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_param before play")
		return false
	return conductor.set_param(name, value)

func get_param(name: String) -> float:
	if _loaded and conductor != null:
		return conductor.get_param(name)
	return 0.0

## Changes the tempo, in beats per minute of the cue's own time signature. It takes effect at the
## next bar line after what has already been scheduled, and lasts until the next load.
func set_tempo(bpm: float) -> bool:
	if not _loaded or transport == null or conductor == null:
		push_warning("CuePlayer: set_tempo before load")
		return false
	if not (bpm > 0.0 and is_finite(bpm)):
		push_warning("CuePlayer: tempo must be a positive number, got %f" % bpm)
		return false
	transport.set_cps(bpm / 60.0 / float(conductor.beats_per_bar))
	return true

## The tempo last set, by the cue or set_tempo(), in beats per minute. 0 with nothing loaded.
func get_tempo() -> float:
	if transport == null or conductor == null:
		return 0.0
	return transport.get_cps() * 60.0 * float(conductor.beats_per_bar)

func get_current_cycle() -> float:
	if transport != null:
		return transport.get_current_cycle()
	return 0.0

func get_state_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["states"]:
		out.append(String(key))
	return out

func get_stinger_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["stingers"]:
		out.append(String(key))
	return out

func get_param_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["params"]:
		out.append(String(key))
	return out

func get_param_range(name: String) -> Vector2:
	if conductor == null:
		return Vector2.ZERO
	var params: Dictionary = conductor.compiled["params"]
	if not params.has(name):
		return Vector2.ZERO
	var p: Dictionary = params[name]
	return Vector2(float(p["lo"]), float(p["hi"]))

## Notes skipped since play() because a stall had already carried the clock past their start.
func get_skipped_note_count() -> int:
	return _sink.skipped_notes if _sink != null else 0

## Schedules everything up to the lookahead horizon.
func _pump() -> void:
	if transport.reanchor_if_unscheduled():
		_sink.origin_frame = transport.origin_frame
	var w := transport.poll_window()
	if not w.is_empty():
		conductor.process_window(w.from_cycle, w.to_cycle)
		var log := conductor.get_log()
		while _log_seen < log.size():
			var e: Dictionary = log[_log_seen]
			_log_seen += 1
			if e["type"] == "switch":
				_announce.append({"cycle": e["cycle"], "from": e["from"], "to": e["to"]})

func _process(_delta: float) -> void:
	if not _playing:
		return
	_pump()
	var now := transport.get_current_cycle()
	while not _announce.is_empty() and now >= float(_announce[0]["cycle"]):
		var a: Dictionary = _announce.pop_front()
		state_changed.emit(a["from"], a["to"])

## Godot would pause the child players one at a time, and a mix step falling in between leaves
## their clocks a block apart for good. A parent is notified before its children, so pausing all
## of them here under one lock keeps them equal; the children's own pause is then a no-op.
## The transport needs no shift: its clock is the mixed frame count, which stops with the players.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		_set_players_paused(true)
	elif what == NOTIFICATION_UNPAUSED:
		_set_players_paused(false)

func _set_players_paused(paused: bool) -> void:
	if players.is_empty():
		return
	AudioServer.lock()
	for key: Variant in players:
		(players[key] as AudioSynthPlayer).stream_paused = paused
	AudioServer.unlock()

func _ready() -> void:
	if autoplay and cue_path != "":
		var ds := load_cue(cue_path)
		if _loaded:
			play()
		elif not ds.is_empty():
			push_warning(String(ds[0]["message"]))

func _exit_tree() -> void:
	stop()

func _unload() -> void:
	stop()
	for child: Node in get_children():
		var in_tree := child.is_inside_tree()
		remove_child(child)
		if in_tree:
			child.queue_free()
		else:
			child.free()
	players.clear()
	pairs.clear()
	transport = null
	conductor = null
	_sink = null
	_loaded = false
	_playing = false
	_announce.clear()
	_log_seen = 0

## The audio server deletes a stopped playback on its next mix step, and nothing
## after that: a playback still in its list when the process quits is a
## GDExtension object that outlives this library, and the engine's leak cleanup
## then deletes it through unloaded code. Wait (bounded) for the mix step that
## reaps the playbacks the transport just stopped.
func _wait_for_reaped_playbacks() -> void:
	var before := _mixed_frames()
	var deadline := Time.get_ticks_msec() + 250
	while Time.get_ticks_msec() < deadline:
		if _mixed_after(before):
			# The reaping is the tail of the mix step that just advanced the clocks.
			OS.delay_usec(2000)
			return
		OS.delay_usec(500)

func _mixed_frames() -> Array[int]:
	var out: Array[int] = []
	if transport != null:
		for p: AudioSynthPlayer in transport.players:
			out.append(p.get_mixed_frames())
	return out

func _mixed_after(p_frames: Array[int]) -> bool:
	if transport == null:
		return true
	for i in p_frames.size():
		if transport.players[i].get_mixed_frames() > p_frames[i]:
			return true
	return p_frames.is_empty()
