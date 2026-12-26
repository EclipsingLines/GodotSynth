@tool
extends VBoxContainer
## The Cue dock's timeline: renders the open tab with a scripted scenario on a worker thread, shows
## what it plays, plays it and writes it to a WAV file. It does not use EditorInterface.
##
## Each tab keeps its own length, events, zoom and last picture.

## A note's place is about to be shown in the text: the text has to be in view.
signal text_requested

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const ViewScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_view.gd")
const ModelScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")
const TaskScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_task.gd")
const TimelineCatalogScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const ValidatorScript = preload("res://addons/godot_synth/cue/cue_validator.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const BakeScript = preload("res://addons/godot_synth/cue/cue_bake.gd")


class State:
	var bars: int = ModelScript.DEFAULT_BARS
	var markers: Array = []
	## The user changed the events, so the default ones are not made again.
	var edited: bool = false
	var compiled: Dictionary = {}
	var model: Dictionary = {}
	var result: Dictionary = {}
	var wav: AudioStreamWAV
	var roles: Dictionary = {}
	## The text and the scenario the picture was made from, for the stems.
	var source: String = ""
	var scenario: Dictionary = {}
	## What the picture was made from, "" while there is none.
	var rendered: String = ""
	var error: String = ""
	## Why there is no picture of a text that reads fine. Reading the text again does not clear it.
	var render_error: String = ""
	var pixels_per_cycle: float = 0.0
	var scroll := Vector2.ZERO
	var playhead: float = 0.0
	## The loudness lines of the last export, "" once closed.
	var summary: String = ""


var view: ViewScript
var preview_button: Button
var play_button: Button
var stop_button: Button
var bars_box: SpinBox
var event_button: MenuButton
var copy_button: Button
var reset_button: Button
var export_button: Button
var stems_button: Button
var loop_button: Button
var bake_button: Button
var bake_dialog: FileDialog
var _bake: TaskScript.Bake
var stems_dialog: FileDialog
var loop_dialog: ConfirmationDialog
var loop_state_box: OptionButton
var loop_bars_box: SpinBox
var loop_params_box: GridContainer
var loop_file_dialog: FileDialog
var volume_slider: HSlider
var status_label: Label
var summary_box: VBoxContainer
var summary_text: TextEdit
var speaker: AudioStreamPlayer
var file_dialog: FileDialog
var add_menu: PopupMenu
var value_popup: PopupPanel
var value_box: SpinBox

var _cues: PanelScript
var _audition: AuditionScript
var _states: Dictionary = {}   # entry -> State
var _entry: PanelScript.Entry
var _state: State
var _render := TaskScript.new()
var _export := TaskScript.new()
var _rendering: State
var _exporting: bool = false
var _menu_at: float = 0.0
var _menu_index: int = -1      # the marker being changed, -1 to add one
var _value_index: int = -1
var _note: String = ""         # about the last action, until the next one


func _init(cue_panel: PanelScript, audition: AuditionScript = null) -> void:
	_cues = cue_panel
	_audition = audition
	var bar := HFlowContainer.new()
	add_child(bar)
	preview_button = _button(bar, "Preview", preview, "Render this tab's text, saved or not, and show what it plays.")
	play_button = _button(bar, "Play", play, "Play the preview from the playhead. A click in the timeline moves it.")
	stop_button = _button(bar, "Stop", stop, "Stop the playback of the preview.")
	var length := Label.new()
	length.text = "Bars"
	bar.add_child(length)
	bars_box = SpinBox.new()
	bars_box.min_value = 1
	bars_box.max_value = ModelScript.SCENARIO_MAX_BARS
	bars_box.value = ModelScript.DEFAULT_BARS
	bars_box.tooltip_text = "Length of the preview."
	bars_box.value_changed.connect(func(value: float) -> void: set_bars(int(value)))
	bar.add_child(bars_box)
	event_button = MenuButton.new()
	event_button.text = "+ Event"
	event_button.flat = false
	event_button.tooltip_text = "Add a state change, a stinger or a param at the playhead. " \
			+ "A click in the Events row of the timeline adds one there."
	event_button.about_to_popup.connect(_fill_menu_button)
	event_button.get_popup().index_pressed.connect(func(i: int) -> void: _on_menu(event_button.get_popup(), i))
	bar.add_child(event_button)
	reset_button = _button(bar, "Reset events", reset_markers, "Visit each state in turn, spread evenly.")
	copy_button = _button(bar, "Copy scenario", copy_scenario,
			"Copy the length and events as the JSON that tools/cue_render.gd takes with --scenario.")
	export_button = _button(bar, "Export WAV...", _ask_export, "Write the preview to a WAV file and measure its loudness.")
	stems_button = _button(bar, "Export stems...", _ask_stems,
			"Render the preview's text and events again, as one WAV per instrument and their mix, into a folder.")
	loop_button = _button(bar, "Export loop...", _ask_loop,
			"Write one state as a WAV that loops without a gap, its tail folded onto its start.")
	bake_button = _button(bar, "Bake...", _ask_bake,
			"For slow devices: write the cue as ready-rendered loops and a new cue that plays them.")
	volume_slider = HSlider.new()
	volume_slider.custom_minimum_size.x = 70.0
	volume_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	volume_slider.tooltip_text = "Volume of the playback here. The game's volume is not changed."
	bar.add_child(volume_slider)

	status_label = Label.new()
	status_label.clip_text = true
	status_label.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(status_label)

	view = ViewScript.new()
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	view.seek_requested.connect(seek)
	view.source_requested.connect(show_in_text)
	view.add_requested.connect(_open_add_menu)
	view.move_requested.connect(move_marker)
	view.edit_requested.connect(_edit_marker)
	view.remove_requested.connect(remove_marker)
	add_child(view)

	# The summary takes the picture's place: a bottom dock has no room for both.
	summary_box = VBoxContainer.new()
	summary_box.visible = false
	summary_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	summary_box.visibility_changed.connect(func() -> void: view.visible = not summary_box.visible)
	add_child(summary_box)
	summary_text = TextEdit.new()
	summary_text.editable = false
	summary_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	summary_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	summary_text.theme_changed.connect(func() -> void:
		var color := summary_text.get_theme_color("font_color", "Label")
		if summary_text.get_theme_color("font_readonly_color") != color:
			summary_text.add_theme_color_override("font_readonly_color", color))
	summary_box.add_child(summary_text)
	_button(summary_box, "Close summary", _close_summary, "").size_flags_horizontal = Control.SIZE_SHRINK_END

	speaker = AudioStreamPlayer.new()
	speaker.finished.connect(_on_finished)
	add_child(speaker)

	add_menu = PopupMenu.new()
	add_menu.index_pressed.connect(func(i: int) -> void: _on_menu(add_menu, i))
	add_child(add_menu)
	value_popup = PopupPanel.new()
	value_box = SpinBox.new()
	value_box.step = 0.01
	value_box.custom_minimum_size.x = 120.0
	value_box.value_changed.connect(_on_value_changed)
	value_popup.add_child(value_box)
	add_child(value_popup)

	# The audition's volume is the one volume: the two sliders share their value.
	if audition != null:
		audition.controls.volume_slider.share(volume_slider)
		audition.player.changed.connect(_on_audition_changed)
	else:
		volume_slider.min_value = -48.0
		volume_slider.max_value = 6.0
		volume_slider.value = -12.0
	volume_slider.value_changed.connect(func(db: float) -> void: speaker.volume_db = db)

	_render.finished.connect(_on_rendered)
	_export.finished.connect(_on_exported)
	cue_panel.refreshed.connect(_on_cues_refreshed)
	cue_panel.entry_closed.connect(_on_entry_closed)
	set_process(false)
	_on_cues_refreshed()


## Renders the current tab.
func preview() -> void:
	if _state == null:
		return
	if not ClassDB.class_exists("AudioSynthPlayer"):
		_state.error = "The Godot Synth native library is not loaded."
		_refresh()
		return
	_note = ""
	_close_summary()
	_state.render_error = ""
	var source := _entry.editor.get_text()
	var catalog := CatalogScript.load_project()
	if not _compile(source, catalog):
		# An older render must not put its picture over the error.
		if _rendering == _state:
			_render.cancel()
			_rendering = null
		stop()
		_state.model = {}
		_state.result = {}
		_state.wav = null
		_state.rendered = ""
		_show()
		return
	var scenario := current_scenario()
	var scan := ScanScript.instruments(ParserScript.parse(source)["ast"])
	var job := TaskScript.Render.new()
	job.source = source
	job.scenario = scenario
	job.catalog = TimelineCatalogScript.new()
	job.catalog.prepare(catalog, scan)
	_state.roles = {}
	for group: Variant in scan:
		for name: String in scan[group]:
			job.instruments[name] = {"role": catalog.role(name), "silent": catalog.is_silent(name)}
			if not catalog.role(name).is_empty():
				_state.roles[name] = catalog.role(name)
	job.set_meta("rendered", _key(source, scenario))
	job.set_meta("source", source)
	job.set_meta("scenario", scenario)
	if _rendering != null and _rendering != _state:
		_rendering.render_error = "Its render gave way to another tab's: press Preview again."
	_rendering = _state
	_render.request(job)
	set_process(true)
	_refresh()


func is_rendering() -> bool:
	return _render.is_busy()


func is_exporting() -> bool:
	return _exporting


## Whether the picture is of another text or other events than there are now.
func is_out_of_date() -> bool:
	return _state != null and _state.rendered != "" \
			and _state.rendered != _key(_entry.editor.get_text(), current_scenario())


## The picture of the current tab: the model of cue_timeline_model.gd, {} while there is none.
func model() -> Dictionary:
	return _state.model if _state != null else {}


func markers() -> Array:
	return _state.markers if _state != null else []


func current_scenario() -> Dictionary:
	if _state == null:
		return {}
	return ModelScript.scenario(_state.markers, _state.compiled, _state.bars)


func copy_scenario() -> void:
	if _state == null:
		return
	if not _compile(_entry.editor.get_text(), CatalogScript.load_project()):
		_note = "The scenario was not copied: the text has errors."
		_refresh()
		return
	DisplayServer.clipboard_set(JSON.stringify(current_scenario(), "\t", false))
	_note = "The scenario is on the clipboard."
	_refresh()


func set_bars(bars: int) -> void:
	if _state == null or bars == _state.bars:
		return
	_state.bars = clampi(bars, 1, ModelScript.SCENARIO_MAX_BARS)
	_state.render_error = ""
	bars_box.set_value_no_signal(_state.bars)
	if not _state.edited:
		_default_markers()
	_update_markers()


func add_marker(kind: String, name: String, at: float, value: float = 0.0) -> void:
	if _state == null:
		return
	_state.edited = true
	_state.markers.append({"at": at, "kind": kind, "name": name, "value": value})
	view.selected = _state.markers.size() - 1
	_update_markers()


func move_marker(index: int, at: float) -> void:
	if _state == null or index < 0 or index >= _state.markers.size():
		return
	_state.edited = true
	_state.markers[index]["at"] = at
	_update_markers()


func remove_marker(index: int) -> void:
	if _state == null or index < 0 or index >= _state.markers.size():
		return
	_state.edited = true
	_state.markers.remove_at(index)
	view.selected = -1
	_update_markers()


func reset_markers() -> void:
	if _state == null:
		return
	_compile(_entry.editor.get_text(), CatalogScript.load_project())
	_state.edited = false
	_default_markers()
	_update_markers()


func play() -> void:
	if _state == null or _state.wav == null:
		return
	if _audition != null:
		_audition.stop()
	var at := ModelScript.cycle_to_frame(_state.result["tempo_map"], _state.result["sample_rate"], _state.playhead) \
			/ float(_state.result["sample_rate"])
	if at >= _state.wav.get_length() - 0.05:
		at = 0.0
	speaker.stream = _state.wav
	speaker.volume_db = volume_slider.value
	speaker.play(at)
	set_process(true)
	_refresh()


func stop() -> void:
	if speaker.playing:
		speaker.stop()
	_refresh()


func is_playing() -> bool:
	return speaker.playing


## The bar that is heard `seconds` into the preview.
func cycle_at_seconds(seconds: float) -> float:
	var rate: int = _state.result["sample_rate"]
	return ModelScript.frame_to_cycle(_state.result["tempo_map"], rate, int(maxf(0.0, seconds) * rate))


## Moves the playhead, and what plays with it.
func seek(cycle: float) -> void:
	if _state == null:
		return
	_state.playhead = clampf(cycle, 0.0, view.length())
	view.playhead = _state.playhead
	if speaker.playing:
		play()


## Puts the caret on the word of the text that made a note of the picture (CueHap.from).
func show_in_text(from: PackedInt32Array) -> void:
	if _state == null or from.size() < 3:
		return
	var code := _entry.editor.code
	var line := from[0] - 1
	var was := _state.source.split("\n")
	if code.get_line_count() != was.size() or line >= was.size() or code.get_line(line) != was[line]:
		_note = "The text changed there: press Preview first."
		_refresh()
		return
	text_requested.emit()
	_entry.editor.goto(from[0], from[1])


## Writes the preview to `path` and shows the loudness summary when that is done.
func export_wav(path: String) -> void:
	if _state == null or _state.wav == null or _exporting:
		return
	if path.get_extension().to_lower() != "wav":
		path += ".wav"
	var job := TaskScript.Export.new()
	job.path = path
	job.cue_name = _entry.doc.path
	job.set_meta("state", _state)
	job.wav = _state.wav
	job.result = _state.result
	job.roles = _state.roles
	_exporting = true
	_note = "Writing %s and measuring it..." % path
	_export.request(job)
	set_process(true)
	_refresh()


## Renders what the preview shows again and writes its stems, <cue>_<instrument>.wav, and their
## sum, <cue>_mix.wav, into `dir`.
func export_stems(dir: String) -> void:
	if _state == null or _state.wav == null or _exporting:
		return
	var job := TaskScript.Stems.new()
	job.source = _state.source
	job.scenario = _state.scenario
	job.catalog = _ready_catalog(_state.source)
	job.dir = dir
	job.prefix = _entry.doc.path.get_file().get_basename()
	_start_export(job, "Writing stems into %s..." % dir)


## Writes `bars` bars of a state of the tab's text as a loop to `path`.
func export_loop(path: String, state_name: String, bars: int, params: Dictionary = {}) -> void:
	if _state == null or _exporting:
		return
	if path.get_extension().to_lower() != "wav":
		path += ".wav"
	var source := _entry.editor.get_text()
	if not _compile(source, CatalogScript.load_project()):
		_refresh()
		return
	var job := TaskScript.Loop.new()
	job.source = source
	job.options = {"state": state_name, "bars": bars, "params": params}
	job.catalog = _ready_catalog(source)
	job.path = path
	_start_export(job, "Writing the loop %s..." % path)


## Bakes the cue of the open tab into [param dir], a folder under res:// (see CueBake). A second
## press of the button cancels.
func bake(dir: String) -> void:
	if _state == null or _exporting:
		return
	var source := _entry.editor.get_text()
	if not _compile(source, CatalogScript.load_project()):
		_refresh()
		return
	var job := TaskScript.Bake.new()
	job.source = source
	job.dir = dir
	job.options = {"name": _bake_name()}
	var made := TimelineCatalogScript.new()
	var base := CatalogScript.load_project()
	base.add_embedded(source)
	made.prepare(base, BakeScript.parts(source))
	job.catalog = made
	_bake = job
	_start_export(job, "Baking...")


func _bake_name() -> String:
	var path: String = _entry.doc.path
	return "baked" if path.is_empty() else path.get_file().get_basename()


func _ask_bake() -> void:
	if _bake != null:
		_bake.stopped = true
		return
	if _state == null:
		return
	if bake_dialog == null:
		bake_dialog = FileDialog.new()
		bake_dialog.title = "Bake into a folder"
		bake_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		bake_dialog.access = FileDialog.ACCESS_RESOURCES
		bake_dialog.min_size = Vector2i(600, 400)
		bake_dialog.dir_selected.connect(bake)
		add_child(bake_dialog)
	bake_dialog.popup_centered()


func _on_baked(job: TaskScript.Bake, state: State) -> void:
	_bake = null
	if job.stopped:
		_note = "Bake cancelled: nothing was written."
		return
	var written := BakeScript.write(job.result, job.dir)
	if not written["ok"]:
		_note = "Not baked: " + String(written["error"])
		return
	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().scan()
	var lines := PackedStringArray(["Baked to %s (%.1f MB of sound)" % [written["cue_path"], written["bytes"] / 1048576.0]])
	lines.append_array(PackedStringArray(written["notes"]))
	_tell(state, "\n".join(lines), "Baked: " + String(written["cue_path"]))


# A catalog whose sounds are made here, for a render on the worker thread.
func _ready_catalog(source: String) -> CueCatalog:
	var made := TimelineCatalogScript.new()
	var base := CatalogScript.load_project()
	base.add_embedded(source)
	made.prepare(base, ScanScript.instruments(ParserScript.parse(source)["ast"]))
	return made


func _start_export(job: TaskScript.Job, note: String) -> void:
	job.set_meta("state", _state)
	_exporting = true
	_note = note
	_export.request(job)
	set_process(true)
	_refresh()


## Stops the playback and the work in the background. Call it before the panel goes.
func shutdown() -> void:
	stop()
	_render.stop()
	_export.stop()
	_bake = null
	_rendering = null
	_exporting = false
	set_process(false)


func _process(_delta: float) -> void:
	_render.poll()
	_export.poll()
	if _bake != null and _bake.total > 0:
		_note = "Baking: part %d of %d..." % [_bake.done, _bake.total]
		_refresh()
	if speaker.playing and _state != null and not _state.result.is_empty():
		var heard := speaker.get_playback_position() + AudioServer.get_time_since_last_mix() - AudioServer.get_output_latency()
		_state.playhead = cycle_at_seconds(heard)
		view.playhead = _state.playhead
		var x := view.x_of(_state.playhead)
		if x > view.size.x - 8.0 or x < view.gutter():
			view.scroll.x = maxf(0.0, _state.playhead - 1.0)
			view.queue_redraw()
	if not speaker.playing and not _render.is_busy() and not _export.is_busy():
		set_process(false)


static func _key(source: String, scenario: Dictionary) -> String:
	return source + "\n" + JSON.stringify(scenario)


# Parses as CueRenderer.render does, keeping what the events can name. False with _state.error set.
# With `quiet` an error is not shown: nobody asked for a picture.
func _compile(source: String, catalog: CueCatalog, quiet: bool = false) -> bool:
	catalog.add_embedded(source)
	var parsed: Dictionary = ParserScript.parse(source)
	var errors: Array = []
	if not bool(parsed.get("ok", false)):
		errors = parsed.get("diagnostics", [])
	else:
		for diagnostic: Dictionary in ValidatorScript.validate(parsed["ast"], catalog.validator_catalog()):
			if String(diagnostic.get("severity", "")) == "error":
				errors.append(diagnostic)
	var compiled: Dictionary = {}
	if errors.is_empty():
		compiled = LibScript.compile(parsed["ast"], 0)
		errors = compiled.get("errors", [])
	if not errors.is_empty():
		if not quiet:
			_state.error = _first_error(errors)
		return false
	_state.error = ""
	_state.compiled = compiled
	if not _state.edited:
		_default_markers()
	_update_markers()
	return true


# The renderer counts in frames; here it is bars that can be changed.
static func _render_error(state: State, diagnostics: Array) -> String:
	var message := _first_error(diagnostics)
	if not message.begins_with("render too long") or state.compiled.is_empty():
		return message
	var tempo: Dictionary = state.compiled["tempo"]
	var seconds := float(RendererScript.MAX_FRAMES) / float(RendererScript.default_scenario()["sample_rate"])
	var most := floori((seconds - 2.0) * float(tempo["bpm"]) / 60.0 / float(tempo["beats"]))
	return "%d bars are too long to preview at this tempo: the limit is %d minutes, about %d bars. Set Bars lower." \
			% [state.bars, floori(seconds / 60.0), most]


static func _first_error(diagnostics: Array) -> String:
	for d: Dictionary in diagnostics:
		if String(d.get("severity", "error")) == "error":
			var line := int(d.get("line", 0))
			return ("line %d: " % line if line > 0 else "") + String(d["message"])
	return "The cue has errors."


func _default_markers() -> void:
	_state.markers = ModelScript.default_markers((_state.compiled.get("states", {}) as Dictionary).keys(), _state.bars)


func _update_markers() -> void:
	var problems := PackedStringArray()
	for marker: Dictionary in _state.markers:
		problems.append("" if _state.compiled.is_empty()
				else ModelScript.marker_problem(marker, _state.compiled, float(_state.bars)))
	view.bars = _state.bars
	if not _state.compiled.is_empty():
		view.beats = int(_state.compiled["tempo"]["beats"])
	view.set_markers(_state.markers, problems)
	_refresh()


func _on_cues_refreshed() -> void:
	var entry := _cues.current_entry()
	if entry == _entry:
		_refresh()
		return
	if _state != null:
		stop()
		_state.pixels_per_cycle = view.pixels_per_cycle
		_state.scroll = view.scroll
	_entry = entry
	_state = null
	_note = ""
	if entry != null:
		if not _states.has(entry):
			_states[entry] = State.new()
			entry.editor.text_changed.connect(_on_text_changed)
		_state = _states[entry]
		bars_box.set_value_no_signal(_state.bars)
	_show()
	_read_cue()


# Puts the current tab's picture into the view.
func _show() -> void:
	if _state == null:
		view.set_model({})
		view.set_markers([], PackedStringArray())
		_show_summary()
		_refresh()
		return
	view.bars = _state.bars
	view.set_model(_state.model)
	view.pixels_per_cycle = _state.pixels_per_cycle
	view.scroll = _state.scroll
	view.playhead = _state.playhead
	view.selected = -1
	_show_summary()
	_update_markers()


func _show_summary() -> void:
	summary_text.text = _state.summary if _state != null else ""
	summary_box.visible = summary_text.text != ""


func _close_summary() -> void:
	if _state != null:
		_state.summary = ""
	_show_summary()


func _on_text_changed() -> void:
	_note = ""
	# What was wrong may be gone; Preview says again.
	if _state != null:
		_state.error = ""
		_state.render_error = ""
	_refresh()


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	var state: State = _states.get(entry)
	_states.erase(entry)
	if state != null and state == _rendering:
		_render.cancel()
		_rendering = null
	if entry == _entry:
		stop()
		_entry = null
		_state = null
		_show()


func _on_rendered(job: TaskScript.Job) -> void:
	var done := job as TaskScript.Render
	var state := _rendering
	_rendering = null
	if state == null:
		return
	if not done.result.get("ok", false):
		state.render_error = _render_error(state, done.result.get("diagnostics", []))
		state.model = {}
		state.result = {}
		state.wav = null
		state.rendered = ""
	else:
		state.error = ""
		state.render_error = ""
		state.model = done.model
		state.result = done.result
		state.wav = done.wav
		state.rendered = done.get_meta("rendered")
		state.source = done.get_meta("source")
		state.scenario = done.get_meta("scenario")
	if state == _state:
		# Zoom, scroll and playhead stay where the user has them.
		stop()
		view.set_model(state.model)
		_update_markers()


func _on_exported(job: TaskScript.Job) -> void:
	var state: State = job.get_meta("state")
	_exporting = false
	if job is TaskScript.Bake:
		_on_baked(job as TaskScript.Bake, state)
		_refresh()
		return
	if job is TaskScript.Stems:
		_on_stems(job as TaskScript.Stems, state)
		return
	if job is TaskScript.Loop:
		_on_loop(job as TaskScript.Loop, state)
		return
	var done := job as TaskScript.Export
	if done.error != OK:
		_note = "Cannot write %s: %s" % [done.path, error_string(done.error)]
	else:
		state.summary = "%s, written to %s\n%s" % [done.cue_name.get_file(), done.path,
				"\n".join(PackedStringArray(done.summary))]
		if state == _state:
			_note = "Written: " + done.path
			_show_summary()
	_refresh()


func _on_stems(done: TaskScript.Stems, state: State) -> void:
	if done.saved["error"] != "":
		_note = "No stems: " + String(done.saved["error"])
	else:
		var lines := PackedStringArray(["%d stems written to %s" % [done.saved["files"].size(), done.dir]])
		if done.saved["mix"] != "":
			var mix_peak: float = done.saved["clipped"].get(done.saved["mix"], 0.0)
			lines.append("Their sum is " + String(done.saved["mix"]).get_file()
					+ ("" if mix_peak == 0.0 else ": CLIPPED, peak %.2f of full scale" % mix_peak))
		for path: String in done.saved["files"]:
			var peak: float = done.saved["clipped"].get(path, 0.0)
			lines.append(path.get_file() + ("" if peak == 0.0 else ": CLIPPED, peak %.2f of full scale" % peak))
		if not (done.saved["silent"] as Array).is_empty():
			lines.append("Silent, so not written: " + ", ".join(PackedStringArray(done.saved["silent"])))
		_tell(state, "\n".join(lines), "Stems written: " + done.dir)
	_refresh()


func _on_loop(done: TaskScript.Loop, state: State) -> void:
	if done.error != "":
		_note = "No loop: " + done.error
	else:
		var lines := PackedStringArray(["%s: %d bars of %s as a loop, %d frames" % [done.path,
				done.result["bars"], done.result["state"], done.result["frames"].size()]])
		lines.append_array(PackedStringArray(RendererScript.loop_notes(done.result)))
		_tell(state, "\n".join(lines), "Loop written: " + done.path)
	_refresh()


func _tell(state: State, summary: String, note: String) -> void:
	state.summary = summary
	if state == _state:
		_note = note
		_show_summary()


func _on_finished() -> void:
	if _state != null:
		_state.playhead = 0.0
		view.playhead = 0.0
	_refresh()


func _on_audition_changed() -> void:
	if _audition.player.is_active():
		stop()


func _refresh() -> void:
	var has := _state != null
	var made := has and _state.wav != null
	preview_button.disabled = not has
	event_button.disabled = not has
	reset_button.disabled = not has
	copy_button.disabled = not has
	bars_box.editable = has
	play_button.disabled = not made
	stop_button.disabled = not speaker.playing
	export_button.disabled = not made or _exporting
	stems_button.disabled = not made or _exporting
	loop_button.disabled = not has or _exporting
	bake_button.disabled = _bake == null and (not has or _exporting)
	bake_button.text = "Bake..." if _bake == null else "Cancel bake"

	var message := "Open a cue file."
	var color := ""
	if has:
		var left_out := 0
		for problem: String in view.problems:
			left_out += int(problem != "")
		if _render.is_busy() and _rendering == _state:
			message = "Rendering..."
		elif _state.error != "":
			message = _state.error
			color = "error_color"
		elif _state.render_error != "":
			message = _state.render_error
			color = "error_color"
		elif _state.model.is_empty():
			message = "Press Preview to see what this cue plays."
		elif _state.wav == null:
			message = "Nothing to hear: the cue plays no sound in this preview."
		elif is_out_of_date():
			message = "Out of date: press Preview."
			color = "warning_color"
		else:
			message = "%s: %d bars." % [_entry.doc.path.get_file(), _state.result["duration_cycles"]]
		if left_out > 0 and _state.error == "":
			message += " %d event%s left out (struck through)." % [left_out, "" if left_out == 1 else "s"]
		if _note != "":
			message += " " + _note
		if speaker.playing and AudioServer.get_driver_name() == "Dummy":
			message += " No audio device, so nothing is heard."
	status_label.text = message
	status_label.tooltip_text = message
	if color != "" and has_theme_color(color, "Editor"):
		status_label.add_theme_color_override("font_color", get_theme_color(color, "Editor"))
	else:
		status_label.remove_theme_color_override("font_color")


# The events the cue offers, as items whose metadata is the marker to make.
func _fill(menu: PopupMenu) -> void:
	menu.clear()
	var catalog := CatalogScript.load_project()
	# The text as it is now; with errors, what was last understood.
	_compile(_entry.editor.get_text(), catalog, true)
	for entry: Array in [["set_state", "states", "Go to %s"], ["stinger", "stingers", "Stinger %s"], ["set_param", "params", "Set %s..."]]:
		for name: String in _state.compiled.get(entry[1], {}):
			menu.add_item(entry[2] % name)
			menu.set_item_metadata(menu.item_count - 1, {"kind": entry[0], "name": name})
	if menu.item_count == 0:
		menu.add_item("The cue has nothing to change")
		menu.set_item_disabled(0, true)


func _fill_menu_button() -> void:
	_menu_at = view.snapped_to_beat(_state.playhead)
	_menu_index = -1
	_fill(event_button.get_popup())


func _open_add_menu(at: float, screen_position: Vector2) -> void:
	if _state == null:
		return
	_menu_at = at
	_menu_index = -1
	_fill(add_menu)
	_popup_at(add_menu, screen_position)


func _edit_marker(index: int, screen_position: Vector2) -> void:
	if _state == null or index >= _state.markers.size():
		return
	var marker: Dictionary = _state.markers[index]
	if marker["kind"] == "set_param":
		_open_value(index, screen_position)
		return
	_menu_at = marker["at"]
	_menu_index = index
	_fill(add_menu)
	_popup_at(add_menu, screen_position)


func _on_menu(menu: PopupMenu, item: int) -> void:
	var chosen: Variant = menu.get_item_metadata(item)
	if not chosen is Dictionary or _state == null:
		return
	var value := 0.0
	if chosen["kind"] == "set_param":
		value = float(_state.compiled["params"][chosen["name"]]["default"])
	if _menu_index >= 0 and _menu_index < _state.markers.size():
		_state.edited = true
		_state.markers[_menu_index].merge({"kind": chosen["kind"], "name": chosen["name"], "value": value}, true)
		_update_markers()
	else:
		add_marker(chosen["kind"], chosen["name"], _menu_at, value)
		_menu_index = _state.markers.size() - 1
	if chosen["kind"] == "set_param":
		var rect := view.marker_rect(_menu_index)
		_open_value(_menu_index, view.get_screen_position() + rect.position + Vector2(0, rect.size.y))


func _open_value(index: int, screen_position: Vector2) -> void:
	var marker: Dictionary = _state.markers[index]
	var param: Dictionary = (_state.compiled.get("params", {}) as Dictionary).get(marker["name"], {})
	if param.is_empty():
		return
	_value_index = -1
	value_box.min_value = param["lo"]
	value_box.max_value = param["hi"]
	value_box.set_value_no_signal(marker["value"])
	value_box.prefix = String(marker["name"]) + " ="
	_value_index = index
	_popup_at(value_popup, screen_position)


func _popup_at(popup: Window, screen_position: Vector2) -> void:
	if not is_inside_tree() or DisplayServer.get_name() == "headless":
		return
	popup.reset_size()
	popup.position = Vector2i(screen_position)
	popup.popup()


func _on_value_changed(value: float) -> void:
	if _state == null or _value_index < 0 or _value_index >= _state.markers.size():
		return
	_state.edited = true
	_state.markers[_value_index]["value"] = value
	_update_markers()


func _ask_export() -> void:
	if file_dialog == null:
		file_dialog = FileDialog.new()
		file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		file_dialog.filters = PackedStringArray(["*.wav ; WAV files"])
		file_dialog.title = "Export the preview"
		file_dialog.current_dir = ProjectSettings.globalize_path("res://")
		file_dialog.file_selected.connect(export_wav)
		add_child(file_dialog)
	file_dialog.current_file = _entry.doc.path.get_file().get_basename() + ".wav"
	file_dialog.popup_centered_ratio(0.6)


func _ask_stems() -> void:
	if stems_dialog == null:
		stems_dialog = FileDialog.new()
		stems_dialog.access = FileDialog.ACCESS_FILESYSTEM
		stems_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		stems_dialog.title = "Export stems into a folder"
		stems_dialog.current_dir = ProjectSettings.globalize_path("res://")
		stems_dialog.dir_selected.connect(export_stems)
		add_child(stems_dialog)
	stems_dialog.popup_centered_ratio(0.6)


func _ask_loop() -> void:
	if _state == null:
		return
	if not _compile(_entry.editor.get_text(), CatalogScript.load_project()) \
			or (_state.compiled.get("states", {}) as Dictionary).is_empty():
		_refresh()
		return
	if loop_dialog == null:
		_make_loop_dialog()
	loop_state_box.clear()
	for name: String in _state.compiled["states"]:
		loop_state_box.add_item(name)
	for child: Node in loop_params_box.get_children():
		loop_params_box.remove_child(child)
		child.queue_free()
	for name: String in _state.compiled["params"]:
		var param: Dictionary = _state.compiled["params"][name]
		var label := Label.new()
		label.text = name
		loop_params_box.add_child(label)
		var box := SpinBox.new()
		box.step = 0.01
		box.min_value = param["lo"]
		box.max_value = param["hi"]
		box.value = param["default"]
		box.set_meta("param", name)
		loop_params_box.add_child(box)
	loop_dialog.popup_centered()


func _make_loop_dialog() -> void:
	loop_dialog = ConfirmationDialog.new()
	loop_dialog.title = "Export a loop"
	loop_dialog.ok_button_text = "Choose file..."
	var rows := VBoxContainer.new()
	loop_dialog.add_child(rows)
	var grid := GridContainer.new()
	grid.columns = 2
	rows.add_child(grid)
	for text: String in ["State", "Bars"]:
		var label := Label.new()
		label.text = text
		grid.add_child(label)
		if text == "State":
			loop_state_box = OptionButton.new()
			grid.add_child(loop_state_box)
		else:
			loop_bars_box = SpinBox.new()
			loop_bars_box.min_value = 1
			loop_bars_box.max_value = ModelScript.SCENARIO_MAX_BARS
			loop_bars_box.value = 4
			grid.add_child(loop_bars_box)
	loop_params_box = GridContainer.new()
	loop_params_box.columns = 2
	rows.add_child(loop_params_box)
	loop_dialog.confirmed.connect(_ask_loop_file)
	add_child(loop_dialog)


func _ask_loop_file() -> void:
	if loop_file_dialog == null:
		loop_file_dialog = FileDialog.new()
		loop_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		loop_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		loop_file_dialog.filters = PackedStringArray(["*.wav ; WAV files"])
		loop_file_dialog.title = "Export a loop"
		loop_file_dialog.current_dir = ProjectSettings.globalize_path("res://")
		loop_file_dialog.file_selected.connect(_on_loop_file)
		add_child(loop_file_dialog)
	loop_file_dialog.current_file = "%s_%s_loop.wav" % [_entry.doc.path.get_file().get_basename(),
			loop_state_box.get_item_text(loop_state_box.selected)]
	loop_file_dialog.popup_centered_ratio(0.6)


func _on_loop_file(path: String) -> void:
	var params: Dictionary = {}
	for child: Node in loop_params_box.get_children():
		if child is SpinBox:
			params[child.get_meta("param")] = (child as SpinBox).value
	export_loop(path, loop_state_box.get_item_text(loop_state_box.selected), int(loop_bars_box.value), params)


# Hidden, there is nothing to stop the sound with. Deferred: moving the dock hides it for a moment.
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_EXIT_TREE:
		_stop_if_hidden.call_deferred()
		if what == NOTIFICATION_VISIBILITY_CHANGED:
			_read_cue.call_deferred()


# The meter, to snap events to its beats, and the default events, before the first Preview.
func _read_cue() -> void:
	if _state != null and is_visible_in_tree() and ClassDB.class_exists("AudioSynthPlayer"):
		_compile(_entry.editor.get_text(), CatalogScript.load_project(), true)


func _stop_if_hidden() -> void:
	if speaker.playing and (not is_inside_tree() or not is_visible_in_tree()):
		stop()


func _input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and is_visible_in_tree() \
			and key.get_keycode_with_modifiers() == KEY_MASK_ALT | KEY_PERIOD:
		var focus := get_viewport().gui_get_focus_owner()
		if focus != null and (focus == self or is_ancestor_of(focus)):
			stop()
			get_viewport().set_input_as_handled()


static func _button(parent: Control, text: String, action: Callable, tooltip: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	button.pressed.connect(action)
	parent.add_child(button)
	return button
