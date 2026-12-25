@tool
extends RefCounted
# Finds what an edit changed in a SynthConfiguration and everything it uses.
# Most setters don't emit "changed", so the caller takes a snapshot when the
# editor reports an edit and compares it with the previous one.
#
# A snapshot separates what a playing note can take over ("live": the base
# values AudioSynthPlayer.schedule_parameter() reaches) from all the rest
# ("structural"), which needs the configuration to be assigned again.

const _IGNORED: Array[String] = ["script", "resource_local_to_scene", "resource_name", "resource_path", "resource_scene_unique_id"]


# Returns {live: {name: value}, structural: {path: value}, resources: Array[Resource]}.
# by_value: a resource is recorded as its class, not its instance, so that two copies of a sound
# compare equal. Metadata is left out then.
static func take(config: Resource, by_value: bool = false) -> Dictionary:
	var snapshot := {"live": {}, "structural": {}, "resources": [], "by_value": by_value}
	if config != null:
		_walk(config, "", _live_names(config), snapshot, [])
	return snapshot


# Returns {structural: bool, live: {name: value}} with the live values that changed.
static func diff(before: Dictionary, after: Dictionary) -> Dictionary:
	var live := {}
	var structural: bool = before.structural != after.structural
	var old_live: Dictionary = before.live
	var new_live: Dictionary = after.live
	if old_live.size() != new_live.size() or not old_live.has_all(new_live.keys()):
		structural = true
	else:
		for name: String in new_live:
			if new_live[name] != old_live[name]:
				live[name] = new_live[name]
	return {"structural": structural, "live": live}


# Parameter instance id -> the names schedule_parameter() knows it by. Parameters
# of the master chain have no such name.
static func _live_names(config: Resource) -> Dictionary:
	var names := {}
	var parameters: Variant = config.get("parameters")
	if parameters is Dictionary:
		for key: Variant in parameters:
			_add_name(names, parameters[key], str(key))
	var chain := config.get("effect_chain") as EffectChain
	if chain != null:
		# The voices' copy of the chain leaves empty slots out.
		var index := 0
		for effect: Variant in chain.get_effects():
			if effect == null:
				continue
			var effect_parameters: Dictionary = effect.get_parameters()
			for key: Variant in effect_parameters:
				_add_name(names, effect_parameters[key], "fx%d.%s" % [index, key])
			index += 1
	# A parameter the master chain uses too would change only in the voices.
	var master := config.get("master_effect_chain") as EffectChain
	if master != null:
		for effect: Variant in master.get_effects():
			if effect != null:
				for parameter: Variant in effect.get_parameters().values():
					if parameter is ModulatedParameter:
						names.erase(parameter.get_instance_id())
	return names


static func _add_name(names: Dictionary, parameter: Variant, name: String) -> void:
	if parameter is ModulatedParameter:
		var id: int = parameter.get_instance_id()
		if not names.has(id):
			names[id] = []
		names[id].append(name)


static func _walk(resource: Resource, path: String, names: Dictionary, snapshot: Dictionary, stack: Array) -> void:
	if stack.has(resource):
		return
	stack.append(resource)
	if not snapshot.resources.has(resource):
		snapshot.resources.append(resource)

	var properties := {}
	for info: Dictionary in resource.get_property_list():
		if info.usage & (PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_EDITOR) and not info.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			properties[info.name] = info.type

	for name: String in properties:
		# A macro's default reaches the players and their sounding notes by itself.
		if name in _IGNORED or (resource is SynthMacro and name == "default_value") \
				or snapshot.by_value and name.begins_with("metadata/"):
			continue
		# A number that mirrors a parameter's base value is read from the parameter. A
		# choice (FuzzDistortion.fuzz_type) shows as an int in the property list.
		if properties[name] in [TYPE_FLOAT, TYPE_INT] and (name.ends_with("_base_value") or properties.has(name + "_parameter") or properties.has(name + "_modulation")):
			continue
		var key := path + "/" + name
		var value: Variant = resource.get(name)
		if name == "base_value" and names.has(resource.get_instance_id()):
			for live_name: String in names[resource.get_instance_id()]:
				snapshot.live[live_name] = value
			continue
		snapshot.structural[key] = _record(value, key, names, snapshot, stack)

	stack.pop_back()


# The comparable form of a value; resources in it are walked too.
static func _record(value: Variant, path: String, names: Dictionary, snapshot: Dictionary, stack: Array) -> Variant:
	if value is Resource:
		_walk(value, path, names, snapshot, stack)
		return value.get_class() if snapshot.by_value else value.get_instance_id()
	if value is Array:
		var items := []
		for i: int in value.size():
			items.append(_record(value[i], "%s/%d" % [path, i], names, snapshot, stack))
		return items
	if value is Dictionary:
		var entries := {}
		for key: Variant in value:
			entries[key] = _record(value[key], "%s/%s" % [path, key], names, snapshot, stack)
		return entries
	return value
