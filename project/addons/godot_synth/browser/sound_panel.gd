@tool
extends VBoxContainer
## The content of the Sounds dock: search, filters and the list. What needs the editor is
## asked for through signals and Callables, so that it works in a headless run.

const Index := preload("sound_index.gd")
const Player := preload("sound_player.gd")

## The chosen sound should open in the inspector.
signal edit_requested(path: String)
## A place for a copy of [param source] should be chosen, then [method make_copy] called.
signal copy_requested(source: String, proposed: String)
signal reveal_requested(path: String)
## Search text or filters changed: [method get_view_state] has them.
signal view_changed

enum Menu { EDIT, COPY, REVEAL, COPY_PATH }

## How long reading files may take in one frame.
const READ_BUDGET_USEC := 4000
## While files are read the list is not rebuilt more often than this.
const REFRESH_SECONDS := 0.15
const SCOPES: Array[String] = ["All", "Built-in", "Mine"]

var index := Index.new()
## Returns the project's files, as [method Index.sync] takes them.
var lister: Callable
## Called with an Entry and its resource once it is read, to ask for a thumbnail.
var thumbnailer: Callable
var clipboard: Callable = DisplayServer.clipboard_set

var search: LineEdit
var scope_button: OptionButton
var tag_button: MenuButton
var list: ItemList
var hint: Label
var status: Label
var edit_button: Button
var copy_button: Button
var stop_button: Button
var menu: PopupMenu
var builtin_dialog: ConfirmationDialog

var _player := Player.new()
var _scale := 1.0
var _tags := PackedStringArray()
var _selected := ""
var _scroll_to_selected := false
var _thumbnails := {} # path -> Texture2D
var _button_texts := {} # Button -> its text, left out where the row does not fit
var _stale := true
var _dirty := true
var _since_refresh := 0.0
# The sound a left click started on; the release plays it. A path, because the list
# may be rebuilt in between.
var _press := ""


func _init(p_scale: float = 1.0) -> void:
	_scale = p_scale
	name = "SoundPanel"
	custom_minimum_size = Vector2(180, 160) * _scale

	search = LineEdit.new()
	search.placeholder_text = "Search name, tag or path"
	search.tooltip_text = "Every word has to be in the name, a tag or the path.\nDown: to the list. Enter: play the chosen sound."
	search.clear_button_enabled = true
	search.text_changed.connect(func(_text: String) -> void: _view_edited())
	search.text_submitted.connect(func(_text: String) -> void: play_selected())
	search.gui_input.connect(_on_search_input)
	add_child(search)

	var filters := HFlowContainer.new()
	add_child(filters)
	scope_button = OptionButton.new()
	for scope: String in SCOPES:
		scope_button.add_item(scope)
	scope_button.tooltip_text = "All sounds, those that come with the addon, or your own."
	scope_button.item_selected.connect(func(_i: int) -> void: _view_edited())
	filters.add_child(scope_button)
	tag_button = MenuButton.new()
	tag_button.text = "Tags"
	tag_button.flat = false
	tag_button.focus_mode = Control.FOCUS_ALL
	tag_button.tooltip_text = "Show only sounds that have all the checked tags."
	tag_button.about_to_popup.connect(_fill_tag_menu)
	tag_button.get_popup().hide_on_checkable_item_selection = false
	tag_button.get_popup().index_pressed.connect(_on_tag_pressed)
	filters.add_child(tag_button)

	list = ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.custom_minimum_size = Vector2(0, 80) * _scale
	list.fixed_icon_size = Vector2i(Vector2(44, 44) * _scale)
	list.allow_reselect = true
	list.allow_rmb_select = true
	list.item_selected.connect(_on_item_selected)
	list.item_clicked.connect(_on_item_clicked)
	list.item_activated.connect(func(_i: int) -> void: edit_selected())
	list.gui_input.connect(_on_list_input)
	list.set_drag_forwarding(_get_drag, Callable(), Callable())
	add_child(list)

	# Over the list, for when it has nothing to show.
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	hint.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, int(8 * _scale))
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.add_child(hint)

	var buttons := HFlowContainer.new()
	add_child(buttons)
	edit_button = _button(buttons, "Edit", "Open the sound in the inspector (double click, Shift+Enter).", edit_selected)
	copy_button = _button(buttons, "Make a copy...", "Save your own copy outside addons/ (Ctrl+D).", copy_selected)
	stop_button = _button(buttons, "Stop", "Silence (Escape in the list).", stop)

	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.visible = false
	add_child(status)

	menu = PopupMenu.new()
	menu.add_item("Edit", Menu.EDIT)
	menu.add_item("Make a copy...", Menu.COPY)
	menu.add_separator()
	menu.add_item("Show in FileSystem", Menu.REVEAL)
	menu.add_item("Copy path", Menu.COPY_PATH)
	menu.id_pressed.connect(run_menu)
	add_child(menu)

	builtin_dialog = ConfirmationDialog.new()
	builtin_dialog.title = "Built-in sound"
	builtin_dialog.dialog_autowrap = true
	builtin_dialog.min_size = Vector2i(Vector2(420, 0) * _scale)
	builtin_dialog.ok_button_text = "Make a copy..."
	builtin_dialog.add_button("Edit the built-in file", true, "edit")
	builtin_dialog.confirmed.connect(copy_selected)
	builtin_dialog.custom_action.connect(func(_action: StringName) -> void:
		builtin_dialog.hide()
		edit_requested.emit(_selected))
	add_child(builtin_dialog)

	add_child(_player)
	_update_buttons()


func _ready() -> void:
	set_process(is_visible_in_tree())


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_RESIZED:
			_fit_buttons.call_deferred()
		NOTIFICATION_THEME_CHANGED:
			_apply_theme()
		NOTIFICATION_VISIBILITY_CHANGED:
			if not is_inside_tree():
				return
			var shown := is_visible_in_tree()
			set_process(shown)
			if shown:
				files_changed()
			else:
				stop()
		NOTIFICATION_APPLICATION_FOCUS_IN:
			files_changed()


func get_player() -> Player:
	return _player


## Files may have been added, moved, removed or changed: looked at while visible.
func files_changed() -> void:
	_stale = true


## This file was saved or reloaded, so it is read again.
func file_edited(path: String) -> void:
	index.invalidate(path)
	_stale = true


func _process(delta: float) -> void:
	_since_refresh += delta
	if _stale and lister.is_valid():
		_stale = false
		# With nothing listed the hint has to change as well.
		if index.sync(lister.call()) or list.item_count == 0:
			_dirty = true
	if index.has_pending():
		index.read_pending(READ_BUDGET_USEC, _on_read)
		_dirty = true
		if index.has_pending() and _since_refresh < REFRESH_SECONDS:
			return
	if _dirty:
		refresh()


## Rebuilds the list from the index, the search and the filters.
func refresh() -> void:
	_dirty = false
	_since_refresh = 0.0
	var found := index.search(search.text, _tags, scope_button.selected as Index.Scope)
	list.clear()
	for entry: Index.Entry in found:
		var broken := entry.state == Index.State.BROKEN
		var i := list.add_item("%s  —  %s" % [entry.name, _detail(entry)], _icon_of(entry))
		list.set_item_metadata(i, entry.path)
		list.set_item_tooltip(i, _tooltip(entry))
		if broken and has_theme_color("error_color", "Editor"):
			list.set_item_custom_fg_color(i, get_theme_color("error_color", "Editor"))
		if entry.path == _selected:
			list.select(i)
	# Rows are laid out at the next draw: a release may come before it.
	list.force_update_list_size()
	if _scroll_to_selected and list.is_anything_selected():
		_scroll_to_selected = false
		list.ensure_current_is_visible.call_deferred()
	hint.text = _hint_text(found.size())
	hint.visible = not hint.text.is_empty()
	tag_button.text = "Tags" if _tags.is_empty() else "Tags (%d)" % _tags.size()
	_update_buttons()


## The paths the list shows, in order.
func shown_paths() -> PackedStringArray:
	var out := PackedStringArray()
	for i in list.item_count:
		out.append(list.get_item_metadata(i))
	return out


## The chosen sound, or "" when it is not in the list.
func selected_path() -> String:
	var chosen := list.get_selected_items()
	return list.get_item_metadata(chosen[0]) if not chosen.is_empty() else ""


## Chooses a sound, also one the index has yet to find. Search and filters that would
## hide it are cleared.
func select(path: String) -> void:
	_selected = path
	_scroll_to_selected = true
	var entry: Index.Entry = index.entries.get(path)
	var scope := scope_button.selected as Index.Scope
	if entry == null or not entry in index.search(search.text, _tags, scope):
		search.text = ""
		_tags = PackedStringArray()
		if scope == Index.Scope.BUILTIN and not path.begins_with(Index.BUILTIN_DIR) \
				or scope == Index.Scope.MINE and path.begins_with(Index.BUILTIN_DIR):
			scope_button.select(Index.Scope.ALL)
		view_changed.emit()
	refresh()


func play_selected() -> bool:
	var path := selected_path()
	if path.is_empty() and list.item_count > 0:
		path = list.get_item_metadata(0)
		_selected = path
		list.select(0)
		_update_buttons()
	if path.is_empty():
		return false
	var sound: Resource = load(path) if _readable(path) else null
	var played := _player.play(sound)
	if not played:
		_player.stop()
	tell("" if played else "%s has nothing to play." % path.get_file())
	return played


func stop() -> void:
	_player.stop()


## Opens the chosen sound. A built-in one asks first.
func edit_selected() -> void:
	var path := selected_path()
	if not _readable(path):
		return
	if not path.begins_with(Index.BUILTIN_DIR):
		edit_requested.emit(path)
		return
	builtin_dialog.dialog_text = ("%s comes with the addon. A change to this file changes it for every player that "
			+ "uses it, and an addon update overwrites it. Make your own copy and edit that.") % path.get_file()
	if builtin_dialog.is_inside_tree():
		builtin_dialog.popup_centered()


func copy_selected() -> void:
	var path := selected_path()
	if _readable(path):
		copy_requested.emit(path, Index.copy_path(path))


## Saves the copy and chooses it. Returns "", or why there is none.
func make_copy(source: String, destination: String) -> String:
	var error := Index.save_copy(source, destination)
	tell(error if not error.is_empty() else "Saved " + destination)
	if error.is_empty():
		files_changed()
		select(destination)
	return error


func run_menu(id: int) -> void:
	var path := selected_path()
	if path.is_empty():
		return
	match id:
		Menu.EDIT:
			edit_selected()
		Menu.COPY:
			copy_selected()
		Menu.REVEAL:
			reveal_requested.emit(path)
		Menu.COPY_PATH:
			clipboard.call(path)
			tell("Copied " + path)


func tell(text: String) -> void:
	status.text = text
	status.visible = not text.is_empty()


func set_thumbnail(path: String, texture: Texture2D) -> void:
	if texture == null:
		return
	_thumbnails[path] = texture
	for i in list.item_count:
		if list.get_item_metadata(i) == path:
			list.set_item_icon(i, texture)


## The search and filters, to keep for the next session.
func get_view_state() -> Dictionary:
	return {"search": search.text, "scope": scope_button.selected, "tags": Array(_tags)}


func set_view_state(state: Dictionary) -> void:
	search.text = String(state.get("search", ""))
	scope_button.select(clampi(int(state.get("scope", 0)), 0, SCOPES.size() - 1))
	_tags = PackedStringArray(state.get("tags", []))
	refresh()


## Checks or unchecks a tag of the filter.
func set_tag(tag: String, on: bool) -> void:
	if on == (tag in _tags):
		return
	if on:
		_tags.append(tag)
	else:
		_tags.remove_at(_tags.find(tag))
	_view_edited()


func drag_data(path: String) -> Dictionary:
	return {"type": "files", "files": PackedStringArray([path]), "from": list}


func _get_drag(at: Vector2) -> Variant:
	var i := list.get_item_at_position(at, true)
	if i < 0:
		return null
	_selected = list.get_item_metadata(i)
	list.select(i)
	_update_buttons()
	var preview := Label.new()
	preview.text = _selected.get_file()
	list.set_drag_preview(preview)
	return drag_data(_selected)


func _on_item_selected(i: int) -> void:
	_selected = list.get_item_metadata(i)
	tell("")
	_update_buttons()


func _on_item_clicked(i: int, _at: Vector2, button: int) -> void:
	if button == MOUSE_BUTTON_LEFT:
		_press = list.get_item_metadata(i)
	elif button == MOUSE_BUTTON_RIGHT:
		_on_item_selected(i)
		_open_menu(list.get_screen_position() + list.get_local_mouse_position())


func _on_list_input(event: InputEvent) -> void:
	var mouse := event as InputEventMouseButton
	if mouse != null and mouse.button_index == MOUSE_BUTTON_LEFT and not mouse.pressed:
		# A click plays on release, so that dragging a sound away stays silent.
		var at := list.get_item_at_position(mouse.position, true)
		if at >= 0 and list.get_item_metadata(at) == _press:
			play_selected()
		_press = ""
		return
	# The second press of a double click opens the sound, which already plays.
	if mouse != null and mouse.double_click:
		_press = ""
		return
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	match key.get_keycode_with_modifiers():
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			play_selected()
		KEY_MASK_SHIFT | KEY_ENTER:
			edit_selected()
		KEY_MASK_CTRL | KEY_D:
			copy_selected()
		KEY_ESCAPE:
			stop()
		KEY_MENU, KEY_MASK_SHIFT | KEY_F10:
			if selected_path().is_empty():
				return
			_open_menu(list.get_screen_position() + Vector2(24, 24) * _scale)
		_:
			return
	list.accept_event()


func _on_search_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_down") or list.item_count == 0:
		return
	if not list.is_anything_selected():
		list.select(0)
		_on_item_selected(0)
	list.grab_focus()
	search.accept_event()


func _open_menu(at: Vector2) -> void:
	if menu.is_inside_tree():
		menu.popup(Rect2i(Vector2i(at), Vector2i.ZERO))


func _fill_tag_menu() -> void:
	var popup := tag_button.get_popup()
	popup.clear()
	var tags := index.all_tags()
	for tag: String in _tags:
		if not tag in tags:
			tags.append(tag)
	for tag: String in tags:
		popup.add_check_item(tag)
		popup.set_item_checked(popup.item_count - 1, tag in _tags)
	if tags.is_empty():
		popup.add_item("No sound has tags yet")
		popup.set_item_disabled(0, true)


func _on_tag_pressed(i: int) -> void:
	var popup := tag_button.get_popup()
	if not popup.is_item_checkable(i):
		return
	popup.set_item_checked(i, not popup.is_item_checked(i))
	set_tag(popup.get_item_text(i), popup.is_item_checked(i))


func _view_edited() -> void:
	tell("")
	refresh()
	view_changed.emit()


func _on_read(entry: Index.Entry, resource: Resource) -> void:
	_thumbnails.erase(entry.path)
	if thumbnailer.is_valid():
		thumbnailer.call(entry, resource)


func _readable(path: String) -> bool:
	if path.is_empty():
		return false
	var entry: Index.Entry = index.entries.get(path)
	if entry == null or entry.state == Index.State.BROKEN:
		tell("%s cannot be read. Look at the file, or restore it." % path.get_file())
		return false
	return true


# The tags before the folder: the list is narrow, and they say more.
func _detail(entry: Index.Entry) -> String:
	var parts := PackedStringArray()
	if entry.state == Index.State.BROKEN:
		parts.append("broken file")
	elif entry.kind == Index.Kind.RECIPE:
		parts.append("recipe")
	if not entry.tags.is_empty():
		parts.append(", ".join(entry.tags))
	parts.append(entry.folder())
	return " · ".join(parts)


func _tooltip(entry: Index.Entry) -> String:
	var kind := "Sound effect recipe (SynthSfxRecipe)" if entry.kind == Index.Kind.RECIPE else "Synth sound"
	var lines := PackedStringArray([entry.path, kind + (", built-in" if entry.is_builtin() else "")])
	if entry.state == Index.State.BROKEN:
		lines.append("The file cannot be read.")
		return "\n".join(lines)
	if not entry.tags.is_empty():
		lines.append("Tags: " + ", ".join(entry.tags))
	lines.append("Click: play. Double click: edit. Drag it onto a slot.")
	return "\n".join(lines)


func _icon_of(entry: Index.Entry) -> Texture2D:
	if entry.state == Index.State.BROKEN:
		return _theme_icon("StatusError")
	if _thumbnails.has(entry.path):
		return _thumbnails[entry.path]
	return _theme_icon("AudioStreamPlayer")


func _theme_icon(icon: String) -> Texture2D:
	return get_theme_icon(icon, "EditorIcons") if has_theme_icon(icon, "EditorIcons") else null


func _hint_text(shown: int) -> String:
	if shown > 0:
		return ""
	if index.entries.is_empty():
		if _stale or index.has_pending():
			return "Looking for sounds..."
		return "No sounds in this project.\nCreate a VASynthConfiguration or a SynthSfxRecipe resource and save it."
	if search.text.strip_edges().is_empty() and _tags.is_empty() and scope_button.selected == Index.Scope.MINE:
		return "No sounds of your own yet.\nChoose a built-in one under All and use Make a copy..., or create a VASynthConfiguration resource."
	return "No sound matches.\nClear the search, the tags or the All / Built-in / Mine choice."


func _update_buttons() -> void:
	var path := selected_path()
	var entry: Index.Entry = index.entries.get(path)
	var usable := entry != null and entry.state != Index.State.BROKEN
	edit_button.disabled = not usable
	copy_button.disabled = not usable


func _apply_theme() -> void:
	search.right_icon = _theme_icon("Search")
	edit_button.icon = _theme_icon("Edit")
	copy_button.icon = _theme_icon("Duplicate")
	stop_button.icon = _theme_icon("Stop")
	_fit_buttons.call_deferred()
	_dirty = true
	if is_inside_tree() and not is_processing():
		refresh()


# Icons alone, with their tooltips, when the texts would take more than one row.
func _fit_buttons() -> void:
	var needed := 0.0
	for button: Button in _button_texts:
		button.text = _button_texts[button]
		needed += button.get_combined_minimum_size().x
	needed += edit_button.get_parent().get_theme_constant("h_separation") * (_button_texts.size() - 1)
	if needed <= size.x:
		return
	for button: Button in _button_texts:
		if button.icon != null:
			button.text = ""


func _button(parent: Control, text: String, tooltip: String, pressed: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	button.pressed.connect(pressed)
	parent.add_child(button)
	_button_texts[button] = text
	return button
