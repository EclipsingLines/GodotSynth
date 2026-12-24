class_name CueOneShots
extends RefCounted
## Single notes on the beat of a cue: the players and the timing behind [method CuePlayer.play_quantized].
##
## Every instrument used here gets its own AudioSynthPlayer, apart from the cue's: it takes no
## voice from the music and no state change fades it. Its playback counts frames from its own
## start, so a time on the music's clock is carried over by the distance between the two clocks.
##
## [b]When the AudioServer is locked.[/b] Rarely: the CoreAudio and OpenSL drivers only try the
## lock, and put out a silent buffer when they cannot take it.
## The mixer takes queued events at the start of a mix block and starts each on its exact frame; an
## event is late only if its frame is before that block's first frame, and then it starts at once.
## A playback's mixed_frames is the first frame of its next block.
## [br]- "At once" needs no lock: a frame that has just passed starts in the next block.
## [br]- Both clocks advance in the same mix steps, so their distance stays the same while both
## play. It is measured under the lock, kept, and compared with the two clocks on every call: a
## pause, a restart or a reading taken in the middle of a mix step shows as a difference, and it
## is measured again.
## [br]- A grid point further away than [method margin_frames] is queued without the lock: the
## mixer cannot get there before the event does.
## [br]- A nearer one is read and queued under the lock, where the clocks stand still, so it is
## never in the past however long the main thread takes.

## The longest note accepted, in seconds.
const MAX_DURATION_SEC := 30.0
## The finest grid accepted: "beat/64".
const MAX_BEAT_DIVISION := 64
## play_quantized()'s options, with their defaults.
const OPTION_DEFAULTS := {"velocity": 0.8, "duration": 0.15, "max_wait": INF, "play_if_later": false, "snap": true}
const _OPTION_HELP := "The options are velocity, duration, max_wait (numbers), play_if_later (true or false) and snap (true, false or \"chord\")"
## The frames of one mix block of the AudioServer.
const _MIX_BLOCK := 512
## A note played at once without the lock may start a block after its frame: it is at least this
## long, so that its note-off does not fall on its note-on and silence it.
const _MIN_AT_ONCE_FRAMES := 2 * _MIX_BLOCK
## A grid point this far away is taken as never coming (a day, only reachable at absurd tempos).
const _UNREACHABLE_SEC := 86400.0

## The catalog the current players were made from.
var catalog: CueCatalog
## Instrument name -> AudioSynthPlayer.
var players: Dictionary = {}
## Calls that made no sound because too many notes of the instrument were waiting to start.
var dropped: int = 0
## True once a player has had a running playback that stop() has not waited out.
var dirty: bool = false
## Notes that needed the AudioServer lock, since the node was made.
var locked_calls: int = 0

var _waiting: Dictionary = {} # instrument -> Array of {frame, note, grid}, frames on its own player's clock
var _apart: Dictionary = {} # instrument -> its player's clock minus the music's, as last measured
var _tempo: Dictionary = {} # instrument -> the transport's tempo_revision its player has
var _latency: float = -1.0 # output latency in seconds, read once
var _warned: Dictionary = {}

## How many frames ahead of the music's clock a note must be to be queued without the lock. The
## mixer must not get that far between the reading of the clock and the arrival of the event. It
## advances by up to one driver buffer at once: that is 4096 frames with Godot's Dummy driver,
## 1024 on Android, and about [param latency] (the output latency, in seconds) elsewhere. So:
## nine mix blocks (4608 frames), at least 0.1 s, and twice the latency plus 0.05 s for large
## output buffers. What is left over covers a main thread that the system holds up in between.
static func margin_frames(rate: int, latency: float) -> int:
	return maxi(9 * _MIX_BLOCK, ceili(maxf(0.1, 2.0 * latency + 0.05) * rate))

## [param options] over [constant OPTION_DEFAULTS], or {} after a warning if one of them is
## unknown or has a value that cannot be used.
func read_options(options: Dictionary) -> Dictionary:
	var out: Dictionary = OPTION_DEFAULTS.duplicate()
	for key: Variant in options:
		if not (key is String or key is StringName) or not OPTION_DEFAULTS.has(String(key)):
			warn_once("play_quantized(): unknown option '%s'. %s" % [key, _OPTION_HELP])
			return {}
		var name := String(key)
		var value: Variant = options[key]
		var ok := false
		if name == "snap" and (value is String or value is StringName):
			ok = String(value) == "chord"
		elif OPTION_DEFAULTS[name] is bool:
			ok = value is bool
		elif value is float or value is int:
			var number := float(value)
			match name:
				"velocity":
					ok = is_finite(number)
				"duration":
					ok = is_finite(number) and number > 0.0
				"max_wait":
					ok = not is_nan(number)
		if not ok:
			warn_once("play_quantized(): option '%s' cannot be %s. %s" % [name, var_to_str(value), _OPTION_HELP])
			return {}
		out[name] = value
	return out

## Grid points per bar for a quant word: 0 for "now", -1 for a word that is not one.
static func steps_per_bar(quant: String, beats_per_bar: int) -> int:
	var bpb := maxi(1, beats_per_bar)
	match quant:
		"now":
			return 0
		"bar":
			return 1
		"beat":
			return bpb
	if quant.begins_with("beat/"):
		var text := quant.substr(5)
		if text.is_valid_int():
			var division := text.to_int()
			if division >= 1 and division <= MAX_BEAT_DIVISION and str(division) == text:
				return bpb * division
	return -1

## When a note asked for at clock frame [param now] starts, on the transport's player clock.
## [param steps] is [method steps_per_bar]. A grid point further away than [param max_wait]
## seconds gives "now" if [param play_if_later], else nothing.
## Returns {play: bool, frame: int, cycle: float, on_grid: bool}. The frame is the same one the
## cue's own notes on that grid point get, and is never before [param now].
static func plan(transport: SynthTransport, now: int, steps: int, max_wait: float, play_if_later: bool) -> Dictionary:
	var here := transport.frame_to_cycle(now - transport.origin_frame)
	if steps <= 0:
		return {"play": true, "frame": now, "cycle": here, "on_grid": false}
	# Judged in frames, the way the cue's notes are placed: a grid point's frame is rounded, so
	# going by cycles would pass over a point asked for on its own frame. The floor is at or
	# before "now", and the loop takes the first point from there that is not.
	var index := maxf(0.0, floorf(here * float(steps)) - 1.0)
	var frame := transport.cycle_to_absolute_frame(index / float(steps))
	# Bounded: at an absurd tempo the frame numbers overflow and would never reach "now".
	for i in 4:
		if frame >= now:
			break
		index += 1.0
		frame = transport.cycle_to_absolute_frame(index / float(steps))
	var cycle := index / float(steps)
	var wait := float(frame - now) / float(transport.sample_rate)
	if frame < now or wait > _UNREACHABLE_SEC or wait > max_wait:
		return {"play": play_if_later, "frame": now, "cycle": here, "on_grid": false}
	return {"play": true, "frame": frame, "cycle": cycle, "on_grid": true}

## Forgets players that other code has freed.
func drop_freed() -> void:
	for name: String in players.keys():
		if not is_instance_valid(players[name]):
			players.erase(name)
			_waiting.erase(name)
			_apart.erase(name)
			_tempo.erase(name)

## The player of [param instrument], made as a child of [param owner] on first use. Null when the
## catalog has no such instrument or cannot build it, or the child cannot be added.
func ensure_player(owner: Node, from: CueCatalog, instrument: String) -> AudioSynthPlayer:
	if from != catalog:
		free_players(owner)
		catalog = from
	drop_freed()
	if players.has(instrument):
		return players[instrument]
	if not catalog.has_instrument(instrument):
		warn_once("unknown instrument '%s'" % instrument)
		return null
	if catalog.is_silent(instrument):
		warn_once("'%s' is a silent instrument: there is no sound to play" % instrument)
		return null
	var cfg := catalog.create_configuration(instrument)
	if cfg == null:
		warn_once("cannot create configuration for '%s'" % instrument)
		return null
	var player := AudioSynthPlayer.new()
	player.configuration = cfg
	player.polyphony = catalog.polyphony(instrument)
	player.name = "one_shot_" + instrument
	# Internal: not copied by duplicate(), nor listed with the node's children.
	owner.add_child(player, false, Node.INTERNAL_MODE_BACK)
	if not player.is_inside_tree(): # refused, as from the _ready() of a child of the owner
		player.free()
		warn_once("cannot add a sound effect player while the node is setting up its children: call prepare_one_shots() later")
		return null
	players[instrument] = player
	_waiting[instrument] = []
	dirty = true
	return player

## Gives the players the music's tempo and position, each on its own clock. Cheap while nothing
## has changed.
func follow_tempo(transport: SynthTransport) -> void:
	for name: String in players:
		if _tempo.get(name) == transport.tempo_revision or not is_instance_valid(players[name]):
			continue
		var player: AudioSynthPlayer = players[name]
		if not player.playing and not player.stream_paused:
			continue # play() restarts it, and gives it the tempo then
		# The clocks stand still under the lock, so their distance is exact.
		AudioServer.lock()
		var taken := transport.give_tempo(player, player.get_mixed_frames() - transport.now_frame())
		AudioServer.unlock()
		if taken:
			_tempo[name] = transport.tempo_revision

## Queues one note on the player of [param instrument]. [param transport] is the music's clock, or
## null without music, which plays at once. [param steps] is [method steps_per_bar].
## [param snap], if valid, takes the cycle the note starts on and returns the note to play.
## Returns {reason, delay (frames), rate, frame (on the transport's clock, -1 without), on_grid,
## note}; reason is "" when queued, "merged" when the same note already waits for the same frame, and
## "too_late", "full" or "failed" when nothing was queued.
func play(transport: SynthTransport, instrument: String, note: int, steps: int, options: Dictionary, snap: Callable = Callable()) -> Dictionary:
	var player: AudioSynthPlayer = players[instrument]
	if not player.playing and not player.stream_paused:
		player.restart_stream() # stopped by stop()
		_waiting[instrument] = []
		_apart.erase(instrument)
		_tempo.erase(instrument)
		dirty = true
	if transport != null:
		follow_tempo(transport)
	var rate: int = transport.sample_rate if transport != null else roundi(AudioServer.get_mix_rate())
	var request := {"instrument": instrument, "note": note, "steps": steps, "snap": snap,
			"velocity": clampf(options["velocity"], 0.0, 1.0), "max_wait": float(options["max_wait"]),
			"play_if_later": bool(options["play_if_later"]),
			"length": maxi(1, roundi(minf(options["duration"], MAX_DURATION_SEC) * rate))}
	var out := {"reason": "failed", "delay": 0, "rate": rate, "frame": -1, "on_grid": false, "note": note}
	if transport == null:
		_play_at_once(request, out)
		return out
	var now := transport.now_frame()
	var planned := plan(transport, now, steps, request["max_wait"], request["play_if_later"])
	if not bool(planned["play"]):
		out["reason"] = "too_late"
		return out
	if not bool(planned["on_grid"]):
		out["frame"] = now
		_snap(request, planned, out)
		_play_at_once(request, out)
		return out
	var own := player.get_mixed_frames()
	var delay: int = int(planned["frame"]) - now
	if _latency < 0.0:
		_latency = maxf(float(ProjectSettings.get_setting_with_override("audio/driver/output_latency")) / 1000.0,
				AudioServer.get_output_latency())
	if delay > margin_frames(rate, _latency) and transport.now_frame() == now and _apart.get(instrument) == own - now:
		out["frame"] = planned["frame"]
		out["on_grid"] = true
		out["delay"] = delay
		_snap(request, planned, out)
		out["reason"] = _queue(request, own, own + delay, true)
		return out
	locked_calls += 1
	# The locked part is a function of its own: a script error ends only the function it is in,
	# so the unlock is always reached.
	AudioServer.lock()
	_play_locked(transport, request, out)
	AudioServer.unlock()
	return out

# Call with the AudioServer locked.
func _play_locked(transport: SynthTransport, request: Dictionary, out: Dictionary) -> void:
	var instrument: String = request["instrument"]
	var now := transport.now_frame()
	var own := (players[instrument] as AudioSynthPlayer).get_mixed_frames()
	_apart[instrument] = own - now
	var planned := plan(transport, now, request["steps"], request["max_wait"], request["play_if_later"])
	if not bool(planned["play"]):
		out["reason"] = "too_late"
		return
	out["frame"] = planned["frame"]
	out["on_grid"] = planned["on_grid"]
	out["delay"] = int(planned["frame"]) - now
	_snap(request, planned, out)
	out["reason"] = _queue(request, own, own + int(out["delay"]), planned["on_grid"])

func _snap(request: Dictionary, planned: Dictionary, out: Dictionary) -> void:
	var snap: Callable = request["snap"]
	if snap.is_valid():
		request["note"] = snap.call(planned["cycle"])
		out["note"] = request["note"]

# The next block of the player's own clock. Needs no lock: if the mixer passes that frame before
# the event arrives, the note starts in the block after, which is still at once.
func _play_at_once(request: Dictionary, out: Dictionary) -> void:
	var own := (players[request["instrument"]] as AudioSynthPlayer).get_mixed_frames()
	request["length"] = maxi(int(request["length"]), _MIN_AT_ONCE_FRAMES)
	out["reason"] = _queue(request, own, own, false)

# own: the player's clock. on_frame: when the note starts, on that clock.
func _queue(request: Dictionary, own: int, on_frame: int, grid: bool) -> String:
	var instrument: String = request["instrument"]
	var note: int = request["note"]
	var player: AudioSynthPlayer = players[instrument]
	var waiting: Array = _waiting[instrument].filter(func(w: Dictionary) -> bool: return int(w["frame"]) >= own)
	_waiting[instrument] = waiting
	for w: Dictionary in waiting:
		if w["frame"] == on_frame and w["note"] == note:
			return "merged"
	# More than the voices could play would only steal from each other before being heard. A note
	# played at once is heard before a waiting grid note takes its voice, so it only counts others
	# like it.
	var ahead: int = waiting.size() if grid else waiting.filter(func(w: Dictionary) -> bool: return not w["grid"]).size()
	if ahead >= player.polyphony or player.get_free_event_slots() < 3:
		dropped += 1
		return "full"
	if player.schedule_note(note, request["velocity"], on_frame, on_frame + int(request["length"])) == null:
		return "failed"
	waiting.append({"frame": on_frame, "note": note, "grid": grid})
	return ""

## The music now runs on another clock: what was measured against the old one says nothing.
## Notes that wait stay queued.
func music_changed() -> void:
	_apart.clear()
	_tempo.clear()

## Stops every player, dropping the notes that wait.
func stop() -> void:
	drop_freed()
	_apart.clear()
	_tempo.clear()
	if players.is_empty():
		return
	AudioServer.lock()
	_stop_locked()
	AudioServer.unlock()

func _stop_locked() -> void:
	for name: String in players:
		(players[name] as AudioSynthPlayer).stop()
		_waiting[name] = []

## Removes the players.
func free_players(owner: Node) -> void:
	drop_freed()
	for name: String in players:
		var player: AudioSynthPlayer = players[name]
		var in_tree := player.is_inside_tree()
		if player.get_parent() == owner:
			owner.remove_child(player)
		if in_tree:
			player.queue_free()
		else:
			player.free()
	players.clear()
	_waiting.clear()
	_apart.clear()
	_tempo.clear()

## A mistake in a call is reported once, not on every frame it is repeated.
func warn_once(message: String) -> void:
	if _warned.has(message):
		return
	_warned[message] = true
	push_warning("CuePlayer: " + message)
