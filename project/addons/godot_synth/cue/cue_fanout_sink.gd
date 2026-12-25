class_name CueFanoutSink
extends CueSink
## Forwards every call to each child sink in order.

var sinks: Array[CueSink] = []

func _init(p_sinks: Array[CueSink] = []) -> void:
	sinks = p_sinks

func note(track: String, note: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	for s: CueSink in sinks:
		s.note(track, note, velocity, on_frame, off_frame, controls)

func param(track: String, name: String, value: float, frame: int) -> void:
	for s: CueSink in sinks:
		s.param(track, name, value, frame)

func param_ramp(track: String, name: String, value: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.param_ramp(track, name, value, frame, ramp_frames)

func gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.gain_ramp(group, gain, frame, ramp_frames)

func layer_gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.layer_gain_ramp(group, gain, frame, ramp_frames)

func level_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.level_gain_ramp(track, gain, frame, ramp_frames)

func duck_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.duck_gain_ramp(track, gain, frame, ramp_frames)

func pitch_ramp(group: String, scale: float, frame: int, ramp_frames: int) -> void:
	for s: CueSink in sinks:
		s.pitch_ramp(group, scale, frame, ramp_frames)

func silence(group: String, frame: int) -> void:
	for s: CueSink in sinks:
		s.silence(group, frame)

func muted_note(track: String, note_number: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	for s: CueSink in sinks:
		s.muted_note(track, note_number, velocity, on_frame, off_frame, controls)
