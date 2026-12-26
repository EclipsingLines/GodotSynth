@tool
extends RefCounted
## Whether this computer's MIDI inputs can be opened.

# The platforms Godot has a MIDI driver for. Elsewhere open_midi_inputs() prints an error.
const PLATFORMS: Array[String] = ["Windows", "macOS", "Linux", "FreeBSD", "NetBSD", "OpenBSD", "Web"]


static func can_open() -> bool:
	if not OS.get_name() in PLATFORMS:
		return false
	if OS.get_name() != "Linux":
		return true
	# Godot 4.7 on Linux crashes in open_midi_inputs() with the Dummy audio driver
	# (libasound is not loaded then), and without /dev/snd ALSA prints an error.
	return AudioServer.get_driver_name() != "Dummy" and DirAccess.dir_exists_absolute("/dev/snd")


# The inputs are opened and closed for the whole program, so what in the editor wants them shares
# them: the first to acquire() opens them, the last to release() closes them.
static var _users: int = 0
static var _open: bool = false
## For tests: called instead of OS.open_midi_inputs() and close_midi_inputs(), where no input can
## be opened too.
static var open_call: Callable
static var close_call: Callable


static func acquire() -> void:
	_users += 1
	if _open or not (open_call.is_valid() or can_open()):
		return
	if open_call.is_valid():
		open_call.call()
	else:
		OS.open_midi_inputs()
	_open = true


static func release() -> void:
	_users = maxi(0, _users - 1)
	# macOS cannot open them a second time, so there they stay open.
	if _users > 0 or not _open or OS.get_name() == "macOS":
		return
	if close_call.is_valid():
		close_call.call()
	else:
		OS.close_midi_inputs()
	_open = false
