extends RefCounted
## The game's end of the Cue dock's "Game" view: answers the editor's polls with what the music of
## the CuePlayers does, and does what the view asks, through the CuePlayer's public methods.
## synth_live_game.gd passes the "music_..." messages on. Nothing runs by itself: a game that
## nobody watches does nothing.
##
## Messages in: "music_poll" [{seq: int, player: String or null, have: int}] and "music_do"
## [{player: String, do: "state"|"stinger"|"param"|"play"|"stop"|"session", name: String,
## value: float}]. Out: "godot_synth:music" [Dictionary] and "godot_synth:session" [Dictionary].

const Recorder := preload("synth_live_recorder.gd")

const MAX_PLAYERS := 32
const MAX_NAMES := 256
const _MAX_TEXT := 4096
const _SCAN_MSEC := 500

# There is no static variable here: making one is code, during which the debugger can be polled
# again while this script is still loading, and the load for the next message then fails. What is
# kept is a State on the tree's root.
const _META := &"synth_live_music"


class State:
	## A message can arrive in the middle of a script of the game (the debugger is polled between
	## lines), so it is acted on when the frame is over. Tests set this to act at once.
	var immediate := false
	## Takes the replies as (message: String, data: Array) in place of EngineDebugger. For tests.
	var reply_to := Callable()
	var players: Array = []
	var scanned_at := -1             # msec of the last look for players
	var recorders: Dictionary = {}   # player's instance id -> Recorder
	var statics: Dictionary = {}     # conductor's instance id -> [id, Dictionary]
	var warned: Dictionary = {}


static func state() -> State:
	var root := (Engine.get_main_loop() as SceneTree).root
	# Another State class after the script was loaded anew: make it again.
	var held: Variant = root.get_meta(_META) if root.has_meta(_META) else null
	if not held is State:
		held = State.new()
		root.set_meta(_META, held)
	return held


## Forgets what was seen, as in a game that has just started. For tests.
static func reset() -> void:
	var kept := state()
	kept.players = []
	kept.scanned_at = -1
	kept.recorders = {}
	kept.statics = {}
	kept.warned = {}


static func receive(message: String, data: Array) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or data.size() != 1 or not data[0] is Dictionary or (data[0] as Dictionary).size() > 8:
		_warn("message", "a message of the music view that cannot be read")
		return false
	var request: Dictionary = data[0]
	if not message in ["music_poll", "music_do"]:
		_warn("message", "an unknown message of the music view: %s" % message.left(40))
		return false
	if not state().immediate:
		_act.call_deferred(message, request)
		return true
	return _act(message, request)


static func _act(message: String, request: Dictionary) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	return _poll(tree, request) if message == "music_poll" else _do(tree.root, request)


static func _warn(kind: String, text: String) -> void:
	var warned := state().warned
	if not warned.has(kind):
		warned[kind] = true
		push_warning("Godot Synth: " + text)


static func _is_text(value: Variant) -> bool:
	return value is String and (value as String).length() <= _MAX_TEXT


static func _send(message: String, content: Dictionary) -> void:
	var reply_to := state().reply_to
	if reply_to.is_valid():
		reply_to.call("godot_synth:" + message, [content])
	elif EngineDebugger.is_active():
		EngineDebugger.send_message("godot_synth:" + message, [content])


# The CuePlayers in the tree. Looked for twice a second at most: a scene can be large.
static func _find(tree: SceneTree) -> Array[CuePlayer]:
	var kept := state()
	var now := Time.get_ticks_msec()
	if kept.scanned_at < 0 or now - kept.scanned_at >= _SCAN_MSEC:
		kept.scanned_at = now
		kept.players = []
		var nodes: Array[Node] = [tree.root]
		var i := 0
		while i < nodes.size():
			if nodes[i] is CuePlayer and kept.players.size() < MAX_PLAYERS:
				kept.players.append(nodes[i])
			nodes.append_array(nodes[i].get_children(true))
			i += 1
	var out: Array[CuePlayer] = []
	for player: Variant in kept.players:
		if is_instance_valid(player) and (player as Node).is_inside_tree():
			out.append(player)
	return out


static func _player(root: Node, path: String) -> CuePlayer:
	if path.is_empty() or not path.begins_with("/root/"):
		return null
	return root.get_node_or_null(NodePath(path)) as CuePlayer


static func _poll(tree: SceneTree, request: Dictionary) -> bool:
	var seq: Variant = request.get("seq")
	var wanted: Variant = request.get("player")
	var have: Variant = request.get("have", 0)
	if not seq is int or not have is int or not (wanted == null or _is_text(wanted)):
		_warn("poll", "a poll of the music view that cannot be read")
		return false
	var players := _find(tree)
	var recorders := state().recorders
	var list: Array = []
	var live_ids: Dictionary = {}
	var chosen: CuePlayer = null
	for player: CuePlayer in players:
		var id := player.get_instance_id()
		live_ids[id] = true
		if not recorders.has(id):
			recorders[id] = Recorder.new()
		(recorders[id] as Recorder).update(player)
		list.append([str(player.get_path()), player.is_loaded(), player.is_playing()])
		if wanted is String and str(player.get_path()) == wanted:
			chosen = player
	for id: int in recorders.keys():
		if not live_ids.has(id) and not is_instance_id_valid(id):
			recorders.erase(id)
	var reply := {"seq": seq, "players": list, "player": ""}
	# null asks for the list only.
	if wanted != null:
		if chosen == null:
			for player: CuePlayer in players:
				if player.is_playing():
					chosen = player
					break
		if chosen == null and not players.is_empty():
			chosen = players[0]
		if chosen != null:
			reply["player"] = str(chosen.get_path())
			if chosen.is_loaded() and chosen.conductor != null:
				var described := _describe(chosen)
				reply["static_id"] = described[0]
				if described[0] != have:
					reply["static"] = described[1]
				reply["live"] = _live(chosen, described[1])
	_send("music", reply)
	return true


# What only changes with the cue: [id, {cue, states, stingers, params: [[name, lo, hi]], beats}].
static func _describe(player: CuePlayer) -> Array:
	var statics := state().statics
	var key := player.conductor.get_instance_id()
	if not statics.has(key):
		if statics.size() > MAX_PLAYERS:
			statics.clear()
		var params: Array = []
		for name: String in player.get_param_names().slice(0, MAX_NAMES):
			var limits := player.get_param_range(name)
			params.append([name, limits.x, limits.y])
		var made := {"cue": player._deck.path, "states": player.get_state_names().slice(0, MAX_NAMES),
				"stingers": player.get_stinger_names().slice(0, MAX_NAMES), "params": params,
				"beats": player.conductor.beats_per_bar}
		statics[key] = [made.hash(), made]
	return statics[key]


# What is heard now.
static func _live(player: CuePlayer, described: Dictionary) -> Dictionary:
	var conductor := player.conductor
	var out := {"playing": player.is_playing(), "paused": not player.can_process(),
			"position": player.get_heard_cycle(), "tempo": player.get_tempo(),
			"state": "", "section": "", "pending": "", "due": -1.0, "key": player.get_key()}
	var values: Array = []
	for param: Array in described["params"]:
		values.append(player.get_param(param[0]))
	out["values"] = values
	if not player.is_playing():
		return out
	var heard: float = out["position"]
	var span := conductor.heard_span(heard)
	if span.is_empty():
		out["state"] = player.get_state()
		out["section"] = player.get_section()
		out["pending"] = player.get_pending_state()
		out["due"] = conductor.get_pending_cycle()
		return out
	var ahead := conductor.heard_switch(heard)
	out["state"] = span["state"]
	out["section"] = "body"
	if ahead["outro"]:
		out["section"] = "outro"
	elif heard < float(span["origin"]) and float(span["intro_from"]) < float(span["origin"]):
		out["section"] = "intro"
	var pending := conductor.get_pending_state()
	# A switch that is scheduled already, and not heard yet.
	if pending.is_empty() and not span["last"]:
		pending = conductor.get_state()
	out["pending"] = pending
	if not pending.is_empty():
		out["due"] = ahead["due"]
	return out


static func _do(root: Node, request: Dictionary) -> bool:
	var path: Variant = request.get("player")
	var action: Variant = request.get("do")
	var name: Variant = request.get("name", "")
	var value: Variant = request.get("value", 0.0)
	if not _is_text(path) or not _is_text(action) or not _is_text(name) or not (value is float or value is int) \
			or not is_finite(float(value)):
		_warn("do", "a command of the music view that cannot be read")
		return false
	var player := _player(root, path)
	if player == null:
		# A scene change between the poll and the click.
		if action == "session":
			_send("session", {"player": path, "error": "The CuePlayer is not in the game any more."})
		return false
	match action:
		"session":
			return _session(player, path)
		"play":
			if player.is_loaded():
				return player.play()
		"stop":
			player.stop()
			return true
		"state":
			if player.is_playing() and player.get_state_names().has(name):
				return player.set_state(name)
		"stinger":
			if player.is_playing() and player.get_stinger_names().has(name):
				return player.stinger(name)
		"param":
			if player.is_playing() and player.get_param_names().has(name):
				return player.set_param(name, float(value))
	# A player that has just stopped, or a cue that has just changed.
	_warn("do " + action, "the music view asked for '%s %s', which %s cannot do now" % [action.left(20), name.left(40), path])
	return false


static func _session(player: CuePlayer, path: String) -> bool:
	var id := player.get_instance_id()
	var recorders := state().recorders
	if not recorders.has(id):
		recorders[id] = Recorder.new()
	var recorder: Recorder = recorders[id]
	recorder.update(player)
	var reply := recorder.session(player)
	reply["player"] = path
	_send("session", reply)
	return not reply.has("error")
