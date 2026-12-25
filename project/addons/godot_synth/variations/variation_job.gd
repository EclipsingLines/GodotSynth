@tool
extends RefCounted
## Makes the cells of one grid on a worker thread, one after the other. Everything it
## is given is its own copy. Finished cells are picked up by take().

const _Walk := preload("variation_walk.gd")
const _Thumbnail := preload("../thumbnails/sound_thumbnail.gd")
const _RECIPE_RATE := 16000
# As in SynthSoundMutator: what a game plays at.
const _LEVEL_RATES: Array[int] = [44100, 48000]
const _RECIPE_TRIES := 4

var middle: Resource
var other: Resource # For a mix: the middle becomes a child of the two.
var cells: Array[int] = [] # Grid positions to fill.
var amount := 0.25
var batch_seed := 0
var locks := PackedStringArray()
var size := Vector2i(176, 88)
var cancelled := false
var returned := false # run() is over, finished or cancelled.

var _done: Array[Array] = []
var _mutex := Mutex.new()


func run() -> void:
	_make()
	returned = true


func _make() -> void:
	if other != null:
		middle = SynthSoundMutator.cross(middle as SynthConfiguration, other as SynthConfiguration,
				batch_seed, locks)
		_put(4, _Walk.copy(middle), middle.get_meta("synth_variation", {}).get("seed") != batch_seed)
	for cell: int in cells:
		if cancelled:
			return
		if cell == 4:
			if other == null:
				_put(4, _Walk.copy(middle))
			continue
		var cell_seed := batch_seed * 9 + cell
		var out := _relative(cell_seed)
		# A sound for which nothing usable was found is a plain copy.
		_put(cell, out, out.get_meta("synth_variation", {}).get("seed") != cell_seed)


## The cells finished since the last call: [position, sound, image, plain copy].
func take() -> Array[Array]:
	_mutex.lock()
	var out := _done
	_done = []
	_mutex.unlock()
	return out


func _relative(cell_seed: int) -> Resource:
	if middle is SynthSfxRecipe:
		return relative_recipe(middle as SynthSfxRecipe, amount, cell_seed)
	return SynthSoundMutator.mutate(middle as SynthConfiguration, amount, cell_seed, locks)


## A variant of SynthSfxGenerator, turned to the loudness of the recipe it comes from
## (the generator has a level of its own). A plain copy if none can be.
static func relative_recipe(source: SynthSfxRecipe, by: float, cell_seed: int) -> SynthSfxRecipe:
	var references: Array[Dictionary] = []
	for rate: int in _LEVEL_RATES:
		references.append(_recipe_levels(source, rate))
	for attempt in _RECIPE_TRIES:
		var out := SynthSfxGenerator.mutate(source, by, cell_seed + attempt * 100003)
		if _level_recipe(out, references):
			for meta: StringName in source.get_meta_list():
				out.set_meta(meta, source.get_meta(meta))
			out.set_meta("synth_variation", {"seed": cell_seed, "amount": by})
			return out
	return _Walk.copy(source) as SynthSfxRecipe


# {level, peak} of the plain shot in dB, as SynthSoundMutator.measure(), or {}.
static func _recipe_levels(recipe: SynthSfxRecipe, rate: int) -> Dictionary:
	var frames := recipe.render(1, {"variation": 0.0}, rate)
	var window := rate / 20
	var peak := 0.0
	var sum := 0.0
	var loudest := 0.0
	var powers := PackedFloat32Array()
	powers.resize(frames.size())
	for i in frames.size():
		if not frames[i].is_finite():
			return {}
		peak = maxf(peak, maxf(absf(frames[i].x), absf(frames[i].y)))
		powers[i] = 0.5 * frames[i].length_squared()
		sum += powers[i]
		if i >= window:
			sum -= powers[i - window]
		loudest = maxf(loudest, sum / window)
	if peak <= 0.0:
		return {}
	return {"level": linear_to_db(maxf(sqrt(loudest), 1.0e-9)), "peak": linear_to_db(peak)}


static func _level_recipe(recipe: SynthSfxRecipe, references: Array[Dictionary]) -> bool:
	var reference := references[0]
	if reference.is_empty():
		return false
	for pass_number in 3:
		var levels := _recipe_levels(recipe, _LEVEL_RATES[0])
		if levels.is_empty():
			return false
		var off: float = reference.level - levels.level
		var ceiling := clampf(reference.peak, -0.2, -0.1)
		if absf(off) <= 1.0 and levels.peak <= ceiling:
			var high := _recipe_levels(recipe, _LEVEL_RATES[1])
			return not high.is_empty() and absf(high.level - references[1].level) <= 2.0 \
					and high.peak <= -0.1
		var gain := minf(off, ceiling - levels.peak)
		for part: SynthSfxRecipe in recipe.parts():
			var wanted := part.volume_db + gain
			part.volume_db = clampf(snappedf(wanted, 0.1), -60.0, 0.0)
			# A part at full volume gets louder by the headroom of its sound.
			if wanted > 0.0 and part.configuration != null:
				part.configuration.headroom_db = maxf(part.configuration.headroom_db - wanted, 0.0)
	return false


func _put(cell: int, sound: Resource, same: bool = false) -> void:
	var image := draw(sound, size)
	_mutex.lock()
	_done.append([cell, sound, image, same])
	_mutex.unlock()


static func draw(sound: Resource, image_size: Vector2i) -> Image:
	if sound is SynthSfxRecipe:
		var frames := (sound as SynthSfxRecipe).render(1, {"variation": 0.0}, _RECIPE_RATE)
		var samples := PackedFloat32Array()
		samples.resize(frames.size())
		for i in frames.size():
			samples[i] = frames[i].x
		return _Thumbnail.draw(samples, image_size)
	return _Thumbnail.make(sound as SynthConfiguration, image_size)
