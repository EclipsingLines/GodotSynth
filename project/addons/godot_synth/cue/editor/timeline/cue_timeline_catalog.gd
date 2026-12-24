extends "res://addons/godot_synth/cue/cue_catalog.gd"
## A catalog whose configurations are made beforehand, on the main thread: making one loads saved
## patches and creates a node, which a render on a worker thread must not do.
##
## [member cancelled] also makes a running render finish soon: every instrument then counts as
## silent, so no more notes are made.

var cancelled: bool = false

var _to_make: int = 0

var _ready_made: Dictionary = {}   # name -> Array of SynthConfiguration or null
var _why: Dictionary = {}          # name -> last_error of a configuration that could not be made


## Call on the main thread. `scan` is CueScan.instruments() of the cue: one configuration per
## player, as the renderer asks for them.
func prepare(base: CueCatalog, scan: Dictionary) -> void:
	_inst = base._inst.duplicate(true)
	_completed = base._completed.duplicate()
	warnings = base.warnings.duplicate()
	for group: Variant in scan:
		for name: String in scan[group]:
			if not has_instrument(name) or super.is_silent(name):
				continue
			var made: SynthConfiguration = super.create_configuration(name)
			if made == null:
				_why[name] = last_error
			(_ready_made.get_or_add(name, []) as Array).append(made)
			_to_make += 1


func is_silent(name: String) -> bool:
	# Not before the players are made: a mixer without any cannot render.
	return (cancelled and _to_make == 0) or super.is_silent(name)


func create_configuration(name: String) -> SynthConfiguration:
	var made: Array = _ready_made.get(name, [])
	last_error = String(_why.get(name, ""))
	if made.is_empty():
		last_error = name + ": no configuration was made"
		return null
	_to_make -= 1
	return made.pop_back()
