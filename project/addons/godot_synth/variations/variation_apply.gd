@tool
extends RefCounted
## What "Use" does: the steps that turn a sound into one of its relatives in place,
## each with its way back. No editor classes, so that it can be tested headless.

const _Walk := preload("variation_walk.gd")
const _ADDON := "res://addons/godot_synth/"


## Why target may not be changed, or "" if it may.
static func refusal(target: Resource) -> String:
	if target.resource_path.begins_with(_ADDON):
		return "This sound comes with the addon and is not changed. Use \"Save as...\" to keep a variation."
	return ""


## The steps, in order: {"method", "do": arguments, "undo": arguments}. Only the
## variant given is referred to by the new values, never changed.
static func steps(target: Resource, variant: Resource) -> Array[Dictionary]:
	var from: Resource = _Walk.copy(variant)
	var out: Array[Dictionary] = []
	var parameters: Dictionary = {}
	if target.has_method("get_parameters"):
		parameters = target.get_parameters()
	for info: Dictionary in target.get_property_list():
		var name: String = info.name
		if not info.usage & PROPERTY_USAGE_STORAGE or name in ["script", "parameters", "preset"] \
				or name.begins_with("resource_") or name.begins_with("metadata/"):
			continue
		# The number beside a parameter goes with the parameter, set below.
		if info.type == TYPE_FLOAT and parameters.has(name):
			continue
		var value: Variant = from.get(name)
		var old: Variant = target.get(name)
		# Null too: what was added since the sound was opened goes.
		if (typeof(value) != typeof(old) or value != old) and not _same_file(old, value):
			out.append({"method": "set", "do": [name, value], "undo": [name, old]})
	for name: String in parameters:
		var value: ModulatedParameter = from.call("get_parameter", name)
		if value != null and not _same_file(parameters[name], value):
			out.append({"method": "set_parameter", "do": [name, value], "undo": [name, parameters[name]]})
	var metas: Array[StringName] = from.get_meta_list()
	for name: StringName in target.get_meta_list():
		if name not in metas:
			metas.append(name)
	for name: StringName in metas:
		var value: Variant = from.get_meta(name) if from.has_meta(name) else null
		var old: Variant = target.get_meta(name) if target.has_meta(name) else null
		if typeof(value) != typeof(old) or value != old:
			out.append({"method": "set_meta", "do": [name, value], "undo": [name, old]})
	return out


# Whether old lives in a file of its own and the new value says the same: the link
# to the file is then kept.
static func _same_file(old: Variant, value: Variant) -> bool:
	if not old is Resource or not value is Resource:
		return false
	var path: String = old.resource_path
	return not path.is_empty() and not "::" in path and describe(old) == describe(value)


## A text of everything in a sound, to see whether it was changed.
static func describe(resource: Resource) -> String:
	return var_to_str(_plain(resource, []))


static func _plain(value: Variant, above: Array) -> Variant:
	if value is Array:
		return (value as Array).map(func(item: Variant) -> Variant: return _plain(item, above))
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		return keys.map(func(key: Variant) -> Variant: return [key, _plain(value[key], above)])
	if not value is Resource:
		return value
	var resource := value as Resource
	if resource in above or resource is Script:
		return resource.resource_path
	var out: Array = [resource.get_class()]
	var inside := above + [resource]
	for info: Dictionary in resource.get_property_list():
		var name: String = info.name
		if info.usage & PROPERTY_USAGE_STORAGE and name not in ["script", "resource_path", "resource_local_to_scene",
				"resource_scene_unique_id"] and not name.begins_with("metadata/"):
			out.append([name, _plain(resource.get(name), inside)])
	var metas := Array(resource.get_meta_list())
	metas.sort()
	for name: StringName in metas:
		out.append([name, _plain(resource.get_meta(name), inside)])
	return out
