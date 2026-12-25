class_name CueRecordingSink
extends CueSink
## Records every event in call order.
## note:      {type: "note", track, note, velocity, on_frame, off_frame, controls}
## param:     {type: "param", track, name, value, frame}, plus ramp_frames for a glide
## gain_ramp: {type: "gain_ramp", group, gain, frame, ramp_frames}
## layer_gain_ramp: the same, for a layer's group
## level_gain_ramp: {type: "level_gain_ramp", track, gain, frame, ramp_frames}
## duck_gain_ramp: the same as level_gain_ramp, for "duck"
## pitch_ramp: {type: "pitch_ramp", group, scale, frame, ramp_frames}
## release: {type: "release", group, frame}
## muted_note: as note, for a note of a layer that is off
var events: Array[Dictionary] = []

func clear() -> void:
	events.clear()

func of_type(type: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in events:
		if e["type"] == type:
			out.append(e)
	return out

func note(track: String, note: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	events.append({
		"type": "note",
		"track": track,
		"note": note,
		"velocity": velocity,
		"on_frame": on_frame,
		"off_frame": off_frame,
		"controls": controls.duplicate(),
	})

func param(track: String, name: String, value: float, frame: int) -> void:
	events.append({
		"type": "param",
		"track": track,
		"name": name,
		"value": value,
		"frame": frame,
	})

func param_ramp(track: String, name: String, value: float, frame: int, ramp_frames: int) -> void:
	param(track, name, value, frame)
	events.back()["ramp_frames"] = ramp_frames

func gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	events.append({
		"type": "gain_ramp",
		"group": group,
		"gain": gain,
		"frame": frame,
		"ramp_frames": ramp_frames,
	})

func layer_gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	gain_ramp(group, gain, frame, ramp_frames)
	events.back()["type"] = "layer_gain_ramp"

func level_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	events.append({"type": "level_gain_ramp", "track": track, "gain": gain, "frame": frame, "ramp_frames": ramp_frames})

func duck_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	level_gain_ramp(track, gain, frame, ramp_frames)
	events.back()["type"] = "duck_gain_ramp"

func muted_note(track: String, note_number: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	note(track, note_number, velocity, on_frame, off_frame, controls)
	events.back()["type"] = "muted_note"

func pitch_ramp(group: String, scale: float, frame: int, ramp_frames: int) -> void:
	events.append({"type": "pitch_ramp", "group": group, "scale": scale, "frame": frame, "ramp_frames": ramp_frames})

func release(group: String, frame: int) -> void:
	events.append({"type": "release", "group": group, "frame": frame})
