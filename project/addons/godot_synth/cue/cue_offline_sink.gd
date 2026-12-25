class_name CueOfflineSink
extends CueSink
## Renders cue events into a SynthOfflineMixer. Same calls, same rounding as CueLiveSink.
## Frames from the scheduler are relative to cycle 0; origin_frame is the mixer frame of cycle 0.

var mixer: SynthOfflineMixer
var track_index: Dictionary = {} # "group/instrument" -> int (mixer track)
var groups: Dictionary = {} # group -> Array[int] (mixer tracks)
var origin_frame: int = 0

var _warned: Dictionary = {}

func _init(p_mixer: SynthOfflineMixer = null) -> void:
	mixer = p_mixer

## A group with no track of its own (only silent instruments) still gets gain ramps.
func register_group(group: String) -> void:
	if not groups.has(group):
		groups[group] = []

func register_track(group: String, instrument: String, index: int) -> void:
	track_index[group + "/" + instrument] = index
	register_group(group)
	groups[group].append(index)

func note(track: String, note: float, velocity: float, on_frame: int, off_frame: int, controls: Dictionary) -> void:
	if mixer == null:
		return
	if not track_index.has(track):
		_warn_unknown(track)
		return
	if origin_frame + on_frame < 0:
		return
	var index: int = track_index[track]
	mixer.schedule_note(index, float(roundi(note)), velocity, origin_frame + on_frame, origin_frame + off_frame, controls)

func param(track: String, name: String, value: float, frame: int) -> void:
	if mixer == null:
		return
	if not track_index.has(track):
		_warn_unknown(track)
		return
	var index: int = track_index[track]
	mixer.schedule_parameter(index, name, value, maxi(origin_frame + frame, 0))

func param_ramp(track: String, name: String, value: float, frame: int, ramp_frames: int) -> void:
	if mixer == null:
		return
	if not track_index.has(track):
		_warn_unknown(track)
		return
	var index: int = track_index[track]
	mixer.schedule_parameter_ramp(index, name, value, maxi(origin_frame + frame, 0), ramp_frames)

func gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	_group_ramp(group, gain, frame, ramp_frames, 0)

func layer_gain_ramp(group: String, gain: float, frame: int, ramp_frames: int) -> void:
	_group_ramp(group, gain, frame, ramp_frames, 1)

func level_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	_track_ramp(track, gain, frame, ramp_frames, 2)

func duck_gain_ramp(track: String, gain: float, frame: int, ramp_frames: int) -> void:
	_track_ramp(track, gain, frame, ramp_frames, 3)

func pitch_ramp(group: String, scale: float, frame: int, ramp_frames: int) -> void:
	if mixer == null:
		return
	if not groups.has(group):
		_warn_unknown(group)
		return
	for index: int in groups[group]:
		mixer.schedule_pitch_scale_ramp(index, scale, maxi(origin_frame + frame, 0), ramp_frames)

func release(group: String, frame: int) -> void:
	if mixer == null or not groups.has(group):
		return
	for index: int in groups[group]:
		mixer.schedule_release_all(index, maxi(origin_frame + frame, 0))

func _track_ramp(track: String, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
	if mixer == null:
		return
	if not track_index.has(track):
		_warn_unknown(track)
		return
	mixer.schedule_gain_ramp(track_index[track], gain, maxi(origin_frame + frame, 0), ramp_frames, stage)

func _group_ramp(group: String, gain: float, frame: int, ramp_frames: int, stage: int) -> void:
	if mixer == null:
		return
	if not groups.has(group):
		_warn_unknown(group)
		return
	for index: int in groups[group]:
		mixer.schedule_gain_ramp(index, gain, maxi(origin_frame + frame, 0), ramp_frames, stage)

func _warn_unknown(name: String) -> void:
	if _warned.has(name):
		return
	_warned[name] = true
	push_warning("CueOfflineSink: no track for '" + name + "'")
