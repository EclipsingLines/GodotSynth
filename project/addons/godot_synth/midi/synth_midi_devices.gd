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
