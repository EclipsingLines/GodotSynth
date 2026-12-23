@icon("res://addons/godot_synth/icons/synth_player.svg")
class_name SynthSfxPlayer
extends Node
## Plays sound effects from [SynthSfxRecipe]s, a little different every time.
##
## [codeblock]
## $SynthSfxPlayer.play("coin")
## [/codeblock]
## A name is looked up in [member recipes], then among the ready-made ones (see
## [method get_builtin_names]). The players and voices of [member recipes] are
## made when the node enters the scene, those of a ready-made recipe at its first
## shot (see [member prepare_builtins_on_ready]). One node is enough for a game.
## The sounds have no position.
## [br][br]
## While the tree is paused a node with the default process mode plays nothing:
## give one for menu sounds [constant Node.PROCESS_MODE_ALWAYS].

## The ready-made recipes, saved in [code]sfx/recipes/[/code]. Duplicate one to
## change it.
const BUILTIN: Array[String] = [
	"coin", "jump", "laser", "hit", "explosion", "footstep_grass", "footstep_stone", "footstep_wood",
	"menu_move", "menu_accept", "menu_cancel", "powerup", "switch",
]
## How many recipes that are not listed by name keep their players.
const MAX_UNLISTED: int = 16
const _DIR := "res://addons/godot_synth/sfx/recipes/"
const Output = preload("res://addons/godot_synth/sfx/sfx_output.gd")

## Your own recipes by name. A name here wins over a ready-made one.
@export var recipes: Dictionary[String, SynthSfxRecipe] = {}
## Also offer the ready-made recipes by name.
@export var use_builtin_recipes: bool = true
## Make the players of all ready-made recipes when the node enters the scene,
## instead of each at its first shot. That costs memory and start-up time, for
## every node, and saves a few milliseconds once per recipe.
@export var prepare_builtins_on_ready: bool = false
## How much shots differ, when [method play] does not say: 0 not at all, 1 as the
## recipe allows.
@export_range(0.0, 1.0, 0.01) var variation: float = 1.0
## Volume in dB of everything this node plays.
@export_range(-60.0, 12.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = value
		_apply_output()
## The audio bus.
@export var bus: StringName = &"Master":
	set(value):
		bus = value
		_apply_output()

# Recipe instance id -> {recipe, outputs, engines and configurations (one per part
# that has one), polyphony, shots: Array of contexts arrays, last: seconds}.
var _banks: Dictionary = {}
var _builtin: Dictionary = {} # name -> SynthSfxRecipe
var _rng := RandomNumberGenerator.new()
var _last_seed: int = -1
var _dropped: int = 0
# Parts released before they had started: {output, context, frame}. A note-off
# before the note-on does nothing, so it is sent again once the part has begun.
var _late_releases: Array[Dictionary] = []


func _init() -> void:
	_rng.randomize()


func _ready() -> void:
	set_process(false)
	for name: String in recipes:
		if recipes[name] != null:
			prepare(recipes[name])
	if use_builtin_recipes and prepare_builtins_on_ready:
		for name: String in BUILTIN:
			if not recipes.has(name):
				prepare(get_recipe(name))


## The names of the ready-made recipes.
static func get_builtin_names() -> PackedStringArray:
	return PackedStringArray(BUILTIN)


## The recipe [method play] would use for [param name], or [code]null[/code].
func get_recipe(name: String) -> SynthSfxRecipe:
	if recipes.has(name):
		return recipes[name]
	if not use_builtin_recipes or name not in BUILTIN:
		return null
	if not _builtin.has(name):
		_builtin[name] = load(_DIR + name + ".tres")
	return _builtin[name]


## Makes the players and voices of [param recipe] now, rather than at its first
## shot. Of recipes that are neither in [member recipes] nor ready-made, such as
## generated ones, only the [constant MAX_UNLISTED] last played are kept ready.
## Call it again after editing a configuration that the recipe already had:
## the voices keep a copy. Another configuration or layer, or a raised
## [member SynthSfxRecipe.max_shots], is noticed by itself.
func prepare(recipe: SynthSfxRecipe) -> void:
	if recipe == null:
		return
	_forget(recipe.get_instance_id())
	for problem: String in recipe.get_problems():
		push_warning("SynthSfxPlayer: %s: %s" % [_name_of(recipe), problem])
	var outputs: Array[Output] = []
	var configurations := _configurations_of(recipe)
	# For roll() to read the parameters from, so that a shot builds no engine.
	var engines: Array = []
	var polyphony := _polyphony_of(recipe)
	for configuration: SynthConfiguration in configurations:
		engines.append(configuration.create_engine())
		outputs.append(Output.new(self, configuration, polyphony))
		outputs.back().set_output(bus, volume_db)
	_banks[recipe.get_instance_id()] = {"recipe": recipe, "outputs": outputs, "engines": engines, "configurations": configurations,
			"polyphony": polyphony, "shots": [], "last": -INF, "used": Time.get_ticks_usec() / 1.0e6}
	_trim(recipe)


## Plays a recipe, given itself or its name. [param options]:
## [br]- [code]volume_db[/code]: on top of the recipe's level.
## [br]- [code]pitch[/code]: semitones up or down.
## [br]- [code]variation[/code]: 0..1, instead of [member variation].
## [br]- [code]seed[/code]: the same seed and options give the same sound. Without
## one, every shot takes a new seed.
## [br][br]
## Returns the seed of the shot, or -1 if nothing was played: an unknown name, a
## node outside the tree or one that cannot process (a paused tree), a shot within [member SynthSfxRecipe.min_interval] of the
## last one, one more than [member SynthSfxRecipe.max_shots] before the first of them
## has started, or one that no longer fits the mixer's queue.
func play(recipe_or_name: Variant, options: Dictionary = {}) -> int:
	var recipe := _resolve(recipe_or_name)
	if recipe == null:
		return -1
	if not is_inside_tree():
		push_warning("SynthSfxPlayer: play() needs the node to be in the scene tree.")
		return -1
	# A paused player would keep the shot, and all of them would sound at once
	# when the tree goes on.
	if not can_process():
		return -1
	var chosen := SynthSfxRecipe.read_options(options)
	var id := recipe.get_instance_id()
	# Made at the first shot, and again for another configuration or layer since,
	# or for more shots at once than there are voices for.
	if not _banks.has(id) or _banks[id].configurations != _configurations_of(recipe) or _banks[id].polyphony < _polyphony_of(recipe):
		prepare(recipe)
	var bank: Dictionary = _banks[id]
	var time := Time.get_ticks_usec() / 1.0e6
	if time - bank.last < recipe.min_interval:
		return -1
	var shot_seed: int = chosen.get("seed", -1)
	if not chosen.has("seed"):
		shot_seed = _rng.randi() & 0x7fffffff
		if shot_seed == _last_seed:
			shot_seed ^= 1
		_last_seed = shot_seed
	var shot := recipe.roll(shot_seed, chosen.get("variation", variation), chosen.get("pitch", 0.0), chosen.get("volume_db", 0.0), bank.engines)
	var outputs: Array = bank.outputs
	if shot.is_empty():
		return -1
	# The mixer's queue has a fixed size: what does not fit is left out quietly.
	for i in shot.size():
		if not outputs[i].has_room(shot[i].controls.size()):
			return -1
	_drop_ended(bank)
	while bank.shots.size() >= maxi(recipe.max_shots, 1):
		# A shot the mixer has not started yet cannot give way: releasing it would
		# free nothing, and a burst in one frame would fill the queue with releases.
		if bank.shots[0].starts[0] >= outputs[0].now():
			return -1
		_release(bank, bank.shots.pop_front())
		_dropped += 1
	var contexts: Array = []
	var starts: Array[int] = []
	var rate := AudioServer.get_mix_rate()
	# With the mixer held, "now" is the first frame of its next block: the note is
	# not late, and the parts of a shot start together.
	AudioServer.lock()
	for i in shot.size():
		var part: Dictionary = shot[i]
		var on: int = outputs[i].now() + roundi(part.delay * rate)
		starts.append(on)
		contexts.append(outputs[i].start(part.note, part.velocity, on, on + roundi(part.length * rate), part.controls))
	AudioServer.unlock()
	if contexts.all(func(context: Variant) -> bool: return context == null):
		return -1
	bank.shots.append({"contexts": contexts, "starts": starts})
	bank.last = time
	bank.used = time
	return shot_seed


## Frees the players of recipes that are in neither [member recipes] nor the
## ready-made ones, such as generated ones no longer needed.
func forget_unused() -> void:
	for id: int in _unlisted():
		_forget(id)


func _unlisted() -> Array:
	var kept: Array = recipes.values() + _builtin.values()
	return _banks.keys().filter(func(id: int) -> bool: return _banks[id].recipe not in kept)


# The configuration of each part that has one, in the order roll() gives them.
static func _configurations_of(recipe: SynthSfxRecipe) -> Array:
	var out: Array = []
	for part: SynthSfxRecipe in recipe.parts():
		if part.configuration != null:
			out.append(part.configuration)
	return out


# Twice the shots: a released one still sounds while its successor starts.
static func _polyphony_of(recipe: SynthSfxRecipe) -> int:
	return clampi(recipe.max_shots * 2 + 2, 4, 32)


# A game may play a new recipe every time: the longest unused make room.
func _trim(newest: SynthSfxRecipe) -> void:
	var others := _unlisted()
	others.erase(newest.get_instance_id())
	if newest in recipes.values() or newest in _builtin.values() or others.size() < MAX_UNLISTED:
		return
	others.sort_custom(func(a: int, b: int) -> bool: return _banks[a].used < _banks[b].used)
	for i in others.size() - MAX_UNLISTED + 1:
		_forget(others[i])


## Releases every shot that sounds.
func stop_all() -> void:
	for bank: Dictionary in _banks.values():
		for shot: Dictionary in bank.shots:
			_release(bank, shot)
		bank.shots.clear()


## How many shots of [param recipe_or_name] are sounding (released ones that ring
## out are not counted).
func get_active_shot_count(recipe_or_name: Variant) -> int:
	var recipe := _resolve(recipe_or_name)
	if recipe == null or not _banks.has(recipe.get_instance_id()):
		return 0
	_drop_ended(_banks[recipe.get_instance_id()])
	return _banks[recipe.get_instance_id()].shots.size()


## How many shots have been released early to make room for newer ones.
func get_dropped_shot_count() -> int:
	return _dropped


func _resolve(recipe_or_name: Variant) -> SynthSfxRecipe:
	if recipe_or_name is SynthSfxRecipe:
		return recipe_or_name
	if recipe_or_name is String or recipe_or_name is StringName:
		var found := get_recipe(String(recipe_or_name))
		if found == null and recipes.has(String(recipe_or_name)):
			push_warning("SynthSfxPlayer: '%s' in recipes is empty, so nothing is played." % recipe_or_name)
		elif found == null:
			var names: Array = recipes.keys()
			if use_builtin_recipes:
				names.append_array(BUILTIN.filter(func(name: String) -> bool: return not recipes.has(name)))
			push_warning("SynthSfxPlayer: there is no recipe '%s'. Recipes: %s." % [recipe_or_name, ", ".join(names)])
		return found
	push_warning("SynthSfxPlayer: play() takes a recipe or its name, not %s." % type_string(typeof(recipe_or_name)))
	return null


func _drop_ended(bank: Dictionary) -> void:
	var sounding: Array = []
	for shot: Dictionary in bank.shots:
		if shot.contexts.any(func(c: Variant) -> bool: return c != null and not c.is_note_finished() and not c.is_note_released()):
			sounding.append(shot)
	bank.shots = sounding


func _release(bank: Dictionary, shot: Dictionary) -> void:
	for i in shot.contexts.size():
		var context: SynthNoteContext = shot.contexts[i]
		if context == null:
			continue
		var output: Output = bank.outputs[i]
		output.release(context)
		if shot.starts[i] >= output.now():
			_late_releases.append({"output": output, "context": context, "frame": shot.starts[i]})
			set_process(true)


func _process(_delta: float) -> void:
	for i in range(_late_releases.size() - 1, -1, -1):
		var late := _late_releases[i]
		var output: Output = late.output
		if output.now() > late.frame:
			output.release(late.context)
			_late_releases.remove_at(i)
	set_process(not _late_releases.is_empty())


func _forget(id: int) -> void:
	if not _banks.has(id):
		return
	var outputs: Array = _banks[id].outputs
	_late_releases = _late_releases.filter(func(late: Dictionary) -> bool: return late.output not in outputs)
	for output: Output in outputs:
		output.free_player()
	_banks.erase(id)


func _apply_output() -> void:
	for bank: Dictionary in _banks.values():
		for output: Output in bank.outputs:
			output.set_output(bus, volume_db)


func _name_of(recipe: SynthSfxRecipe) -> String:
	for name: String in recipes:
		if recipes[name] == recipe:
			return name
	return recipe.resource_path.get_file() if not recipe.resource_path.is_empty() else "recipe"
