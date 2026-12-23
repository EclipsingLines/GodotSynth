@tool
extends MarginContainer
## Playback in the Cue dock: connects cue_controls.gd and cue_audition_player.gd to the tabs of
## cue_editor_panel.gd. It plays the text of a tab as it is, saved or not, and stops when that tab
## closes or the dock is hidden. It does not use EditorInterface.
##
## Alt+Enter plays the current tab, or updates what plays from it; Alt+Period stops. Both only while
## the keyboard focus is in the dock.

const PanelScript = preload("res://addons/godot_synth/cue/editor/cue_editor_panel.gd")
const CodeEditorScript = preload("res://addons/godot_synth/cue/editor/cue_code_editor.gd")
const ControlsScript = preload("res://addons/godot_synth/cue/controls/cue_controls.gd")
const AuditionPlayerScript = preload("res://addons/godot_synth/cue/editor/cue_audition_player.gd")

const PLAY_KEY := KEY_MASK_ALT | KEY_ENTER
const STOP_KEY := KEY_MASK_ALT | KEY_PERIOD

var controls: ControlsScript
var player: AuditionPlayerScript

var _panel: PanelScript
var _playing: PanelScript.Entry
var _played_text: String = ""
var _unchecked: bool = false   # the playing tab's text is newer than its diagnostics
var _sounds_changed: bool = false
var _failed: PanelScript.Entry   # the tab an error message of Play is about


func _init(panel: PanelScript, audition_player: AuditionPlayerScript) -> void:
	_panel = panel
	player = audition_player
	controls = ControlsScript.new()
	add_child(controls)
	controls.play_button.tooltip_text = "Play this tab's text from the start, saved or not (Alt+Enter)."
	controls.stop_button.tooltip_text = "Stop the music (Alt+Period)."
	controls.update_button.tooltip_text += " (Alt+Enter)"
	controls.set_target(player)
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


## Plays the newer text of what plays, from the same state and param values.
func update() -> void:
	if _playing != null:
		_start(_playing, true)


func stop() -> void:
	if is_instance_valid(player):
		player.stop()


## Call it when files in the project may have changed. Only this reads them again: the
## message is redrawn on every keystroke.
func check_instruments() -> void:
	_sounds_changed = player.instruments_changed()
	_refresh()


func _start(entry: PanelScript.Entry, keep: bool) -> void:
	if not ClassDB.class_exists("AudioSynthPlayer"):
		controls.set_message("The Godot Synth native library is not loaded.", ControlsScript.Kind.ERROR)
		return
	_failed = entry
	var text := entry.editor.get_text()
	var diagnostics := player.play(text, keep)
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
	_unchecked = entry.editor.is_checking()
	_played_text = text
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
		_playing.editor.text_changed.disconnect(_on_text_changed)
		_playing.editor.diagnostics_updated.disconnect(_on_diagnostics)
	_playing = null


func _on_player_changed() -> void:
	if not player.is_active():
		_unwatch()
		_played_text = ""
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


# The message, and whether there is something newer to hear.
func _refresh() -> void:
	controls.play_button.disabled = _panel.current_entry() == null
	if _playing == null or not player.is_active():
		controls.set_update(false)
		# Why the last Play failed stays while its tab is shown.
		if _failed == null or _failed != _panel.current_entry():
			_failed = null
			controls.set_message("")
		return
	var file := _playing.doc.path.get_file()
	var text_changed := _playing.editor.get_text() != _played_text
	var has_errors := false
	for d: Dictionary in _playing.editor.diagnostics:
		has_errors = has_errors or String(d["severity"]) == "error"
	var message := "Playing " + file + "."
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
	if key == null or not key.pressed or key.echo or not is_visible_in_tree():
		return
	var code := key.get_keycode_with_modifiers()
	if code == KEY_MASK_ALT | KEY_KP_ENTER:
		code = PLAY_KEY
	if code != PLAY_KEY and code != STOP_KEY:
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null or not _panel.is_ancestor_of(focus):
		return
	get_viewport().set_input_as_handled()
	if code == STOP_KEY:
		stop()
	elif _playing != null and _playing == _panel.current_entry() and controls.update_button.visible:
		# Also while the check of a new edit still runs: loading checks it again.
		update()
	else:
		play()


# Hidden, there is nothing to stop the music with. Deferred: moving the dock hides it for a moment.
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_EXIT_TREE:
		_stop_if_hidden.call_deferred()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN and _panel != null:
		check_instruments.call_deferred()


func _stop_if_hidden() -> void:
	if not is_inside_tree() or not is_visible_in_tree():
		stop()
