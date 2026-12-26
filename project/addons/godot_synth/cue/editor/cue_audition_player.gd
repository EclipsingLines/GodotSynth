@tool
extends "res://addons/godot_synth/cue/controls/cue_controls_target.gd"
## The one player behind the Cue dock's playback. The plugin owns it, so it is never part of a
## scene. Every play() makes a new CuePlayer and frees it again on stop(), so nothing exists or
## runs while nothing plays, and the project catalog and saved patches are read each time.
##
## The CuePlayer scripts are not @tool: they run here only because this script makes them itself.

const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const EditorCheckScript = preload("res://addons/godot_synth/cue/cue_editor_check.gd")

## The editor gets 10 frames a second or fewer while unfocused: more than CuePlayer's 0.15 s.
const LOOKAHEAD := 0.3

var player: PlayerScript
var _volume_db: float = -12.0
var _stamp: String = ""


func _init() -> void:
	name = "SynthCueAuditionPlayer"
	process_mode = Node.PROCESS_MODE_ALWAYS


# The CuePlayer stays a child, to be freed with this node: when the program quits, a queued free
# would never run. (The plugin calls stop() itself before it frees this node.)
func _exit_tree() -> void:
	if player == null:
		return
	player.stop()
	player = null
	changed.emit()


## Plays `source` from the start. With `keep`, from the same state and param values as what plays
## now, and if the new text cannot be loaded the old one goes on. Returns the diagnostics of the
## load; it plays if none of them is an error (and the node is in the tree). Without [param keep],
## [param from_state] is the state to start in ("": the first).
func play(source: String, keep: bool = false, from_state: String = "") -> Array[Dictionary]:
	var state := from_state
	var pending := ""
	var values: Dictionary = {}
	if keep and is_active():
		state = player.get_state()
		pending = player.get_pending_state()
		for param: String in player.get_param_names():
			values[param] = player.get_param(param)
	else:
		stop()
	if not is_inside_tree():
		return []
	# Loaded next to the old one, which plays on meanwhile.
	var next := PlayerScript.new()
	next.lookahead = LOOKAHEAD
	next.volume_db = _volume_db
	next._trace_sources = true
	add_child(next)
	var diagnostics := next.load_source(source)
	if not next.is_loaded():
		_discard(next)
		return diagnostics
	if player != null:
		_discard(player)
	player = next
	# Writes while stopped are presets for play(). Names that are gone are left out.
	if state in next.get_state_names():
		next.set(&"state", state)
	for param: String in values:
		if param in next.get_param_names():
			next.set("params/" + param, values[param])
	if not next.play():
		stop()
		return diagnostics
	if pending != "" and pending in next.get_state_names():
		# Asked for only once the first notes are scheduled: at the very start, bar 0 is a switch
		# point, and the cue would skip the state it was in.
		next.prebuffer(0.0)
		next.set_state(pending)
	_stamp = _instrument_stamp()
	changed.emit()
	return diagnostics


## Stops at once. CuePlayer.stop() waits for the mixer to let go of the voices: one mix step,
## and 250 ms at the very most if the audio driver hangs.
func stop() -> void:
	if player == null:
		return
	var old := player
	player = null
	_stamp = ""
	_discard(old)
	changed.emit()


## True when the catalog or a saved patch of what plays was changed since it was loaded.
func instruments_changed() -> bool:
	return is_active() and _instrument_stamp() != _stamp


func is_active() -> bool:
	return is_instance_valid(player) and player.is_playing()


func get_state_names() -> PackedStringArray:
	return player.get_state_names() if is_active() else PackedStringArray()


func get_state() -> String:
	return player.get_state() if is_active() else ""


func get_pending_state() -> String:
	return player.get_pending_state() if is_active() else ""


## What is heard now: {state, pending, bars}, bars being those until the waiting state is heard,
## an outro before it included, -1 without one. {} while nothing plays.
func get_heard() -> Dictionary:
	if not is_active():
		return {}
	var heard := player._heard_state()
	var entry: float = heard["entry"]
	return {"state": heard["state"], "pending": heard["pending"],
			"bars": -1.0 if entry < 0.0 else maxf(0.0, entry - player.get_heard_cycle())}


func set_state(state: String) -> void:
	if is_active():
		player.set_state(state)


func get_stinger_names() -> PackedStringArray:
	return player.get_stinger_names() if is_active() else PackedStringArray()


func stinger(which: String) -> void:
	if is_active():
		player.stinger(which)


func get_param_names() -> PackedStringArray:
	return player.get_param_names() if is_active() else PackedStringArray()


func get_param_range(param: String) -> Vector2:
	return player.get_param_range(param) if is_active() else Vector2.ZERO


func get_param(param: String) -> float:
	return player.get_param(param) if is_active() else 0.0


func set_param(param: String, value: float) -> void:
	if is_active():
		player.set_param(param, value)


func get_tempo() -> float:
	return player.get_tempo() if is_active() else 0.0


func get_beats_per_bar() -> int:
	return player.conductor.beats_per_bar if is_active() else 4


func get_position_cycles() -> float:
	return player.get_current_cycle() if is_active() else 0.0


## The notes heard since the last call, for lighting up their words: see CueMusicClock.take_heard().
func heard_sources() -> Array[Dictionary]:
	return player._heard_sources() if is_active() else ([] as Array[Dictionary])


func set_volume_db(db: float) -> void:
	_volume_db = db
	if is_instance_valid(player):
		player.volume_db = db


func get_skipped_note_count() -> int:
	return player.get_skipped_note_count() if is_active() else 0


func _discard(old: PlayerScript) -> void:
	old.stop()
	remove_child(old)
	old.queue_free()


# The catalog file's content and that of every patch the cue plays, with what those patches load.
func _instrument_stamp() -> String:
	var parts := PackedStringArray([str(EditorCheckScript.catalog_hash())])
	var catalog := CatalogScript.load_project()
	var seen: Dictionary = {}
	var waiting: Array[String] = []
	for group: String in player.pairs:
		for instrument: String in player.pairs[group]:
			var path := catalog.config_path(instrument)
			parts.append(instrument + "=" + path)
			if path != "":
				waiting.append(path)
	while not waiting.is_empty():
		var path: String = waiting.pop_back()
		if path.begins_with("uid://"):
			var id := ResourceUID.text_to_id(path)
			path = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else path
		if seen.has(path):
			continue
		seen[path] = true
		if not FileAccess.file_exists(path):
			parts.append(path + " missing")
			continue
		parts.append(path + " " + FileAccess.get_md5(path))
		for dependency: String in ResourceLoader.get_dependencies(path):
			# "uid://...::Type::res://path", or the path alone.
			var last := dependency.get_slice("::", dependency.get_slice_count("::") - 1)
			waiting.append(last if last != "" else dependency.get_slice("::", 0))
	parts.sort()
	return "\n".join(parts)
