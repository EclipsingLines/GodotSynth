@tool
extends MarginContainer
## Playback in the Cue dock: connects cue_controls.gd and cue_audition_player.gd to the tabs of
## cue_editor_panel.gd. It plays the text of a tab as it is, saved or not, and stops when that tab
## closes or the dock is hidden. It does not use EditorInterface.
##
## Alt+Enter plays the current tab, or updates what plays from it; Alt+Period stops. Both only while
## the keyboard focus is in the dock. On a layout where the period needs Shift, Alt+Shift with that
## key stops too.

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const ControlsScript = preload("res://addons/godot_synth/cue/controls/cue_controls.gd")
const AuditionPlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")

## The user switched the lighting of words on or off. For remembering it.
signal lights_committed(on: bool)

const PLAY_KEY := KEY_MASK_ALT | KEY_ENTER
const STOP_KEY := KEY_MASK_ALT | KEY_PERIOD

var controls: ControlsScript
var player: AuditionPlayerScript
## Whether the words light up in the text as their notes are heard.
var lights_box: CheckBox

var _panel: PanelScript
var _playing: PanelScript.Entry
var _played_text: String = ""
var _preview: bool = false   # what plays is not the tab's text, see play_text()
var _unchecked: bool = false   # the playing tab's text is newer than its diagnostics
var _sounds_changed: bool = false
var _failed: PanelScript.Entry   # the tab an error message of Play or Update is about
var _failed_text: String = ""
var _failed_update: bool = false
var _held_key: Key = KEY_NONE   # the key of a shortcut the dock took, while it is down


func _init(panel: PanelScript, audition_player: AuditionPlayerScript) -> void:
	_panel = panel
	player = audition_player
	controls = ControlsScript.new()
	add_child(controls)
	controls.play_button.tooltip_text = "Play this tab's text from the start, saved or not (Alt+Enter)."
	controls.stop_button.tooltip_text = "Stop the music (Alt+Period)."
	controls.update_button.tooltip_text += " (Alt+Enter)"
	controls.set_target(player)
	lights_box = CheckBox.new()
	lights_box.text = "Light notes"
	lights_box.tooltip_text = "Light up each word in the text when its note is heard."
	lights_box.button_pressed = true
	lights_box.toggled.connect(_on_lights_toggled)
	controls.play_button.get_parent().add_child(lights_box)
	set_process(false)
	controls.play_requested.connect(play)
	controls.update_requested.connect(update)
	player.changed.connect(_on_player_changed)
	panel.entry_closed.connect(_on_entry_closed)
	panel.refreshed.connect(_refresh)
	panel.set_side(self)
	_refresh()


## Plays the current tab from the start.
func play() -> void:
	var entry := _panel.current_entry()
	if entry == null:
		return
	_start(entry, false)


## Plays [param text], a version of the current tab's text that is not in the tab, from
## [param state]. It counts as playing that tab, but no words light up. False when it did not
## start; the controls then say why.
func play_text(text: String, state: String) -> bool:
	var entry := _panel.current_entry()
	if entry == null:
		return false
	_start(entry, false, text, state)
	return _preview and player.is_active()


## Plays the newer text of what plays, from the same state and param values.
func update() -> void:
	if _playing != null:
		_start(_playing, true)


## The tab whose text plays, null while nothing does.
func playing_entry() -> PanelScript.Entry:
	return _playing


func stop() -> void:
	if is_instance_valid(player):
		player.stop()


## Sets the switch without reporting it as the user's choice.
func set_lights(on: bool) -> void:
	lights_box.set_pressed_no_signal(on)
	if not on and _playing != null:
		_playing.editor.code.playing.clear()


func _on_lights_toggled(on: bool) -> void:
	set_lights(on)
	lights_committed.emit(on)


func _ready() -> void:
	# Godot turns processing on at ready, whatever _init() asked for.
	set_process(_playing != null)


# Also with the lights off: what was heard is then taken and dropped.
func _process(_delta: float) -> void:
	if _playing == null or not is_instance_valid(player):
		set_process(false)
		return
	var heard := player.heard_sources()
	if lights_box.button_pressed and not _preview and not heard.is_empty():
		_playing.editor.code.playing.light(heard)


## Call it when files in the project may have changed. Only this reads them again: the
## message is redrawn on every keystroke.
func check_instruments() -> void:
	_sounds_changed = player.instruments_changed()
	_refresh()


func _start(entry: PanelScript.Entry, keep: bool, preview_text: String = "", state: String = "") -> void:
	if not ClassDB.class_exists("AudioSynthPlayer"):
		controls.set_message("The Godot Synth native library is not loaded.", ControlsScript.Kind.ERROR)
		return
	_failed = entry
	var text := entry.editor.get_text() if preview_text == "" else preview_text
	_failed_text = entry.editor.get_text()
	_failed_update = keep
	if not entry.editor.diagnostics_updated.is_connected(_on_tried_text_checked):
		entry.editor.diagnostics_updated.connect(_on_tried_text_checked.bind(entry))
	var diagnostics := player.play(text, keep, state)
	var errors: Array[Dictionary] = []
	for d: Dictionary in diagnostics:
		if String(d["severity"]) == "error":
			errors.append(d)
	if not errors.is_empty():
		var first: Dictionary = errors[0]
		var where := "line %d: " % first["line"] if int(first["line"]) > 0 else ""
		controls.set_message("%s: %d error%s. %s%s" % ["Not updated, the old version plays on" if keep else "Not played",
				errors.size(), "" if errors.size() == 1 else "s", where, first["message"]], ControlsScript.Kind.ERROR)
		return
	if not player.is_active():
		controls.set_message("The cue could not be started. See the Output panel.", ControlsScript.Kind.ERROR)
		return
	_failed = null
	_sounds_changed = false
	_watch(entry)
	_preview = preview_text != ""
	if _preview:
		entry.editor.code.playing.forget()
	else:
		entry.editor.code.playing.load_text()
	set_process(true)
	_unchecked = entry.editor.is_checking()
	_played_text = entry.editor.get_text()
	_refresh()


func _watch(entry: PanelScript.Entry) -> void:
	if entry == _playing:
		return
	_unwatch()
	_playing = entry
	entry.editor.text_changed.connect(_on_text_changed)
	entry.editor.diagnostics_updated.connect(_on_diagnostics)


func _unwatch() -> void:
	if _playing == null:
		return
	if is_instance_valid(_playing.editor):
		_playing.editor.code.playing.forget()
		_playing.editor.text_changed.disconnect(_on_text_changed)
		_playing.editor.diagnostics_updated.disconnect(_on_diagnostics)
	_playing = null


func _on_player_changed() -> void:
	if not player.is_active():
		_unwatch()
		_played_text = ""
		_preview = false
		_refresh()


func _on_entry_closed(entry: PanelScript.Entry) -> void:
	if entry == _playing:
		stop()
	_refresh()


# The editor starts its check timer after this signal, so is_checking() cannot tell yet.
func _on_text_changed() -> void:
	_unchecked = true
	_refresh()


func _on_diagnostics(_diagnostics: Array) -> void:
	_unchecked = false
	_refresh()


# A corrected text: what Play said about the old one no longer holds.
func _on_tried_text_checked(diagnostics: Array, entry: PanelScript.Entry) -> void:
	if entry == _failed and not _has_errors(diagnostics) and entry.editor.get_text() != _failed_text:
		_failed = null
		_refresh()


static func _has_errors(diagnostics: Array) -> bool:
	for d: Dictionary in diagnostics:
		if String(d["severity"]) == "error":
			return true
	return false


# The message, and whether there is something newer to hear.
func _refresh() -> void:
	controls.play_button.disabled = _panel.current_entry() == null
	if _playing == null or not player.is_active():
		controls.set_update(false)
		# Why the last Play failed stays while its tab is shown and the text is not corrected.
		# A failed Update says that the old version plays on, which it no longer does.
		if _failed == null or _failed != _panel.current_entry() or _failed_update:
			_failed = null
			controls.set_message("")
		return
	var file := _playing.doc.path.get_file()
	var text_changed := _playing.editor.get_text() != _played_text
	var has_errors := _has_errors(_playing.editor.diagnostics)
	var message := "Playing " + file + (" with the take." if _preview else ".")
	var kind := ControlsScript.Kind.INFO
	if text_changed and not _unchecked and has_errors:
		message += " The new text has errors; the last version plays on."
		kind = ControlsScript.Kind.WARNING
	elif text_changed:
		message += " The text changed."
	elif _sounds_changed:
		message += " Its instruments changed."
	if AudioServer.get_driver_name() == "Dummy":
		message += " No audio device, so nothing is heard."
		kind = ControlsScript.Kind.WARNING
	controls.set_message(message, kind)
	controls.set_update(text_changed or _sounds_changed, not text_changed or (not _unchecked and not has_errors))


func _input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null:
		return
	var which := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	if which == _held_key:
		if key.echo:
			# Its repeats would type into a text field, wherever the focus is by now and
			# also once Alt is let go.
			get_viewport().set_input_as_handled()
			return
		_held_key = KEY_NONE
	if not key.pressed or not is_visible_in_tree():
		return
	var code := _shortcut(key)
	if code == KEY_NONE:
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null or not _panel.is_ancestor_of(focus):
		return
	# Also a repeat of a key that was pressed before the focus came here.
	get_viewport().set_input_as_handled()
	if key.echo:
		return
	_held_key = which
	if code == STOP_KEY:
		stop()
	elif _playing != null and _playing == _panel.current_entry() and controls.update_button.visible:
		# Also while the check of a new edit still runs: loading checks it again.
		update()
	else:
		play()


# PLAY_KEY, STOP_KEY or KEY_NONE.
static func _shortcut(key: InputEventKey) -> int:
	var code := key.get_keycode_with_modifiers()
	if code == KEY_MASK_ALT | KEY_ENTER or code == KEY_MASK_ALT | KEY_KP_ENTER:
		return PLAY_KEY
	if code == STOP_KEY:
		return STOP_KEY
	# Where the period needs Shift (French AZERTY), by the character it types.
	if key.alt_pressed and key.shift_pressed and not key.ctrl_pressed and not key.meta_pressed \
			and key.unicode == ".".unicode_at(0):
		return STOP_KEY
	return KEY_NONE


# Hidden, there is nothing to stop the music with. Deferred: moving the dock hides it for a moment.
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_EXIT_TREE:
		_stop_if_hidden.call_deferred()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN and _panel != null:
		check_instruments.call_deferred()


func _stop_if_hidden() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		stop()
