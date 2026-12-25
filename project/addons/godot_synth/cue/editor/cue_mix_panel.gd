@tool
extends VBoxContainer
## "Check mix" in the Cue dock: runs CueMixCheck over the text of the current tab, saved or not, on
## a worker thread, and lists what it found. It puts its button into the toolbar of
## cue_editor_panel.gd and itself under its text. It does not use EditorInterface, and it never
## runs by itself.
##
## Call shutdown() before it goes.

## A finding was clicked and the tab is about to show its line.
signal line_requested

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const TaskScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_task.gd")
const TimelineCatalogScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_catalog.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")

const LIST_HEIGHT := 150.0


class Check:
	extends TaskScript.Job
	const Checker = preload("res://addons/godot_synth/cue/cue_mix_check.gd")

	var source: String
	var catalog: CueCatalog
	var progress: float = 0.0   # written by the thread, read by the panel
	var result: Dictionary

	func run() -> void:
		if cancelled:
			return
		var options := {"progress": func(fraction: float) -> void: progress = fraction}
		result = Checker.run(source, catalog, options, is_cancelled)


var button: Button
var status: Label
var progress_bar: ProgressBar
var cancel_button: Button
var close_button: Button
var list: ItemList

var _panel: PanelScript
var _task := TaskScript.new()
var _job: Check
var _entry: PanelScript.Entry   # the tab that was checked
var _text: String = ""          # the text that was checked
var _result: Dictionary = {}


func _init(panel: PanelScript) -> void:
	_panel = panel
	button = Button.new()
	button.text = "Check mix"
	button.tooltip_text = "Render every state of this tab's text and say what clips, what is silent, what is cut off and what it costs."
	button.pressed.connect(check)
	var top := panel.tabs.get_parent()
	top.add_child(button)
	top.move_child(button, panel.tabs.get_index())

	var header := HBoxContainer.new()
	add_child(header)
	status = Label.new()
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status.clip_text = true
	status.mouse_filter = Control.MOUSE_FILTER_PASS
	header.add_child(status)
	progress_bar = ProgressBar.new()
	progress_bar.custom_minimum_size.x = 160.0
	progress_bar.max_value = 1.0
	progress_bar.step = 0.01
	header.add_child(progress_bar)
	cancel_button = Button.new()
	cancel_button.text = "Cancel"
	cancel_button.pressed.connect(cancel)
	header.add_child(cancel_button)
	close_button = Button.new()
	close_button.text = "Close"
	close_button.pressed.connect(close)
	header.add_child(close_button)
	list = ItemList.new()
	list.custom_minimum_size.y = LIST_HEIGHT
	list.auto_height = false
	list.item_selected.connect(_on_selected)
	list.item_activated.connect(_on_selected)
	add_child(list)

	_task.finished.connect(_on_finished)
	panel.entry_closed.connect(_on_entry_closed)
	panel.refreshed.connect(_refresh)
	panel.add_child(self)
	visible = false
	set_process(false)
	_refresh()


## Checks the current tab's text. A check that runs is dropped.
func check() -> void:
	var entry := _panel.current_entry()
	if entry == null:
		return
	_watch(entry)
	_text = entry.editor.get_text()
	_result = {}
	list.clear()
	visible = true
	if not ClassDB.class_exists("AudioSynthPlayer"):
		status.text = "The Godot Synth native library is not loaded."
		return
	var catalog := TimelineCatalogScript.new()
	catalog.prepare(CatalogScript.load_project(), MixCheckScript.needed_instruments(_text))
	_job = Check.new()
	_job.source = _text
	_job.catalog = catalog
	_task.request(_job)
	set_process(true)
	_refresh()


func is_checking() -> bool:
	return _job != null


## The result shown, as CueMixCheck.run() gives it; empty without one.
func get_result() -> Dictionary:
	return _result


func cancel() -> void:
	if _job == null:
		return
	_task.cancel()
	_job = null
	status.text = "Check cancelled."
	_refresh()


func close() -> void:
	cancel()
	_watch(null)
	_result = {}
	list.clear()
	visible = false


## Stops the work and waits for it. Call it before the panel goes.
func shutdown() -> void:
	_task.stop()
	_job = null
	set_process(false)


func _process(_delta: float) -> void:
	if _job != null:
		progress_bar.value = _job.progress
	_task.poll()
	if not _task.is_busy():
		set_process(false)


func _on_finished(job: TaskScript.Job) -> void:
	if job != _job:
		return
	_job = null
	_result = (job as Check).result
	_show_result()
	_refresh()


func _show_result() -> void:
	list.clear()
	if _result.is_empty():
		return
	if not _result["ok"]:
		for d: Dictionary in _result["diagnostics"]:
			_add_row("%s: %s" % [d.get("severity", "error"), d.get("message", "")], int(d.get("line", 0)), int(d.get("col", 0)))
		return
	for finding: Dictionary in _result["findings"]:
		_add_row("%s: %s" % [finding["severity"], finding["message"]], finding["line"], 0)
	# The numbers, under the findings.
	for text: String in MixCheckScript.report(_result, "").slice(1 + (_result["findings"] as Array).size()):
		_add_row(text.strip_edges(), 0, 0)


func _add_row(text: String, line: int, column: int) -> void:
	var shown := "line %d: %s" % [line, text] if line > 0 else text
	var index := list.add_item(shown)
	list.set_item_tooltip(index, _wrap(shown))
	list.set_item_metadata(index, Vector2i(line, column))


static func _wrap(text: String, width: int = 80) -> String:
	var out := ""
	var used := 0
	for word: String in text.split(" "):
		if used > 0 and used + word.length() > width:
			out += "\n"
			used = 0
		elif used > 0:
			out += " "
			used += 1
		out += word
		used += word.length()
	return out


func _on_selected(index: int) -> void:
	var at: Vector2i = list.get_item_metadata(index)
	if at.x <= 0 or _entry == null:
		return
	line_requested.emit()
	_panel.tabs.current_tab = _panel.entries.find(_entry)
	_entry.editor.goto(at.x, at.y)


func _watch(entry: PanelScript.Entry) -> void:
	if entry == _entry:
		return
	if _entry != null and is_instance_valid(_entry.editor):
		_entry.editor.text_changed.disconnect(_refresh)
	_entry = entry
	if _entry != null:
		_entry.editor.text_changed.connect(_refresh)


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	if entry == _entry:
		close()
	_refresh()


func _refresh() -> void:
	button.disabled = _panel.current_entry() == null
	var running := _job != null
	progress_bar.visible = running
	cancel_button.visible = running
	close_button.visible = not running
	if _entry == null:
		return
	var file := _entry.doc.path.get_file()
	if running:
		status.text = "Checking %s..." % file
	elif not _result.is_empty():
		if not _result["ok"]:
			status.text = "%s has errors and was not checked." % file
		elif MixCheckScript.has_warnings(_result):
			status.text = "Mix check of %s: see the warnings." % file
		else:
			status.text = "Mix check of %s: no warnings." % file
		if _entry.editor.get_text() != _text:
			status.text += " The text has changed since this check."
	status.tooltip_text = status.text
