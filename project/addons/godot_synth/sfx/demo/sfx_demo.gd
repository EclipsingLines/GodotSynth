extends Control
## Every ready-made sound effect on a button, and a generator.
##
## Click a recipe to play it (click again: it is never quite the same). The
## generator makes a new recipe of a category from a seed, "Mutate" makes a
## neighbour of the last one, and "Save" writes it to user:// as a .tres that
## [SynthSfxPlayer] and the inspector can use.

const _SHORTCUTS := "1234567890"

var player: SynthSfxPlayer
var generated: SynthSfxRecipe
var saved_path: String = ""

var _category: OptionButton
var _seed: SpinBox
var _status: Label
var _variation_label: Label
var _mutations: int = 0


func _ready() -> void:
	player = SynthSfxPlayer.new()
	add_child(player)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	add_child(margin)
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", 12)
	margin.add_child(page)

	page.add_child(_heading("Sound effects (keys 1-0 play the first ten)"))
	var grid := GridContainer.new()
	grid.columns = 4
	page.add_child(grid)
	for i in SynthSfxPlayer.BUILTIN.size():
		var name := SynthSfxPlayer.BUILTIN[i]
		var button := _button(name.capitalize(), _play.bind(name))
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(button)

	var row := HBoxContainer.new()
	page.add_child(row)
	_variation_label = Label.new()
	row.add_child(_variation_label)
	var slider := HSlider.new()
	slider.max_value = 1.0
	slider.step = 0.05
	slider.value = player.variation
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.value_changed.connect(_set_variation)
	row.add_child(slider)
	_set_variation(player.variation)

	page.add_child(_heading("Generator"))
	row = HBoxContainer.new()
	page.add_child(row)
	_category = OptionButton.new()
	for category: String in SynthSfxGenerator.get_categories():
		_category.add_item(category)
	row.add_child(_category)
	_seed = SpinBox.new()
	_seed.prefix = "Seed"
	_seed.max_value = 999999
	_seed.rounded = true
	row.add_child(_seed)
	row.add_child(_button("Generate", _generate))
	row.add_child(_button("New seed", _new_seed))
	row = HBoxContainer.new()
	page.add_child(row)
	row.add_child(_button("Play again", _replay))
	row.add_child(_button("Mutate", _mutate))
	row.add_child(_button("Save .tres", _save))
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	page.add_child(_status)


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	var index := _SHORTCUTS.find(char(key.unicode)) if key.unicode > 0 else -1
	if index >= 0 and index < SynthSfxPlayer.BUILTIN.size():
		_play(SynthSfxPlayer.BUILTIN[index])


func _heading(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 20)
	return label


func _button(text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(120.0, 40.0)
	button.pressed.connect(action)
	return button


func _set_variation(value: float) -> void:
	player.variation = value
	_variation_label.text = "Variation %d%%" % roundi(value * 100.0)


func _play(name: String) -> void:
	var used := player.play(name)
	if used >= 0:
		_status.text = "%s, shot seed %d" % [name, used]


func _generate() -> void:
	_use(SynthSfxGenerator.make(_category.get_item_text(_category.selected), int(_seed.value)))
	_mutations = 0


func _new_seed() -> void:
	_seed.value = randi_range(0, int(_seed.max_value))
	_generate()


func _mutate() -> void:
	if generated == null:
		_generate()
		return
	_mutations += 1
	_use(SynthSfxGenerator.mutate(generated, 0.3, int(_seed.value) * 1000 + _mutations))


func _use(recipe: SynthSfxRecipe) -> void:
	generated = recipe
	saved_path = ""
	# Only the newest generated sound needs players.
	player.recipes.clear()
	player.forget_unused()
	player.recipes["generated"] = generated
	_replay()


func _replay() -> void:
	if generated != null:
		player.play(generated)
		_status.text = generated.resource_name if not generated.resource_name.is_empty() else "variant %d" % _mutations


func _save() -> void:
	if generated == null:
		_status.text = "Generate a sound first."
		return
	var path := "user://sfx_%s_%d_%d.tres" % [_category.get_item_text(_category.selected), int(_seed.value), _mutations]
	var error := ResourceSaver.save(generated, path)
	saved_path = path if error == OK else ""
	_status.text = "Saved %s" % ProjectSettings.globalize_path(path) if error == OK else "Could not save: %s" % error_string(error)
