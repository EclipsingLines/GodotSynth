@tool
extends RefCounted
## Makes the cells of one grid on a worker thread, one after the other. Everything it
## is given is its own copy. Finished cells are picked up by take().

const _Walk := preload("variation_walk.gd")
const _Thumbnail := preload("../thumbnails/sound_thumbnail.gd")
const _RECIPE_RATE := 16000

var middle: Resource
var other: Resource # For a mix: the middle becomes a child of the two.
var cells: Array[int] = [] # Grid positions to fill.
var amount := 0.25
var batch_seed := 0
var locks := PackedStringArray()
var size := Vector2i(176, 88)
var cancelled := false

var _done: Array[Array] = []
var _mutex := Mutex.new()


func run() -> void:
	if other != null:
		middle = SynthSoundMutator.cross(middle as SynthConfiguration, other as SynthConfiguration,
				batch_seed, locks)
		_put(4, _Walk.copy(middle))
	for cell: int in cells:
		if cancelled:
			return
		if cell == 4:
			if other == null:
				_put(4, _Walk.copy(middle))
			continue
		_put(cell, _relative(cell))


## The cells finished since the last call: [position, sound, image].
func take() -> Array[Array]:
	_mutex.lock()
	var out := _done
	_done = []
	_mutex.unlock()
	return out


func _relative(cell: int) -> Resource:
	var cell_seed := batch_seed * 9 + cell
	if middle is SynthSfxRecipe:
		var out := SynthSfxGenerator.mutate(middle as SynthSfxRecipe, amount, cell_seed)
		for meta: StringName in middle.get_meta_list():
			out.set_meta(meta, middle.get_meta(meta))
		if amount > 0.0:
			out.set_meta("synth_variation", {"seed": cell_seed, "amount": amount})
		return out
	return SynthSoundMutator.mutate(middle as SynthConfiguration, amount, cell_seed, locks)


func _put(cell: int, sound: Resource) -> void:
	var image := draw(sound, size)
	_mutex.lock()
	_done.append([cell, sound, image])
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
