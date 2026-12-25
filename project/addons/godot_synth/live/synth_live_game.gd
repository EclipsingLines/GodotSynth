extends RefCounted
# The game's side of editing while the game runs. SynthLive (C++) loads this script when a
# message of the editor arrives and calls receive(). Everything happens on the main thread.

const Changes := preload("../audition/audition_changes.gd")

# The largest text that is taken.
const MAX_SIZE := 4 * 1024 * 1024
const _DIR := "user://godot_synth_live"


# What two states of a sound are compared by, everything it uses included.
static func snapshot(config: SynthConfiguration) -> Array:
	var taken := Changes.take(config, true)
	var macros: Array = []
	for resource: Resource in taken["resources"]:
		if resource is SynthMacro:
			macros.append(resource.default_value)
	return [taken["structural"], taken["live"], macros]


# The editor's part of "sound": the sound as .tres text with everything it uses inside, so that
# it reads the same in a game that runs on another device. "" if it cannot be written.
static func serialize(config: SynthConfiguration) -> String:
	var copy := config.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	var file := "user://godot_synth_live_send_%d.tres" % OS.get_process_id()
	if ResourceSaver.save(copy, file) != OK:
		return ""
	var text := FileAccess.get_file_as_string(file)
	DirAccess.remove_absolute(file)
	return text


# "cue" [path, source] and "sound" [path, the sound as .tres text]. False for anything else,
# with a warning.
static func receive(message: String, data: Array) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or data.size() != 2 or not data[0] is String or not data[1] is String \
			or (data[0] as String).length() > 4096 or (data[1] as String).length() > MAX_SIZE \
			or not message in ["cue", "sound"]:
		push_warning("Godot Synth: a live editing message that cannot be read")
		return false
	if message == "cue":
		apply_cue(tree.root, data[0], data[1])
		return true
	return apply_sound(tree.root, data[0], data[1])


static func normalize(path: String) -> String:
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else path
	return path


# A .cue file was saved: the loaded CueFile gets the text, and the players of it go over to it.
static func apply_cue(root: Node, path: String, source: String) -> void:
	path = normalize(path)
	var loaded: CueFile = null
	if ResourceLoader.has_cached(path):
		loaded = ResourceLoader.load(path) as CueFile
	var players: Array[CuePlayer] = []
	for node: Node in _nodes(root):
		if node is CuePlayer:
			players.append(node)
	for player: CuePlayer in players:
		if player.cue != null and player.cue.resource_path == path:
			player.cue.source = source
	if loaded != null:
		loaded.source = source
	var to := loaded
	if to == null:
		to = CueFile.new()
		to.source = source
	for player: CuePlayer in players:
		if player._deck.path != "" and normalize(player._deck.path) == path:
			player._deck.path = path
		var pending: CueDeck = player._after if player._after != null else player._next
		if pending != null and normalize(pending.path) == path:
			pending.path = path
		player._live_reload(path, to)


# A saved sound was edited: every copy of it in the game becomes equal to the editor's.
static func apply_sound(root: Node, path: String, text: String) -> bool:
	path = normalize(path)
	var users: Dictionary = {} # configuration -> the players that play it
	var others: Array[AudioSynthPlayer] = []
	var nodes := _nodes(root)
	for node: Node in nodes:
		var player := node as AudioSynthPlayer
		if player == null or player.configuration == null:
			continue
		if _path_of(player.configuration) == path:
			users.get_or_add(player.configuration, []).append(player)
		else:
			others.append(player)
	var cached: SynthConfiguration = null
	if ResourceLoader.has_cached(path):
		cached = ResourceLoader.load(path) as SynthConfiguration
		if cached != null:
			users.get_or_add(cached, [])
	if users.is_empty():
		return true # nothing here plays it

	DirAccess.make_dir_recursive_absolute(_DIR)
	var file_path := "%s/%d.tres" % [_DIR, OS.get_process_id()]
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		push_warning("Godot Synth: cannot write " + file_path)
		return false
	file.store_string(text)
	file.close()

	var changed: Array = []
	var ok := true
	for target: SynthConfiguration in users:
		# A copy for each, so that no two share a parameter.
		var fresh := ResourceLoader.load(file_path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as SynthConfiguration
		if fresh == null:
			push_warning("Godot Synth: the edited sound %s cannot be loaded" % path)
			ok = false
			break
		if _update(target, fresh, users[target]):
			changed.append(target)
	DirAccess.remove_absolute(file_path)

	# Layered sounds that use it as a layer, and sound effects, keep copies.
	if cached != null and cached in changed:
		for player: AudioSynthPlayer in others:
			if _uses(player.configuration, cached):
				player.configuration = player.configuration
	for node: Node in nodes:
		if node is SynthSfxPlayer:
			_prepare_sfx(node, changed)
	return ok


# Makes `target` equal to `fresh`. Base values go to the players as set_parameter(), so that held
# notes take them; anything else assigns the sound again, which releases them. False if nothing
# differed.
static func _update(target: SynthConfiguration, fresh: SynthConfiguration, players: Array) -> bool:
	if target.has_meta(&"synth_live_trim_db"):
		fresh.headroom_db = fresh.headroom_db - float(target.get_meta(&"synth_live_trim_db"))
	if target.get_class() != fresh.get_class():
		push_warning("Godot Synth: %s is another kind of sound now: restart the game" % _path_of(target))
		return false
	var before := Changes.take(target, true)
	var after := Changes.take(fresh, true)
	var change := Changes.diff(before, after)
	if change.structural:
		for info: Dictionary in target.get_property_list():
			var name: String = info.name
			if info.usage & PROPERTY_USAGE_STORAGE and name not in Changes._IGNORED and not name.begins_with("metadata/"):
				target.set(name, fresh.get(name))
		for player: AudioSynthPlayer in players:
			player.configuration = target
		return true
	var live: Dictionary = change.live
	for name: String in live:
		for player: AudioSynthPlayer in players:
			player.set_parameter(name, live[name])
		# Also with no player, and whatever set_parameter() made of it.
		var parameter := _parameter(target, name)
		if parameter != null:
			parameter.base_value = live[name]
	var macros := target.macros
	var moved := false
	for i: int in mini(macros.size(), fresh.macros.size()):
		var macro: SynthMacro = macros[i]
		if macro != null and fresh.macros[i] != null and macro.default_value != fresh.macros[i].default_value:
			macro.default_value = fresh.macros[i].default_value
			moved = true
	return moved or not live.is_empty()


# The parameter of "name" or "fx<i>.<name>", counted as the voices count the chain.
static func _parameter(config: SynthConfiguration, name: String) -> ModulatedParameter:
	if not name.begins_with("fx") or not "." in name:
		return config.get_parameter(name)
	var index := name.get_slice(".", 0).substr(2).to_int()
	for effect: SynthAudioEffect in config.effect_chain.get_effects():
		if effect == null:
			continue
		if index == 0:
			return effect.get_parameters().get(name.get_slice(".", 1))
		index -= 1
	return null


# The file a configuration came from: its own path, or what a copy remembers.
static func _path_of(config: SynthConfiguration) -> String:
	return str(config.get_meta(&"synth_live_path", config.resource_path))


static func _uses(config: SynthConfiguration, layer_sound: SynthConfiguration) -> bool:
	var layered := config as SynthLayeredConfiguration
	if layered == null:
		return false
	for layer: SynthLayer in layered.layers:
		if layer != null and layer.configuration != null \
				and (layer.configuration == layer_sound or _uses(layer.configuration, layer_sound)):
			return true
	return false


static func _prepare_sfx(player: SynthSfxPlayer, changed: Array) -> void:
	for bank: Dictionary in player._banks.values():
		for config: SynthConfiguration in bank["configurations"]:
			if config in changed:
				player.prepare(bank["recipe"])
				break


static func _nodes(root: Node) -> Array[Node]:
	var out: Array[Node] = [root]
	var i := 0
	while i < out.size():
		out.append_array(out[i].get_children(true))
		i += 1
	return out
