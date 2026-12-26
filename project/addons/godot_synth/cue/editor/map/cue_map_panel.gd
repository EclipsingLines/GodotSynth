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
const LayoutScript = preload("res://addons/godot_synth/cue/editor/map/cue_map_layout.gd")
const TaskScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_task.gd")

const BROKEN := "The text has errors. This is the map from before them."
const NOTHING := "No map: the text has errors."

var view: ViewScript
var scroll: ScrollContainer
var status_label: Label
var note_label: Label
## How often a model was made from a text, and a model laid out.
var builds := 0
var layouts := 0

var _panel: PanelScript
var _audition: AuditionScript
var _game: GameScript
var _entry: PanelScript.Entry      # the tab that is shown
var _models: Dictionary = {}       # Entry -> {text, model, layout}: its last text without errors
var _task := TaskScript.new()      # reads and lays out away from the main thread
var _drawn: PanelScript.Entry      # whose picture the view holds
var _source := ""                  # what is lit comes from: "dock", "game" or ""


# A model from a text.
class Read:
	extends TaskScript.Job
	var entry: PanelScript.Entry
	var source: String
	var model: Dictionary

	func run() -> void:
		if not cancelled:
			model = ModelScript.of_source(source)


# Where a measured model draws what.
class Place:
	extends TaskScript.Job
	var entry: PanelScript.Entry
	var source: String
	var model: Dictionary
	var sizes: Dictionary
	var scale: float
	var layout: Dictionary

	func run() -> void:
		if not cancelled:
			layout = LayoutScript.place(model, sizes, scale)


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
	view.stale.connect(_on_stale)
	_task.finished.connect(_on_finished)
	set_process(false)


func _ready() -> void:
	_on_shown()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_EXIT_TREE:
		_on_shown.call_deferred()


## Lets go of the tab it watches. Call it before the panel is shut down.
func shutdown() -> void:
	_task.stop()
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
		_task.cancel()
		_watch(null)
		view.set_live("", "", -1.0)


func _on_refreshed() -> void:
	var entry := _panel.current_entry()
	# At once, also while hidden: another tab's picture must not be there when the map comes back.
	if _drawn != null and entry != _drawn:
		_drawn = null
		view.show_model({})
	if not is_processing():
		return
	if entry == _entry:
		return
	_task.cancel()
	_watch(entry)
	view.zoom_override = 0.0
	_show(_models.get(entry, {}))
	# A check that runs reports when it is done.
	if entry != null and not entry.editor.is_checking():
		_update(entry.editor.diagnostics)


## True while a map is being worked out.
func is_busy() -> bool:
	return _task.is_busy()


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
	_task.cancel()
	if diagnostics.any(func(d: Dictionary) -> bool: return d["severity"] == "error"):
		_broken()
		return
	var text := _entry.editor.get_text()
	if _models.get(_entry, {}).get("text") == text:
		_show(_models[_entry])
		return
	var job := Read.new()
	job.entry = _entry
	job.source = text
	_task.request(job)


func _on_finished(job: TaskScript.Job) -> void:
	# A newer text has a check of its own on the way.
	if job.get("entry") != _entry or _entry == null or job.get("source") != _entry.editor.get_text():
		return
	if job is Place:
		layouts += 1
		_keep(job.source, job.model, job.layout)
		return
	var model: Dictionary = job.model
	builds += 1
	if not (model["errors"] as Array).is_empty():
		_broken()
		return
	var had: Dictionary = _models.get(_entry, {})
	# Lines that moved change nothing in the picture.
	if not had.is_empty() and not had["layout"].is_empty() and LayoutScript.picture(had["model"]) == LayoutScript.picture(model):
		_keep(job.source, model, had["layout"])
	elif (model["nodes"] as Array).is_empty():
		_keep(job.source, model, {})
	else:
		_lay_out(job.source, model)


func _lay_out(source: String, model: Dictionary) -> void:
	var job := Place.new()
	job.entry = _entry
	job.source = source
	job.model = model
	job.sizes = view.measure(model)
	job.scale = get_theme_default_base_scale()
	_task.request(job)


func _keep(source: String, model: Dictionary, layout: Dictionary) -> void:
	_models[_entry] = {"text": source, "model": model, "layout": layout}
	_show(_models[_entry])


# The theme or the editor's scale changed: every size is another.
func _on_stale() -> void:
	_task.cancel()   # it may be placing with the old sizes
	for entry: PanelScript.Entry in _models:
		_models[entry]["layout"] = {}
	if not is_processing() or _entry == null:
		return
	_show(_models.get(_entry, {}))
	if not _entry.editor.is_checking():
		_update(_entry.editor.diagnostics)


func _broken() -> void:
	view.modulate.a = 0.4
	_set_label(status_label, BROKEN if _models.has(_entry) else NOTHING)


# `kept` is a value of _models, {} for none. The view never keeps another tab's picture: a kept
# model that lost its layout is laid out here and now, as no check may follow (a text with errors).
func _show(kept: Dictionary) -> void:
	_drawn = _entry
	view.modulate.a = 1.0
	_set_label(status_label, "")
	var model: Dictionary = kept.get("model", {})
	var layout: Dictionary = kept.get("layout", {})
	if model.is_empty() or (model["nodes"] as Array).is_empty():
		view.show_model({})
	elif layout.is_empty():
		view.show_model(model)
		kept["layout"] = view.layout
		layouts += 1
	elif not is_same(view.layout, layout):
		view.show_model(model, layout)
	else:
		view.set_lines(model)
	var note: String = model.get("note", "")
	if note == "" and not model.is_empty() and (model["nodes"] as Array).is_empty():
		note = "This cue has no state yet."
	_set_label(note_label, note)


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	_models.erase(entry)
	# Hidden, no tab is watched, and the picture may be the closed one's.
	if entry == _entry or _entry == null:
		_watch(null)
		view.show_model({})


func _process(_delta: float) -> void:
	_task.poll()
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
				"bars": _game.target.get_entry_bars()}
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
