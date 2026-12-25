@tool
extends VBoxContainer
# The Modulation section of a sound: one row for each parameter with a source, grouped as
# the signal goes, and a button that adds one. Every change goes through "commit", so that
# the editor can undo it. Nothing is kept in the sound.

const Model := preload("modulation_view_model.gd")
const RackModel := preload("../effect_rack/effect_rack_model.gd")
const Row := preload("modulation_view_row.gd")
const DRAG_TYPE := "synth_modulation_source"

# The inspector's "Open in inspector".
signal open_requested(resource: Resource)

# Folded for the rest of the session, for every sound.
static var folded := false

# func(action: String, changes: Array), each change [object, property, value, previous]
var commit: Callable = func(_action: String, changes: Array) -> void:
	for change: Array in changes:
		(change[0] as Object).set(change[1], change[2])

var config: SynthConfiguration
var editor_scale: float
var read_only := false:
	set(value):
		if read_only != value:
			read_only = value
			_shown = []
			refresh()
var rows: Array[Row] = []
var child_buttons: Array[Button] = []
var header := Button.new()
var add_button := MenuButton.new()
var drop_targets := VBoxContainer.new()

var _body := VBoxContainer.new()
var _list := VBoxContainer.new()
var _empty := Label.new()
var _shown: Array = []
var _add_menus: Array[PopupMenu] = []
var _add_entries := {} # Submenu -> the targets it lists, by item id
var _add_types: PackedStringArray = []


func _init(p_config: SynthConfiguration, p_scale: float = 1.0) -> void:
	config = p_config
	editor_scale = p_scale
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.tooltip_text = "What moves in this sound. Click to fold."
	header.pressed.connect(func() -> void:
			folded = not folded
			_body.visible = not folded
			_title())
	add_child(header)
	add_child(_body)
	_body.visible = not folded
	_body.add_child(_list)
	_empty.text = "Nothing moves this sound yet."
	_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(_empty)
	_body.add_child(drop_targets)
	drop_targets.hide()
	add_button.text = "Add modulation"
	add_button.flat = false
	add_button.focus_mode = Control.FOCUS_ALL
	add_button.about_to_popup.connect(fill_add_menu)
	_body.add_child(add_button)
	refresh()


# The source kinds, each with the parameters it can go on.
func fill_add_menu() -> void:
	var popup := add_button.get_popup()
	popup.clear()
	for menu: PopupMenu in _add_menus:
		popup.remove_child(menu)
		menu.queue_free()
	_add_menus.clear()
	_add_entries.clear()
	_add_types = Model.source_types()
	var macros := Model.macro_names(config)
	for type: String in _add_types:
		var targets := Model.targets(config, type)
		var menu := PopupMenu.new()
		popup.add_child(menu)
		_add_menus.append(menu)
		popup.add_submenu_node_item(Model.title(type), menu)
		var item := popup.item_count - 1
		var icon := RackModel.icon_path(type)
		if icon != "":
			popup.set_item_icon(item, load(icon))
		var tip := Model.description(type)
		if type == "SynthMacroModSource" and macros.is_empty():
			popup.set_item_disabled(item, true)
			tip += "\nAdd a SynthMacro to the sound's macros first."
		elif targets.is_empty():
			popup.set_item_disabled(item, true)
			tip += "\nEvery parameter it can go on has a source."
		elif type in Model.NOTE_BASED:
			tip += "\nNot for master effects: they play no notes."
		popup.set_item_tooltip(item, tip)
		fill_targets(menu, targets)
		_add_entries[menu] = targets
		menu.id_pressed.connect(func(id: int) -> void:
				add.call_deferred(type, _add_entries[menu][id].parameter))


# Items with the index into entries as id, under a title for each group.
func fill_targets(menu: PopupMenu, entries: Array[Dictionary]) -> void:
	menu.clear()
	var group := ""
	for i in entries.size():
		if entries[i].group != group:
			group = entries[i].group
			menu.add_separator(group)
		menu.add_item(_target_name(entries[i]), i)
		menu.set_item_tooltip(menu.item_count - 1, _target_tip(entries[i]))
	if entries.is_empty():
		menu.add_item("No free parameter")
		menu.set_item_disabled(0, true)


# Says before the change that it lands in another file.
func _target_name(entry: Dictionary) -> String:
	var files := Model.external_files(config, entry)
	if files.is_empty():
		return entry.label
	return "%s (in %s)" % [entry.label,
			", ".join(Array(files).map(func(path: String) -> String: return path.get_file()))]


func _target_tip(entry: Dictionary) -> String:
	var files := Model.external_files(config, entry)
	return "" if files.is_empty() \
			else "Saved in %s: a change there is one for every sound that uses it." % ", ".join(files)


func _entry(parameter: ModulatedParameter) -> Dictionary:
	for entry: Dictionary in Model.parameters(config):
		if entry.parameter == parameter:
			return entry
	return {}


func add(type: String, parameter: ModulatedParameter) -> void:
	var entry := _entry(parameter)
	if entry.is_empty() or not Model.accepts(entry, type):
		return
	var source := Model.create(type, entry, config)
	if source != null:
		change("Add " + Model.title(type), Model.added(entry, source))


func copy_source(from: ModulatedParameter, to: ModulatedParameter) -> void:
	var entry := _entry(to)
	if from == to or from.source == null or entry.is_empty() or not Model.accepts(entry, from.source.get_class()):
		return
	change("Copy " + Model.title(from.source.get_class()), Model.copied(from, entry))


func remove(parameter: ModulatedParameter) -> void:
	if parameter.source != null:
		change("Remove " + Model.title(parameter.source.get_class()), Model.removed(parameter))


func change(action: String, changes: Array) -> void:
	if read_only:
		return
	commit.call(action, changes)
	for one: Array in changes:
		(one[0] as Resource).emit_changed() # The audition strip listens; not every setter tells
	refresh()


func can_drop(data: Variant, entry: Dictionary) -> bool:
	if read_only or not data is Dictionary or data.get("type") != DRAG_TYPE \
			or data.get("view") != get_instance_id():
		return false
	var from: ModulatedParameter = data.from
	return from != entry.parameter and from.source != null and Model.accepts(entry, from.source.get_class()) \
			and from.source != entry.parameter.source


func _title() -> void:
	header.text = "%s Modulation (%d)" % ["▸" if folded else "▾", rows.size()]


# Builds the rows again when a routing changed, else only shows the new values.
func refresh() -> void:
	if config == null:
		return
	var entries := Model.parameters(config)
	var uses := Model.uses(entries)
	var routed: Array[Dictionary] = []
	routed.assign(entries.filter(func(entry: Dictionary) -> bool: return entry.parameter.source != null))
	var children := Model.children(config)
	var counts: Array = children.map(func(child: Dictionary) -> int:
			return Model.routings(child.configuration).size())
	var shape: Array = [read_only]
	for entry: Dictionary in routed:
		var parameter: ModulatedParameter = entry.parameter
		var control := Model.amount_control(parameter, entry.name)
		shape.append([parameter, parameter.source, entry.label, entry.key, entry.enabled, uses[parameter.source],
				Model.external_files(config, entry), control.bounds, control.log])
	for i in children.size():
		shape.append([children[i].configuration, children[i].label, counts[i]])
	add_button.disabled = read_only
	if shape == _shown:
		for row: Row in rows:
			row.update()
		return
	_shown = shape
	_rebuild(routed, uses, children, counts)


func _rebuild(routed: Array[Dictionary], uses: Dictionary, children: Array[Dictionary], counts: Array) -> void:
	# The keyboard stays with the parameter it was on, or goes to the button.
	var focus := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	var held: ModulatedParameter = null
	var which := ""
	for row: Row in rows:
		for part: String in ["chip", "menu", "type_button", "invert_box", "slider"]:
			if focus == row.get(part):
				held = row.parameter
				which = part
	var lost := focus != null and _list.is_ancestor_of(focus)
	for node: Node in _list.get_children():
		_list.remove_child(node)
		node.queue_free()
	rows.clear()
	child_buttons.clear()
	var group := ""
	for entry: Dictionary in routed:
		if entry.group != group:
			group = entry.group
			_heading(group)
		var row := Row.new(self, entry, uses[entry.parameter.source], Model.external_files(config, entry))
		rows.append(row)
		_list.add_child(row)
	if not children.is_empty():
		_heading("Sounds inside, each with its own section")
	for i in children.size():
		var button := Button.new()
		button.text = "%s: %d modulation%s" % [children[i].label, counts[i], "" if counts[i] == 1 else "s"]
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.clip_text = true
		button.tooltip_text = "Open its sound"
		button.pressed.connect(open_requested.emit.bind(children[i].configuration))
		child_buttons.append(button)
		_list.add_child(button)
	_empty.visible = routed.is_empty()
	_title()
	if lost:
		var goal: Control = add_button
		for row: Row in rows:
			if row.parameter == held:
				goal = row.get(which)
		if goal.is_visible_in_tree():
			goal.grab_focus()


func _heading(text: String) -> void:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.modulate.a = 0.7
	_list.add_child(label)


# While a source is dragged, the parameters without one are offered to drop it on.
func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_BEGIN:
		var data: Variant = get_viewport().gui_get_drag_data()
		if data is Dictionary and data.get("type") == DRAG_TYPE and data.get("view") == get_instance_id():
			show_drop_targets(data.from)
	elif what == NOTIFICATION_DRAG_END:
		drop_targets.hide()


func show_drop_targets(from: ModulatedParameter) -> void:
	for node: Node in drop_targets.get_children():
		drop_targets.remove_child(node)
		node.queue_free()
	if from.source == null:
		return
	var flow := HFlowContainer.new()
	var title := Label.new()
	title.text = "Or drop on:"
	drop_targets.add_child(title)
	drop_targets.add_child(flow)
	for entry: Dictionary in Model.targets(config, from.source.get_class()):
		var spot := Button.new()
		spot.text = _target_name(entry)
		spot.tooltip_text = _target_tip(entry)
		spot.focus_mode = Control.FOCUS_NONE
		var parameter: ModulatedParameter = entry.parameter
		spot.set_drag_forwarding(Callable(),
				func(_at: Vector2, data: Variant) -> bool: return can_drop(data, entry),
				func(_at: Vector2, data: Variant) -> void: copy_source.call_deferred(data.from, parameter))
		flow.add_child(spot)
	drop_targets.show()
