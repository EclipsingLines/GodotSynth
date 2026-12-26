@tool
extends VBoxContainer
## The Cue dock's map: the states of the open tab's cue and the ways between them, beside its text.
## It follows the text with the editor's own check, and lights the state that the dock's player or
## the running game plays. Nothing is done while it is hidden. It does not use EditorInterface.

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const GameScript = preload("res://addons/godot_synth/live/synth_live_music_view.gd")
const ModelScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_model.gd")
const ViewScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_view.gd")

const BROKEN := "The text has errors. This is the map from before them."
const NOTHING := "No map: the text has errors."

var view: ViewScript
var scroll: ScrollContainer
var status_label: Label
var note_label: Label
## How often a model was made from a text.
var builds := 0

var _panel: PanelScript
var _audition: AuditionScript
var _game: GameScript
var _entry: PanelScript.Entry      # the tab that is shown
var _models: Dictionary = {}       # Entry -> [text, model]: its last text without errors
var _source := ""                  # what is lit comes from: "dock", "game" or ""


func _init(panel: PanelScript, audition: AuditionScript = null, game: GameScript = null) -> void:
	_panel = panel
	_audition = audition
	_game = game
	custom_minimum_size = Vector2(160.0, 80.0)
	status_label = _make_label()
	scroll = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)
	view = ViewScript.new()
	view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(view)
	note_label = _make_label()
	scroll.resized.connect(func() -> void: view.room = scroll.size)
	view.line_requested.connect(_on_line)
	view.state_requested.connect(_on_state)
	panel.refreshed.connect(_on_refreshed)
	panel.entry_closed.connect(_on_entry_closed)
	set_process(false)


func _ready() -> void:
	_on_shown()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_EXIT_TREE:
		_on_shown.call_deferred()


## Lets go of the tab it watches. Call it before the panel is shut down.
func shutdown() -> void:
	_watch(null)
	_models.clear()
	set_process(false)
	if _game != null:
		_game.watched = false


func _on_shown() -> void:
	var shown := is_inside_tree() and is_visible_in_tree()
	set_process(shown)
	if _game != null and is_instance_valid(_game):
		_game.watched = shown
	if shown:
		view.room = scroll.size
		_on_refreshed()
	else:
		_watch(null)
		view.set_live("", "", -1.0)


func _on_refreshed() -> void:
	if not is_processing():
		return
	var entry := _panel.current_entry()
	if entry == _entry:
		return
	_watch(entry)
	view.zoom_override = 0.0
	_show(_models[entry][1] if _models.has(entry) else {})
	# A check that runs reports when it is done.
	if entry != null and not entry.editor.is_checking():
		_update(entry.editor.diagnostics)


func _watch(entry: PanelScript.Entry) -> void:
	if _entry != null and is_instance_valid(_entry.editor) and _entry.editor.diagnostics_updated.is_connected(_update):
		_entry.editor.diagnostics_updated.disconnect(_update)
	_entry = entry
	if entry != null:
		entry.editor.diagnostics_updated.connect(_update)


# The text of the shown tab was checked.
func _update(diagnostics: Array) -> void:
	if _entry == null:
		return
	var text := _entry.editor.get_text()
	var broken := diagnostics.any(func(d: Dictionary) -> bool: return d["severity"] == "error")
	var model: Dictionary = {}
	if not broken:
		if _models.has(_entry) and _models[_entry][0] == text:
			model = _models[_entry][1]
		else:
			builds += 1
			model = ModelScript.of_source(text)
			broken = not (model["errors"] as Array).is_empty()
			if not broken:
				_models[_entry] = [text, model]
	if not broken:
		_show(model)
	view.modulate.a = 0.4 if broken else 1.0
	_set_label(status_label, "" if not broken else (BROKEN if _models.has(_entry) else NOTHING))


func _show(model: Dictionary) -> void:
	view.modulate.a = 1.0
	_set_label(status_label, "")
	if view.model != model or view.layout.is_empty():
		view.show_model(model)
	var note: String = model.get("note", "")
	if not model.is_empty() and (model["nodes"] as Array).is_empty():
		note = "This cue has no state yet."
	_set_label(note_label, note)


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	_models.erase(entry)
	if entry == _entry:
		_watch(null)
		view.show_model({})


func _process(_delta: float) -> void:
	var live := _live()
	view.set_live(live.get("state", ""), live.get("pending", ""), live.get("bars", -1.0))


# What plays the shown cue now: the dock's player for its own tab, else a running game that has
# loaded the same file. {} for neither.
func _live() -> Dictionary:
	_source = ""
	if _entry == null:
		return {}
	if _audition != null and _audition.playing_entry() == _entry:
		_source = "dock"
		return _audition.player.get_heard()
	if _game != null and _game.target.is_active() and _game.target.static_data.get("cue", "") == _entry.doc.path:
		_source = "game"
		return {"state": _game.target.get_state(), "pending": _game.target.get_pending_state(),
				"bars": _game.target.get_pending_bars()}
	return {}


func _on_line(line: int) -> void:
	if _entry != null and line > 0:
		_entry.editor.goto(line, 1)


func _on_state(state: String) -> void:
	_live()
	if _source == "dock":
		_audition.player.set_state(state)
	elif _source == "game":
		_game.target.set_state(state)


func _make_label() -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 100.0
	label.visible = false
	add_child(label)
	return label


static func _set_label(label: Label, text: String) -> void:
	label.text = text
	label.visible = text != ""
