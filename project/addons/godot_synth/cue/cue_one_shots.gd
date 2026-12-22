class_name CueOneShots
extends RefCounted
## Single notes on the beat of a cue: the players and the timing behind [method CuePlayer.play_quantized].
##
## Every instrument used here gets its own AudioSynthPlayer, apart from the cue's: it takes no
## voice from the music and no state change fades it. Its playback counts frames from its own
## start, so a time is carried over as a distance from "now", with both clocks read under one
## [method AudioServer.lock].
##
## [b]Why there is no extra safety margin.[/b] The mixer takes queued events at the start of a
## mix block and starts each on its exact frame, splitting the block there; an event is late only
## if its frame is before the block's first frame. A playback's mixed_frames is the first frame of
## its next block, and the audio thread mixes only while it holds the AudioServer lock. So a frame
## read and used under that lock is never in the past, however long the main thread took to get
## there, and "now" is simply the next block's first frame. Without the lock the margin would have
## to cover a whole output buffer of the audio driver.

## The longest note accepted, in seconds.
const MAX_DURATION_SEC := 30.0
## The finest grid accepted: "beat/64".
const MAX_BEAT_DIVISION := 64

## The catalog the current players were made from.
var catalog: CueCatalog
## Instrument name -> AudioSynthPlayer.
var players: Dictionary = {}
## Calls that made no sound because too many notes of the instrument were waiting to start.
var dropped: int = 0
## True once a player has had a running playback that stop() has not waited out.
var dirty: bool = false

var _waiting: Dictionary = {} # instrument -> Array of {frame, note}, frames on its own player's clock
var _warned: Dictionary = {}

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
	while frame < now:
		index += 1.0
		frame = transport.cycle_to_absolute_frame(index / float(steps))
	var cycle := index / float(steps)
	if float(frame - now) / float(transport.sample_rate) > max_wait:
		return {"play": play_if_later, "frame": now, "cycle": here, "on_grid": false}
	return {"play": true, "frame": frame, "cycle": cycle, "on_grid": true}

## The player of [param instrument], made as a child of [param owner] on first use. Null when the
## catalog has no such instrument or cannot build it.
func ensure_player(owner: Node, from: CueCatalog, instrument: String) -> AudioSynthPlayer:
	if from != catalog:
		free_players(owner)
		catalog = from
	if players.has(instrument):
		return players[instrument]
	if not catalog.has_instrument(instrument):
		warn_once("unknown instrument '%s'" % instrument)
		return null
	var cfg := catalog.create_configuration(instrument)
	if cfg == null:
		warn_once("cannot create configuration for '%s'" % instrument)
		return null
	var player := AudioSynthPlayer.new()
	player.configuration = cfg
	player.polyphony = catalog.polyphony(instrument)
	player.name = "one_shot_" + instrument
	owner.add_child(player)
	players[instrument] = player
	_waiting[instrument] = []
	dirty = true
	return player

## Queues one note on the player of [param instrument], [param delay] frames after its next mix
## block begins. Call with the AudioServer locked. Returns "" when queued, "merged" when the same
## note already waits for the same frame, "full" or "failed" when nothing was queued.
func schedule(instrument: String, note: int, velocity: float, delay: int, length: int) -> String:
	var player: AudioSynthPlayer = players[instrument]
	if not player.playing and not player.stream_paused:
		player.restart_stream() # stopped by stop()
		_waiting[instrument] = []
		dirty = true
	var now := player.get_mixed_frames()
	var on_frame := now + delay
	var waiting: Array = _waiting[instrument].filter(func(w: Dictionary) -> bool: return int(w["frame"]) >= now)
	_waiting[instrument] = waiting
	for w: Dictionary in waiting:
		if w["frame"] == on_frame and w["note"] == note:
			return "merged"
	# More than the voices could play would only steal from each other before being heard.
	if waiting.size() >= player.polyphony or player.get_free_event_slots() < 3:
		dropped += 1
		return "full"
	if player.schedule_note(note, velocity, on_frame, on_frame + length) == null:
		return "failed"
	waiting.append({"frame": on_frame, "note": note})
	return ""

## Stops every player, dropping the notes that wait.
func stop() -> void:
	if players.is_empty():
		return
	AudioServer.lock()
	for name: String in players:
		(players[name] as AudioSynthPlayer).stop()
		_waiting[name] = []
	AudioServer.unlock()

## Removes the players.
func free_players(owner: Node) -> void:
	for name: String in players:
		var player: AudioSynthPlayer = players[name]
		var in_tree := player.is_inside_tree()
		owner.remove_child(player)
		if in_tree:
			player.queue_free()
		else:
			player.free()
	players.clear()
	_waiting.clear()

## A mistake in a call is reported once, not on every frame it is repeated.
func warn_once(message: String) -> void:
	if _warned.has(message):
		return
	_warned[message] = true
	push_warning("CuePlayer: " + message)
