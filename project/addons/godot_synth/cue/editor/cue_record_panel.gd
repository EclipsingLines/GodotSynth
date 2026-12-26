@tool
extends VBoxContainer
## "Record" in the Cue dock: plays along on a MIDI keyboard, the computer keyboard or the drawn
## keys, in time with the cue that plays or a click, and writes what was played into a state
## (cue_take.gd, cue_take_insert.gd). It does not use EditorInterface.
##
## The time of a note is [code]clock() - start[/code] in cycles, where clock() is
## [method CuePlayer.get_heard_cycle] of the cue (or click) that is heard. That position is already
## what leaves the speakers, the output latency taken off, so nothing more is subtracted here: a key
## struck with a beat that is heard lands on that beat. The delay of the keyboard itself and up to
## one editor frame are not compensated; the grid absorbs them.

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const AuditionScript = preload("res://addons/godot_synth/cue/editor/cue_audition.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")
const Take = preload("res://addons/godot_synth/cue/editor/cue_take.gd")
const Insert = preload("res://addons/godot_synth/cue/editor/cue_take_insert.gd")
const NotesPlayer = preload("res://addons/godot_synth/audition/audition_player.gd")
const Piano = preload("res://addons/godot_synth/audition/audition_piano.gd")
const Keys = preload("res://addons/godot_synth/audition/audition_keys.gd")
const MidiDevices = preload("res://addons/godot_synth/midi/synth_midi_devices.gd")
const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

enum Mode { IDLE, COUNT_IN, RECORDING, PREVIEW }

const BARS: Array[int] = [1, 2, 4, 8]
const MONITOR_DB := -12.0

var mode: Mode = Mode.IDLE
## The take: {on, off, note, velocity}, times in cycles since recording began.
var take: Array[Dictionary] = []
## What the take reads as now: the result of cue_take.gd.
var result: Dictionary = {}
## Returns the heard position in cycles. Set while a take runs; tests set [member clock_source].
var clock: Callable = Callable()
## For tests: used instead of the player's clock.
var clock_source: Callable = Callable()

var instrument_box: OptionButton
var bars_box: OptionButton
var grid_box: OptionButton
var click_box: CheckBox
var record_button: Button
var stop_button: Button
var insert_button: Button
var listen_button: Button
var discard_button: Button
var status: Label
var preview: TextEdit
var piano: Piano
var notes_player: NotesPlayer
## The inspector's audition player, if there is one: its MIDI keyboard is kept quiet during a take.
var inspector_player: NotesPlayer

var _panel: PanelScript
var _audition: AuditionScript
var _click: PlayerScript
var _catalog: CueCatalog
var _entry: PanelScript.Entry
var _held: Dictionary = {}       # source -> {on, note, velocity}
var _keys: Dictionary = {}       # physical key codes this panel took, while they are down
var _start: float = 0.0          # the cycle where recording begins
var _end: float = 0.0
var _beats: int = 4
var _beat_unit: int = 4
var _offset: int = 0             # the bar of the loop at _start
var _last_time: float = 0.0
var _bars: int = 2
var _midi_opened: bool = false
var _bpm: float = 120.0
var _mouse_note: int = -1
var _state: String = ""          # the state that played when the take began


func _init(panel: PanelScript, audition: AuditionScript = null) -> void:
	_panel = panel
	_audition = audition
	_click = PlayerScript.new()
	_click.name = "SynthCueClick"
	add_child(_click)
	notes_player = NotesPlayer.new()
	notes_player.name = "SynthCueRecordNotes"
	add_child(notes_player)

	var row := HFlowContainer.new()
	add_child(row)
	instrument_box = _option(row, "Instrument", [])
	instrument_box.item_selected.connect(func(_index: int) -> void: _choose_instrument())
	bars_box = _option(row, "Bars", BARS.map(func(count: int) -> String: return str(count)))
	bars_box.select(1)
	grid_box = _option(row, "Grid", Take.GRIDS)
	grid_box.item_selected.connect(func(_index: int) -> void: _write_take())
	grid_box.tooltip_text = "The note value the notes are moved onto, or auto. Changing it rewrites the same take."
	click_box = CheckBox.new()
	click_box.text = "Click"
	click_box.button_pressed = true
	click_box.tooltip_text = "A metronome while no cue plays."
	row.add_child(click_box)
	record_button = _button(row, "Record", record)
	record_button.tooltip_text = "One bar of count-in, then the chosen bars. Plays along with the cue if it plays."
	stop_button = _button(row, "Stop", stop)
	insert_button = _button(row, "Insert", insert)
	insert_button.tooltip_text = "Write the lines into the state with the caret (else the one that plays)."
	listen_button = _button(row, "Listen", listen)
	listen_button.tooltip_text = "Play the cue with the lines in it, without changing the text."
	discard_button = _button(row, "Discard", discard)

	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.x = 100.0
	add_child(status)
	preview = TextEdit.new()
	preview.editable = false
	preview.custom_minimum_size.y = 64.0
	add_child(preview)
	piano = Piano.new(notes_player, null, maxf(1.0, get_theme_default_base_scale()))
	add_child(piano)
	notes_player.state_changed.connect(_on_notes_changed)
	set_process(false)
	set_process_input(false)
	panel.entry_closed.connect(_on_entry_closed)
	_refresh()


func _ready() -> void:
	set_process(mode == Mode.COUNT_IN or mode == Mode.RECORDING)
	set_process_input(false)
	# It only plays held notes here; its own _process() is for the inspector.
	notes_player.set_process(false)


## Reads the project's instruments again. Called whenever the panel is shown.
func load_instruments() -> void:
	if not ClassDB.class_exists("AudioSynthPlayer"):
		return
	var chosen := instrument()
	_catalog = CatalogScript.load_project()
	instrument_box.clear()
	for name: String in _catalog.instrument_names():
		if not _catalog.is_silent(name):
			instrument_box.add_item(name)
	for i in instrument_box.item_count:
		if instrument_box.get_item_text(i) == chosen or (chosen == "" and instrument_box.get_item_text(i) == "lead"):
			instrument_box.select(i)
	_choose_instrument()


func instrument() -> String:
	return instrument_box.get_item_text(instrument_box.selected) if instrument_box.selected >= 0 else ""


func is_taking() -> bool:
	return mode == Mode.COUNT_IN or mode == Mode.RECORDING


## Starts the count-in.
func record() -> void:
	var entry := _panel.current_entry()
	if is_taking():
		return
	if entry == null:
		_say("Open a .cue file first.")
		return
	if _catalog == null:
		load_instruments()
	if instrument() == "":
		_say("There is no instrument to play.")
		return
	var parsed: Dictionary = ParserScript.parse(entry.editor.get_text())
	if not parsed["ok"]:
		# Its tempo and meter cannot be known, and the take could not be inserted.
		_say("The cue has a syntax error on line %d. Fix it, then record." % parsed["diagnostics"][0]["line"])
		return
	discard()
	_entry = entry
	_bars = BARS[bars_box.selected]
	var origin := 0.0
	_state = ""
	var playing := _audition != null and _audition.player.is_active()
	if playing:
		var heard_now: Dictionary = _audition.player.player.conductor.heard_span(_audition.player.player.get_heard_cycle())
		_state = heard_now.get("state", "")
	var meter := _meter(parsed["ast"], Insert.target_state(entry.editor.get_text(), _caret_line(), _state))
	_bpm = meter["bpm"]
	_beats = meter["beats"]
	_beat_unit = meter["unit"]
	if playing:
		var player := _audition.player.player
		clock = player.get_heard_cycle
		_beats = player.conductor.beats_per_bar
		var span: Dictionary = player.conductor.heard_span(player.get_heard_cycle())
		origin = float(span.get("origin", 0.0))
		# The tempo as heard now, which the game or a glide may have moved.
		_bpm = player.get_tempo()
	else:
		var diagnostics := _click.play(click_source(meter, click_box.button_pressed))
		if not _click.is_active() and not clock_source.is_valid():
			_say("The click could not be started." if diagnostics.is_empty() else diagnostics[0]["message"])
			return
		clock = func() -> float: return _click.player.get_heard_cycle()
	if clock_source.is_valid():
		clock = clock_source
	# One whole bar of count-in at least, then on the next bar of the pattern.
	var now: float = clock.call()
	var bar := ceili(now + 1.0 - origin - 0.001)
	_start = origin + bar
	# Along with the cue the loop keeps step with the pattern; alone, it starts where the take does.
	_offset = posmod(bar, _bars) if playing else 0
	_end = _start + _bars
	_last_time = now
	mode = Mode.COUNT_IN
	set_process(true)
	set_process_input(true)
	_open_midi()
	record_button.release_focus()
	_say("Count-in...")
	_refresh()


## Ends the take now, held notes with it, and shows what it reads as.
func stop() -> void:
	if not is_taking():
		return
	var recorded := mode == Mode.RECORDING or not take.is_empty() or not _held.is_empty()
	var now := minf(_time(), _end - _start)
	for source: String in _held.keys():
		_release(source, now)
	notes_player.stop_all()
	_click.stop()
	_close_midi()
	set_process(false)
	set_process_input(not _keys.is_empty())
	mode = Mode.PREVIEW if recorded else Mode.IDLE
	_write_take()
	if not recorded:
		_say("Stopped in the count-in: nothing was recorded.")
	_refresh()


func discard() -> void:
	if is_taking():
		stop()
	take.clear()
	result = {}
	preview.text = ""
	mode = Mode.IDLE
	_say("")
	_refresh()


## Writes the lines of the take into the text, as one undo step.
func insert() -> bool:
	var entry := _panel.current_entry()
	if mode != Mode.PREVIEW or not result.get("ok", false) or entry == null:
		return false
	if entry.read_only:
		_say("This file is read-only.")
		return false
	var code := entry.editor.code
	var placed := Insert.insert(code.text, result["lines"], code.get_caret_line(), _state)
	if not placed["ok"]:
		_say(placed["error"].left(1).to_upper() + placed["error"].substr(1) + ".")
		return false
	var at: int = placed["line"]
	code.begin_complex_operation()
	code.remove_secondary_carets()
	code.deselect()
	if at < code.get_line_count():
		code.insert_text(placed["block"] + "\n", at, 0)
	else:
		code.insert_text("\n" + placed["block"], at - 1, code.get_line(at - 1).length())
	code.end_complex_operation()
	mode = Mode.IDLE
	take.clear()
	result = {}
	preview.text = ""
	_say("Inserted into state %s. Undo takes it out again." % placed["state"])
	_refresh()
	return true


## Plays the cue with the lines in it, in the state that would get them, as Play in the dock would.
func listen() -> void:
	var entry := _panel.current_entry()
	if _audition == null or entry == null or not result.get("ok", false):
		return
	var placed := Insert.insert(entry.editor.get_text(), result["lines"], _caret_line(), _state)
	if not placed["ok"]:
		_say(placed["error"].left(1).to_upper() + placed["error"].substr(1) + ".")
		return
	if _audition.play_text(placed["source"], placed["state"]):
		_say("Playing the cue with the take in state %s." % placed["state"])
	else:
		_say(_audition.controls.message_label.text)


## Stops everything: the plugin is removed or a scene is run.
func shutdown() -> void:
	if is_taking():
		stop()
	_release_keys()
	piano.release_mouse()
	notes_player.stop_all()


## The cue that keeps time while nothing else plays.
static func click_source(meter: Dictionary, audible: bool) -> String:
	var beats: int = meter["beats"]
	var header := "tempo %s %d/%d\nstate click:\n  " % [String.num(meter["bpm"], 3).trim_suffix(".0"), beats, meter["unit"]]
	if not audible:
		return header + "silence\n"
	var accents := PackedStringArray(["0.9"])
	for i in beats - 1:
		accents.append("0.4")
	return header + "s(\"hat*%d\").velocity(\"%s\")\n" % [beats, " ".join(accents)]


# The file's meter, and the tempo of [param state] or else of the file.
func _meter(ast: Dictionary, state: String) -> Dictionary:
	var compiled: Dictionary = LibScript.compile(ast, 0)
	var meter := {"bpm": 120.0, "beats": 4, "unit": 4}
	meter.merge(compiled.get("tempo", {}), true)
	meter["bpm"] = float((compiled.get("tempos", {}) as Dictionary).get(state, meter["bpm"]))
	return meter


func _caret_line() -> int:
	var entry := _panel.current_entry()
	return 0 if entry == null else entry.editor.code.get_caret_line()


func _process(_delta: float) -> void:
	if not is_taking():
		set_process(false)
		return
	var now: float = clock.call() if _clock_alive() else -1.0e9
	# The music was stopped or started over.
	if now < _last_time - 0.25:
		stop()
		return
	_last_time = now
	if mode == Mode.COUNT_IN:
		if now >= _start:
			mode = Mode.RECORDING
		else:
			_say("Count-in: %d" % maxi(1, ceili((_start - now) * _beats)))
	if mode == Mode.RECORDING:
		if now >= _end:
			stop()
			return
		var at := now - _start
		_say("Recording: bar %d of %d, beat %d" % [floori(at) + 1, _bars, floori(fposmod(at, 1.0) * _beats) + 1])


func _clock_alive() -> bool:
	if clock_source.is_valid():
		return true
	if _click.is_active():
		return true
	return _audition != null and _audition.player.is_active() and clock.get_object() == _audition.player.player


func _time() -> float:
	return (float(clock.call()) if _clock_alive() else _last_time) - _start


func _press(source: String, note: int, velocity: float) -> void:
	_release(source, _time())
	_held[source] = {"on": _time(), "note": note, "velocity": velocity}


func _release(source: String, at: float) -> void:
	if not _held.has(source):
		return
	var held: Dictionary = _held[source]
	_held.erase(source)
	# Let go in the count-in: that was practice.
	if at * _beats < -Take.EARLY:
		return
	take.append({"on": held["on"], "off": maxf(at, held["on"]), "note": held["note"], "velocity": held["velocity"]})


func _play(source: String, note: int, velocity: float) -> void:
	var drums := _catalog.role(instrument()) == "drums"
	var sounds := _catalog.default_note(instrument()) if drums else note
	notes_player.note_on(source, sounds, velocity)
	_press(source, note, velocity)


func _lift(source: String) -> void:
	notes_player.note_off(source)
	if is_taking():
		_release(source, _time())


# The drawn keys talk to the notes player themselves.
func _on_notes_changed() -> void:
	var note := notes_player.held_note(Piano.MOUSE_SOURCE)
	if note == _mouse_note:
		return
	var last := _mouse_note
	_mouse_note = note
	if not is_taking():
		return
	if last >= 0:
		_release(Piano.MOUSE_SOURCE, _time())
	if note >= 0:
		_press(Piano.MOUSE_SOURCE, note, notes_player.velocity)


func _input(event: InputEvent) -> void:
	var midi := event as InputEventMIDI
	if midi != null:
		if not is_taking():
			return
		var source := "midi:%d:%d" % [midi.channel, midi.pitch]
		if midi.message == MIDI_MESSAGE_NOTE_ON and midi.velocity > 0:
			_play(source, midi.pitch, midi.velocity / 127.0)
		elif midi.message == MIDI_MESSAGE_NOTE_OFF or midi.message == MIDI_MESSAGE_NOTE_ON:
			_lift(source)
		return
	var key := event as InputEventKey
	if key == null:
		return
	var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	var source := "key:%d" % code
	if _keys.has(code):
		get_viewport().set_input_as_handled()
		if not key.pressed:
			_keys.erase(code)
			_lift(source)
			set_process_input(is_taking() or not _keys.is_empty())
		return
	if not is_taking() or not key.pressed or not is_visible_in_tree():
		return
	# Shortcuts stay the editor's.
	if key.ctrl_pressed or key.alt_pressed or key.meta_pressed or (code >= KEY_F1 and code <= KEY_F35):
		return
	# Every other key is taken: nothing may be typed into the cue during a take.
	get_viewport().set_input_as_handled()
	_keys[code] = true
	if key.echo:
		return
	if code == KEY_ESCAPE:
		stop()
	elif code == Keys.OCTAVE_DOWN_KEY:
		notes_player.shift_octave(-1)
	elif code == Keys.OCTAVE_UP_KEY:
		notes_player.shift_octave(1)
	else:
		var note := Keys.note_for_key(code, notes_player.base_note)
		if note >= 0:
			_play(source, note, notes_player.velocity)


# What goes up unseen (the window lost focus) must not stay down here.
func _release_keys() -> void:
	for code: int in _keys.keys():
		_lift("key:%d" % code)
	_keys.clear()
	set_process_input(is_taking())


func _notification(what: int) -> void:
	if notes_player == null:
		return
	match what:
		NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT:
			_release_keys()
		NOTIFICATION_VISIBILITY_CHANGED:
			if is_visible_in_tree():
				load_instruments()
			else:
				# Deferred: moving the dock hides it for a moment.
				_end_if_hidden.call_deferred()
		NOTIFICATION_EXIT_TREE:
			shutdown()


func _end_if_hidden() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		shutdown()


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	if entry == _entry:
		_entry = null
		discard()


func _choose_instrument() -> void:
	var name := instrument()
	if name == "" or _catalog == null:
		return
	var config := _catalog.create_configuration(name)
	notes_player.activate(config)
	notes_player.get_player().volume_db = MONITOR_DB + _catalog.trim_db(name)
	piano.config = config
	var drums := _catalog.role(name) == "drums"
	piano.tooltip_text = "Any key plays the %s." % name if drums \
			else "Play with the mouse, a MIDI keyboard, or the keys A to ; (Z and X change the octave)."
	if drums:
		_say("Drums: any key plays the %s; record one drum at a time." % name)
	elif not is_taking():
		_say("During a take, or with the drawn keys focused: A to ; play, W E T Y U O P are the black keys, Z and X change the octave.")
	_write_take()


func _write_take() -> void:
	if mode != Mode.PREVIEW:
		return
	var entry := _panel.current_entry()
	var source := "" if entry == null else entry.editor.get_text()
	result = Take.build(take, {"instrument": instrument(), "catalog": _catalog, "bars": _bars,
			"grid": grid_box.get_item_text(grid_box.selected), "beats": _beats, "beat_unit": _beat_unit, "bpm": _bpm,
			"offset": _offset, "flats": not RegEx.create_from_string("(?m)^\\s*key\\s+[A-Ga-g]#").search(source)})
	preview.text = result["text"]
	var messages := PackedStringArray()
	if result["ok"]:
		var count: int = result["notes"].size()
		messages.append("%d note%s, %d moved onto the grid." % [count, "" if count == 1 else "s", result["moved"]])
		messages.append_array(PackedStringArray(result["warnings"]))
	else:
		messages.append_array(PackedStringArray(result["warnings"]))
		messages.append(result["error"])
		if take.is_empty():
			mode = Mode.IDLE
	_say("  ".join(messages))
	_refresh()


# The inputs are shared with the inspector's MIDI button. While a take runs, its player stays quiet,
# or every note would sound twice.
func _open_midi() -> void:
	if inspector_player != null:
		inspector_player.set_midi_muted(true)
	if not _midi_opened:
		MidiDevices.acquire()
		_midi_opened = true


func _close_midi() -> void:
	if inspector_player != null:
		inspector_player.set_midi_muted(false)
	if _midi_opened:
		MidiDevices.release()
		_midi_opened = false


func _say(message: String) -> void:
	status.text = message


func _refresh() -> void:
	var taking := is_taking()
	var has_lines: bool = mode == Mode.PREVIEW and result.get("ok", false)
	record_button.disabled = taking
	stop_button.disabled = not taking
	insert_button.disabled = not has_lines
	listen_button.disabled = not has_lines or _audition == null
	discard_button.disabled = mode != Mode.PREVIEW
	preview.visible = mode == Mode.PREVIEW
	instrument_box.disabled = taking
	bars_box.disabled = taking or mode == Mode.PREVIEW


static func _button(parent: Control, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE   # Space and Enter must not press it during a take
	button.pressed.connect(action)
	parent.add_child(button)
	return button


static func _option(parent: Control, label: String, items: Array) -> OptionButton:
	var box := HBoxContainer.new()
	parent.add_child(box)
	var text := Label.new()
	text.text = label
	box.add_child(text)
	var option := OptionButton.new()
	for item: String in items:
		option.add_item(item)
	box.add_child(option)
	return option
