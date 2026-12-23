@icon("res://addons/godot_synth/icons/synth_player.svg")
class_name CuePlayer
extends Node
## Plays an adaptive cue (.cue file): loads it, creates the players, drives the conductor from the audio clock.
##
## A loaded cue also appears as properties, so AnimationPlayer, Tween and the remote inspector can
## drive it: "state" (writing it is [method set_state]) and "params/<name>" ([method set_param]). A value
## written while stopped is kept and applies at the next [method play].

## Emitted when the audio clock passes a state switch point (not when set_state was called).
signal state_changed(from_state: String, to_state: String)

## The cue to load as a resource. When both this and cue_path are set, this one wins.
@export var cue: CueFile
## A res://, user:// or absolute path, read as a plain file. Used when cue is empty.
@export_file("*.cue") var cue_path: String = ""
## Start playing when the node is ready, if a cue is assigned.
@export var autoplay: bool = false
## Use seed_override for the cue's random choices instead of the file's seed line.
## Read when a cue is loaded: set it before load_cue(), or load again.
@export var override_seed: bool = false
## The seed used when override_seed is on.
@export var seed_override: int = 0
## How far ahead of the audio clock the cue is scheduled. A frame longer than this loses notes;
## a longer lookahead makes set_state(), stingers and params respond later.
@export_range(0.05, 1.0, 0.01, "suffix:s") var lookahead: float = 0.15:
	set(value):
		lookahead = value
		if transport != null:
			transport.lookahead_sec = value
## Audio bus of every player of the cue. Empty: each instrument's configuration decides.
@export var bus: StringName = &"":
	set(value):
		bus = value
		for player: AudioSynthPlayer in _live(players.values()):
			_apply_bus(player)
		_apply_one_shot_mix()
## Volume of every player of the cue, on top of the cue's own gains and fades.
@export_range(-80.0, 24.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = value
		for player: AudioSynthPlayer in _live(players.values()):
			player.volume_db = value
		_apply_one_shot_mix()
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
			process_mode = (_process_mode_before if _process_mode_before >= 0 else Node.PROCESS_MODE_INHERIT) as ProcessMode
## Internal, do not set. The process_mode to return to, -1 when none was recorded. Stored so that
## duplicate() and a saved scene keep it: declared after keep_playing_when_paused, it is applied
## after that setter, which on a copy only sees the ALWAYS that was copied first.
@export_storage var _process_mode_before: int = -1
## The key of the game's sound effects, in the form the cue language's scale() takes:
## "root[octave]:mode", such as "D:minor" or "Bb4:majPent". Empty: no key. It does not change the
## cue, and can change while it plays. A value that is not a scale is refused with a warning and
## the previous one is kept. See [method snap_note] and [method scale_note].
@export var key: String = "":
	set(value):
		if value == "":
			_scale = {}
		else:
			var parsed := CueTheory.parse_scale(value)
			if not bool(parsed["ok"]):
				push_warning("CuePlayer: '%s' is not a key (%s); keeping '%s'" % [value, parsed["error"], key])
				return
			_scale = parsed
		key = value
## Audio bus of the one-shots of [method play_quantized]. Empty: they follow [member bus].
@export var one_shot_bus: StringName = &"":
	set(value):
		one_shot_bus = value
		_apply_one_shot_mix()

## The instrument catalog used to check and play the cue. Set it before loading to use your own, alone; otherwise the default one is loaded, with the project's catalog over it ([method CueCatalog.load_project]).
var catalog: CueCatalog
## The clock of the loaded cue, locked to the audio. [code]null[/code] with nothing loaded.
var transport: SynthTransport
## Runs the states, params and stingers of the loaded cue. [code]null[/code] with nothing loaded.
var conductor: CueConductor
## The [AudioSynthPlayer] children of the loaded cue, keyed by "group/instrument".
var players: Dictionary = {}          # "group/instrument" -> AudioSynthPlayer
## The instruments each group of the loaded cue uses, by group name.
var pairs: Dictionary = {}            # CueScan result: {group: PackedStringArray}
## Errors and warnings of the last load, each with "code", "message", "line", "col" and "severity".
var diagnostics: Array[Dictionary] = []   # of the last load (errors and warnings)

## For [method scale_note]: the octave written in [member key], 3 if it has none.
const KEY_OCTAVE := -1000
## The most prebuffer() schedules ahead. A dense cue gets less: see prebuffer().
const MAX_PREBUFFER_SEC := 10.0
## The highest tempo set_tempo() accepts, in beats per minute.
const MAX_TEMPO_BPM := 1000.0
const _PREBUFFER_STEP_SEC := 0.25
const _PREBUFFER_WAIT_MSEC := 100   # for the mixer to take events off a full queue

var _sink: CueLiveSink
var _loaded: bool = false
var _playing: bool = false
var _log_seen: int = 0
var _max_cps: float = INF              # past it the loaded cue costs more than the work limit
var _state_preset: String = ""        # "state" written while stopped
var _param_presets: Dictionary = {}   # "params/<name>" written while stopped
var _announce: Array[Dictionary] = []    # {cycle, from, to}: switches the clock has not passed yet
var _scale: Dictionary = {}              # CueTheory.parse_scale(key), empty without a key
var _one_shots := CueOneShots.new()

## Loads the .cue file at [param path] and creates its players. Returns the diagnostics; the cue is loaded if none of them has severity "error". A cue already loaded is unloaded first.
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

## Loads cue if it is set, else cue_path. With neither, does nothing and returns [].
func load_assigned() -> Array[Dictionary]:
	if cue != null:
		return load_source(cue.source)
	if cue_path != "":
		return load_cue(cue_path)
	return []

## Like [method load_cue], with the cue's source text.
func load_source(source: String) -> Array[Dictionary]:
	_unload()
	_ensure_catalog()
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
				p.free()
				var cfg_diag: Dictionary = {"code": "E_CATALOG", "message": "cannot create configuration for '" + inst + "': " + catalog.last_error, "line": 0, "col": 0, "severity": "error"}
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
	var played := PackedStringArray()
	for group: Variant in scan:
		played.append_array(scan[group])
	for warning: Dictionary in catalog.load_warnings(played):
		validated.append(warning)
		push_warning("CuePlayer: " + String(warning["message"]))
	transport = SynthTransport.new()
	transport.lookahead_sec = lookahead
	add_child(transport)
	for key: Variant in players:
		transport.players.append(players[key])
	var tempo: Dictionary = compiled["tempo"]
	transport.reset_tempo(float(tempo["bpm"]) / 60.0 / float(tempo["beats"]))
	conductor = CueConductor.new(compiled, catalog, _sink, transport.cycle_to_frame, pairs)
	_max_cps = CueCost.measure(parsed["ast"])["max_cps"]
	_loaded = true
	diagnostics = validated
	notify_property_list_changed()
	return diagnostics

# The catalog set on the node, else the default one, loaded once.
func _ensure_catalog() -> void:
	if catalog == null:
		catalog = CueCatalog.load_project()

# Other code can free a player, for example by clearing the node's children.
func _live(of: Array) -> Array:
	return of.filter(func(player: Variant) -> bool: return is_instance_valid(player))

func _apply_bus(player: AudioSynthPlayer) -> void:
	player.bus = bus if bus != &"" else StringName(player.configuration.output_bus)

## True if a cue is loaded.
func is_loaded() -> bool:
	return _loaded

## True between [method play] and [method stop].
func is_playing() -> bool:
	return _playing

## Starts the loaded cue from the beginning. Returns false if nothing is loaded or the node is not in the tree.
func play() -> bool:
	if not _loaded or not is_instance_valid(transport) or conductor == null:
		push_warning("CuePlayer: play() before load")
		return false
	if not is_inside_tree():
		push_warning("CuePlayer: play() requires the node in the scene tree")
		return false
	if _playing:
		_one_shots.stop()   # what waits for the beat belongs to the run that ends here
	transport.start()
	if not can_process():
		_set_players_paused(true)   # started under a paused tree: restart_stream() made them run
	_sink.origin_frame = transport.origin_frame
	_sink.clock = transport.now_frame
	_sink.skipped_notes = 0
	_sink.sent_notes = 0
	_sink.clear_held()
	conductor.start(_state_preset)
	for name: String in _param_presets:
		conductor.set_param(name, _param_presets[name])
	_state_preset = ""
	_param_presets.clear()
	_log_seen = 0
	_announce.clear()
	_one_shots.dropped = 0
	_playing = true
	return true

## Stops the cue and its players.
func stop() -> void:
	var was_running := _playing or (is_instance_valid(transport) and transport.running)
	_playing = false
	if is_instance_valid(transport):
		transport.stop()
	if _sink != null:
		_sink.clear_held()
	_one_shots.stop()
	if was_running or _one_shots.dirty:
		_wait_for_reaped_playbacks()
		_one_shots.dirty = false

## Asks for a switch to the state [param name]; the cue decides on which beat or bar it happens. Returns false before [method play] or for an unknown state.
func set_state(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_state before play")
		return false
	return conductor.set_state(name)

## The state that is playing, or "" while stopped.
func get_state() -> String:
	if _loaded and _playing and conductor != null:
		return conductor.get_state()
	return ""

## The state a switch is waiting to go to, or "" when none is pending.
func get_pending_state() -> String:
	if _loaded and conductor != null:
		return conductor.get_pending_state()
	return ""

## Plays the stinger [param name] over the cue. Returns false before [method play] or if it cannot be played.
func stinger(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: stinger before play")
		return false
	return conductor.stinger(name)

## Sets the cue param [param name]. Returns false before [method play], for an unknown name or for a value that is not finite.
func set_param(name: String, value: float) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_param before play")
		return false
	return conductor.set_param(name, value)

## The value of the cue param [param name], or 0.0 with nothing loaded.
func get_param(name: String) -> float:
	if _loaded and conductor != null:
		return conductor.get_param(name)
	return 0.0

## Changes the tempo, in beats per minute of the cue's own time signature. It takes effect at the
## next bar line after what has already been scheduled, and lasts until the next load.
## Refuses values that are not above 0 and at most MAX_TEMPO_BPM, and tempos at which the loaded
## cue would pass CueValidator.MAX_WORK_PER_SECOND.
func set_tempo(bpm: float) -> bool:
	if not _loaded or not is_instance_valid(transport) or conductor == null:
		push_warning("CuePlayer: set_tempo before load")
		return false
	if not (bpm > 0.0 and bpm <= MAX_TEMPO_BPM):   # also false for NaN
		push_warning("CuePlayer: tempo must be above 0 and at most %d, got %f" % [int(MAX_TEMPO_BPM), bpm])
		return false
	var cps := bpm / 60.0 / float(conductor.beats_per_bar)
	if cps > _max_cps:
		push_warning("CuePlayer: this cue is too heavy to play above %d bpm, got %f" % [
				int(_max_cps * 60.0 * conductor.beats_per_bar), bpm])
		return false
	transport.set_cps(cps)
	return true

## The tempo last set, by the cue or set_tempo(), in beats per minute. 0 with nothing loaded.
func get_tempo() -> float:
	if not is_instance_valid(transport) or conductor == null:
		return 0.0
	return transport.get_cps() * 60.0 * float(conductor.beats_per_bar)

## Position of the audio clock in cycles (bars) of the cue.
func get_current_cycle() -> float:
	if is_instance_valid(transport):
		return transport.get_current_cycle()
	return 0.0

## Names of the states of the loaded cue.
func get_state_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["states"]:
		out.append(String(key))
	return out

## Names of the stingers of the loaded cue.
func get_stinger_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["stingers"]:
		out.append(String(key))
	return out

## Names of the params of the loaded cue.
func get_param_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["params"]:
		out.append(String(key))
	return out

## Lowest (x) and highest (y) value of the param [param name], or zero if there is no such param.
func get_param_range(name: String) -> Vector2:
	if conductor == null:
		return Vector2.ZERO
	var params: Dictionary = conductor.compiled["params"]
	if not params.has(name):
		return Vector2.ZERO
	var p: Dictionary = params[name]
	return Vector2(float(p["lo"]), float(p["hi"]))

## Notes skipped since play() because a stall had already carried the clock past their start,
## including notes that were held back for room until it was too late.
func get_skipped_note_count() -> int:
	return _sink.skipped_notes if _sink != null else 0

## Events the players received too late, or refused because too many were waiting, since play(). Notes a stall skipped are
## not events and are counted by get_skipped_note_count().
func get_late_event_count() -> int:
	var total := 0
	for player: AudioSynthPlayer in _live(players.values()):
		total += player.get_late_event_count()
	return total

## Schedules the cue up to `seconds` ahead (at most MAX_PREBUFFER_SEC), once. Call it right before
## a load that blocks the main thread, and the music plays through it. What is already scheduled
## cannot change: a later set_state(), stinger() or param takes effect after it.
##
## Returns how far ahead the players are now scheduled, in seconds (get_scheduled_ahead()), or 0.0
## when refused. A dense cue can fill the players before `seconds` is reached; scheduling stops
## there, no note is lost, and later frames schedule the rest. The call takes as long as scheduling
## that far costs: a small part of the time scheduled for most cues, up to about a third of it
## for the heaviest cues the limits accept. The 0.1 s limit inside is only on waiting for room in the players.
func prebuffer(seconds: float) -> float:
	if not _playing:
		push_warning("CuePlayer: prebuffer before play")
		return 0.0
	if not is_instance_valid(transport):
		return 0.0
	if not is_finite(seconds):
		push_warning("CuePlayer: prebuffer needs a finite number of seconds, got %f" % seconds)
		return 0.0
	var target := clampf(seconds, 0.0, MAX_PREBUFFER_SEC)
	_pump()
	var deadline := Time.get_ticks_msec() + _PREBUFFER_WAIT_MSEC
	var ahead := lookahead
	# In small steps, so that little has to be held back when the players fill up.
	while ahead < target and _send_held(deadline):
		ahead = minf(ahead + _PREBUFFER_STEP_SEC, target)
		_schedule_window(ahead)
	_send_held(deadline)
	return get_scheduled_ahead()

## How far ahead of the audio clock every player has its events, in seconds. 0 while stopped.
func get_scheduled_ahead() -> float:
	if not _playing or not is_instance_valid(transport):
		return 0.0
	var frame := transport.cycle_to_absolute_frame(conductor.get_scheduled_to())
	var held := _sink.get_first_held_frame()
	if held >= 0:
		frame = mini(frame, held)
	return maxf(0.0, float(frame - transport.now_frame())) / float(transport.sample_rate)

## The note of [member key] nearest to the MIDI note [param midi]; a note exactly between two goes
## to the lower one. Without a key, [param midi] unchanged.
func snap_note(midi: int) -> int:
	if _scale.is_empty():
		return midi
	var from := clampi(midi, 0, 127)
	for distance in 12:
		for candidate: int in [from - distance, from + distance]:
			if candidate >= 0 and candidate <= 127 \
					and posmod(candidate - int(_scale["root_midi"]), 12) in _scale["steps"]:
				return candidate
	return from

## The MIDI note of a degree of [member key], counted from 0 as n() with scale() does: in "C:major"
## degree 0 is C, 2 is E, 7 the C above and -1 the B below. [param octave] is the octave of degree
## 0 (4 puts C4 at MIDI 60); by default the key's own. Returns -1 without a key, or if the note
## would be outside 0..127.
func scale_note(degree: int, octave: int = KEY_OCTAVE) -> int:
	if _scale.is_empty():
		return -1
	var at: Dictionary = _scale
	if octave != KEY_OCTAVE:
		at = _scale.duplicate()
		# Shifted from the written octave, so that Cb and B# stay where their name puts them.
		at["root_midi"] = int(_scale["root_midi"]) + 12 * (octave - _octave_of_key())
	var note := CueTheory.degree_to_midi(degree, at)
	return note if note >= 0 and note <= 127 else -1

# The octave number written in the key (DEFAULT_OCTAVE without one).
func _octave_of_key() -> int:
	var root := key.substr(0, key.find(":"))
	var digits := root.length()
	while digits > 0 and (root[digits - 1] >= "0" and root[digits - 1] <= "9" or root[digits - 1] == "-"):
		digits -= 1
	return root.substr(digits).to_int() if digits < root.length() else CueTheory.DEFAULT_OCTAVE

## Makes the players [method play_quantized] needs for these catalog instruments, so that their
## first note costs no frame time: call it while loading. They stay until the node is freed or
## [member catalog] is replaced. False if the node is not in the tree or a name is unknown.
func prepare_one_shots(instruments: PackedStringArray) -> bool:
	if not is_inside_tree():
		push_warning("CuePlayer: prepare_one_shots() requires the node in the scene tree")
		return false
	var all_made := true
	for instrument: String in instruments:
		all_made = _one_shot_player(instrument) != null and all_made
	return all_made

## Plays one note of the catalog instrument [param instrument], whether or not the cue uses it,
## on the next point of a grid of the music.
##
## [param note] is a MIDI note (60 = C4). [param quant] is "now", "beat", "bar", or "beat/N" for N
## equal parts of a beat (N from 1 to 64): "beat/2" eighths, "beat/4" sixteenths, "beat/3"
## triplets, where the beat is the one counted in the cue's tempo line. The grid is counted from
## the start of the cue, like its patterns.
##
## [param options] may hold any of:
## [br]- "velocity": 0..1 (0.8).
## [br]- "duration": seconds until note-off, above 0 (0.15, at most 30).
## [br]- "max_wait": if the grid point is more than this many seconds away, it is not waited for
## (INF).
## [br]- "play_if_later": play at once when the grid point is too far, or when there is no music to
## take a grid from, instead of not at all (false).
## [br]- "snap": move the note into [member key] (true). Pass false for drums or a fixed pitch.
##
## "now" also plays while the cue is stopped or with none loaded; the other words then only play
## with "play_if_later". Nothing plays while the node is paused. At most as many notes of an
## instrument as it has voices can wait for their grid point, and asking again for a note that
## already waits on the same frame does not double it.
##
## The first call in the frame of [method play] schedules the start of the cue, so that the note
## and the music stay together through a long frame. What is called later in that frame applies
## from after that start: [method set_param] about a quarter of a second in, [method set_state],
## [method stinger] and [method set_tempo] at their next quant point or bar line. To have them
## from the first note, call them before this.
##
## Returns a Dictionary: "scheduled" (bool), "delay" (seconds until the note starts in the mix,
## -1.0 if not scheduled; the output latency comes on top, as for the music), "note" (after
## snapping), "on_grid" (false when it plays at once), "frame" (its frame on [member transport]'s
## clock, -1 while stopped) and "reason": "" or "merged" when scheduled, else "not_in_tree",
## "bad_argument", "bad_quant", "unknown_instrument", "paused", "not_playing", "too_late", "full"
## or "failed".
func play_quantized(instrument: String, note: int, quant: String = "beat/4", options: Dictionary = {}) -> Dictionary:
	var result: Dictionary = {"scheduled": false, "delay": -1.0, "note": note, "on_grid": false, "frame": -1, "reason": ""}
	if not is_inside_tree():
		return _refused(result, "not_in_tree")
	if note < 0 or note > 127:
		if note == -1:
			_one_shots.warn_once("play_quantized() got the note -1, which scale_note() returns while no key is set (set key first) or for a note outside 0..127")
		else:
			_one_shots.warn_once("play_quantized() needs a note of 0..127, got %d" % note)
		return _refused(result, "bad_argument")
	var opts := _one_shots.read_options(options)
	if opts.is_empty():
		return _refused(result, "bad_argument")
	var beats := conductor.beats_per_bar if conductor != null else 4
	var steps := CueOneShots.steps_per_bar(quant, beats)
	if steps < 0:
		_one_shots.warn_once("'%s' is not a quant: use \"now\", \"beat\", \"bar\" or \"beat/N\"" % quant)
		return _refused(result, "bad_quant")
	if bool(opts["snap"]):
		note = snap_note(note)
		result["note"] = note
	if _one_shot_player(instrument) == null:
		return _refused(result, "failed" if catalog.has_instrument(instrument) else "unknown_instrument")
	if not can_process():
		return _refused(result, "paused")
	var running := _playing and is_instance_valid(transport) and transport.has_players()
	if steps > 0 and not running:
		if not bool(opts["play_if_later"]):
			return _refused(result, "not_playing")
		steps = 0
	if steps > 0 and conductor.get_scheduled_to() <= 0.0:
		# The first window, before the grid is used: once the music's first notes are queued, a long
		# frame can no longer move cycle 0 away from under this note. Past start_delay_sec, so that
		# cycle 0 is inside the window whatever the lookahead.
		_pump(transport.start_delay_sec + lookahead)

	var out := _one_shots.play(transport if running else null, instrument, note, steps, opts)
	var reason: String = out["reason"]
	if reason != "" and reason != "merged":
		return _refused(result, reason)
	result["scheduled"] = true
	result["reason"] = reason
	result["delay"] = float(out["delay"]) / float(out["rate"])
	result["on_grid"] = out["on_grid"]
	result["frame"] = out["frame"]
	return result

## Calls of [method play_quantized] since [method play] that made no sound because too many notes
## of the instrument were already waiting ("full").
func get_dropped_one_shot_count() -> int:
	return _one_shots.dropped

func _refused(result: Dictionary, reason: String) -> Dictionary:
	result["reason"] = reason
	return result

func _one_shot_player(instrument: String) -> AudioSynthPlayer:
	_ensure_catalog()
	_one_shots.drop_freed() # a freed one is made again, and needs the mix settings again
	var known := _one_shots.players.has(instrument) and _one_shots.catalog == catalog
	var player := _one_shots.ensure_player(self, catalog, instrument)
	if player != null and not known:
		_apply_one_shot_mix()
		if not can_process():
			player.stream_paused = true
	return player

func _apply_one_shot_mix() -> void:
	_one_shots.drop_freed()
	for name: String in _one_shots.players:
		var player: AudioSynthPlayer = _one_shots.players[name]
		player.volume_db = volume_db
		if one_shot_bus != &"":
			player.bus = one_shot_bus
		else:
			_apply_bus(player)

# Retries held events until they are all sent (true) or the deadline passes (false). The mixer
# makes room by taking events off the queue; events still waiting for their frame do not move.
func _send_held(deadline_msec: int) -> bool:
	while true:
		_sink.flush()
		if _sink.get_held_count() == 0:
			return true
		if Time.get_ticks_msec() >= deadline_msec:
			return false
		OS.delay_usec(1000)
	return false

## Sends what was held back, then schedules everything up to the lookahead horizon.
func _pump(at_least_sec: float = 0.0) -> void:
	if transport.reanchor_if_unscheduled():
		_sink.origin_frame = transport.origin_frame
	_sink.flush()
	_schedule_window(at_least_sec)

## Schedules up to the lookahead horizon, or `at_least_sec` ahead if that is further.
func _schedule_window(at_least_sec: float = 0.0) -> void:
	var w := transport.poll_window(at_least_sec)
	if not w.is_empty():
		conductor.process_window(w.from_cycle, w.to_cycle)
		# _log_seen counts all entries ever recorded; the conductor drops old ones.
		var log := conductor.get_log()
		var dropped := conductor.get_log_dropped()
		for i in range(maxi(0, _log_seen - dropped), log.size()):
			var e: Dictionary = log[i]
			if e["type"] == "switch":
				_announce.append({"cycle": e["cycle"], "from": e["from"], "to": e["to"]})
		_log_seen = dropped + log.size()

func _process(_delta: float) -> void:
	if not _playing or not is_instance_valid(transport): # other code may have freed the children
		return
	_pump()
	var now := transport.get_current_cycle()
	while not _announce.is_empty() and now >= float(_announce[0]["cycle"]):
		var a: Dictionary = _announce.pop_front()
		state_changed.emit(a["from"], a["to"])

func _get_property_list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _loaded:
		return out
	out.append({"name": "state", "type": TYPE_STRING, "usage": PROPERTY_USAGE_EDITOR,
			"hint": PROPERTY_HINT_ENUM, "hint_string": ",".join(get_state_names())})
	for name: String in get_param_names():
		var limits := get_param_range(name)
		out.append({"name": "params/" + name, "type": TYPE_FLOAT, "usage": PROPERTY_USAGE_EDITOR,
				"hint": PROPERTY_HINT_RANGE, "hint_string": "%f,%f,0.001" % [limits.x, limits.y]})
	return out

# The declared param behind "params/<name>", or "" when there is none.
func _param_of(property: StringName) -> String:
	var path := String(property)
	if not _loaded or not path.begins_with("params/"):
		return ""
	var name := path.trim_prefix("params/")
	return name if (conductor.compiled["params"] as Dictionary).has(name) else ""

func _get(property: StringName) -> Variant:
	if property == &"state":
		return _state_preset if not _playing and _state_preset != "" else get_state()
	var name := _param_of(property)
	if name == "":
		return null
	if not _playing and _param_presets.has(name):
		return _param_presets[name]
	return get_param(name)

func _set(property: StringName, value: Variant) -> bool:
	if property == &"state":
		if not (value is String or value is StringName):
			return false
		_write_state(String(value))
		return true
	var name := _param_of(property)
	if name == "" or not (value is float or value is int):
		return false
	if _playing:
		conductor.set_param(name, float(value))
	else:
		var limits := get_param_range(name)
		_param_presets[name] = clampf(float(value), limits.x, limits.y)
	return true

# With nothing loaded there is nothing to drive, and "" is what "state" reads while stopped.
func _write_state(name: String) -> void:
	if not _loaded or name == "":
		return
	if not (conductor.compiled["states"] as Dictionary).has(name):
		push_warning("CuePlayer: unknown state '%s'" % name)
	elif not _playing:
		_state_preset = name
	elif name != conductor.get_pending_state():
		# An animation may write the same value every frame: asking again for the pending state
		# would move its switch point each time.
		conductor.set_state(name)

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
	var all := _live(players.values() + _one_shots.players.values())
	if all.is_empty():
		return
	AudioServer.lock()
	_pause_locked(all, paused)
	AudioServer.unlock()

func _pause_locked(all: Array, paused: bool) -> void:
	for player: AudioSynthPlayer in all:
		player.stream_paused = paused

func _ready() -> void:
	if autoplay and (cue != null or cue_path != ""):
		var ds := load_assigned()
		if _loaded:
			play()
		elif not ds.is_empty():
			push_warning(String(ds[0]["message"]))

func _exit_tree() -> void:
	stop()

func _unload() -> void:
	stop()
	for child: Node in get_children(): # the one-shot players are internal: they stay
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
	_state_preset = ""
	_param_presets.clear()
	notify_property_list_changed()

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
	for p: AudioSynthPlayer in _playback_owners():
		out.append(p.get_mixed_frames())
	return out

# The players whose playbacks a stop() ends.
func _playback_owners() -> Array:
	var out: Array = []
	if is_instance_valid(transport):
		out.append_array(transport.players)
	out.append_array(_one_shots.players.values())
	return _live(out)

func _mixed_after(p_frames: Array[int]) -> bool:
	var owners := _playback_owners()
	for i in p_frames.size():
		if (owners[i] as AudioSynthPlayer).get_mixed_frames() > p_frames[i]:
			return true
	return p_frames.is_empty()
