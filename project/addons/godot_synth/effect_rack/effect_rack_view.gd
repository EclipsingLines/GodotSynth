@tool
extends VBoxContainer
# The rack: one card for each effect of an EffectChain, in signal order.
# Every change goes through "commit", so that the editor can undo it.

const Model := preload("effect_rack_model.gd")
const Card := preload("effect_rack_card.gd")

# The inspector's "Open in inspector".
signal open_requested(resource: Resource)

# func(action: String, object: Object, property: String, value: Variant, previous: Variant)
var commit: Callable = func(_action: String, object: Object, property: String, value: Variant,
		_previous: Variant) -> void:
	object.set(property, value)

var chain: EffectChain
var editor_scale: float
var read_only := false:
	set(value):
		if read_only != value:
			read_only = value
			_shown = []
			refresh()
var cards: Array[Card] = []
var add_button := MenuButton.new()

var _list := VBoxContainer.new()
var _empty := Label.new()
var _shown: Array = []
var _types: PackedStringArray = []


func _init(p_chain: EffectChain, p_scale: float = 1.0) -> void:
	chain = p_chain
	editor_scale = p_scale
	add_child(_list)
	_empty.text = "No effects."
	add_child(_empty)
	add_button.text = "Add effect"
	add_button.flat = false
	add_button.focus_mode = Control.FOCUS_ALL
	add_child(add_button)
	_fill_palette()
	refresh()


func _fill_palette() -> void:
	var popup := add_button.get_popup()
	var palette := Model.palette()
	for group: String in palette:
		popup.add_separator(group)
		for type: String in palette[group]:
			popup.add_item(Model.title(type), _types.size())
			if type == "Reverb":
				var item := popup.item_count - 1
				popup.set_item_text(item, "Reverb (for the master chain)")
				popup.set_item_tooltip(item, "Expensive: put it on master_effect_chain, where all voices share it.")
			_types.append(type)
	popup.id_pressed.connect(func(id: int) -> void: add_effect(_types[id]))


func add_effect(type: String) -> void:
	var effect := Model.create(type)
	if effect != null:
		_assign("Add " + Model.title(type), Model.added(chain.get_effects(), effect))


func remove(index: int) -> void:
	_assign("Remove effect", Model.removed(chain.get_effects(), index))


func move(from: int, to: int) -> void:
	if from == to or to < 0 or to >= chain.get_effects().size():
		return
	var focus := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	var held := focus != null and from < cards.size() \
			and focus in [cards[from].up_button, cards[from].down_button, cards[from].menu]
	_assign("Move effect", Model.moved(chain.get_effects(), from, to))
	# The cards are new: the keyboard stays with the effect that moved.
	if held:
		var button: Button = cards[to].up_button if to < from else cards[to].down_button
		if button.disabled:
			button = cards[to].down_button if to < from else cards[to].up_button
		if not button.visible:
			button = cards[to].menu
		button.grab_focus()


func duplicate_effect(index: int) -> void:
	_assign("Duplicate effect", Model.duplicated(chain.get_effects(), index))


func reset_effect(index: int) -> void:
	_assign("Reset effect", Model.reset_to_defaults(chain.get_effects(), index))


func _assign(action: String, effects: Array[SynthAudioEffect]) -> void:
	if read_only:
		return
	change(action, chain, "effects", effects, chain.get_effects())


func change(action: String, object: Object, property: String, value: Variant, previous: Variant) -> void:
	if read_only:
		return
	commit.call(action, object, property, value, previous)
	refresh()


# Builds the cards again when the effects changed, else only shows the new values.
func refresh() -> void:
	if chain == null:
		return
	var effects := chain.get_effects()
	var shape: Array = []
	for effect: Variant in effects:
		shape.append(0 if effect == null else effect.get_instance_id())
		if effect != null:
			for row: Dictionary in Model.rows(effect):
				var source: ModulationSource = row.parameter.source
				shape.append([row.parameter.get_instance_id(), 0 if source == null else source.get_instance_id(),
						row.bounds])
	add_button.disabled = read_only
	_empty.visible = effects.is_empty()
	if shape == _shown and cards.size() == effects.size():
		for card: Card in cards:
			card.update()
		return
	_shown = shape
	for card: Card in cards:
		_list.remove_child(card)
		card.queue_free()
	cards.clear()
	for i in effects.size():
		var card := Card.new(self, effects[i], i)
		cards.append(card)
		_list.add_child(card)
