@tool
extends VBoxContainer
## The grid of the Variations window: a sound in the middle, eight relatives around
## it. No editor classes, so that it can be tested headless; the window around it
## does what needs the editor.

signal use_requested(sound: Resource)
signal save_requested(sound: Resource)

const _Walk := preload("variation_walk.gd")
const _Job := preload("variation_job.gd")
const _SoundPlayer := preload("../browser/sound_player.gd")
const _MIDDLE := 4
const _CELL_SIZE := Vector2i(176, 88)
const _HISTORY := 30
const _LOCK_TIPS := {
	"pitch": "The note, pitch movement, tuned effects and layer tuning stay as they are.",
	"tone": "Waveforms and the engine's settings stay as they are.",
	"envelope": "Every envelope's attack, decay, sustain and release stay, on pitch and effects too.",
	"effects": "Filters, echoes and the other effects stay as they are.",
	"modulation": "Every LFO, ramp and other source that is no envelope, and how strongly it moves things, stays.",
}

var amount_slider := HSlider.new()
var lock_boxes: Dictionary[String, CheckBox] = {}
var new_button := Button.new()
var middle_button := Button.new()
var mix_button := Button.new()
var back_button := Button.new()
var use_button := Button.new()
var save_button := Button.new()
var status := Label.new()
var buttons: Array[Button] = []

var _sounds: Array[Resource] = []
var _images: Array[Image] = []
var _same: Array[bool] = [] # A plain copy of the middle.
var _history: Array[Dictionary] = []
var _heard: Array[int] = [] # The last two cells heard, for Mix.
var _selected := _MIDDLE
var _seed := 0
var _last_seed := 0 # The highest used: Back does not lead to old ones again.
var _batch_amount := 0.25
var _batch_locks := PackedStringArray()
var _job: _Job
var _task := -1
var _retired: Array[int] = [] # Tasks of cancelled jobs, to be waited for.
var _retired_jobs: Array[_Job] = []
var _player := _SoundPlayer.new()
var _use_refusal := ""


func _init() -> void:
	name = "Variations"
	_sounds.resize(9)
	_images.resize(9)
	_same.resize(9)
	var top := HBoxContainer.new()
	var label := Label.new()
	label.text = "How different"
	amount_slider.min_value = 0.05
	amount_slider.max_value = 1.0
	amount_slider.step = 0.05
	amount_slider.value = 0.25
	amount_slider.custom_minimum_size.x = 160
	amount_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	amount_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	amount_slider.tooltip_text = "Left: close relatives. Right: quite something else. Takes effect with the next eight."
	top.add_child(label)
	top.add_child(amount_slider)
	add_child(top)
	var lock_row := HBoxContainer.new()
	var keep := Label.new()
	keep.text = "Keep:"
	lock_row.add_child(keep)
	for lock: String in SynthSoundMutator.LOCKS:
		var box := CheckBox.new()
		box.text = lock.capitalize()
		box.tooltip_text = _LOCK_TIPS[lock]
		lock_boxes[lock] = box
		lock_row.add_child(box)
	add_child(lock_row)
	var grid := GridContainer.new()
	grid.columns = 3
	for i in 9:
		var button := Button.new()
		button.custom_minimum_size = Vector2(_CELL_SIZE) + Vector2(16, 40)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.size_flags_vertical = Control.SIZE_EXPAND_FILL
		button.toggle_mode = true
		button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		button.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		button.expand_icon = true
		button.pressed.connect(hear.bind(i))
		button.gui_input.connect(_on_cell_input.bind(i))
		buttons.append(button)
		grid.add_child(button)
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(grid)
	_add_row([[new_button, "New eight", "Eight other relatives of the middle.", new_eight],
			[middle_button, "Make this the middle", "Eight relatives of the chosen one. Double click does the same.", make_selected_middle],
			[mix_button, "Mix the last two", "A child of the two sounds heard last goes into the middle.", mix],
			[back_button, "Back", "The grid before.", back]])
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.x = 200
	add_child(status)
	_add_row([[use_button, "Use", "The sound you opened becomes the chosen one. Undo brings it back.",
			func() -> void: _emit_selected(use_requested)],
			[save_button, "Save as...", "Save the chosen one to a new file.",
			func() -> void: _emit_selected(save_requested)]])
	add_child(_player)


func _add_row(entries: Array) -> void:
	var row := HBoxContainer.new()
	for entry: Array in entries:
		var button: Button = entry[0]
		button.text = entry[1]
		button.tooltip_text = entry[2]
		button.pressed.connect(entry[3])
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(button)
	add_child(row)


## Puts a copy of sound (a SynthConfiguration or a SynthSfxRecipe) in the middle and
## makes eight relatives. use_refusal, if not empty, says why "Use" is off.
func open(sound: Resource, use_refusal: String = "") -> void:
	_cancel()
	_history.clear()
	_heard.clear()
	_sounds.fill(null)
	_images.fill(null)
	_same.fill(false)
	_use_refusal = use_refusal
	var config := sound as SynthConfiguration
	var recipe := sound as SynthSfxRecipe
	var playable := config != null and config.create_engine() != null \
			or recipe != null and recipe.configuration != null
	for lock: String in lock_boxes:
		lock_boxes[lock].disabled = recipe != null
		lock_boxes[lock].tooltip_text = "Locks are not offered for sound-effect recipes." \
				if recipe != null else _LOCK_TIPS[lock]
	if playable:
		_sounds[_MIDDLE] = _Walk.copy(sound)
	_selected = _MIDDLE
	_seed = randi() % 100000
	_last_seed = _seed
	_batch(null)
	status.text = use_refusal if playable else "This has no sound to vary."


func new_eight() -> void:
	if _sounds[_MIDDLE] == null:
		return
	_remember()
	_next_seed()
	_clear_around()
	_batch(null)


func make_selected_middle() -> void:
	make_middle(_selected)


func make_middle(cell: int) -> void:
	var sound := _sounds[cell]
	if sound == null or cell == _MIDDLE:
		return
	_remember()
	var image := _images[cell]
	_next_seed()
	_clear_around()
	_sounds[_MIDDLE] = sound
	_images[_MIDDLE] = image
	_same[_MIDDLE] = false
	_selected = _MIDDLE
	_heard.clear()
	_batch(null)


## The two sounds heard last, mixed, become the middle.
func mix() -> void:
	if not can_mix():
		return
	var a := _sounds[_heard[0]]
	var b := _sounds[_heard[1]]
	_remember()
	_next_seed()
	_sounds.fill(null)
	_images.fill(null)
	_selected = _MIDDLE
	_heard.clear()
	_batch(b, a)


func can_mix() -> bool:
	return _heard.size() == 2 and _sounds[_heard[0]] is SynthConfiguration and _sounds[_heard[1]] is SynthConfiguration


func back() -> void:
	if _history.is_empty():
		return
	_cancel()
	var state: Dictionary = _history.pop_back()
	_sounds.assign(state.sounds)
	_same.assign(state.same)
	_images.assign(state.images)
	_seed = state.seed
	_batch_amount = state.amount
	_batch_locks = state.locks
	_selected = _MIDDLE
	_heard.clear()
	_start(null) # Fills what was not finished when it was left.
	_refresh()


## Plays a cell and chooses it.
func hear(cell: int) -> void:
	_selected = cell
	if _sounds[cell] != null:
		_player.play(_sounds[cell])
		_heard.erase(cell)
		_heard.append(cell)
		if _heard.size() > 2:
			_heard.pop_front()
	_refresh()


func get_sound(cell: int) -> Resource:
	return _sounds[cell]


func get_image(cell: int) -> Image:
	return _images[cell]


func get_selected() -> int:
	return _selected


func get_history_size() -> int:
	return _history.size()


func is_busy() -> bool:
	return _task != -1


func stop() -> void:
	_player.stop()


func _on_cell_input(event: InputEvent, cell: int) -> void:
	var click := event as InputEventMouseButton
	if click != null and click.double_click and click.button_index == MOUSE_BUTTON_LEFT:
		make_middle.call_deferred(cell)


func _emit_selected(to: Signal) -> void:
	if _sounds[_selected] != null:
		to.emit(_sounds[_selected])


func _remember() -> void:
	_history.append({"sounds": _sounds.duplicate(), "images": _images.duplicate(), "same": _same.duplicate(),
			"seed": _seed,
			"amount": _batch_amount, "locks": _batch_locks})
	if _history.size() > _HISTORY:
		_history.pop_front()


func _next_seed() -> void:
	_last_seed += 1
	_seed = _last_seed


func _clear_around() -> void:
	for i in 9:
		if i != _MIDDLE:
			_sounds[i] = null
			_images[i] = null


# A batch with the slider and locks of now.
# For a mix the middle is made from "first" and other, and is empty until then.
func _batch(other: Resource, first: Resource = null) -> void:
	_cancel()
	_batch_amount = amount_slider.value
	_batch_locks = PackedStringArray()
	for lock: String in lock_boxes:
		if lock_boxes[lock].button_pressed and not lock_boxes[lock].disabled:
			_batch_locks.append(lock)
	_start(other, first)
	_refresh()


func _start(other: Resource, first: Resource = null) -> void:
	var middle := first if first != null else _sounds[_MIDDLE]
	if middle == null:
		return
	var job := _Job.new()
	for i: int in [4, 0, 1, 2, 3, 5, 6, 7, 8]:
		if _sounds[i] == null or i == _MIDDLE and _images[i] == null:
			job.cells.append(i)
	if job.cells.is_empty() and other == null:
		return
	job.middle = _Walk.copy(middle)
	job.other = _Walk.copy(other)
	job.amount = _batch_amount
	job.batch_seed = _seed
	job.locks = _batch_locks
	job.size = _CELL_SIZE
	_job = job
	_task = WorkerThreadPool.add_task(job.run, false, "Sound variations")


# The task ends after the cell it is making; nothing of it is shown any more.
func _cancel() -> void:
	if _task == -1:
		return
	_job.cancelled = true
	_retired.append(_task)
	_retired_jobs.append(_job)
	_task = -1
	_job = null


func _process(_delta: float) -> void:
	for i in range(_retired.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_retired[i]):
			WorkerThreadPool.wait_for_task_completion(_retired[i])
			_retired.remove_at(i)
			_retired_jobs.remove_at(i)
	if _task == -1:
		return
	var completed := WorkerThreadPool.is_task_completed(_task)
	var done := _job.take()
	for entry: Array in done:
		var cell: int = entry[0]
		_sounds[cell] = entry[1]
		_images[cell] = entry[2]
		_same[cell] = entry[3]
	if completed:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_job = null
	if completed or not done.is_empty():
		_refresh()


func _exit_tree() -> void:
	stop()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_cancel()
		for task: int in _retired:
			WorkerThreadPool.wait_for_task_completion(task)
		_retired.clear()


func _refresh() -> void:
	for i in 9:
		var button := buttons[i]
		var title := "Your sound" if _history.is_empty() else "Middle"
		if i != _MIDDLE:
			title = str(i + 1 if i < _MIDDLE else i)
		if _sounds[i] == null:
			title += " ..."
		elif _same[i] and i != _MIDDLE:
			title += " (same)"
		button.text = title
		button.tooltip_text = "Nothing usable was found here: this is the middle again." \
				if _same[i] and i != _MIDDLE else ""
		var image := _images[i]
		button.icon = ImageTexture.create_from_image(image) if image != null else null
		button.disabled = _sounds[i] == null
		button.set_pressed_no_signal(i == _selected)
	var chosen := _sounds[_selected] != null
	new_button.disabled = _sounds[_MIDDLE] == null
	middle_button.disabled = not chosen or _selected == _MIDDLE
	mix_button.disabled = not can_mix()
	back_button.disabled = _history.is_empty()
	use_button.disabled = not chosen or not _use_refusal.is_empty()
	save_button.disabled = not chosen
