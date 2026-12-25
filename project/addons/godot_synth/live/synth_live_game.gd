extends RefCounted
# The game's side of editing while the game runs. SynthLive (C++) loads this script when a
# message of the editor arrives and calls receive(). Everything happens on the main thread.

const Changes := preload("../audition/audition_changes.gd")
const Music := preload("synth_live_music.gd")

# How deep the resources of a sound can nest; a sound of the addon needs less than ten.
const _MAX_DEPTH := 64
# The largest content that is taken, in bytes.
const MAX_SIZE := 4 * 1024 * 1024


# What two states of a sound are compared by, everything it uses included.
static func snapshot(config: SynthConfiguration) -> Array:
	var taken := Changes.take(config, true)
	var macros: Array = []
	for resource: Resource in taken["resources"]:
		if resource is SynthMacro:
			macros.append(resource.default_value)
	return [taken["structural"], taken["live"], macros]


# The editor's part of "sound": the sound and everything it uses as plain data, so that it reads
# the same in a game that runs on another device. Not ResourceSaver: saving prints a warning for
# every modulated parameter class each time.
# {"nodes": [[class, script path, file path, {property: value}], ...]}, the sound first. A resource
# in a value is {"@res": index}; an imported asset is {"@load": path}.
static func serialize(config: SynthConfiguration) -> Dictionary:
	var nodes: Array = []
	_encode(config, nodes, {})
	return {"nodes": nodes}


static func _encode(value: Variant, nodes: Array, seen: Dictionary) -> Variant:
	if value is Array:
		return (value as Array).map(func(item: Variant) -> Variant: return _encode(item, nodes, seen))
	if value is Dictionary:
		var out: Dictionary = {}
		for key: Variant in value:
			out[key] = _encode(value[key], nodes, seen)
		return out
	# A preset of a configuration is not a Resource, but a part of the sound all the same.
	if not (value is Resource or value is ConfigurationPrototype):
		return null if value is Object else value
	var resource: RefCounted = value
	var file := ""
	if resource is Resource and not "::" in (resource as Resource).resource_path:
		file = (resource as Resource).resource_path
	if not file.is_empty() and (resource is Script or FileAccess.file_exists(file + ".import")):
		return {"@load": file}
	if not seen.has(resource):
		seen[resource] = nodes.size()
		var node: Array = [resource.get_class(), "", file, {}]
		nodes.append(node)
		var script := resource.get_script() as Script
		if script != null:
			node[1] = script.resource_path
		for info: Dictionary in resource.get_property_list():
			var name: String = info.name
			# "parameters" cannot be set: each is stored as its "<name>_modulation" too.
			if info.usage & PROPERTY_USAGE_STORAGE and name not in Changes._IGNORED and not name.begins_with("metadata/") \
					and name != "parameters":
				var held: Variant = resource.get(name)
				# As a saved file does: an empty slot is left out. Setting a null modulation would
				# make the parameter it stands for.
				if held != null:
					node[3][name] = _encode(held, nodes, seen)
	return {"@res": seen[resource]}


# The resource a description's node stands for, null when it cannot be read. With `shared`, a
# sound used inside that has a file the game has loaded is that loaded one.
static func _build(nodes: Array, index: int, built: Dictionary, shared: bool, depth: int = 0) -> RefCounted:
	if built.has(index):
		return built[index]
	if depth >= _MAX_DEPTH or index < 0 or index >= nodes.size() or not _is_node(nodes[index]):
		return null
	var node: Array = nodes[index]
	var type: String = node[0]
	if shared and not built.is_empty() and ClassDB.is_parent_class(type, "SynthConfiguration") \
			and node[2] != "" and ResourceLoader.has_cached(node[2]):
		built[index] = ResourceLoader.load(node[2])
		return built[index]
	if not (ClassDB.is_parent_class(type, "Resource") or ClassDB.is_parent_class(type, "ConfigurationPrototype")) \
			or not ClassDB.can_instantiate(type):
		return null
	var resource: RefCounted = ClassDB.instantiate(type)
	built[index] = resource
	if (node[1] as String).begins_with("res://") and ResourceLoader.exists(node[1]):
		resource.set_script(load(node[1]))
	for name: Variant in node[3]:
		var value: Variant = _decode(node[3][name], nodes, built, shared, depth + 1)
		# A typed array or dictionary takes only one of its own type. Nothing else is read first:
		# reading a parameter of an empty configuration fills it with the defaults.
		if value is Array or value is Dictionary:
			var current: Variant = resource.get(str(name))
			if typeof(current) == typeof(value):
				var typed: Variant = current.duplicate()
				typed.clear()
				typed.assign(value)
				value = typed
		resource.set(str(name), value)
	return resource


static func _is_node(node: Variant) -> bool:
	return node is Array and node.size() == 4 and node[0] is String and node[1] is String \
			and node[2] is String and node[3] is Dictionary


static func _decode(value: Variant, nodes: Array, built: Dictionary, shared: bool, depth: int = 0) -> Variant:
	if value is Array:
		return (value as Array).map(func(item: Variant) -> Variant: return _decode(item, nodes, built, shared, depth))
	if value is Dictionary:
		if value.get("@res") is int:
			return _build(nodes, value["@res"], built, shared, depth)
		if value.get("@load") is String:
			var path: String = value["@load"]
			return load(path) if path.begins_with("res://") and ResourceLoader.exists(path) else null
		var out: Dictionary = {}
		for key: Variant in value:
			out[key] = _decode(value[key], nodes, built, shared, depth)
		return out
	return value


# "cue" [path, source], "sound" [path, serialize()'s description] and the "music_..." messages of
# synth_live_music.gd. False for anything else, with a warning.
static func receive(message: String, data: Array) -> bool:
	if message.begins_with("music_"):
		return Music.receive(message, data)
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or data.size() != 2 or not data[0] is String or (data[0] as String).length() > 4096 \
			or not (message == "cue" and data[1] is String or message == "sound" and data[1] is Dictionary) \
			or var_to_bytes(data[1]).size() > MAX_SIZE:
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
static func apply_sound(root: Node, path: String, data: Dictionary) -> bool:
	path = normalize(path)
	var nodes_of: Variant = data.get("nodes")
	var top: Variant = data.get("root", 0)
	if not nodes_of is Array or not top is int or top < 0 or top >= nodes_of.size() or not _is_node(nodes_of[top]):
		push_warning("Godot Synth: the edited sound %s cannot be read" % path)
		return false
	# The sounds it uses that have files of their own, such as layers, first.
	if not data.has("root"):
		for i: int in range(1, nodes_of.size()):
			if _is_node(nodes_of[i]) and nodes_of[i][2] != "" and ClassDB.is_parent_class(nodes_of[i][0], "SynthConfiguration"):
				apply_sound(root, nodes_of[i][2], {"nodes": nodes_of, "root": i})
	var users: Dictionary = {} # configuration -> the players that play it
	var others: Array[AudioSynthPlayer] = []
	var nodes := _nodes(root)
	for node: Node in nodes:
		var player := node as AudioSynthPlayer
		if player == null or player.configuration == null:
			continue
		if player.configuration.resource_path == path:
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

	var changed: Array = []
	var ok := true
	for target: SynthConfiguration in users:
		# A copy for each, so that no two share a parameter.
		var fresh := _build(nodes_of, top, {}, target == cached) as SynthConfiguration
		if fresh == null:
			push_warning("Godot Synth: the edited sound %s cannot be loaded" % path)
			ok = false
			break
		if _update(target, fresh, users[target]):
			changed.append(target)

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
		push_warning("Godot Synth: %s is another kind of sound now: restart the game" % target.resource_path)
		return false
	var before := Changes.take(target, true)
	var after := Changes.take(fresh, true)
	var change := Changes.diff(before, after)
	if change.structural:
		for info: Dictionary in target.get_property_list():
			var name: String = info.name
			if info.usage & PROPERTY_USAGE_STORAGE and name not in Changes._IGNORED and not name.begins_with("metadata/"):
				var value: Variant = fresh.get(name)
				if value != null or target.get(name) != null:
					target.set(name, value)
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


static func _uses(config: SynthConfiguration, layer_sound: SynthConfiguration) -> bool:
	var parts: Array = []
	if config is SynthLayeredConfiguration:
		parts = (config as SynthLayeredConfiguration).layers
	elif config is SynthDrumKitConfiguration:
		parts = (config as SynthDrumKitConfiguration).pieces
	for part: Resource in parts:
		var sound: SynthConfiguration = part.get("configuration") if part != null else null
		if sound != null and (sound == layer_sound or _uses(sound, layer_sound)):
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
