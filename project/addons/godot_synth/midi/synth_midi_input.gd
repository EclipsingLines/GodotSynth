@icon("res://addons/godot_synth/icons/synth_player.svg")
class_name SynthMidiInput
extends Node
## Plays an [AudioSynthPlayer] from a MIDI keyboard.
##
## Add it as a child of the player, or set [member player_path]. Handles notes, velocity, the
## sustain pedal (CC 64), all notes off and all sound off (CC 123, CC 120, which release this
## node's notes), reset all controllers (CC 121), pitch bend and the mod wheel. The computer's
## MIDI inputs are opened while a node of this class is enabled and in the tree (macOS: they stay
## open). Does nothing where Godot has no MIDI input. A game that uses this node should not call
## [method OS.open_midi_inputs] itself.

## A key was played. [param note] is after [member transpose], [param velocity] 0 to 1.
signal note_started(note: int, velocity: float)
## A note was released: its key, or the sustain pedal holding it, was let go.
signal note_stopped(note: int)

const Devices = preload("res://addons/godot_synth/midi/synth_midi_devices.gd")
const GROUP := &"_synth_midi_input"

## The player to play. Empty: the parent, if it is an [AudioSynthPlayer].
@export_node_path("AudioSynthPlayer") var player_path: NodePath:
	set(value):
		player_path = value
		if is_inside_tree():
			_follow_player()
## The MIDI channel to listen to, 1 to 16, or 0 for all of them.
@export_range(0, 16) var channel: int = 0:
	set(value):
		if value != channel:
			channel = value
			release_all()
			_pedal.clear()
## Semitones added to each key. Keys that come to lie outside 0 to 127 are not played.
@export_range(-48, 48) var transpose: int = 0
## Multiplies the velocity of each key; the result is clamped to 1.
@export_range(0.0, 2.0, 0.01, "or_greater") var velocity_scale: float = 1.0
## Off: the keyboard is ignored and what it held is released.
@export var enabled: bool = true:
	set(value):
		if value == enabled:
			return
		enabled = value
		if not is_inside_tree():
			return
		if value:
			_open()
		else:
			_shut_down()
## Semitones at the end of the pitch bend wheel; 0 ignores the wheel. Bending adds to the sound's
## "pitch" parameter for all notes of the player, and the sound's own value comes back when this
## node lets go of the player.
@export_range(0.0, 24.0, 0.1, "or_greater", "suffix:st") var bend_range: float = 2.0:
	set(value):
		bend_range = value
		_bend_pending = true
## A macro of the sound, or a parameter that takes 0 to 1, for the mod wheel. Empty: none.
@export var mod_wheel_target: StringName

static var _users := 0
static var _opened := false

var _using := false
var _held := {}   # channel * 128 + key -> {note: int, voice: SynthNoteContext, sustained: bool}
var _pedal := {}  # channel -> bool
var _player_id := 0
var _configuration: SynthConfiguration
var _bend := 0.0        # the wheel, -1 to 1
var _bent := 0.0        # semitones the player has been given
var _bend_pending := false
var _playback_id := 0   # the player's stream playback and polyphony: another has new voices
var _polyphony := 0
var _mod := -1.0        # the mod wheel, 0 to 1, when it has still to be sent
var _mod_used := false


## Nodes of this class that keep the MIDI inputs open.
static func get_user_count() -> int:
	return _users


## The notes that sound for this node, those the pedal holds included.
func get_held_notes() -> Array[int]:
	var notes: Array[int] = []
	for entry: Dictionary in _held.values():
		notes.append(entry["note"])
	notes.sort()
	return notes


## Releases every note this node holds.
func release_all() -> void:
	for id: int in _held.keys():
		_release(id)


func _enter_tree() -> void:
	add_to_group(GROUP)
	if enabled:
		_open()


func _exit_tree() -> void:
	_shut_down()


func _notification(what: int) -> void:
	# A paused node gets no events, so no key would ever be let go.
	if what == NOTIFICATION_PAUSED or what == NOTIFICATION_DISABLED:
		release_all()
		_pedal.clear()
		# Nor would the wheel's return to the middle arrive.
		_bend = 0.0
		_bend_pending = false
		_unbend()


func _input(event: InputEvent) -> void:
	var midi := event as InputEventMIDI
	if midi == null or not enabled or (channel != 0 and midi.channel != channel - 1):
		return
	_follow_player()
	match midi.message:
		MIDI_MESSAGE_NOTE_ON:
			# Many keyboards send a note on of velocity 0 for a key let go.
			if midi.velocity > 0:
				_press(midi.channel, midi.pitch, midi.velocity)
			else:
				_let_go(midi.channel, midi.pitch)
		MIDI_MESSAGE_NOTE_OFF:
			_let_go(midi.channel, midi.pitch)
		MIDI_MESSAGE_CONTROL_CHANGE:
			_control(midi.channel, midi.controller_number, midi.controller_value)
		MIDI_MESSAGE_PITCH_BEND:
			_bend = clampf((midi.pitch - 8192) / 8192.0, -1.0, 1.0)
			_bend_pending = true


func _process(_delta: float) -> void:
	if not enabled:
		return
	_follow_player()
	_follow_voices()
	# Once a frame: a wheel sends far more than the player needs to hear.
	if _bend_pending:
		_apply_bend()
	if _mod >= 0.0:
		_apply_mod()


func _press(from: int, key: int, velocity: int) -> void:
	var id := from * 128 + key
	_release(id)
	var player := _player()
	var note := key + transpose
	var strength := clampf(velocity / 127.0 * velocity_scale, 0.0, 1.0)
	if player == null or not player.is_inside_tree() or note < 0 or note > 127 or strength <= 0.0:
		return
	var voice := player.get_context()
	if voice == null:
		return
	_follow_voices()
	if _bend_pending:
		_apply_bend()
	voice.note_on_deferred(note, strength)
	_held[id] = {"note": note, "voice": voice, "sustained": false}
	note_started.emit(note, strength)


func _let_go(from: int, key: int) -> void:
	var id := from * 128 + key
	if not _held.has(id):
		return
	if _pedal.get(from, false):
		_held[id]["sustained"] = true
	else:
		_release(id)


func _control(from: int, number: int, value: int) -> void:
	match number:
		1:
			_mod = value / 127.0
			_mod_used = true
		64:
			_set_pedal(from, value >= 64)
		121: # Reset all controllers
			_set_pedal(from, false)
			_bend = 0.0
			_bend_pending = true
			# A mod wheel never moved leaves its target as the game set it.
			if _mod_used:
				_mod = 0.0
		120, 123:
			for id: int in _held.keys():
				if id / 128 == from:
					_release(id)


func _set_pedal(from: int, down: bool) -> void:
	_pedal[from] = down
	if down:
		return
	for id: int in _held.keys():
		if id / 128 == from and _held[id]["sustained"]:
			_release(id)


func _release(id: int) -> void:
	if not _held.has(id):
		return
	var entry: Dictionary = _held[id]
	_held.erase(id)
	var player := _player()
	# A stopped player has dropped its notes, and releasing one would start it again.
	if player != null and player.is_inside_tree() and (player.playing or player.stream_paused):
		(entry["voice"] as SynthNoteContext).note_off_deferred()
	note_stopped.emit(entry["note"])


# The player that was last followed, or null when it is gone.
func _player() -> AudioSynthPlayer:
	if _player_id == 0 or not is_instance_id_valid(_player_id):
		return null
	return instance_from_id(_player_id) as AudioSynthPlayer


# Lets go of the notes when the player or its sound is another one.
func _follow_player() -> void:
	var found: AudioSynthPlayer = null
	if not player_path.is_empty():
		found = get_node_or_null(player_path) as AudioSynthPlayer
	else:
		found = get_parent() as AudioSynthPlayer
	var id := 0 if found == null else int(found.get_instance_id())
	var configuration: SynthConfiguration = null if found == null else found.configuration
	if id == _player_id and configuration == _configuration:
		return
	release_all()
	_unbend()
	_player_id = id
	_configuration = configuration
	_bend_pending = _bend != 0.0


# play() on a playing player and a new polyphony make new voices, at the sound's own pitch.
func _follow_voices() -> void:
	var player := _player()
	if player == null or not player.has_stream_playback():
		return
	var playback := player.get_stream_playback().get_instance_id()
	if playback == _playback_id and player.polyphony == _polyphony:
		return
	_playback_id = playback
	_polyphony = player.polyphony
	if _bent != 0.0:
		_send_bend_again()


func _send_bend_again() -> void:
	_bent = 0.0
	_bend_pending = true


func _apply_bend() -> void:
	var player := _player()
	if player == null or not (player.playing or player.stream_paused):
		return # tried again once it plays
	_bend_pending = false
	var semitones := _bend * bend_range
	if semitones == _bent or not player.has_parameter("pitch"):
		return
	player.schedule_parameter("pitch", _own_pitch(player) + semitones, player.get_mixed_frames())
	_bent = semitones


func _unbend() -> void:
	var player := _player()
	if _bent != 0.0 and player != null and player.configuration != null and player.has_parameter("pitch"):
		if player.is_inside_tree() and (player.playing or player.stream_paused):
			player.schedule_parameter("pitch", _own_pitch(player), player.get_mixed_frames())
		else:
			# Stopped: this reaches its voices at once and does not start it.
			player.set_parameter("pitch", _own_pitch(player))
		# That took the bend of the player's other nodes along.
		for other: SynthMidiInput in get_tree().get_nodes_in_group(GROUP):
			if other != self and other._player_id == _player_id and other._bent != 0.0:
				other._send_bend_again()
	_bent = 0.0


# The pitch the sound itself holds, which scheduling a parameter leaves as it is.
static func _own_pitch(player: AudioSynthPlayer) -> float:
	var parameter := player.configuration.get_parameter("pitch")
	if parameter != null:
		return parameter.base_value
	var value: Variant = player.configuration.get("pitch")
	return float(value) if value is float or value is int else 0.0


func _apply_mod() -> void:
	var value := _mod
	var player := _player()
	if mod_wheel_target.is_empty() or player == null or player.configuration == null:
		_mod = -1.0
	elif player.has_macro(mod_wheel_target):
		player.set_macro(mod_wheel_target, value)
		_mod = -1.0
	elif player.playing or player.stream_paused:
		if player.has_parameter(mod_wheel_target):
			player.schedule_parameter(mod_wheel_target, value, player.get_mixed_frames())
		_mod = -1.0


func _open() -> void:
	if _using:
		return
	_using = true
	_users += 1
	# Inputs the game opened itself are left for the game to close. Godot only tells which
	# keyboards were found, so with none a game's own opening is not seen.
	if _users == 1 and not _opened and Devices.can_open() and OS.get_connected_midi_inputs().is_empty():
		OS.open_midi_inputs()
		_opened = true


func _shut_down() -> void:
	release_all()
	_unbend()
	_bend = 0.0
	_bend_pending = false
	_mod = -1.0
	_mod_used = false
	_pedal.clear()
	_player_id = 0
	_configuration = null
	if not _using:
		return
	_using = false
	_users -= 1
	# macOS cannot open them a second time, so there they stay open.
	if _users == 0 and _opened and OS.get_name() != "macOS":
		OS.close_midi_inputs()
		_opened = false
