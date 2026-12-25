class_name CueSink
extends RefCounted
## Receives the events a CueScheduler/CueConductor produces. Frames are relative to cycle 0 of the cue.
## The base class ignores everything; subclasses record (CueRecordingSink) or play (live/offline sinks).

func note(_track: String, _note: float, _velocity: float, _on_frame: int, _off_frame: int, _controls: Dictionary) -> void:
	pass

func param(_track: String, _name: String, _value: float, _frame: int) -> void:
	pass

## A glide to [param value] over [param ramp_frames] frames from [param frame] on. A sink that
## does not override this gets the value as a step at [param frame].
func param_ramp(track: String, name: String, value: float, frame: int, _ramp_frames: int) -> void:
	param(track, name, value, frame)

func gain_ramp(_group: String, _gain: float, _frame: int, _ramp_frames: int) -> void:
	pass

## The gain of a layer's group. It multiplies with [method gain_ramp].
func layer_gain_ramp(_group: String, _gain: float, _frame: int, _ramp_frames: int) -> void:
	pass

## A bound gain of one track ("group/instrument"). It multiplies with the other two.
func level_gain_ramp(_track: String, _gain: float, _frame: int, _ramp_frames: int) -> void:
	pass

## The gain of one track while "duck" dips it. It multiplies with the other three.
func duck_gain_ramp(_track: String, _gain: float, _frame: int, _ramp_frames: int) -> void:
	pass

## The playing speed of a group's pitch ramps to [param scale], 1 being normal, over
## [param ramp_frames] frames from [param frame] on. See
## [method AudioSynthPlayer.schedule_pitch_scale_ramp].
func pitch_ramp(_group: String, _scale: float, _frame: int, _ramp_frames: int) -> void:
	pass

## Ends all sound of a group at [param frame], what rings in its effects too, and drops the notes
## asked for before this call. See [method AudioSynthPlayer.schedule_silence].
func silence(_group: String, _frame: int) -> void:
	pass

## A note of a layer that is off: it plays, at gain 0, but the game is not told of it. A sink
## that plays sound treats it like any other note.
func muted_note(track: String, note_number: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	note(track, note_number, velocity, on_frame, off_frame, controls)
