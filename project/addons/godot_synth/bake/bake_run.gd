@tool
extends RefCounted
# One saved SynthBake, for "Bake synth sounds" and bake_all.gd.

const Bake := preload("res://addons/godot_synth/bake/synth_bake.gd")

enum Result { CURRENT, BAKED, STALE, FAILED }


# {result, line}. With check nothing is written.
static func one(path: String, check: bool, force: bool) -> Dictionary:
	var bake := load(path) as Bake
	if bake == null:
		return {"result": Result.FAILED, "line": "%s: not a SynthBake, or it cannot be loaded" % path}
	var state := bake.get_bake_state()
	if state == "current" and not force:
		return {"result": Result.CURRENT, "line": "%s: up to date" % path}
	if check:
		var why: String = {"never": "never baked", "stale": "the sound or its settings have changed", "missing": "files are missing", "current": "up to date"}[state]
		# A source that is gone or broken would never bake: say that, not "stale".
		var problem := bake.begin_bake()
		if problem != OK:
			return {"result": Result.FAILED, "line": "%s: %s" % [path, bake.last_message]}
		return {"result": Result.CURRENT if state == "current" else Result.STALE, "line": "%s: %s" % [path, why]}
	if bake.bake() != OK:
		return {"result": Result.FAILED, "line": "%s: %s" % [path, bake.last_message]}
	return {"result": Result.BAKED, "line": "%s: %s" % [path, bake.last_message.replace("\n", " ")]}
