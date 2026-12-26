@tool
extends VBoxContainer
## The Cue dock's "Game" view: what the music of the running game does, controls that steer it,
## and "Save session..." for a scenario of what was played. It polls the game only while it is
## visible, and nothing here needs the Godot editor.
##
## The link to the games (set_link) is synth_live_debugger.gd, or anything with its
## active_sessions(), is_breaked(), send_to() and the signal music_received.

const Controls := preload("../cue/controls/cue_controls.gd")
const Target := preload("synth_live_music_target.gd")

## Seconds between two polls.
const INTERVAL := 0.1
## A poll without an answer is given up after this many seconds, and the next one is sent.
const TIMEOUT := 2.0
const NO_GAME := "Run the game from the editor to see its music here."
const NO_PLAYER := "The game has no CuePlayer."
const PAUSED := "The game is paused in the debugger."
const SILENT := "The game has not answered. It may have no CuePlayer or synth yet, or it is busy."
const UNLOADED := "This CuePlayer has no cue loaded."
const STOPPED := "This CuePlayer is stopped. Play calls its play()."

var controls: Controls
var target := Target.new()
var chooser: OptionButton
var save_button: Button
var status_label: Label
var info_label: Label
var pending_label: Label
## What a save said, with the command to copy.
var notice: TextEdit
var notice_dialog: AcceptDialog
var file_dialog: FileDialog
## True while another view shows what the game plays: the game is then polled although this one is
## hidden.
var watched := false

var _link: Object
var _sessions: Dictionary = {}   # id -> {players: Array, sent: msec of the open poll or -1, heard: msec}
var _choice: Array = []          # [session id, player path] the user chose, or the first that played
var _shown: Array = []           # [session id, player path] that `target` holds
var _static_id := 0
var _seq := 0
var _wait := 0.0
var _listed: Array = []          # what the chooser holds, [session id, path, loaded, playing]
var _session: Dictionary = {}    # the session reply that waits for a file name
var _asked_session := -1         # msec at which a session was asked for, -1 if none is awaited


func _init() -> void:
	var bar := HBoxContainer.new()
	add_child(bar)
	chooser = OptionButton.new()
	chooser.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chooser.fit_to_longest_item = false
	chooser.clip_text = true
	chooser.tooltip_text = "The CuePlayer of the running game that is shown."
	chooser.item_selected.connect(_on_chosen)
	bar.add_child(chooser)
	save_button = Button.new()
	save_button.text = "Save session..."
	save_button.tooltip_text = "Save what was played as a scenario file that tools/cue_render.gd renders again."
	save_button.pressed.connect(save_session)
	bar.add_child(save_button)
	status_label = _make_label()
	info_label = _make_label()
	pending_label = _make_label()
	# A window of its own: in the bottom panel a box here would push the controls out of sight.
	notice_dialog = AcceptDialog.new()
	notice_dialog.title = "Save session"
	notice = TextEdit.new()
	notice.editable = false
	notice.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	notice.custom_minimum_size = Vector2(520.0, 180.0)
	notice_dialog.add_child(notice)
	add_child(notice_dialog)
	controls = Controls.new()
	controls.size_flags_vertical = Control.SIZE_EXPAND_FILL
	controls.volume_slider.get_parent().visible = false   # the game's volume is the game's
	controls.play_button.tooltip_text = "Call play() of the CuePlayer."
	controls.stop_button.tooltip_text = "Call stop() of the CuePlayer."
	add_child(controls)
	add_child(target)   # a Node: freed with the view
	controls.set_target(target)
	controls.play_requested.connect(func() -> void: _ask("play", "", 0.0))
	target.asked.connect(_ask)
	_show()


func set_link(link: Object) -> void:
	if _link != null and _link.music_received.is_connected(receive):
		_link.music_received.disconnect(receive)
	_link = link
	_sessions.clear()
	if _link != null:
		_link.music_received.connect(receive)
	_show()


func _ready() -> void:
	_apply_theme()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_apply_theme()


func _process(delta: float) -> void:
	if not is_visible_in_tree() and not watched:
		return
	_wait -= delta
	if _wait <= 0.0:
		_wait = INTERVAL
		poll()
	_show_pending()


## Sends one poll to every game that is not stopped in the debugger and has answered the last one.
func poll() -> void:
	if _link == null:
		return
	var now := Time.get_ticks_msec()
	var active: Array = _link.active_sessions()
	for id: int in _sessions.keys():
		if not id in active:
			_sessions.erase(id)
	for id: int in active:
		var session: Dictionary = _sessions.get_or_add(id, {"players": [], "sent": -1, "heard": now, "answered": false})
		if _link.is_breaked(id):
			session["heard"] = now
			continue
		if session["sent"] >= 0 and now - int(session["sent"]) < TIMEOUT * 1000.0:
			continue
		session["sent"] = now
		_seq += 1
		var shown := id == _shown_session()
		var wanted: Variant = null
		if shown:
			wanted = _choice[1] if not _choice.is_empty() and _choice[0] == id else ""
			target.poll_seq = _seq
		_link.send_to(id, "music_poll", [{"seq": _seq, "player": wanted,
				"have": _static_id if shown and not _shown.is_empty() and _shown[0] == id else 0}])
	if _asked_session >= 0 and now - _asked_session > TIMEOUT * 1000.0:
		_asked_session = -1
		_tell("The game did not answer: the session was not saved.")
	_show()


## A message of a game. What cannot be read is dropped.
func receive(session_id: int, message: String, data: Array) -> void:
	if data.size() != 1 or not data[0] is Dictionary:
		return
	var reply: Dictionary = data[0]
	if message == "godot_synth:session":
		_receive_session(reply)
	elif message == "godot_synth:music" and _sessions.has(session_id):
		_receive_music(session_id, reply)


## Asks the game for the session of the CuePlayer that is shown; a file dialog follows.
func save_session() -> void:
	if _shown.is_empty():
		return
	_asked_session = Time.get_ticks_msec()
	_ask("session", "", 0.0)


## Writes the session the game sent to `path`.
func save_to(path: String) -> bool:
	if _session.is_empty():
		return false
	if path.get_extension().to_lower() != "json":
		path += ".json"
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_tell("Not saved: %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return false
	file.store_string(JSON.stringify(_session["scenario"], "\t", false, true) + "\n")
	file.close()
	var cue: String = _session["cue"] if not (_session["cue"] as String).is_empty() else "<cue file>"
	var lines := PackedStringArray(["Saved %s (bars: %d, events: %d). To hear it again:" % [path, int(_session["bars"]), int(_session["events"])],
			"godot --headless --path project -s ../tools/cue_render.gd -- \"%s\" --scenario \"%s\" --out \"res://session.wav\"" % [cue, path]])
	lines.append_array(PackedStringArray(_session["notes"]))
	_tell("\n".join(lines))
	return true


func _receive_session(reply: Dictionary) -> void:
	if _asked_session < 0:
		return
	_asked_session = -1
	if reply.get("error") is String:
		_tell("Not saved: " + (reply["error"] as String).left(300))
		return
	if not reply.get("scenario") is Dictionary or not reply.get("notes") is Array or not reply.get("cue") is String \
			or not reply.get("bars") is float or not reply.get("events") is int:
		_tell("Not saved: the game's answer cannot be read.")
		return
	_session = reply
	_session["notes"] = (reply["notes"] as Array).filter(func(note: Variant) -> bool: return note is String)
	if not is_inside_tree() or DisplayServer.get_name() == "headless":
		return
	if file_dialog == null:
		file_dialog = FileDialog.new()
		file_dialog.title = "Save session"
		file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		file_dialog.access = FileDialog.ACCESS_RESOURCES
		file_dialog.filters = PackedStringArray(["*.json ; Scenario"])
		file_dialog.file_selected.connect(save_to)
		add_child(file_dialog)
	file_dialog.current_file = "session.json"
	file_dialog.popup_centered_ratio(0.6)


func _receive_music(id: int, reply: Dictionary) -> void:
	var session: Dictionary = _sessions[id]
	var seq: Variant = reply.get("seq")
	if not seq is int or seq > _seq or seq <= int(session.get("seq", 0)):
		return
	var players: Variant = reply.get("players")
	if not players is Array or (players as Array).size() > 32 or not (players as Array).all(_is_entry):
		return
	session["seq"] = seq
	session["sent"] = -1
	session["heard"] = Time.get_ticks_msec()
	session["answered"] = true
	session["players"] = players
	var path: Variant = reply.get("player")
	if id == _shown_session() and path is String and not (path as String).is_empty():
		_take(id, seq, path, reply)
	elif id == _shown_session() and (players as Array).is_empty():
		_drop_shown()
	_show()


# What the reply says of one player. The first one that plays becomes the choice.
func _take(id: int, seq: int, path: String, reply: Dictionary) -> void:
	var static_data: Variant = reply.get("static", {})
	var live: Variant = reply.get("live", {})
	if not static_data is Dictionary or not live is Dictionary:
		return
	if not (static_data as Dictionary).is_empty() and not _is_static(static_data):
		return
	if not (live as Dictionary).is_empty() and not _is_live(live):
		return
	if _shown != [id, path]:
		_drop_shown()
		# Without the names the values mean nothing: they come with the next poll.
		if (static_data as Dictionary).is_empty() and not (live as Dictionary).is_empty():
			_shown = [id, path]
			return
		_shown = [id, path]
	if not (static_data as Dictionary).is_empty() and reply.get("static_id") is int:
		_static_id = reply["static_id"]
	target.take(seq, static_data, live)
	if _choice.is_empty() and bool((live as Dictionary).get("playing", false)):
		_choice = [id, path]


func _drop_shown() -> void:
	_shown = []
	_static_id = 0
	target.clear()


static func _is_entry(entry: Variant) -> bool:
	return entry is Array and entry.size() == 3 and entry[0] is String and entry[1] is bool and entry[2] is bool


static func _is_static(data: Dictionary) -> bool:
	if not data.get("cue") is String or not data.get("states") is PackedStringArray \
			or not data.get("stingers") is PackedStringArray or not data.get("params") is Array \
			or not data.get("beats") is int or int(data["beats"]) < 1:
		return false
	if (data["states"] as PackedStringArray).size() > 256 or (data["stingers"] as PackedStringArray).size() > 256 \
			or (data["params"] as Array).size() > 256:
		return false
	return (data["params"] as Array).all(func(p: Variant) -> bool:
		return p is Array and p.size() == 3 and p[0] is String and p[1] is float and p[2] is float)


static func _is_live(data: Dictionary) -> bool:
	for name: String in ["playing", "paused"]:
		if not data.get(name) is bool:
			return false
	for name: String in ["position", "tempo", "due"]:
		if not data.get(name) is float or not is_finite(data[name]):
			return false
	var entry: Variant = data.get("entry", -1.0)
	if not entry is float or not is_finite(entry):
		return false
	for name: String in ["state", "section", "pending", "key"]:
		if not data.get(name) is String:
			return false
	return data.get("values") is Array and (data["values"] as Array).all(
			func(v: Variant) -> bool: return v is float and is_finite(v))


# The game whose player is shown: the choice's while it runs, else the first with music.
func _shown_session() -> int:
	if not _choice.is_empty() and _sessions.has(_choice[0]):
		return _choice[0]
	var ids: Array = _sessions.keys()
	for id: int in ids:
		if (_sessions[id]["players"] as Array).any(func(p: Array) -> bool: return p[2]):
			return id
	return ids[0] if not ids.is_empty() else -1


func _ask(action: String, name: String, value: float) -> void:
	if _link == null or _shown.is_empty() or not _shown[0] in _link.active_sessions():
		return
	_link.send_to(_shown[0], "music_do", [{"player": _shown[1], "do": action, "name": name, "value": value}])


func _on_chosen(index: int) -> void:
	_choice = [_listed[index][0], _listed[index][1]]
	_drop_shown()
	_wait = 0.0


func _show() -> void:
	var entries: Array = []
	var several := _sessions.size() > 1
	for id: int in _sessions:
		for player: Array in _sessions[id]["players"]:
			entries.append([id, player[0], player[1], player[2]])
	if entries != _listed:
		_listed = entries
		chooser.clear()
		for entry: Array in entries:
			var text: String = (entry[1] as String).trim_prefix("/root/")
			if several:
				text = "Game %d: %s" % [int(entry[0]) + 1, text]
			if not entry[2]:
				text += " (no cue)"
			elif not entry[3]:
				text += " (stopped)"
			chooser.add_item(text)
	for i: int in _listed.size():
		if [_listed[i][0], _listed[i][1]] == _shown and chooser.selected != i:
			chooser.select(i)
	chooser.visible = _listed.size() > 1

	var id := _shown_session()
	var breaked: bool = id >= 0 and _link.is_breaked(id)
	target.frozen = breaked
	if breaked:
		controls.end_drags()   # a slider that cannot be edited gets no drag_ended
	var status := ""
	if id < 0:
		status = NO_GAME
	elif breaked:
		status = PAUSED
	elif Time.get_ticks_msec() - int(_sessions[id]["heard"]) > TIMEOUT * 1000.0:
		status = SILENT
	elif not _sessions[id]["answered"]:
		status = "Waiting for the game..."
	elif (_sessions[id]["players"] as Array).is_empty():
		status = NO_PLAYER
	elif not _shown.is_empty() and target.live.is_empty():
		status = UNLOADED
	elif not target.live.is_empty() and not target.live["playing"]:
		status = STOPPED
	if id < 0:
		_drop_shown()
		_static_id = 0
	_set_label(status_label, status)
	var usable := not _shown.is_empty() and id >= 0 and not target.live.is_empty()
	controls.visible = usable
	save_button.disabled = not usable or breaked
	controls.play_button.disabled = breaked or target.is_active()
	controls.stop_button.disabled = breaked or not target.is_active()
	for buttons: Dictionary in [controls.state_buttons, controls.stinger_buttons]:
		for button: Button in buttons.values():
			button.disabled = breaked
	for slider: HSlider in controls.param_sliders.values():
		slider.editable = not breaked

	var info := PackedStringArray()
	if usable and target.is_active():
		var section: String = target.live["section"]
		info.append("State: %s%s" % [target.get_state(), "" if section in ["", "body"] else " (%s)" % section])
		if not (target.live["key"] as String).is_empty():
			info.append("Key: " + String(target.live["key"]))
		if target.live["paused"]:
			info.append("Paused")
	if usable and not (target.static_data.get("cue", "") as String).is_empty():
		info.append(target.static_data["cue"])
	_set_label(info_label, "   ".join(info))
	_show_pending()


func _show_pending() -> void:
	var bars := target.get_pending_bars() if target.is_active() else -1.0
	_set_label(pending_label, "" if bars < 0.0 else "%s in %.1f bars" % [target.get_pending_state(), bars])


func _tell(text: String) -> void:
	notice.text = text
	if is_inside_tree() and DisplayServer.get_name() != "headless":
		notice_dialog.popup_centered()


func _apply_theme() -> void:
	if has_theme_color("accent_color", "Editor"):
		pending_label.add_theme_color_override("font_color", get_theme_color("accent_color", "Editor"))
	custom_minimum_size.x = 200.0 * get_theme_default_base_scale()
	notice.custom_minimum_size = Vector2(520.0, 180.0) * get_theme_default_base_scale()


func _make_label() -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 100.0
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.visible = false
	add_child(label)
	return label


static func _set_label(label: Label, text: String) -> void:
	if label.text != text:
		label.text = text
		label.tooltip_text = text
	label.visible = text != ""
