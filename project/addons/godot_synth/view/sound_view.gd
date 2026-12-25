@tool
extends VBoxContainer
## The "Look" section under a configuration's play strip: what a note of the sound
## looks like. Closed it renders nothing. Open, it renders a copy of the sound on
## a worker thread shortly after the last edit. No editor classes, so that it can
## be tested in a headless run.

const Audition := preload("../audition/audition_player.gd")
const Changes := preload("../audition/audition_changes.gd")
const Debounce := preload("../audition/audition_debounce.gd")
const Keys := preload("../audition/audition_keys.gd")
const Render := preload("sound_render.gd")
const Runner := preload("sound_runner.gd")
const Plot := preload("sound_plot.gd")

const DELAY := 0.25
const RUNNER_NAME := "SynthViewRunner"
const MAX_HOLD := 6.0
const MAX_SECONDS := 8.0
## The most traces drawn until others are chosen.
const DEFAULT_TRACES := 4
## The most sounds whose earlier and kept versions are remembered.
const REMEMBERED := 8
const TAB_NAMES: Array[String] = ["Wave", "Spectrum", "Spectrogram", "Movement"]

var toggle: Button
var body: VBoxContainer
var tabs: OptionButton
var hold_box: SpinBox
var keep_button: Button
var hear_button: Button
var show_button: MenuButton
var plot: Plot
var legend: HFlowContainer
var status: Label

var _audition: Audition
var _config: SynthConfiguration
var _scale: float
var _runner: Runner
var _restart := Debounce.new(DELAY)
var _generation := 0
# What the newest request renders.
var _asked_signature := {}
var _asked_settings := ""
## How many renders this view has asked for.
var requests := 0


func _init(p_audition: Audition, p_config: SynthConfiguration, p_scale: float) -> void:
	_audition = p_audition
	_config = p_config
	_scale = p_scale

	toggle = Button.new()
	toggle.text = "Look"
	toggle.toggle_mode = true
	toggle.flat = true
	toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
	toggle.focus_mode = Control.FOCUS_NONE
	toggle.tooltip_text = "See the waveform, spectrum and modulation of a note of this sound."
	add_child(toggle)

	body = VBoxContainer.new()
	body.visible = false
	add_child(body)
	var row := HFlowContainer.new()
	body.add_child(row)
	tabs = OptionButton.new()
	tabs.focus_mode = Control.FOCUS_NONE
	for name: String in TAB_NAMES:
		tabs.add_item(name)
	row.add_child(tabs)
	var held := HBoxContainer.new()
	row.add_child(held)
	var held_label := Label.new()
	held_label.text = "Hold"
	held.add_child(held_label)
	hold_box = SpinBox.new()
	hold_box.suffix = "s"
	hold_box.min_value = 0.05
	hold_box.max_value = MAX_HOLD
	hold_box.step = 0.05
	hold_box.tooltip_text = "How long the key is held in the picture."
	held.add_child(hold_box)
	keep_button = Button.new()
	keep_button.text = "Keep"
	keep_button.toggle_mode = true
	keep_button.focus_mode = Control.FOCUS_NONE
	keep_button.tooltip_text = "Keep the present version and draw it behind later ones."
	row.add_child(keep_button)
	hear_button = Button.new()
	hear_button.text = "Hear kept"
	hear_button.focus_mode = Control.FOCUS_NONE
	hear_button.tooltip_text = "Play the kept version once. The keys and Once play the sound as it is now."
	row.add_child(hear_button)
	show_button = MenuButton.new()
	show_button.text = "Show"
	show_button.flat = false
	show_button.tooltip_text = "Which settings Movement draws."
	row.add_child(show_button)

	plot = Plot.new()
	plot.ui_scale = _scale
	plot.custom_minimum_size = Vector2(0.0, 150.0 * _scale)
	body.add_child(plot)
	legend = HFlowContainer.new()
	body.add_child(legend)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size = Vector2(100.0 * _scale, 0.0)
	status.add_theme_font_size_override("font_size", int(11.0 * _scale))
	body.add_child(status)

	toggle.toggled.connect(set_open)
	tabs.item_selected.connect(set_tab)
	hold_box.value_changed.connect(_on_hold)
	keep_button.toggled.connect(set_kept)
	hear_button.pressed.connect(hear_kept)
	show_button.get_popup().index_pressed.connect(_on_show)
	show_button.get_popup().hide_on_checkable_item_selection = false
	plot.hovered.connect(_on_hovered)
	set_process(false)


func _enter_tree() -> void:
	if not _audition.marked.is_connected(_on_marked):
		_audition.marked.connect(_on_marked)
	var memory := _audition.view_memory
	tabs.select(memory.get("tab", 0))
	plot.tab = tabs.selected as Plot.Tab
	hold_box.set_value_no_signal(_memory().get("hold", _default_hold()))
	_settings()
	toggle.set_pressed_no_signal(memory.get("open", false))
	_show_open(toggle.button_pressed)


func _exit_tree() -> void:
	if is_instance_valid(_runner):
		_runner.cancel(get_instance_id())
	# A render that was waiting is asked for again when the view comes back.
	_asked_settings = ""
	if is_instance_valid(_audition) and _audition.marked.is_connected(_on_marked):
		_audition.marked.disconnect(_on_marked)


func is_open() -> bool:
	return body.visible


func set_open(open: bool) -> void:
	_audition.view_memory.open = open
	toggle.set_pressed_no_signal(open)
	_show_open(open)


func set_tab(index: int) -> void:
	_audition.view_memory.tab = index
	tabs.select(index)
	plot.tab = index as Plot.Tab
	plot.redraw()
	_show_state()


## Pins the version shown as the one to compare with, or lets it go.
func set_kept(kept: bool) -> void:
	var memory := _memory()
	if kept and memory.has("present"):
		memory.kept = memory.present
	else:
		memory.erase("kept")
	_show_state()


func hear_kept() -> void:
	var kept: Dictionary = _memory().get("kept", {})
	if kept.is_empty():
		return
	_audition.activate(_config)
	_audition.play_other(Render.copy_of(kept.config), kept.note, kept.velocity, kept.hold, kept.seconds)


## The present version and the one drawn behind it; empty before the first render.
func get_versions() -> Array[Dictionary]:
	var memory := _memory()
	return [memory.get("present", {}), memory.get("kept", memory.get("previous", {}))]


func is_waiting() -> bool:
	return _restart.is_pending() or (is_instance_valid(_runner) and _runner.is_busy())


func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	if not _restart.is_pending() and _settings() != _asked_settings:
		_restart.request()
	if _restart.advance(delta):
		refresh()


## Renders now if the sound or the note differs from what was last asked for.
func refresh() -> void:
	if not is_open():
		return
	var signature := _signature()
	var settings := _settings()
	if signature == _asked_signature and settings == _asked_settings:
		return
	var memory := _memory()
	var shown_version: Dictionary = memory.get("present", {})
	if not shown_version.is_empty() and shown_version.signature == signature \
			and shown_version.settings == settings:
		_drop_job()
		_asked_signature = signature
		_asked_settings = settings
		_show_state()
		return
	_asked_signature = signature
	_asked_settings = settings
	if _config.create_engine() == null:
		status.text = "This sound has no engine to render."
		return
	_generation += 1
	requests += 1
	var job := Render.new()
	job.generation = _generation
	var hold := hold_box.value
	var now := Render.make_version(_config, _audition.last_note, _audition.velocity, hold,
			_seconds(hold))
	now.signature = signature
	job.prepare(now)
	# An earlier version shown with another note would compare nothing.
	for key: String in ["present", "previous", "kept"]:
		var old: Dictionary = memory.get(key, {})
		if not old.is_empty() and old.settings != settings:
			var again := Render.make_version(old.config, _audition.last_note, _audition.velocity,
					hold, _seconds(hold))
			again.signature = old.signature
			again.key = key
			job.prepare(again)
	_runner.submit(get_instance_id(), job, _on_rendered)


func _on_rendered(job: Render) -> void:
	if job.generation != _generation:
		return
	var memory := _memory()
	for version: Dictionary in job.versions:
		for key: String in ["render_config", "trace_config", "trace_note"]:
			version.erase(key)
	var now: Dictionary = job.versions[0]
	for i in range(1, job.versions.size()):
		memory[job.versions[i].key] = job.versions[i]
	var old: Dictionary = memory.get("present", {})
	if not old.is_empty() and old.signature != now.signature:
		memory.previous = old
	memory.present = now
	_show_state()


func _show_open(open: bool) -> void:
	body.visible = open
	toggle.icon = _icon("GuiTreeArrowDown" if open else "GuiTreeArrowRight")
	set_process(open)
	if not open:
		_drop_job()
		_restart.cancel()
		return
	if not is_instance_valid(_runner):
		_runner = _find_runner()
	_show_state()
	refresh()


func _drop_job() -> void:
	_generation += 1
	_asked_settings = ""
	if is_instance_valid(_runner):
		_runner.cancel(get_instance_id())


func _find_runner() -> Runner:
	var runner := _audition.get_node_or_null(RUNNER_NAME) as Runner
	if runner == null:
		runner = Runner.new()
		runner.name = RUNNER_NAME
		_audition.add_child(runner)
	return runner


func _on_marked() -> void:
	if is_open():
		_restart.request()


func _on_hold(value: float) -> void:
	_memory().hold = value
	_restart.request()


# What this sound's views remember, across inspector rebuilds.
func _memory() -> Dictionary:
	var all: Dictionary = _audition.view_memory.get_or_add("sounds", {})
	var id := _config.get_instance_id()
	var mine: Dictionary = all.get(id, {})
	# Back to the end: the oldest entry is the one to drop.
	all.erase(id)
	all[id] = mine
	while all.size() > REMEMBERED:
		all.erase(all.keys()[0])
	return mine


func _signature() -> Dictionary:
	var snapshot := Changes.take(_config)
	# The change finder leaves macro defaults out, as players take them over by
	# themselves. The picture is drawn with them.
	var sounds: Array = [_config]
	if _config is SynthLayeredConfiguration:
		for layer: SynthLayer in (_config as SynthLayeredConfiguration).layers:
			if layer != null and layer.configuration != null:
				sounds.append(layer.configuration)
	if _config is SynthDrumKitConfiguration:
		for piece: SynthDrumKitPiece in (_config as SynthDrumKitConfiguration).pieces:
			if piece != null and piece.configuration != null:
				sounds.append(piece.configuration)
	var defaults := []
	for sound: SynthConfiguration in sounds:
		for macro: SynthMacro in sound.macros:
			if macro != null:
				defaults.append(macro.default_value)
	return {"live": snapshot.live, "structural": snapshot.structural, "macros": defaults}


# Until a hold time is chosen, it follows the envelope.
func _settings() -> String:
	if not _memory().has("hold"):
		hold_box.set_value_no_signal(snappedf(_default_hold(), hold_box.step))
	return Render.settings_of(_audition.last_note, _audition.velocity, hold_box.value)


func _default_hold() -> float:
	return clampf(Audition.gate_times(_config).x, 0.05, MAX_HOLD)


# The note held and its release, within bounds: every effect and layer adds to
# the time a render takes.
func _seconds(hold: float) -> float:
	var release := Audition.gate_times(_config).y
	var amplitude: ModulatedParameter = _config.get_parameter("amplitude")
	if amplitude != null and amplitude.source is ADSR:
		release = clampf((amplitude.source as ADSR).release + 0.1, 0.2, 4.0)
	var weight := 0
	for chain: EffectChain in [_config.effect_chain, _config.master_effect_chain]:
		if chain != null:
			weight += chain.get_effects().size()
	if weight > 0:
		release += 0.4
	if _config is SynthLayeredConfiguration:
		weight += (_config as SynthLayeredConfiguration).layers.size()
	if _config is SynthDrumKitConfiguration:
		weight += 1 # One hit plays few of its pieces.
	return minf(hold + release, maxf(MAX_SECONDS if weight <= 3 else 5.0, hold + 0.2))


func _show_state() -> void:
	var versions := get_versions()
	var now := versions[0]
	var before := versions[1]
	var kept := _memory().has("kept")
	keep_button.set_pressed_no_signal(kept)
	keep_button.disabled = now.is_empty()
	hear_button.disabled = not kept
	show_button.visible = plot.tab == Plot.Tab.MOVEMENT
	var names := PackedStringArray()
	for trace: Dictionary in now.get("traces", []):
		names.append(trace.name)
	var memory := _memory()
	if not memory.has("shown") and not now.is_empty():
		memory.shown = names.slice(0, DEFAULT_TRACES)
	plot.shown = memory.get("shown", PackedStringArray())
	plot.set_data(now, before)
	_show_choices(names)
	_show_legend(now, before)
	status.text = _summary(now, before, kept)


func _summary(now: Dictionary, before: Dictionary, kept: bool) -> String:
	if now.is_empty():
		return ""
	var lines := "%s, velocity %.2f" % [Keys.note_name(now.note), now.velocity]
	if not before.is_empty():
		# Movement keeps each curve's colour.
		var mark := "Paler, wider lines" if plot.tab == Plot.Tab.MOVEMENT else "Orange"
		lines += ". %s: %s." % [mark, "the kept version" if kept else "before the last edit"]
	if plot.tab == Plot.Tab.MOVEMENT:
		for line: String in now.skipped:
			lines += "\n" + line
	return lines


func _show_choices(names: PackedStringArray) -> void:
	var popup := show_button.get_popup()
	popup.clear()
	for name: String in names:
		popup.add_check_item(name)
		popup.set_item_checked(popup.item_count - 1, plot.shown.has(name))


func _show_legend(now: Dictionary, before: Dictionary) -> void:
	for child: Node in legend.get_children():
		legend.remove_child(child)
		child.queue_free()
	legend.visible = plot.tab == Plot.Tab.MOVEMENT
	if not legend.visible or now.is_empty():
		return
	var light := Plot.is_light(get_theme_color("font_color", "Label"))
	var traces: Array = now.traces
	for index in traces.size():
		var name: String = traces[index].name
		if not plot.shown.has(name):
			continue
		var limits := Plot.range_of(name, now, before)
		var label := Label.new()
		label.text = "%s %s…%s" % [name, Plot.number_text(limits.x), Plot.number_text(limits.y)] \
				if limits.y > limits.x else "%s %s" % [name, Plot.number_text(limits.x)]
		label.add_theme_color_override("font_color", Plot.trace_color(index, light))
		label.add_theme_font_size_override("font_size", int(11.0 * _scale))
		legend.add_child(label)


func _on_show(index: int) -> void:
	var popup := show_button.get_popup()
	var name := popup.get_item_text(index)
	var names := plot.shown.duplicate()
	if names.has(name):
		names.remove_at(names.find(name))
	else:
		names.append(name)
	_memory().shown = names
	_show_state()


func _on_hovered(text: String) -> void:
	var versions := get_versions()
	status.text = text if not text.is_empty() else _summary(versions[0], versions[1], _memory().has("kept"))


func _icon(name: String) -> Texture2D:
	return get_theme_icon(name, "EditorIcons") if has_theme_icon(name, "EditorIcons") else null
