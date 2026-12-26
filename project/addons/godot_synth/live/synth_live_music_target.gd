@tool
extends "../cue/controls/cue_controls_target.gd"
## The CuePlayer of the running game, for cue_controls.gd: it shows what the last reply said and
## sends what is asked for. synth_live_music_view.gd fills it.

## Asks the game to do something: "state", "stinger", "param", "play" or "stop".
signal asked(action: String, name: String, value: float)

var static_data: Dictionary = {}   # {cue, states, stingers, params: [[name, lo, hi]], beats}
var live: Dictionary = {}          # as synth_live_music.gd sends it
## When the reply with `live` came, Time.get_ticks_usec().
var received_usec := 0
## True while the game is stopped in the debugger.
var frozen := false
## The number of the last poll that was sent.
var poll_seq := 0

var _set: Dictionary = {}          # param name -> [value, the poll from which the game has it]
var _values: Dictionary = {}       # param name -> the game's value


## Takes a reply that the view has checked. `p_static` is {} when it did not change.
func take(seq: int, p_static: Dictionary, p_live: Dictionary) -> void:
	var was := is_active()
	var changes := not p_static.is_empty()
	if changes:
		static_data = p_static
		_set.clear()
	live = p_live
	received_usec = Time.get_ticks_usec()
	_values.clear()
	var params: Array = static_data.get("params", [])
	var values: Array = live.get("values", [])
	for i: int in mini(params.size(), values.size()):
		_values[params[i][0]] = values[i]
	# A value that was set is shown until a poll sent after it has been answered.
	for name: String in _set.keys():
		if seq >= int(_set[name][1]):
			_set.erase(name)
	if changes or was != is_active():
		changed.emit()


func clear() -> void:
	if static_data.is_empty() and live.is_empty():
		return
	static_data = {}
	live = {}
	_set.clear()
	_values.clear()
	changed.emit()


func is_active() -> bool:
	return bool(live.get("playing", false)) and not static_data.is_empty()


func stop() -> void:
	asked.emit("stop", "", 0.0)


func get_state_names() -> PackedStringArray:
	return static_data.get("states", PackedStringArray())


func get_state() -> String:
	return live.get("state", "")


func get_pending_state() -> String:
	return live.get("pending", "")


func set_state(name: String) -> void:
	asked.emit("state", name, 0.0)


func get_stinger_names() -> PackedStringArray:
	return static_data.get("stingers", PackedStringArray())


func stinger(name: String) -> void:
	asked.emit("stinger", name, 0.0)


func get_param_names() -> PackedStringArray:
	var out := PackedStringArray()
	for param: Array in static_data.get("params", []):
		out.append(param[0])
	return out


func get_param_range(name: String) -> Vector2:
	for param: Array in static_data.get("params", []):
		if param[0] == name:
			return Vector2(param[1], param[2])
	return Vector2.ZERO


func get_param(name: String) -> float:
	if _set.has(name):
		return _set[name][0]
	return _values.get(name, 0.0)


func set_param(name: String, value: float) -> void:
	_set[name] = [value, poll_seq + 1]
	asked.emit("param", name, value)


func get_tempo() -> float:
	return live.get("tempo", 0.0)


func get_beats_per_bar() -> int:
	return static_data.get("beats", 4)


## The heard position of the last reply, carried on with the tempo until the next one.
func get_position_cycles() -> float:
	var position: float = live.get("position", 0.0)
	if not is_active() or frozen or live.get("paused", false):
		return position
	var seconds := minf((Time.get_ticks_usec() - received_usec) / 1000000.0, 0.5)
	return position + seconds * get_tempo() / 60.0 / float(get_beats_per_bar())


## Bars until the new state is heard, an outro before it included, -1 without a switch.
func get_entry_bars() -> float:
	var entry: float = live.get("entry", -1.0)
	if get_pending_state().is_empty() or entry < 0.0:
		return -1.0
	return maxf(0.0, entry - get_position_cycles())


## Bars until the switch that waits is heard, -1 without one.
func get_pending_bars() -> float:
	var due: float = live.get("due", -1.0)
	if get_pending_state().is_empty() or due < 0.0:
		return -1.0
	return maxf(0.0, due - get_position_cycles())
