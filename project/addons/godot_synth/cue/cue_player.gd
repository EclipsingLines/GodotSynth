@icon("res://addons/godot_synth/icons/synth_player.svg")
class_name CuePlayer
extends Node
## Plays an adaptive cue (.cue file): loads it, creates the players, drives the conductor from the audio clock.
##
## A loaded cue also appears as properties, so AnimationPlayer, Tween and the remote inspector can
## drive it: "state" (writing it is [method set_state]) and "params/<name>" ([method set_param]). A value
## written while stopped is kept and applies at the next [method play].
##
## [b]The music's time, for the game.[/b] The signals [signal beat], [signal bar],
## [signal note_played] and [signal state_changed] and the methods [method get_heard_cycle],
## [method get_beat_phase], [method get_bar_phase], [method get_time_to_next], [method judge] and
## [method get_upcoming_notes] all follow one clock: the music as it is heard, that is the audio
## clock corrected by the output latency (taken as one driver block at least, as some drivers report
## none, and read again about once a second) and [member calibration_offset_ms]. Positions are in
## cycles (one cycle is one bar) from the start of the cue. [method get_state] and
## [method get_current_cycle] are ahead of it: they are where the music is being made. So
## get_state() gives a new state before state_changed reports it, and after [method stop] no signal
## follows, not even for a switch that get_state() had already shown.
## [br]
## [br]The signals are emitted in [method Node._process], in the order of the music; at the same
## position state_changed comes first, then section_changed, bar, beat and the notes. After a long frame every one
## that was missed is emitted, each once and in that order. This includes notes the audio had to
## skip (see [method get_skipped_note_count]), so that a gameplay marker is never lost. A handler
## may call [method stop], [method play] or load another cue, and may free the node with
## [method Node.queue_free]: nothing more of the old run is emitted. After a long stall a handler can
## run thousands of times in one frame.

## Emitted when a state switch is heard: not when set_state was called, and later than
## [method get_state] gives the new state. A switch that has not been heard by [method stop] (or by a
## new [method play] or load) is never reported.
signal state_changed(from_state: String, to_state: String)
## Only for a cue with intros or outros: emitted when a part of a state is heard to begin, "intro",
## "body" or "outro", also at the start of the cue. A state entered anew gets one without a
## [signal state_changed]. See [method get_section].
signal section_changed(state: String, section: String)
## Emitted when a beat of the cue's time signature is heard. Both count from 0; [param beat_in_bar]
## is 0 on the first beat of a bar.
signal beat(bar_index: int, beat_in_bar: int)
## Emitted when the first beat of a bar is heard, before that [signal beat]. Bars count from 0.
signal bar(bar_index: int)
## Emitted when a note of the cue is heard: the instrument's name in the catalog, its MIDI note
## and its velocity (with the pattern's gain, but not a crossfade's). Also for the silent
## instruments, such as "marker". Notes of velocity 0, those of [method play_quantized] and those
## of a named layer that is off are not reported. It costs nothing while nothing is connected, and a connection made while the music
## plays gets every note from then on.
signal note_played(instrument: String, note: int, velocity: float)
## Emitted when an answer of [method get_upcoming_notes] no longer holds: after [method play],
## [method stop], [method set_state], [method stinger] or [method set_tempo], after a changed
## [method set_param] of a param that a playing pattern reads with game() (one that only drives a
## bind changes no note), and when a state switch has been scheduled. Ask again then. At most once a
## frame.
signal upcoming_notes_changed
## Emitted when the cue of a [method change_cue] is heard to begin, after the signals of the old
## cue up to there and before those of the new one. [param to] is the resource given to
## change_cue(), for change_source() one that holds the source.
signal cue_changed(to: CueFile)
## Emitted when the wind-down of [method tape_stop] is over and the player has stopped. Not when
## [method stop], [method play] or a load ends it first.
signal tape_stopped

## The cue to load as a resource. When both this and cue_path are set, this one wins.
@export var cue: CueFile
## A res://, user:// or absolute path, read as a plain file. Used when cue is empty.
@export_file("*.cue") var cue_path: String = ""
## Start playing when the node is ready, if a cue is assigned.
@export var autoplay: bool = false
## Use seed_override for the cue's random choices instead of the file's seed line.
## Read when a cue is loaded: set it before load_cue(), or load again.
@export var override_seed: bool = false
## The seed used when override_seed is on.
@export var seed_override: int = 0
## How far ahead of the audio clock the cue is scheduled. A frame longer than this loses notes;
## a longer lookahead makes set_state(), stingers and params respond later.
@export_range(0.05, 1.0, 0.01, "suffix:s") var lookahead: float = 0.15:
	set(value):
		lookahead = value
		for deck: CueDeck in _decks():
			deck.transport.lookahead_sec = value
## Whether the cue's rules switch states by themselves: "when" as the params change, "after" as
## time passes. Off: only [method set_state] does, and a switch a rule has waiting is dropped.
## Turned on again, the "for" of a "when" and the time of an "after" count from then.
@export var rules_enabled: bool = true:
	set(value):
		if value == rules_enabled:
			return
		rules_enabled = value
		for deck: CueDeck in _other_decks():
			deck.conductor.rules_enabled = value
		if conductor != null:
			conductor.rules_enabled = value
			_upcoming_void = true
## Audio bus of every player of the cue. Empty: each instrument's configuration decides.
@export var bus: StringName = &"":
	set(value):
		bus = value
		for deck: CueDeck in _playing_decks():
			for track: String in deck.players:
				if is_instance_valid(deck.players[track]):
					_apply_bus(track.get_slice("/", 1), deck.players[track], bus)
		_apply_one_shot_mix()
## Volume of every player of the cue, on top of the cue's own gains and fades.
@export_range(-80.0, 24.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = value
		for deck: CueDeck in _playing_decks():
			for track: String in deck.players:
				if is_instance_valid(deck.players[track]):
					deck.players[track].volume_db = _player_db(track.get_slice("/", 1))
		_apply_one_shot_mix()
## Keep the music running while the SceneTree is paused. Sets process_mode to ALWAYS, and puts the
## previous mode back when turned off. Off: the cue freezes with the tree and resumes where it was.
@export var keep_playing_when_paused: bool = false:
	set(value):
		if value == keep_playing_when_paused:
			return
		keep_playing_when_paused = value
		if value:
			_process_mode_before = process_mode
			process_mode = Node.PROCESS_MODE_ALWAYS
		else:
			process_mode = (_process_mode_before if _process_mode_before >= 0 else Node.PROCESS_MODE_INHERIT) as ProcessMode
## Internal, do not set. The process_mode to return to, -1 when none was recorded. Stored so that
## duplicate() and a saved scene keep it: declared after keep_playing_when_paused, it is applied
## after that setter, which on a copy only sees the ALWAYS that was copied first.
@export_storage var _process_mode_before: int = -1
## The game's own key for its sound effects, in the form the cue language's scale() takes:
## "root[octave]:mode", such as "D:minor" or "Bb4:majPent". Empty: the cue's key, if it has one.
## Set, it wins over the cue's. It does not change the music, and can change while it plays. A value that is not a scale is refused with a warning and
## the previous one is kept. See [method snap_note] and [method scale_note].
@export var key: String = "":
	set(value):
		if value == "":
			_scale = {}
		else:
			var parsed := CueTheory.parse_scale(value)
			if not bool(parsed["ok"]):
				push_warning("CuePlayer: '%s' is not a key (%s); keeping '%s'" % [value, parsed["error"], key])
				return
			_scale = parsed
		key = value
## The tuning of the music and of [method play_quantized], in place of the cue's own "tuning"
## statement; null leaves the cue's. Instruments with the catalog role "drums" are never tuned.
## Notes already sounding or sent keep their pitch.
@export var tuning: SynthTuning = null:
	set(value):
		if value == tuning:
			return
		if tuning != null:
			tuning.changed.disconnect(_retune)
		tuning = value
		if tuning != null:
			tuning.changed.connect(_retune)
		_retune()
## How far the notes are from equal temperament (0) towards the tuning (1), on top of the tuning's
## own [member SynthTuning.amount]. Cheap to move every frame: let a tuning drift as a game value
## rises. Without a tuning it does nothing.
@export_range(0.0, 1.0, 0.001) var tuning_amount: float = 1.0:
	set(value):
		if not is_finite(value):
			return
		tuning_amount = clampf(value, 0.0, 1.0)
		for deck: CueDeck in _tuned_decks():
			if deck.tuned != null:
				deck.tuned.amount = _tuning_source(deck).amount * tuning_amount
## How late the player's inputs reach the game, in milliseconds: the controller's and the screen's
## delay. [method judge] takes it out of every input; nothing else is moved by it. See
## [member calibration_offset_ms] for the sound.
@export_range(-500.0, 500.0, 1.0, "suffix:ms") var input_offset_ms: float = 0.0:
	set(value):
		if is_finite(value):
			input_offset_ms = clampf(value, -500.0, 500.0)
## Calibration of the music's time for the player of the game, in milliseconds, on top of the
## output latency the audio driver reports. Above 0 the sound is heard later than reported:
## signals come later and [method judge] counts presses as that much earlier. Raising it while
## the music plays holds the position until the music has caught up, as it never runs backwards.
## Needed, not optional, with drivers that report no output latency (ALSA, CoreAudio and OpenSL in
## Godot 4.7) or only a part of it (WASAPI). The delay of an input is [member input_offset_ms].
@export_range(-500.0, 500.0, 1.0, "suffix:ms") var calibration_offset_ms: float = 0.0:
	set(value):
		if is_finite(value):
			calibration_offset_ms = clampf(value, -500.0, 500.0)
## Measures the level of every player of the cue, also of those made later, for [method get_level]
## and [method get_band_level]. See [member AudioSynthPlayer.meter_enabled].
@export var meter_enabled: bool = false:
	set(value):
		meter_enabled = value
		_apply_meters()
## How fast the levels fall. See [member AudioSynthPlayer.meter_release_ms].
@export_range(0.0, 1000.0, 1.0, "or_greater", "suffix:ms") var meter_release_ms: float = 150.0:
	set(value):
		# As the players take it: NaN is 0.
		meter_release_ms = minf(value, 60000.0) if value > 0.0 else 0.0
		_apply_meters()
## Audio bus of the one-shots of [method play_quantized]. Empty: they follow [member bus]. An
## instrument with a [method set_track_bus] uses that one.
@export var one_shot_bus: StringName = &"":
	set(value):
		one_shot_bus = value
		_apply_one_shot_mix()

## The instrument catalog used to check and play the cue. Set it before loading to use your own, alone; otherwise the default one is loaded, with the project's catalog over it ([method CueCatalog.load_project]).
var catalog: CueCatalog
## The clock of the loaded cue, locked to the audio. [code]null[/code] with nothing loaded.
var transport: SynthTransport:
	get:
		return _deck.transport
	set(value):
		_deck.transport = value
## Runs the states, params and stingers of the loaded cue. [code]null[/code] with nothing loaded.
var conductor: CueConductor:
	get:
		return _deck.conductor
	set(value):
		_deck.conductor = value
## The [AudioSynthPlayer] children of the loaded cue, keyed by "group/instrument".
var players: Dictionary:              # "group/instrument" -> AudioSynthPlayer
	get:
		return _deck.players
	set(value):
		_deck.players = value
## The instruments each group of the loaded cue uses, by group name.
var pairs: Dictionary:                # CueScan result: {group: PackedStringArray}
	get:
		return _deck.pairs
	set(value):
		_deck.pairs = value
## Errors and warnings of the last load, each with "code", "message", "line", "col" and "severity".
var diagnostics: Array[Dictionary] = []   # of the last load (errors and warnings)

## For [method scale_note]: the octave written in [member key], 3 if it has none.
const KEY_OCTAVE := -1000
## The most prebuffer() schedules ahead. A dense cue gets less: see prebuffer().
const MAX_PREBUFFER_SEC := 10.0
## The highest tempo set_tempo() accepts, in beats per minute.
const MAX_TEMPO_BPM := 1000.0
## The most cycles get_upcoming_notes() looks ahead.
const MAX_UPCOMING_CYCLES := 16.0
## The longest fade-in of play_from(), in seconds.
const MAX_FADE_IN_SEC := 60.0
## The longest [method tape_stop].
const MAX_TAPE_STOP_SEC := 30.0
const _PREBUFFER_STEP_SEC := 0.25
const _MUTED_DB := -200.0   # a player of a silent track, whatever volume_db adds
# The most one frame moves a fade. Above the 0.133 s Godot itself allows a frame by default.
const _MAX_FADE_STEP_SEC := 0.15
const _PREBUFFER_WAIT_MSEC := 100   # for the mixer to take events off a full queue

## The longest fade of change_cue(), in bars, and the largest N of its "N bars".
const _MAX_CHANGE_BARS := 64
## Old cues that may fade or ring out at a time: one more ends the quietest.
const _MAX_OLD_DECKS := 3
## A new version of the running cue waits at most this many bars past its bar line, or past a switch
## that was waiting then. After that it comes in and takes the waiting switch with it.
const _MAX_RELOAD_WAIT := 16

var _deck := CueDeck.new()             # the cue that is current; empty with nothing loaded
var _next: CueDeck                     # the cue of a change_cue() that waits for its boundary
var _after: CueDeck                    # asked for when _next could no longer be withdrawn: follows it
var _old: Array[CueDeck] = []          # cues that fade or ring out
var _next_at: float = 0.0              # the boundary, in cycles of the current cue
var _next_fade: float = 0.0            # in bars of the current cue
var _next_committed: bool = false      # the boundary is within what has been scheduled
var _tell_change: CueFile              # cue_changed is due
var _late_gone: int = 0                # late events of the players of cues that are gone
var _sink: CueLiveSink:
	get:
		return _deck.sink
	set(value):
		_deck.sink = value
var _loaded: bool = false
var _playing: bool = false
var _set_at: float = 0.0               # the bar line the last set_tempo() counts from
var _state_preset: String = ""        # "state" written while stopped
var _param_presets: Dictionary = {}   # "params/<name>" written while stopped
var _announce: Array[Dictionary]:        # {cycle, from, to}: switches the clock has not passed yet
	get:
		return _deck.announce
var _scale: Dictionary = {}              # CueTheory.parse_scale(key), empty without a key
var _one_shots := CueOneShots.new()
var _music := CueMusicClock.new()
var _run: int = 0                        # changes with every play() and stop()
var _tape_end: int = -1                  # the clock frame at which tape_stop() is over, -1 without one
var _tape_tell: bool = false             # tape_stopped is due, after a tape_stop() of 0 seconds
var _upcoming_void: bool = false
var _told_by_stop: bool = false          # upcoming_notes_changed went out since the last _process()
var _clock_player: AudioSynthPlayer:     # only for a cue with no sounding instrument
	get:
		return _deck.clock_player
var _trace_sources: bool = false         # set before loading, by the Cue dock: see _heard_sources()
var _emitters: Dictionary = {}           # instrument -> the node it is heard from
var _track_volumes: Dictionary = {}      # instrument -> dB, only where it is not 0
var _track_buses: Dictionary = {}        # instrument -> the bus of set_track_bus()
var _track_mutes: Dictionary = {}        # instrument -> true
var _track_fades: Dictionary = {}        # instrument -> {from, to (linear gains), passed, length (seconds)}
var _track_fade_tick: int = 0            # the time of the last step
var _track_fade_frame: int = 0           # the process frame of the last step
var _unmetered: Dictionary = {}          # unknown names get_level() has warned about

## Loads the .cue file at [param path] and creates its players. Returns the diagnostics; the cue is loaded if none of them has severity "error". A cue already loaded is unloaded first.
func load_cue(path: String) -> Array[Dictionary]:
	_unload()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		var diagnostic: Dictionary = {"code": "E_IO", "message": "cannot read " + path, "line": 0, "col": 0, "severity": "error"}
		diagnostics = [diagnostic]
		return diagnostics
	var source := file.get_as_text()
	file.close()
	var found := load_source(source)
	_deck.path = path
	return found

## Loads cue if it is set, else cue_path. With neither, does nothing and returns [].
func load_assigned() -> Array[Dictionary]:
	if cue != null:
		var found := load_source(cue.source)
		_deck.path = cue.resource_path
		return found
	if cue_path != "":
		return load_cue(cue_path)
	return []

## Like [method load_cue], with the cue's source text.
func load_source(source: String) -> Array[Dictionary]:
	_unload()
	var deck := _build(source)
	if deck != null:
		_install(deck)
	return diagnostics

## Changes to the cue [param to] on the next bar of the running one, without a break in the music.
## The new cue starts on exactly that frame, from its beginning.
##
## [param options] may hold any of:
## [br]- "at": where, counted in the running cue: "bar" (default), "beat", "N bars" or "N beats"
## (the next bar line or beat whose number is a multiple of N) or "now" (as soon as can still be
## scheduled). Where that point has already been scheduled, the one after it.
## [br]- "fade": bars of the running cue, 0 by default, at most 64. At 0 the old cue gets no note
## from the boundary on, and the notes still held there are released and ring out. Above 0 it
## plays on and fades out while the new one fades in, at equal power.
## [br]- "state": the state the new cue starts in; default its first.
## [br]- "params": {name: value} for the new cue. A param that both cues declare keeps its value
## unless it is given here; [method set_param] while the change waits counts for both.
##
## Returns the diagnostics, as [method load_source] does. With an error, a bad option included,
## nothing changes. While the cue is not playing, it loads the new one and does not start it.
##
## Until [signal cue_changed], everything else ([method set_state], [method get_state],
## [method play_quantized] and so on) is about the running cue.
##
## Another change_cue() replaces one that waits, and its boundary is found anew: call it once, not
## on every frame, or the change may never come ([method get_pending_cue] says what waits). Shortly
## before the boundary of a cut, and from when the new cue has started to be mixed, the waiting
## change cannot be withdrawn: it then happens, and the new request is counted from that cue and
## follows it. An older cue that is still fading out finishes its fade; above three old cues, the
## quietest ends with a short ramp.
##
## After a change [member conductor], [member transport] and [member players] are other objects.
## The players are made during the call, which for a large cue takes some milliseconds.
func change_cue(to: CueFile, options: Dictionary = {}) -> Array[Dictionary]:
	if to == null:
		return _change_refused("E_IO", "change_cue() got no cue")
	return _change(to, options)

## Like [method change_cue], with the cue's source text.
func change_source(source: String, options: Dictionary = {}) -> Array[Dictionary]:
	var file := CueFile.new()
	file.source = source
	return _change(file, options)

## For editing a cue while it plays: changes to [param source], a new version of the running cue,
## on the next bar. It works like [method change_source] and takes the same [param options], but
## the new text goes on where the old one would be: in the same state (the first one if that state
## is gone), at the same bar of it, so that an 8 bar progression does not start over. The params,
## the layers that are on and a tempo set by the game are carried over, and what [method set_state],
## [method set_param] and [method set_tempo] ask for while the change waits holds in the new text.
## A new version never cuts a switch: while one waits, plays its outro or fill, or still fades or
## glides, it is put off to the first bar line after that, for at most 16 bars. With "state" given,
## that state starts from its beginning instead. With an error, the old text plays on. If stop() or
## play() comes first, the next play() plays the new text.
## [signal cue_changed] is emitted as for any change. While [method tape_stop] winds the music down
## it returns the error of a refused change, and the next [method play] plays the new text (its own
## errors are not listed then).
##
## Saving a .cue in the editor does this by itself in a game run from the editor.
func reload_source(source: String, options: Dictionary = {}) -> Array[Dictionary]:
	var file := CueFile.new()
	file.source = source
	var deck := _deck
	if _tape_end >= 0:
		_deck.newer = source   # not lost: the next play() plays it
	var found := _change(file, options, true, _deck.path)
	if deck == _deck and not found.any(func(d: Dictionary) -> bool: return d["severity"] == "error"):
		_deck.newer = source
	return found

# The .cue file at `path` was saved while the game runs; `to` holds its new text.
func _live_reload(path: String, to: CueFile) -> void:
	if _loaded and _deck.path == path:
		_deck.newer = to.source
	var pending: CueDeck = _after if _after != null else _next
	var found: Array[Dictionary] = []
	if pending != null:
		# A change of the game's to another cue is left alone; one to this file gets the new text.
		if pending.path != path or pending.source == to.source:
			return
		found = _change(to, {}, pending.options["resume"], path, pending.options)
	elif _loaded and _deck.path == path and _deck.source != to.source:
		found = _change(to, {}, true, path)
	for d: Dictionary in found:
		if d["severity"] == "error":
			push_warning("CuePlayer: %s:%d:%d: %s: %s" % [path, d["line"], d["col"], d["code"], d["message"]])

## The cue the last [method change_cue] is waiting to change to, null when none is. Where two
## changes follow each other, [signal cue_changed] reports each as it is heard.
func get_pending_cue() -> CueFile:
	if _after != null:
		return _after.cue
	return _next.cue if _next != null else null

func _change_refused(code: String, message: String) -> Array[Dictionary]:
	push_warning("CuePlayer: " + message)
	diagnostics = [{"code": code, "message": message, "line": 0, "col": 0, "severity": "error"}]
	return diagnostics

# {quant, fade, state, params} of change_cue()'s options, or {"error": text}.
func _read_change_options(options: Dictionary) -> Dictionary:
	var out := {"quant": {"kind": "bar", "count": 1}, "fade": 0.0, "state": "", "params": {}}
	for name: Variant in options:
		var value: Variant = options[name]
		var is_text := value is String or value is StringName
		match str(name):
			"at":
				var quant: Variant = null
				if is_text:
					# As the "on" of a transition is read.
					var parser := CueParser._Parser.new(String(value))
					quant = parser._parse_quant()
					if not parser.error.is_empty() or parser.pos != String(value).length():
						quant = null
				if quant == null or int(quant["count"]) < 1 or int(quant["count"]) > _MAX_CHANGE_BARS:
					return {"error": "\"at\" is \"now\", \"beat\", \"bar\", \"N bars\" or \"N beats\", not %s" % var_to_str(value)}
				out["quant"] = quant
			"fade":
				if not (value is float or value is int) or not (float(value) >= 0.0 and float(value) <= _MAX_CHANGE_BARS):
					return {"error": "\"fade\" is a number of bars from 0 to %d, not %s" % [_MAX_CHANGE_BARS, var_to_str(value)]}
				out["fade"] = float(value)
			"state":
				if not is_text:
					return {"error": "\"state\" is the name of a state, not %s" % var_to_str(value)}
				out["state"] = String(value)
			"params":
				if not value is Dictionary:
					return {"error": "\"params\" is a Dictionary of numbers, not %s" % var_to_str(value)}
				out["params"] = value
			_:
				return {"error": "unknown option '%s'. The options are at, fade, state and params" % str(name)}
	return out

# What is wrong with the state and params asked for of this cue, "" if nothing.
func _check_change(deck: CueDeck, state: String, params: Dictionary) -> String:
	if state != "" and not (deck.conductor.compiled["states"] as Dictionary).has(state):
		return "the cue has no state '%s'" % state
	for name: Variant in params:
		var value: Variant = params[name]
		if not (deck.conductor.compiled["params"] as Dictionary).has(name):
			return "the cue has no param '%s'" % str(name)
		if not (value is float or value is int) or not is_finite(float(value)):
			return "the param '%s' needs a finite number, not %s" % [name, var_to_str(value)]
	return ""

# The values the current cue's params have, for those `deck` declares too.
func _carried_params(deck: CueDeck) -> Dictionary:
	var out: Dictionary = {}
	if conductor == null:
		return out
	for name: String in get_param_names():
		if (deck.conductor.compiled["params"] as Dictionary).has(name):
			out[name] = float(_get("params/" + name))
	return out

# `resume` is for a new version of the running cue; `parsed` for one that takes the place of a
# waiting change and keeps its options.
func _change(to: CueFile, options: Dictionary, resume: bool = false, path: String = "",
		parsed: Dictionary = {}) -> Array[Dictionary]:
	var opts := parsed if not parsed.is_empty() else _read_change_options(options)
	if opts.has("error"):
		return _change_refused("E_OPTION", "change_cue(): " + String(opts["error"]))
	opts["resume"] = resume
	if _tape_end >= 0:
		return _change_refused("E_OPTION", "change_cue() while tape_stop() winds the music down: change on tape_stopped")
	var running := _playing and is_instance_valid(transport)
	_feed()
	var deck := _build(to.source)
	if deck == null:
		return diagnostics
	deck.cue = to
	deck.path = path if path != "" else to.resource_path
	deck.options = opts
	var params: Dictionary = opts["params"]
	var wrong := _check_change(deck, opts["state"], params)
	if wrong != "":
		_free_deck(deck)
		return _change_refused("E_OPTION", "change_cue(): " + wrong)
	var found := diagnostics
	if not running:
		var carried := _carried_params(deck)
		carried.merge(params, true)
		var state: String = opts["state"]
		var bpm := 0.0
		if resume:
			if state == "" and (deck.conductor.compiled["states"] as Dictionary).has(_state_preset):
				state = _state_preset
			bpm = _game_tempo(deck)
		_unload()
		_install(deck)
		_state_preset = state
		if bpm > 0.0:
			_take_game_tempo(deck, bpm)
		for name: String in carried:
			var limits := get_param_range(name)
			_param_presets[name] = clampf(float(carried[name]), limits.x, limits.y)
		return found
	# Its release is queued, or it is being mixed: the waiting change happens, this one follows.
	if _next != null and (_deck.release_sent or _next.transport.now_frame() + CueDeck.SOON_FRAMES >= _next.transport.origin_frame):
		if _after != null:
			_free_deck(_after)
		deck.carried = _carried_params(deck)
		_after = deck
	else:
		if _next != null:
			_drop_next()
		_start_next(deck, opts)
	_upcoming_void = true
	return found

# Starts the clock of the waiting cue and finds its boundary.
func _start_next(deck: CueDeck, opts: Dictionary) -> void:
	opts.erase("latest")
	AudioServer.lock() # so that players of a paused tree never run
	deck.offset = deck.transport.start_beside(transport)
	if not can_process():
		_pause_locked(deck.all_players(), true)
	AudioServer.unlock()
	deck.sink.clock = deck.transport.now_frame
	deck.sink.origin_frame = deck.transport.now_frame()
	deck.given = opts["params"]
	# A new version of the running cue takes its place when the boundary is committed: what the game
	# asks for until then is in it.
	if not _resumes(deck):
		_start_conductor(deck, {})
	_feed()
	var at := _boundary(opts["quant"])
	_next = deck
	_next_at = maxf(0.0, at)
	_next_fade = opts["fade"]
	_next_committed = false
	_deck.cap = _next_at + _next_fade
	_pump()

# Starts the conductor of a waiting cue, `from` of _resume_from() part way through.
func _start_conductor(deck: CueDeck, from: Dictionary) -> void:
	if from.is_empty():
		deck.conductor.start(deck.options["state"])
	else:
		deck.conductor.start_at(from)
		deck.conductor.take_rule_times(conductor, float(from["at"]) - _next_at)
	deck.conductor.scheduler.on_window = deck.collect
	var values := deck.carried.duplicate()
	values.merge(_carried_params(deck), true)
	values.merge(deck.options["params"], true)
	for name: String in values:
		deck.conductor.set_param(name, float(values[name]))

# Whether the deck is a new version of the running cue that goes on where that one is.
func _resumes(deck: CueDeck) -> bool:
	return deck.options.get("resume", false) and deck.options["state"] == ""

# Whether such a one has taken its place and waits to be heard: the game's requests are for it too.
func _next_resumed() -> bool:
	return _next != null and _next_committed and _resumes(_next)

# The boundary: past what the old cue has sent, and far enough ahead for the new notes.
func _boundary(quant: Dictionary) -> float:
	var soon := transport.now_frame() - transport.origin_frame + roundi(transport.start_delay_sec * transport.sample_rate)
	var beats := conductor.beats_per_bar
	var at := CueScheduler.next_boundary(maxf(_deck.made_to, transport.frame_to_cycle(soon)), quant, beats)
	if at < _deck.made_to:
		at = CueScheduler.next_boundary(_deck.made_to + 1.0e-6, quant, beats)
	return at

# The tempo the game has set with set_tempo() if `deck` can be played at it, else 0.
func _game_tempo(deck: CueDeck) -> float:
	if conductor == null or conductor.has_bound_tempo() or deck.conductor.has_bound_tempo():
		return 0.0
	var bpm := conductor.file_bpm
	if is_equal_approx(bpm, float(conductor.compiled["tempo"]["bpm"])):
		return 0.0
	return bpm if bpm / 60.0 / float(deck.conductor.beats_per_bar) <= deck.max_cps else 0.0

func _take_game_tempo(deck: CueDeck, bpm: float) -> void:
	deck.conductor.file_bpm = bpm
	deck.transport.reset_tempo(bpm / 60.0 / float(deck.conductor.beats_per_bar))

# What CueConductor.start_at() takes, for a new version of the running cue that begins at cycle
# `boundary` of it: the same state, its patterns at the same bar. The
# new deck counts its cycles from the whole bar where that state began, so that the beats stay where
# they are. Empty when the cue no longer has the state: it then starts from its beginning.
func _resume_from(deck: CueDeck, boundary: float) -> Dictionary:
	var span := conductor.heard_span(boundary)
	if span.is_empty():
		return {}
	var compiled := deck.conductor.compiled
	var state: String = span["state"]
	if not (compiled["states"] as Dictionary).has(state):
		return {}
	var intro_bars := float((compiled.get("sections", {}) as Dictionary).get(state, {}).get("intro", {}).get("bars", 0))
	var entry: float = span["at"]
	var intro_from: float = span["intro_from"]
	var origin: float = span["origin"]
	if boundary < origin:
		origin = intro_from + intro_bars
	else:
		intro_from = origin
	var base := floorf(minf(entry, intro_from) + 1.0e-6)
	# A switch still waits only when the wait for it is over: it goes along. What a "when" rule has
	# waiting is left to the rules.
	var to := conductor.get_pending_state()
	if not (compiled["states"] as Dictionary).has(to) or conductor.is_pending_by_rule():
		to = ""
	var due := conductor.get_pending_cycle() - base
	var groups: Dictionary = {}
	for of_state: Array in (compiled.get("layers", {}) as Dictionary).values():
		for layer: Dictionary in of_state:
			groups[layer["group"]] = true
	return {
		"state": state,
		"at": boundary - base,
		"asked": boundary - base,
		"entry": entry - base,
		"origin": origin - base,
		"intro_from": intro_from - base,
		"visit": span["visit"],
		"timer": maxf(0.0, conductor.get_timer_from() - base),
		"params": {},
		"layers": Array(conductor.get_layers_on()).filter(func(group: String) -> bool: return groups.has(group)),
		"to": to,
		"switch": due if to != "" and conductor.get_section() != "outro" else -1.0,
	}

# Where the waiting cue starts: it moves with the old tempo until that is final.
func _place_next(at_least_sec: float = 0.0) -> void:
	if _next_committed:
		return
	while true:
		var frame := transport.cycle_to_absolute_frame(_next_at)
		_next.transport.origin_frame = frame + _next.offset
		_next.sink.origin_frame = _next.transport.origin_frame
		if _deck.made_to < _next_at:
			return
		if not _resumes(_next):
			break
		# A new version does not cut a switch, an outro or a fade: it comes on a bar line after it.
		var options := _next.options
		var beats := conductor.beats_per_bar
		if not options.has("latest"):
			options["latest"] = maxf(_next_at, conductor.get_pending_cycle()) + _MAX_RELOAD_WAIT
		var busy := conductor.busy_until(_next_at)
		if busy < 0.0 or _next_at >= float(options["latest"]):
			break
		var quant: Dictionary = options["quant"]
		if quant["kind"] != "bars":
			quant = {"kind": "bar", "count": 1}
		# At least a beat on, so that every turn of this loop gets somewhere.
		_next_at = CueScheduler.next_boundary(maxf(busy, _next_at + 1.0 / beats), quant, beats)
		_deck.cap = _next_at + _next_fade
		_deck.pump(at_least_sec)
	var at := transport.cycle_to_absolute_frame(_next_at)
	if _resumes(_next):
		var from := _resume_from(_next, _next_at)
		_next.from_cycle = from.get("at", 0.0)
		_next.made_to = _next.from_cycle
		var bpm := _game_tempo(_next)
		var cps := _next.transport.get_cps()
		if bpm > 0.0:
			_next.conductor.file_bpm = bpm
			cps = bpm / 60.0 / float(_next.conductor.beats_per_bar)
		_next.transport.reset_tempo(cps, _next.from_cycle)
		_start_conductor(_next, from)
		# set_tempo() in a state with a tempo of its own holds until the next switch, also here.
		var set_cps := conductor.set_tempo_at(_next_at)
		if set_cps > 0.0 and not from.is_empty() and not _next.conductor.has_bound_tempo() and set_cps <= _next.max_cps:
			if _next.conductor.has_tempo_changes():
				_next.transport.set_cps_at(_next.from_cycle, set_cps)
			else:
				_next.transport.reset_tempo(set_cps, _next.from_cycle)
	_next_committed = true
	var length := transport.cycle_to_absolute_frame(_next_at + _next_fade) - at
	_deck.end_frame = at + length
	if _next_fade > 0.0:
		_deck.fade_out(at, length)
		_next.fade_in(_next.transport.origin_frame, length)

# The waiting cue is not wanted any more.
func _drop_next() -> void:
	var deck := _next
	_next = null
	_next_committed = false
	_deck.stay()
	_free_deck(deck)

# The waiting cue becomes the current one.
func _hand_over() -> void:
	var old := _deck
	# A save that came too late for this version still counts.
	if old.path == _next.path and old.newer != _next.source and _resumes(_next):
		_next.newer = old.newer
	_deck = _next
	_next = null
	_next_committed = false
	_music.hand_over(_deck.offset, _deck.windows)
	if _deck.from_cycle > 0.0:
		_music.start_at(_deck.from_cycle, _deck.conductor.beats_per_bar)
	_deck.windows.clear()
	_deck.conductor.scheduler.on_window = _music.add_window
	_deck.sink.skipped_notes += old.sink.skipped_notes
	old.conductor.scheduler.on_window = Callable()
	old.announce.clear()
	for player: AudioSynthPlayer in old.all_players():
		player.meter_enabled = true # to tell when it has rung out
	_old.append(old)
	_end_above_limit()
	_one_shots.music_changed()
	_state_preset = ""
	_param_presets.clear()
	_set_at = 0.0
	_upcoming_void = true
	_tell_change = _deck.cue
	notify_property_list_changed()
	if _after != null:
		var after := _after
		_after = null
		_start_next(after, after.options)

# Ends the quietest of the old cues while there are too many. The one that has just become old is
# not among them.
func _end_above_limit() -> void:
	var ringing := _old.filter(func(d: CueDeck) -> bool: return not d.is_ending())
	while ringing.size() > _MAX_OLD_DECKS:
		var quietest: CueDeck = ringing[0]
		for i in range(1, ringing.size() - 1):
			if (ringing[i] as CueDeck).loudness() < quietest.loudness():
				quietest = ringing[i]
		quietest.kill()
		ringing.erase(quietest)

# Stops the players of a deck and removes its nodes.
func _free_deck(deck: CueDeck) -> void:
	if is_instance_valid(deck.transport):
		deck.transport.stop()
	for player: AudioSynthPlayer in deck.all_players():
		player.stop()
		_late_gone += player.get_late_event_count()
	for node: Node in deck.nodes():
		node.queue_free() # no remove_child(): this may run while the node leaves the tree

# A waiting change and the old cues, gone at once.
func _drop_changes() -> void:
	var gone := _old.duplicate()
	if _next != null:
		gone.append(_next)
	if _after != null:
		gone.append(_after)
	_after = null
	_next = null
	_next_committed = false
	_tell_change = null
	_old.clear()
	for deck: CueDeck in gone:
		_free_deck(deck)

# Every deck but the current one.
func _other_decks() -> Array[CueDeck]:
	var out: Array[CueDeck] = _old.duplicate()
	if _next != null:
		out.append(_next)
	if _after != null:
		out.append(_after)
	return out

func _decks() -> Array[CueDeck]:
	var out := _other_decks()
	if _deck.transport != null:
		out.append(_deck)
	return out

# The players of the music, of every cue there is.
func _music_players() -> Array:
	var out := _live(players.values())
	for deck: CueDeck in _other_decks():
		out.append_array(_live(deck.players.values()))
	return out

# Keeps the running cue fed during the work of change_cue().
func _feed() -> void:
	if _playing and is_instance_valid(transport):
		_pump()

# A deck for the cue, its players added as children; null with the diagnostics set.
func _build(source: String) -> CueDeck:
	_ensure_catalog()
	if not catalog.errors.is_empty():
		var cat_diag: Dictionary = {"code": "E_CATALOG", "message": String(catalog.errors[0]), "line": 0, "col": 0, "severity": "error"}
		diagnostics = [cat_diag]
		return null
	var parsed: Dictionary = CueParser.parse(source)
	if not bool(parsed["ok"]):
		diagnostics.assign(parsed["diagnostics"])
		return null
	var own := catalog.with_source(source)
	var validated: Array[Dictionary] = CueValidator.validate(parsed["ast"], own.validator_catalog())
	for d: Dictionary in validated:
		if String(d["severity"]) == "error":
			diagnostics = validated
			return null
	_feed()
	var compiled: Dictionary = CueLib.compile(parsed["ast"], seed_override if override_seed else 0, override_seed, _trace_sources)
	if not (compiled["errors"] as Array).is_empty():
		var errs: Array[Dictionary] = []
		for e: Variant in compiled["errors"]:
			var entry: Dictionary = e
			errs.append({
				"code": String(entry["code"]),
				"message": String(entry["message"]),
				"line": int(entry["line"]),
				"col": int(entry["col"]),
				"severity": "error",
			})
		diagnostics = errs
		return null
	var scan: Dictionary = CueScan.instruments(parsed["ast"])
	var deck := CueDeck.new()
	deck.catalog = own
	deck.pairs = scan
	deck.sink = CueLiveSink.new()
	for group: Variant in scan:
		var g := String(group)
		var instruments: PackedStringArray = scan[group]
		deck.sink.register_group(g)
		for inst: String in instruments:
			if own.is_silent(inst):
				continue # a marker has no sound, and so no player
			var p := AudioSynthPlayer.new()
			var cfg := own.create_configuration(inst)
			if cfg == null:
				p.free()
				var cfg_diag: Dictionary = {"code": "E_CATALOG", "message": "cannot create configuration for '" + inst + "': " + own.last_error, "line": 0, "col": 0, "severity": "error"}
				_free_deck(deck)
				diagnostics = [cfg_diag]
				return null
			p.configuration = cfg
			p.volume_db = _player_db(inst)
			var own_bus: StringName = _track_buses.get(inst, bus)
			if own_bus != &"":
				p.bus = own_bus   # after the configuration, so that an explicit "Master" wins too
			p.polyphony = own.polyphony(inst)
			p.name = "%s_%s" % [g, inst]
			_apply_meter(p)
			add_child(p, true)
			deck.players[g + "/" + inst] = p
			_apply_emitter(inst, p)
			deck.sink.register_player(g, inst, p)
			_feed()
	var played := PackedStringArray()
	for group: Variant in scan:
		played.append_array(scan[group])
	for warning: Dictionary in own.load_warnings(played):
		validated.append(warning)
		push_warning("CuePlayer: " + String(warning["message"]))
	deck.transport = SynthTransport.new()
	deck.transport.lookahead_sec = lookahead
	deck.transport.beats_per_cycle = float(compiled["tempo"]["beats"])
	add_child(deck.transport, true)
	for key: Variant in deck.players:
		deck.transport.players.append(deck.players[key])
	if deck.players.is_empty():
		# The clock counts the frames of a player, and a cue of markers or silence has none.
		deck.clock_player = AudioSynthPlayer.new()
		deck.clock_player.configuration = VASynthConfiguration.new()
		deck.clock_player.name = "clock"
		add_child(deck.clock_player, true)
		deck.transport.players.append(deck.clock_player)
	var tempo: Dictionary = compiled["tempo"]
	deck.transport.reset_tempo(float(tempo["bpm"]) / 60.0 / float(tempo["beats"]))
	deck.source = source
	deck.seed = compiled["seed"]
	deck.conductor = _make_conductor(deck, compiled)
	if deck.conductor.has_tempo_changes():
		deck.transport.manual_tempo_send = true
		deck.transport.reset_tempo(deck.conductor.start_bpm() / 60.0 / float(tempo["beats"]))
	_tune_deck(deck)
	deck.max_cps = CueCost.measure(parsed["ast"])["max_cps"]
	diagnostics = validated
	return deck

func _install(deck: CueDeck) -> void:
	# A load refills the dictionaries `players` and `pairs` gave before it: a game may keep them.
	_deck.players.merge(deck.players)
	deck.players = _deck.players
	_deck.pairs.merge(deck.pairs)
	deck.pairs = _deck.pairs
	_deck = deck
	_loaded = true
	notify_property_list_changed()

# The override, else what the deck's cue says, else null.
func _tuning_source(deck: CueDeck) -> SynthTuning:
	if tuning != null:
		return tuning
	return null if deck.conductor == null else deck.conductor.compiled.get("tuning")

func _tune_deck(deck: CueDeck) -> void:
	var source := _tuning_source(deck)
	deck.tuned = null
	if source != null:
		deck.tuned = source.duplicate()
		deck.tuned.amount = source.amount * tuning_amount
	for track: String in deck.players:
		var player: Variant = deck.players[track]
		if is_instance_valid(player):
			player.tuning = _tuning_of(deck, track.get_slice("/", 1))

func _tuning_of(deck: CueDeck, instrument: String) -> SynthTuning:
	var of_deck := deck.catalog if deck.catalog != null else catalog
	return null if of_deck != null and of_deck.role(instrument) == CueTuning.UNTUNED_ROLE else deck.tuned

# Every deck, and the current one also with no cue loaded: play_quantized() plays by it.
func _tuned_decks() -> Array[CueDeck]:
	var out := _other_decks()
	out.append(_deck)
	return out

func _retune() -> void:
	for deck: CueDeck in _tuned_decks():
		_tune_deck(deck)

# In the catalog, or one the loaded cue carries itself (a baked one).
func _has_instrument(instrument: String) -> bool:
	return catalog.has_instrument(instrument) or (_deck.catalog != null and _deck.catalog.has_instrument(instrument))

# The catalog set on the node, else the default one, loaded once.
func _ensure_catalog() -> void:
	if catalog == null:
		catalog = CueCatalog.load_project()

## Lets the catalog instrument [param instrument] be heard from [param emitter], an
## [AudioStreamPlayer2D] or [AudioStreamPlayer3D] somewhere in the world: a radio that plays the
## bass, say. It stays in time with the rest of the cue, and can be set before or while the music
## plays. null puts the instrument back with the others.
##
## It holds for the instrument in every group, for its [method play_quantized] notes and for cues
## loaded later, until set again. The emitter's own settings apply to it: bus, volume, distance,
## Doppler and process mode, with [member volume_db] on top and [member bus] left out. If the emitter
## is freed the instrument is silent. See [member AudioSynthPlayer.host_path]. Returns false for
## another kind of node or an instrument the catalog does not have.
func set_track_emitter(instrument: String, emitter: Node) -> bool:
	if emitter != null and not (emitter is AudioStreamPlayer2D or emitter is AudioStreamPlayer3D):
		push_warning("CuePlayer: an emitter is an AudioStreamPlayer2D or AudioStreamPlayer3D, got " + emitter.get_class())
		return false
	if not _known_instrument(instrument):
		return false
	if emitter == null:
		_emitters.erase(instrument)
	else:
		_emitters[instrument] = emitter
	for track: String in players:
		if track.get_slice("/", 1) == instrument and is_instance_valid(players[track]):
			_apply_emitter(instrument, players[track])
	for deck: CueDeck in _other_decks():
		for track: String in deck.players:
			if track.get_slice("/", 1) == instrument and is_instance_valid(deck.players[track]):
				_apply_emitter(instrument, deck.players[track])
	_one_shots.drop_freed()
	if _one_shots.players.has(instrument):
		_apply_emitter(instrument, _one_shots.players[instrument])
	return true

## The node the instrument is heard from, or null.
func get_track_emitter(instrument: String) -> Node:
	var emitter: Variant = _emitters.get(instrument)
	return emitter as Node if is_instance_valid(emitter) else null

func _apply_emitter(instrument: String, player: AudioSynthPlayer) -> void:
	if not _emitters.has(instrument):
		player.set_host(null)
	elif is_instance_valid(_emitters[instrument]):
		player.set_host(_emitters[instrument])
	else:
		player.host_path = ^"FreedEmitter"   # names nothing: the instrument stays silent

## Makes the catalog instrument [param instrument] louder or softer, by [param db] decibels on top of
## everything else: [member volume_db], the cue's own gains, layers, ducking and fades between
## cues. 0 is as the cue has it, -6 sounds clearly softer, -80 or below is silent. Values are
## kept within -80..24.
##
## With [param fade_sec] above 0 the volume moves there over that many seconds, from where it is
## now, also in the middle of another fade. The seconds are real ones, whatever
## [member Engine.time_scale] is (in Movie Maker mode, seconds of the movie). The fade runs with
## the node's processing, so it waits while the tree is paused (unless
## [member keep_playing_when_paused]). Asking again for where a fade already goes leaves it
## running if it ends within [param fade_sec] seconds, so a game may make the same call on every
## frame; a shorter [param fade_sec] gets there sooner. [method play], [method stop] and loading
## a cue end the fade at its target. Without a fade there is no click either.
##
## Like [method set_track_emitter] it holds for the instrument in every group, for its
## [method play_quantized] notes and for cues loaded later, until set again, and can be set before
## anything is loaded. It is not part of [method get_position_data]. On an emitter it counts on
## top of the emitter's volume. Returns false, with a warning, for an instrument the catalog does
## not have or a value that is not a number.
func set_track_volume(instrument: String, db: float, fade_sec: float = 0.0) -> bool:
	if not (is_finite(db) and is_finite(fade_sec)):
		push_warning("CuePlayer: set_track_volume() needs numbers, not %s dB over %s seconds" % [db, fade_sec])
		return false
	if not _known_instrument(instrument):
		return false
	var from := _track_gain(instrument)
	db = clampf(db, -80.0, 24.0)
	if db == 0.0:
		_track_volumes.erase(instrument)
	else:
		_track_volumes[instrument] = db
	if not _track_mutes.has(instrument):   # muted: the new volume waits, a fade to silence goes on
		_move_track(instrument, from, fade_sec)
	return true

## The volume set with [method set_track_volume], in decibels, 0 by default. During a fade it is
## where the fade goes. Muting does not change it.
func get_track_volume(instrument: String) -> float:
	return _track_volumes.get(instrument, 0.0)

## Silences the catalog instrument [param instrument], or brings it back at its
## [method set_track_volume], over [param fade_sec] seconds. Everything else is as for that method.
func set_track_muted(instrument: String, muted: bool, fade_sec: float = 0.05) -> bool:
	if not is_finite(fade_sec):
		push_warning("CuePlayer: set_track_muted() needs a number of seconds, not %s" % fade_sec)
		return false
	if not _known_instrument(instrument):
		return false
	var from := _track_gain(instrument)
	if muted:
		_track_mutes[instrument] = true
	else:
		_track_mutes.erase(instrument)
	_move_track(instrument, from, fade_sec)
	return true

## True after [method set_track_muted] with true.
func is_track_muted(instrument: String) -> bool:
	return _track_mutes.has(instrument)

## Sends the catalog instrument [param instrument] to the audio bus [param track_bus], in place
## of [member bus] and of the bus of its configuration: for effects or a volume slider of its own.
## &"" gives it back to those. Moving an instrument while it sounds can click, as with
## [member bus]: choose the bus before the music plays, or while the instrument has been muted
## for a moment.
##
## Like [method set_track_emitter] it holds for the instrument in every group, for cues loaded
## later and for its [method play_quantized] notes, where it wins over [member one_shot_bus].
## While the instrument has an emitter the emitter's bus is used instead. Returns false, with a
## warning, for an instrument the catalog does not have.
func set_track_bus(instrument: String, track_bus: StringName) -> bool:
	if not _known_instrument(instrument):
		return false
	if track_bus == &"":
		_track_buses.erase(instrument)
	else:
		_track_buses[instrument] = track_bus
	for deck: CueDeck in _playing_decks():
		for track: String in deck.players:
			if track.get_slice("/", 1) == instrument and is_instance_valid(deck.players[track]):
				_apply_bus(instrument, deck.players[track], bus)
	_apply_one_shot_mix()
	return true

## The bus set with [method set_track_bus], &"" if none.
func get_track_bus(instrument: String) -> StringName:
	return _track_buses.get(instrument, &"")

# False with a warning for a name neither the catalog nor the loaded cue has.
func _known_instrument(instrument: String) -> bool:
	_ensure_catalog()
	if _has_instrument(instrument):
		return true
	push_warning("CuePlayer: unknown instrument '%s'" % instrument)
	return false

# The linear gain the track settings ask for, once no fade runs.
func _target_gain(instrument: String) -> float:
	var db := get_track_volume(instrument)
	return 0.0 if _track_mutes.has(instrument) or db <= -80.0 else db_to_linear(db)

# The linear gain of the track now.
func _track_gain(instrument: String) -> float:
	if not _track_fades.has(instrument):
		return _target_gain(instrument)
	var fade: Dictionary = _track_fades[instrument]
	return lerpf(fade["from"], fade["to"], float(fade["passed"]) / float(fade["length"]))

# volume_db of a player of the instrument.
func _player_db(instrument: String) -> float:
	if _track_fades.has(instrument):
		var gain := _track_gain(instrument)
		return volume_db + linear_to_db(gain) if gain > 0.0 else _MUTED_DB
	if _target_gain(instrument) == 0.0:
		return _MUTED_DB
	return volume_db + get_track_volume(instrument)

# Takes the track from the gain `from` to what its settings ask for.
func _move_track(instrument: String, from: float, fade_sec: float) -> void:
	var to := _target_gain(instrument)
	if fade_sec > 0.0 and from != to:
		# A fade to the same gain that ends soon enough stays: a game may ask on every frame.
		var running: Dictionary = _track_fades.get(instrument, {})
		if running.is_empty() or running["to"] != to or float(running["length"]) - float(running["passed"]) > fade_sec:
			if _track_fades.is_empty():
				_track_fade_tick = Time.get_ticks_usec()
				_track_fade_frame = Engine.get_process_frames()
			_track_fades[instrument] = {"from": from, "to": to, "passed": 0.0, "length": fade_sec}
	else:
		_track_fades.erase(instrument)
	_apply_volume(instrument)

func _apply_volume(instrument: String) -> void:
	var db := _player_db(instrument)
	for deck: CueDeck in _playing_decks():
		for track: String in deck.players:
			if track.get_slice("/", 1) == instrument and is_instance_valid(deck.players[track]):
				deck.players[track].volume_db = db
	_one_shots.drop_freed()
	if _one_shots.players.has(instrument):
		_one_shots.players[instrument].volume_db = db

# Fades go by real time: a frame's delta is made with the time_scale from before a change of it.
# Time in which the node did not process (a paused tree) does not count: a frame was missed.
func _step_fades(delta: float) -> void:
	var now := Time.get_ticks_usec()
	var frame := Engine.get_process_frames()
	var seconds := float(now - _track_fade_tick) / 1_000_000.0 if frame - _track_fade_frame <= 1 else 0.0
	_track_fade_tick = now
	_track_fade_frame = frame
	if OS.has_feature("movie") and Engine.time_scale > 0.0:   # a movie's frames are not made in real time
		seconds = delta / Engine.time_scale
	_advance_fades(minf(seconds, _MAX_FADE_STEP_SEC))

func _advance_fades(seconds: float) -> void:
	for instrument: String in _track_fades.keys():
		var fade: Dictionary = _track_fades[instrument]
		fade["passed"] = float(fade["passed"]) + seconds
		if float(fade["passed"]) >= float(fade["length"]):
			_track_fades.erase(instrument)
		_apply_volume(instrument)

func _finish_fades() -> void:
	var fading := _track_fades.keys()
	_track_fades.clear()
	for instrument: String in fading:
		_apply_volume(instrument)

# The current deck and every other one.
func _playing_decks() -> Array[CueDeck]:
	var out := _other_decks()
	out.append(_deck)
	return out

# Other code can free a player, for example by clearing the node's children.
func _live(of: Array) -> Array:
	return of.filter(func(player: Variant) -> bool: return is_instance_valid(player))

## The level of the cue's sound, or of one catalog instrument of it in every group: 0..1 linear
## amplitude (use [method @GlobalScope.linear_to_db] for decibels), the players' powers added.
## [param instrument] "" is everything, one-shots included. Needs [member meter_enabled]; 0 while
## off, stopped or paused. It is the level before the players' volume ([member volume_db],
## [method set_track_volume] and [method set_track_muted]) and bus, and of the sound being mixed:
## it is heard the output latency later.
func get_level(instrument: String = "") -> float:
	return _metered(instrument, -1)

## Like [method get_level], for one band: [constant AudioSynthPlayer.BAND_LOW] (below about
## 200 Hz), [constant AudioSynthPlayer.BAND_MID] or [constant AudioSynthPlayer.BAND_HIGH] (above
## about 2.5 kHz).
func get_band_level(band: AudioSynthPlayer.MeterBand, instrument: String = "") -> float:
	return _metered(instrument, band)

func _metered(instrument: String, band: int) -> float:
	var power := 0.0
	var found := instrument == ""
	for track: String in players:
		if instrument != "" and track.get_slice("/", 1) != instrument:
			continue
		found = true
		if is_instance_valid(players[track]):
			power += _power(players[track], band)
	# Cues that fade or ring out count too.
	for deck: CueDeck in _other_decks():
		for track: String in deck.players:
			if meter_enabled and (instrument == "" or track.get_slice("/", 1) == instrument) and is_instance_valid(deck.players[track]):
				found = true
				power += _power(deck.players[track], band)
	for name: String in _one_shots.players:
		if (instrument == "" or name == instrument) and is_instance_valid(_one_shots.players[name]):
			found = true
			power += _power(_one_shots.players[name], band)
	if not found and not _unmetered.has(instrument):
		# A known instrument that nothing plays is just silent.
		_ensure_catalog()
		if not _has_instrument(instrument):
			_unmetered[instrument] = true
			push_warning("CuePlayer: unknown instrument '%s'" % instrument)
	return sqrt(power)

func _power(player: AudioSynthPlayer, band: int) -> float:
	var level := player.get_level() if band < 0 else player.get_band_level(band as AudioSynthPlayer.MeterBand)
	return level * level

func _apply_meter(player: AudioSynthPlayer) -> void:
	player.meter_release_ms = meter_release_ms
	player.meter_enabled = meter_enabled

func _apply_meters() -> void:
	for player: AudioSynthPlayer in _live(_music_players() + _one_shots.players.values()):
		_apply_meter(player)
	for deck: CueDeck in _old:
		for player: AudioSynthPlayer in deck.all_players():
			player.meter_enabled = true

# The track's own bus, else `shared` (bus, or one_shot_bus), else the configuration's.
func _apply_bus(instrument: String, player: AudioSynthPlayer, shared: StringName) -> void:
	var own: StringName = _track_buses.get(instrument, shared)
	player.bus = own if own != &"" else StringName(player.configuration.output_bus)

## True if a cue is loaded.
func is_loaded() -> bool:
	return _loaded

## True between [method play] and [method stop].
func is_playing() -> bool:
	return _playing

## Starts the loaded cue from the beginning. Returns false if nothing is loaded or the node is not in the tree.
func play() -> bool:
	_take_newer()
	return _ready_to_play("play") and _start({})

# A new version of the cue that stop() or play() came before: it is loaded in place of the old one,
# keeping what a play() keeps. With an error in it, the old one stays.
func _take_newer() -> void:
	var newer := _deck.newer
	if newer == "" or newer == _deck.source or not _loaded or not is_inside_tree():
		return
	var found := diagnostics
	var deck := _build(newer)
	if deck == null:
		diagnostics = found
		return
	deck.path = _deck.path
	var state := _state_preset
	var params := _param_presets.duplicate()
	var bpm := _game_tempo(deck)
	_unload()
	_install(deck)
	if (deck.conductor.compiled["states"] as Dictionary).has(state):
		_state_preset = state
	for name: String in params:
		if (deck.conductor.compiled["params"] as Dictionary).has(name):
			_param_presets[name] = params[name]
	if bpm > 0.0:
		_take_game_tempo(deck, bpm)

## Where the music is, for a save game: give it to [method play_from] to go on from there. Empty
## while not playing. It tells what is heard now, not what has been scheduled ahead: the state, the
## position in bars, the params, the layers that are on, the random seed, the switch that waits, and
## the tempo and [member key] if the game set them. The values are plain, so JSON, var_to_str() and
## ConfigFile keep them.
func get_position_data() -> Dictionary:
	if not _playing or not is_instance_valid(transport) or conductor == null:
		return {}
	var heard := maxf(_deck.from_cycle, _heard())
	return CueResume.describe(conductor, _deck.source, heard, float(conductor.compiled["tempo"]["bpm"]), key)

## Starts the loaded cue where [param data] of [method get_position_data] says, instead of at its
## beginning: the same state, bar, params and random choices. It starts on the bar line at or before
## the saved position, so the first thing heard is a downbeat, and fades in over [param fade_sec]
## seconds (at most MAX_FADE_IN_SEC). While playing it restarts there, as [method play] does.
##
## The data may also be written by hand, every key optional: {"state": "combat", "bar": 8} starts
## combat as if it had been playing for 8 bars. "params" is {name: value}.
##
## Returns false, with a warning and without changing anything, if nothing is loaded, the data is
## from another cue text, or a value in it is wrong.
##
## A crossfade or tempo glide that was under way is over, stingers are not restored, and a state
## saved during its outro plays its body to the next switch point and then the outro again. A long
## note that still sounds at the start is started anew with what is left of it (not drums, and none
## that began more than CueScheduler.HELD_LOOKBACK bars back). The "for" of a rule counts anew.
func play_from(data: Dictionary, fade_sec: float = 0.0) -> bool:
	if not _ready_to_play("play_from"):
		return false
	if not (fade_sec >= 0.0 and fade_sec <= MAX_FADE_IN_SEC):
		push_warning("CuePlayer: play_from() fades over 0 to %d seconds, not %s" % [int(MAX_FADE_IN_SEC), fade_sec])
		return false
	var from := CueResume.read(data, conductor.compiled, _deck.source, _deck.max_cps, _state_preset)
	if from.has("error"):
		push_warning("CuePlayer: play_from(): " + String(from["error"]))
		return false
	return _start(from, fade_sec)

func _ready_to_play(what: String) -> bool:
	if not _loaded or not is_instance_valid(transport) or conductor == null:
		push_warning("CuePlayer: %s() before load" % what)
		return false
	if not is_inside_tree():
		push_warning("CuePlayer: %s() requires the node in the scene tree" % what)
		return false
	return true

# Starts from the beginning, or with `from` of CueResume.read() part way through.
func _start(from: Dictionary, fade_sec: float = 0.0) -> bool:
	if _playing:
		_one_shots.stop()   # what waits for the beat belongs to the run that ends here
	_drop_changes()
	_finish_fades()
	_deck.rewind()
	_tape_end = -1
	_tape_tell = false
	_late_gone = 0
	_run += 1
	_music.reset()
	_music.keep_heard = _trace_sources
	_music.start_latency()
	var seed_value: Variant = from.get("seed")
	_use_seed(_deck.seed if seed_value == null else int(seed_value))
	var at: float = from.get("at", 0.0)
	_deck.from_cycle = at
	_deck.made_to = at
	_music.start_at(at, conductor.beats_per_bar)
	if not from.is_empty():
		_take_tempo_and_key(from)
	transport.start(at)
	if not can_process():
		_set_players_paused(true)   # started under a paused tree: restart_stream() made them run
	_sink.origin_frame = transport.origin_frame
	_sink.clock = transport.now_frame
	_sink.skipped_notes = 0
	_sink.sent_notes = 0
	_sink.clear_held()
	if from.is_empty():
		conductor.start(_state_preset)
		conductor.scheduler.on_window = _music.add_window
		for name: String in _param_presets:
			conductor.set_param(name, _param_presets[name])
	else:
		# What the data says wins over what was written while stopped.
		var params := _param_presets.duplicate()
		params.merge(from["params"], true)
		var start: Dictionary = from.duplicate()
		start["params"] = params
		conductor.start_at(start)
		_deck.start_data = start
		conductor.scheduler.on_window = _music.add_window
		if fade_sec > 0.0:
			_deck.fade_in_at_start(roundi(fade_sec * float(transport.sample_rate)))
	_state_preset = ""
	_param_presets.clear()
	_set_at = 0.0
	_one_shots.dropped = 0
	_playing = true
	_upcoming_void = true
	return true

## Stops the cue and its players.
func stop() -> void:
	var was_playing := _playing
	_halt()
	if was_playing:
		_told_by_stop = true
		_tell_upcoming()

## Stops the cue as a tape or a record that is switched off: from as soon as the look-ahead allows,
## all of the music gets slower and lower until nothing is left, over [param seconds] (at most 30).
## The player is then stopped as by [method stop] and [signal tape_stopped] comes. Returns false
## before [method play].
##
## Under 0.05 seconds it is [method stop] at once, with the signal on the next frame. While it winds
## down, a second call changes nothing, and [method set_state], [method stinger],
## [method set_tempo], [method change_cue] and [method play_quantized] are refused. [method play]
## and [method stop] end it at once. It waits while the player is paused. A change of cue that was
## waiting is dropped.
##
## A cue that was changed away from and still rings out falls in pitch too but is not faded: what
## is left of it is cut at the end as by [method stop].
func tape_stop(seconds: float = 1.0) -> bool:
	if not _loaded or not _playing or conductor == null or not is_instance_valid(transport):
		push_warning("CuePlayer: tape_stop before play")
		return false
	if not (is_finite(seconds) and seconds >= 0.0):
		push_warning("CuePlayer: tape_stop() takes 0 or more seconds, not %s" % seconds)
		return false
	if _tape_end >= 0:
		return true
	if seconds < 0.05:
		stop()
		_tape_tell = true
		return true
	_drop_waiting_change()
	_pump()   # the first window, where none has been made yet
	var at := maxf(_deck.made_to, _deck.from_cycle)
	var length := minf(seconds, MAX_TAPE_STOP_SEC) * transport.get_cps_at(at)
	var from := transport.cycle_to_absolute_frame(at)
	var frames := transport.cycle_to_absolute_frame(at + length) - from
	_tape_end = from + frames
	var ramp := roundi(float(frames) * (1.0 - CueConductor.WIND_SCALE))
	conductor.wind_down(at, length)
	for group: String in _deck.sink.groups:
		conductor.sink.pitch_ramp(group, CueConductor.WIND_SCALE, from - transport.origin_frame, ramp)
	# Cues that are still ringing out and one-shots that wait fall with it, on their own clocks.
	var others: Array = _one_shots.players.values()
	for old: CueDeck in _old:
		others.append_array(old.all_players())
	for player: Variant in others:
		if is_instance_valid(player) and player.has_stream_playback():
			player.schedule_pitch_scale_ramp(CueConductor.WIND_SCALE,
					player.get_mixed_frames() + maxi(0, from - transport.now_frame()), ramp)
	var fade := roundi(float(frames) * CueConductor.WIND_FADE)
	_deck.fade_out(_tape_end - fade, fade)
	_deck.cap = at + length
	_upcoming_void = true
	_pump()
	return true

## The beat repeat before a drop: from the next beat that the look-ahead allows, the whole cue
## hangs on one slice for [param bars] bars, then goes on where it would have been by then. The
## first [param into]th of that span is played [param into] times; 0, the default, means slices of
## an eighth of a bar. The notes are repeated, so it sounds the same with every instrument.
## Stingers and [method play_quantized] sounds are not repeated.
##
## [param bars] is above 0 and at most 4, [param into] 0 or 2 to 64. Returns false, and changes
## nothing, for other values, before [method play], while the music winds down to a stop, and
## when a [method change_cue] that waits takes over on or before the beat it would begin on.
## Music that a switch or a change of cue brings in during it plays as ever, so does the outro of
## a state that is left; a second call replaces what is left of the first. What is repeated has
## the game() values of the moment the stutter begins, those set after the call included. See
## also "stutter" on a cue's transition.
func stutter(bars: float = 1.0, into: int = 0) -> bool:
	if not _loaded or not _playing or conductor == null or not is_instance_valid(transport):
		push_warning("CuePlayer: stutter before play")
		return false
	if _refused_by_tape("stutter"):
		return false
	if not (bars > 0.0 and bars <= CueConductor.MAX_STUTTER_BARS) \
			or (into != 0 and (into < 2 or into > CueConductor.MAX_STUTTER_INTO)):
		push_warning("CuePlayer: stutter() takes bars above 0 and at most 4, and into 0 or 2 to 64, not %s and %d" % [bars, into])
		return false
	_pump()   # the first window, where none has been made yet
	var from := maxf(_deck.made_to, _deck.from_cycle)
	if _next != null and conductor.next_beat(from) >= _next_at - CueConductor.ON_BEAT:
		return false   # the cue that waits is there first: nothing would be repeated
	if not conductor.stutter(bars, into, from):
		return false
	# Nothing more is scheduled now: params set later in this frame still count for the stutter.
	_upcoming_void = true
	return true

# For tape_stop(): a cue that waits for its boundary is not wanted any more, unless it is heard.
func _drop_waiting_change() -> void:
	if _after != null:
		_free_deck(_after)
		_after = null
	if _next == null:
		return
	if _next_committed and _next.transport.now_frame() >= _next.transport.origin_frame:
		_hand_over()
	else:
		_drop_next()

func _refused_by_tape(what: String) -> bool:
	if _tape_end < 0:
		return false
	push_warning("CuePlayer: %s() while tape_stop() winds the music down" % what)
	return true

func _tell_upcoming() -> void:
	_upcoming_void = false
	# Every answer is void now; the queries for the next ones note again what they read.
	if conductor != null:
		(conductor.scheduler.controls["read"] as Dictionary).clear()
	upcoming_notes_changed.emit()

func _take_tempo_and_key(from: Dictionary) -> void:
	var file_bpm := float(conductor.compiled["tempo"]["bpm"])
	# Saved data names the tempo only where the game had set one; data by hand leaves it alone.
	if from["tempo"] > 0.0 or from["saved"]:
		var bpm: float = from["tempo"] if from["tempo"] > 0.0 else file_bpm
		conductor.file_bpm = bpm
		transport.reset_tempo(bpm / 60.0 / float(conductor.beats_per_bar))
	if from["key"] != null or from["saved"]:
		key = "" if from["key"] == null else String(from["key"])

# Compiles the cue again for another seed: play_from() plays with that of its data, and the next
# play() with the loaded one again.
func _use_seed(seed_value: int) -> void:
	if int(conductor.compiled["seed"]) == seed_value:
		return
	var compiled := CueLib.compile(CueParser.parse(_deck.source)["ast"], seed_value, true, _trace_sources)
	var bpm := conductor.file_bpm
	_deck.conductor = _make_conductor(_deck, compiled)
	conductor.file_bpm = bpm

func _make_conductor(deck: CueDeck, compiled: Dictionary) -> CueConductor:
	var made := CueConductor.new(compiled, deck.catalog, deck.sink, deck.transport.cycle_to_frame, deck.pairs)
	made.rules_enabled = rules_enabled
	if made.has_tempo_changes():
		made.set_cps_at = deck.transport.set_cps_at
		made.cps_at = deck.transport.get_cps_at
	return made

# stop() without its signal, for leaving the tree.
func _halt() -> void:
	_run += 1
	_tape_end = -1
	_tape_tell = false
	_music.reset()
	_announce.clear()
	_upcoming_void = false
	var was_running := _playing or (is_instance_valid(transport) and transport.running)
	_playing = false
	if is_instance_valid(transport):
		transport.stop()
	if _sink != null:
		_sink.clear_held()
	_one_shots.stop()
	for deck: CueDeck in _other_decks():
		if is_instance_valid(deck.transport):
			deck.transport.stop()
	if was_running or _one_shots.dirty:
		_wait_for_reaped_playbacks()
		_one_shots.dirty = false
	_drop_changes()
	_deck.rewind()
	_finish_fades()

## Asks for a switch to the state [param name]; the cue decides on which beat or bar it happens. Returns false before [method play] or for an unknown state.
##
## A state with an outro plays it before the new one comes in. An outro that has begun is finished:
## a later request only changes where it leads, back into the same state included, which is then
## entered anew. Asking again for what is pending changes nothing, so a game may call this on every
## frame with the state it wants. Compare with [method get_pending_state] too, not only with
## [method get_state], which gives the old state during an outro.
func set_state(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_state before play")
		return false
	if _refused_by_tape("set_state"):
		return false
	return _request_state(name)

func _request_state(name: String) -> bool:
	var before: Array = [conductor.get_pending_state(), conductor.get_pending_cycle()]
	var accepted := conductor.set_state(name)
	if accepted and _next_resumed() and (_next.conductor.compiled["states"] as Dictionary).has(name):
		_next.conductor.set_state(name)
	if before != [conductor.get_pending_state(), conductor.get_pending_cycle()]:
		_upcoming_void = true
	return accepted

## The state the music is being made in, or "" while stopped. It runs ahead of what is heard: it
## changes when a switch is scheduled, [signal state_changed] comes when the switch is heard.
func get_state() -> String:
	if _loaded and _playing and conductor != null:
		return conductor.get_state()
	return ""

## Which part of its state the music is being made in: "intro", "body" (the looping part, and
## all there is of a state without sections) or "outro", or "" while stopped. Like
## [method get_state] it runs ahead of what is heard; [signal section_changed] comes when a part
## is heard.
func get_section() -> String:
	if _loaded and _playing and conductor != null:
		return conductor.get_section()
	return ""

# What is heard of the state now, for the Cue dock's views: {state, section, pending, due, entry}.
# "due" is the cycle where the waiting switch happens, the start of the outro if there is one, and
# "entry" that where the new state is heard. Both are -1 without a switch.
func _heard_state() -> Dictionary:
	var out := {"state": "", "section": "", "pending": "", "due": -1.0, "entry": -1.0}
	if not _loaded or not _playing or conductor == null:
		return out
	var heard := get_heard_cycle()
	var span := conductor.heard_span(heard)
	if span.is_empty():
		out["state"] = get_state()
		out["section"] = get_section()
		out["pending"] = get_pending_state()
		out["due"] = conductor.get_pending_cycle()
		out["entry"] = out["due"]
		return out
	var ahead := conductor.heard_switch(heard)
	out["state"] = span["state"]
	out["section"] = "body"
	if ahead["outro"]:
		out["section"] = "outro"
	elif heard < float(span["origin"]) and float(span["intro_from"]) < float(span["origin"]):
		out["section"] = "intro"
	var pending := conductor.get_pending_state()
	# A switch that is scheduled already, and not heard yet.
	if pending.is_empty() and not span["last"]:
		pending = conductor.get_state()
	out["pending"] = pending
	if not pending.is_empty():
		out["due"] = ahead["due"]
		out["entry"] = ahead["entry"]
	return out

## The state a switch is waiting to go to, or "" when none is pending. During an outro it is the
## state that follows, which is the current one if it was asked for again.
func get_pending_state() -> String:
	if _loaded and conductor != null:
		return conductor.get_pending_state()
	return ""

## Plays the stinger [param name] over the cue. Returns false before [method play] or if it cannot be played.
func stinger(name: String) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: stinger before play")
		return false
	if _refused_by_tape("stinger"):
		return false
	var accepted := conductor.stinger(name)
	if accepted:
		_upcoming_void = true
	return accepted

## Sets the cue param [param name]. Returns false before [method play], for an unknown name or for a value that is not finite.
func set_param(name: String, value: float) -> bool:
	if not _loaded or not _playing or conductor == null:
		push_warning("CuePlayer: set_param before play")
		return false
	return _change_param(name, value)

func _change_param(name: String, value: float) -> bool:
	var params: Dictionary = conductor.scheduler.controls["params"]
	var before: Variant = params.get(name)
	var accepted := conductor.set_param(name, value)
	if accepted and _after != null and not (_after.options["params"] as Dictionary).has(name) and (_after.conductor.compiled["params"] as Dictionary).has(name):
		_after.carried[name] = float(params[name])
	if accepted and _next != null and _next.conductor.is_started() and not _next.given.has(name) and (_next.conductor.compiled["params"] as Dictionary).has(name):
		_next.conductor.set_param(name, float(params[name]))
	if accepted and params[name] != before and (conductor.scheduler.controls["read"] as Dictionary).has(name):
		_upcoming_void = true
	return accepted

## The value of the cue param [param name], or 0.0 with nothing loaded.
func get_param(name: String) -> float:
	if _loaded and conductor != null:
		return conductor.get_param(name)
	return 0.0

## Changes the tempo, in beats per minute of the cue's own time signature. It takes effect at the
## next bar line after what has already been scheduled, and lasts until the next load.
##
## Where states have tempos of their own, it takes effect in the same way and also takes the place
## of the cue's [code]tempo[/code] line for the states without one: the next switch to a state with
## its own tempo plays that. A cue whose tempo is bound to a param refuses it, with a warning.
## Refuses values that are not above 0 and at most MAX_TEMPO_BPM, and tempos at which the loaded
## cue would pass CueValidator.MAX_WORK_PER_SECOND.
func set_tempo(bpm: float) -> bool:
	if not _loaded or not is_instance_valid(transport) or conductor == null:
		push_warning("CuePlayer: set_tempo before load")
		return false
	if _refused_by_tape("set_tempo"):
		return false
	if not (bpm > 0.0 and bpm <= MAX_TEMPO_BPM):   # also false for NaN
		push_warning("CuePlayer: tempo must be above 0 and at most %d, got %f" % [int(MAX_TEMPO_BPM), bpm])
		return false
	if conductor.has_bound_tempo():
		push_warning("CuePlayer: this cue's tempo follows a param (bind tempo): set that param instead")
		return false
	var cps := bpm / 60.0 / float(conductor.beats_per_bar)
	if cps > _deck.max_cps:
		push_warning("CuePlayer: this cue is too heavy to play above %d bpm, got %f" % [
				int(_deck.max_cps * 60.0 * conductor.beats_per_bar), bpm])
		return false
	if not is_equal_approx(cps, transport.get_cps()):
		_upcoming_void = true
	transport.set_cps(cps)
	conductor.file_bpm = bpm
	if _next_resumed() and not _next.conductor.has_bound_tempo():
		var next_cps := bpm / 60.0 / float(_next.conductor.beats_per_bar)
		if next_cps <= _next.max_cps:
			_next.transport.set_cps(next_cps)
			_next.conductor.file_bpm = bpm
	_set_at = ceilf(conductor.get_scheduled_to()) if _playing else 0.0
	return true

## The tempo in beats per minute, 0 with nothing loaded. That last set, by the cue or
## set_tempo(). For a cue with state tempos or a bound tempo, the tempo at the end of what is
## scheduled (or from the bar line a set_tempo() waits for), and while stopped the one
## [method play] would start at.
func get_tempo() -> float:
	if not is_instance_valid(transport) or conductor == null:
		return 0.0
	var cps := transport.get_cps()
	if conductor.has_tempo_changes():
		if not _playing:
			return conductor.start_bpm(_state_preset, _param_presets)
		cps = transport.get_cps_at(maxf(conductor.get_scheduled_to(), _set_at))
	return cps * 60.0 * float(conductor.beats_per_bar)

## Position of the audio clock in cycles (bars) of the cue.
func get_current_cycle() -> float:
	if is_instance_valid(transport):
		return transport.get_current_cycle()
	return 0.0

## The position of the music as it is heard, in cycles (bars) from the start of the cue: it moves
## smoothly between audio blocks, never runs backwards while playing, stands still while the node
## is paused, and is 0 before the first beat is heard and while stopped. For the position the
## cue's state and params act on, which runs ahead, see [method get_current_cycle].
func get_heard_cycle() -> float:
	return maxf(_deck.from_cycle, _heard())   # 0 while stopped

## Where the heard music is within its beat, 0 on the beat up to 1 at the next. 0 while stopped.
func get_beat_phase() -> float:
	if conductor == null:
		return 0.0
	return fposmod(get_heard_cycle() * float(conductor.beats_per_bar), 1.0)

## Where the heard music is within its bar, 0 on the first beat up to 1 at the next. 0 while stopped.
func get_bar_phase() -> float:
	return fposmod(get_heard_cycle(), 1.0)

## Seconds until the next grid point is heard, 0 on it, through any tempo change already made.
## [param quant] is a word of [method play_quantized]: "beat", "bar", "beat/N" or "now" (0).
## INF while not playing or for another word. For visuals and animation: to play a sound on the
## grid use [method play_quantized], which counts on the clock that is mixed, not the heard one.
func get_time_to_next(quant: String = "beat") -> float:
	var steps := _grid_steps(quant)
	if steps < 0 or not _playing or not is_instance_valid(transport):
		return INF
	if steps == 0:
		return 0.0
	var now := _heard()
	if now == -INF:
		now = minf(_deck.from_cycle, transport.frame_to_cycle(roundi(_music.raw_frame(transport, calibration_offset_ms))))
	var index := maxf(0.0, ceilf(now * float(steps) - 1.0e-6))
	var frames := transport.cycle_to_frame(index / float(steps)) - transport.cycle_to_frame(now)
	var seconds := float(frames) / float(transport.sample_rate)
	# At an absurd tempo the next point is days away, or past what a frame number holds.
	if seconds > 86400.0 or seconds < -1.0:
		return INF
	return maxf(0.0, seconds)

## How far an input was from the beat that is heard: milliseconds from the nearest point of the
## grid [param quant] ("beat", "bar" or "beat/N") to [param time_usec], below 0 early and above 0
## late. INF (so that no timing window accepts it) while stopped or paused, and for another word.
##
## [param time_usec] is a [method Time.get_ticks_usec] value, -1 for now. Godot's input events
## carry no time of their own, so take it in [method Node._input] and pass it on: it is when the
## game got the event, up to a frame after the press. That delay, and the controller's and the
## screen's, are what [member input_offset_ms] takes out.
## [codeblock]
## func _input(event: InputEvent) -> void:
##     if event.is_action_pressed("hit"):
##         var off_ms := music.judge("beat/2", Time.get_ticks_usec())
##         if absf(off_ms) < 60.0:
##             score += 1
## [/codeblock]
func judge(quant: String = "beat", time_usec: int = -1) -> float:
	var steps := _grid_steps(quant)
	if steps == 0:
		_one_shots.warn_once("judge() needs a grid: \"beat\", \"bar\" or \"beat/N\"")
	if steps <= 0 or not _playing or not can_process() or not is_instance_valid(transport) \
			or conductor.get_scheduled_to() <= _deck.from_cycle:
		return INF
	return _music.offset_from_grid_ms(transport, calibration_offset_ms, steps,
			(time_usec if time_usec >= 0 else _music.now_usec()) - roundi(input_offset_ms * 1000.0))

## The notes of the catalog instrument [param instrument] that will be heard within the next
## [param cycles] cycles (at most MAX_UPCOMING_CYCLES), for showing them before they sound.
## [param instrument] "" asks for every instrument at once, silent ones included; the notes then
## come in no particular order.
##
## Returns {"notes": an Array of {"cycle", "note", "velocity", "instrument"} in the order they are heard,
## "until_cycle": the cycle up to which this answer is complete}. Compare "cycle" with
## [method get_heard_cycle]. The notes are those that then sound, random choices included.
## "until_cycle" is short of what was asked while a state switch is waiting (it stops where the
## outro begins, and during one where the next state enters) or an "after" rule is about to make
## one, and the answer is void
## once [signal upcoming_notes_changed] is emitted: ask again then, and as the music moves on.
## Only calls on this node emit it, not ones made on [member conductor] directly.
##
## It queries the pattern, at a cost like that of scheduling the same stretch: call it on the
## signal or once a bar rather than every frame. Empty, with "until_cycle" 0, while stopped.
func get_upcoming_notes(instrument: String, cycles: float = 2.0) -> Dictionary:
	var notes: Array[Dictionary] = []
	var out := {"notes": notes, "until_cycle": 0.0}
	if not _playing or not is_instance_valid(transport) or not is_finite(cycles):
		return out
	if instrument != "" and not _has_instrument(instrument):
		_one_shots.warn_once("unknown instrument '%s'" % instrument)
		return out
	var end := get_heard_cycle() + clampf(cycles, 0.0, MAX_UPCOMING_CYCLES)
	var pending := conductor.get_prediction_limit()
	if pending >= 0.0:
		end = minf(end, pending)
	if _next != null:
		end = minf(end, _next_at)
	notes.assign(_music.upcoming(transport, conductor.scheduler, conductor.get_scheduled_to(), instrument, end))
	out["until_cycle"] = end
	return out

# The heard position, brought up to date unless paused; -INF before anything is scheduled.
func _heard() -> float:
	if not _playing or not is_instance_valid(transport) or conductor.get_scheduled_to() <= _deck.from_cycle:
		return -INF
	if can_process():
		return _music.advance(transport, calibration_offset_ms)
	return _music.get_cycle()

func _grid_steps(quant: String) -> int:
	var steps := CueOneShots.steps_per_bar(quant, conductor.beats_per_bar if conductor != null else 4)
	if steps < 0:
		_one_shots.warn_once("'%s' is not a quant: use \"now\", \"beat\", \"bar\" or \"beat/N\"" % quant)
	return steps

# For the Cue dock: the notes heard since the last call, with the words they come from, as
# CueMusicClock.take_heard(). Needs _trace_sources.
func _heard_sources() -> Array[Dictionary]:
	if not _playing or not is_instance_valid(transport) or conductor == null:
		return []
	_heard()
	return _music.take_heard(transport, conductor.scheduler.catalog)

## Names of the states of the loaded cue.
func get_state_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["states"]:
		out.append(String(key))
	return out

## Names of the stingers of the loaded cue.
func get_stinger_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["stingers"]:
		out.append(String(key))
	return out

## Names of the params of the loaded cue.
func get_param_names() -> PackedStringArray:
	var out := PackedStringArray()
	if conductor == null:
		return out
	for key: Variant in conductor.compiled["params"]:
		out.append(String(key))
	return out

## Lowest (x) and highest (y) value of the param [param name], or zero if there is no such param.
func get_param_range(name: String) -> Vector2:
	if conductor == null:
		return Vector2.ZERO
	var params: Dictionary = conductor.compiled["params"]
	if not params.has(name):
		return Vector2.ZERO
	var p: Dictionary = params[name]
	return Vector2(float(p["lo"]), float(p["hi"]))

## Notes skipped since play() because a stall had already carried the clock past their start,
## including notes that were held back for room until it was too late.
func get_skipped_note_count() -> int:
	return _sink.skipped_notes if _sink != null else 0

## Events the players received too late, or refused because too many were waiting, since play(). Notes a stall skipped are
## not events and are counted by get_skipped_note_count().
func get_late_event_count() -> int:
	var total := _late_gone
	for player: AudioSynthPlayer in _music_players():
		total += player.get_late_event_count()
	return total

## Schedules the cue up to `seconds` ahead (at most MAX_PREBUFFER_SEC), once. Call it right before
## a load that blocks the main thread, and the music plays through it. What is already scheduled
## cannot change: a later set_state(), stinger() or param takes effect after it.
##
## Returns how far ahead the players are now scheduled, in seconds (get_scheduled_ahead()), or 0.0
## when refused. A dense cue can fill the players before `seconds` is reached; scheduling stops
## there, no note is lost, and later frames schedule the rest. The call takes as long as scheduling
## that far costs: a small part of the time scheduled for most cues, up to about a third of it
## for the heaviest cues the limits accept. The 0.1 s limit inside is only on waiting for room in the players.
func prebuffer(seconds: float) -> float:
	if not _playing:
		push_warning("CuePlayer: prebuffer before play")
		return 0.0
	if not is_instance_valid(transport):
		return 0.0
	if not is_finite(seconds):
		push_warning("CuePlayer: prebuffer needs a finite number of seconds, got %f" % seconds)
		return 0.0
	var target := clampf(seconds, 0.0, MAX_PREBUFFER_SEC)
	_pump()
	var deadline := Time.get_ticks_msec() + _PREBUFFER_WAIT_MSEC
	var ahead := lookahead
	# In small steps, so that little has to be held back when the players fill up.
	while ahead < target and _send_held(deadline):
		ahead = minf(ahead + _PREBUFFER_STEP_SEC, target)
		_pump(ahead)
	_send_held(deadline)
	return get_scheduled_ahead()

## How far ahead of the audio clock every player has its events, in seconds. 0 while stopped.
## While a [method change_cue] waits or fades, that is of every cue that has notes to come.
func get_scheduled_ahead() -> float:
	if not _playing or not is_instance_valid(transport):
		return 0.0
	var decks: Array[CueDeck] = _old.duplicate()
	decks.append(_deck)
	if _next != null and _next_committed:
		decks.append(_next)
	var least := -1
	for deck: CueDeck in decks:
		var frames := deck.frames_ahead()
		if frames >= 0 and (least < 0 or frames < least):
			least = frames
	return maxf(0.0, float(least)) / float(transport.sample_rate)

## The key in effect at [param at_cycle], by default at the heard position: [member key] if it is
## set, else the key of the cue's state there, "" if there is none. A scheduled switch counts from
## its cycle. While stopped, the key [method play] would start in.
func get_key(at_cycle: float = NAN) -> String:
	if key != "":
		return key
	if conductor == null or not conductor.has_keys:
		return ""
	if not _playing:
		return conductor.start_key(_state_preset)
	return conductor.key_at(_cycle_or_heard(at_cycle))

## The MIDI notes of the chord at [param at_cycle], by default the one heard now: the chord the
## cue's chords name, in the key of [method get_key], root first. That is three notes for a plain
## chord and two to five for one with a colour such as "4:dom7" or "0:5". Empty while stopped, and
## where there is no chord or no key.
func get_chord(at_cycle: float = NAN) -> PackedInt32Array:
	var out := PackedInt32Array()
	if not _playing or conductor == null:
		return out
	var at := _cycle_or_heard(at_cycle)
	var scale := _scale_at(at)
	if scale.is_empty():
		return out
	var degree: Variant = conductor.chord_degree_at(at)
	if degree == null:
		return out
	for note: int in CueTheory.chord_tones(int(degree), conductor.chord_colour_at(at), scale):
		if note >= 0 and note <= 127:
			out.append(note)
	return out

func _cycle_or_heard(at_cycle: float) -> float:
	# Nothing comes before the start: a note in the count-in takes the first key and chord.
	return maxf(_deck.from_cycle, _heard() if is_nan(at_cycle) else at_cycle)

# The parsed scale of get_key(at_cycle), {} without one.
func _scale_at(at_cycle: float = NAN) -> Dictionary:
	if key != "":
		return _scale
	var text := get_key(at_cycle)
	return {} if text == "" else conductor.scale_of(text)

## The note of the key ([method get_key]) nearest to the MIDI note [param midi]; a note exactly
## between two goes to the lower one. Without a key, [param midi] unchanged.
func snap_note(midi: int) -> int:
	var scale := _scale_at()
	if scale.is_empty():
		return midi
	return _nearest(midi, int(scale["root_midi"]), scale["steps"])

# The nearest MIDI note that is one of `steps` semitones above `root`, in any octave.
static func _nearest(midi: int, root: int, steps: Array) -> int:
	var from := clampi(midi, 0, 127)
	for distance in 12:
		for candidate: int in [from - distance, from + distance]:
			if candidate >= 0 and candidate <= 127 and posmod(candidate - root, 12) in steps:
				return candidate
	return from

# play_quantized()'s note for the cycle it starts on: in the chord there if `chord` asks for it
# and there is one, else in the key.
func _snapped(midi: int, at_cycle: float, chord: bool) -> int:
	if chord:
		var notes := get_chord(at_cycle)
		if not notes.is_empty():
			return _nearest(midi, 0, Array(notes).map(func(note: int) -> int: return note % 12))
	var scale := _scale_at(at_cycle)
	if scale.is_empty():
		return midi
	return _nearest(midi, int(scale["root_midi"]), scale["steps"])

## The MIDI note of a degree of the key ([method get_key]), counted from 0 as n() with scale() does: in "C:major"
## degree 0 is C, 2 is E, 7 the C above and -1 the B below. [param octave] is the octave of degree
## 0 (4 puts C4 at MIDI 60); by default the key's own. Returns -1 without a key, or if the note
## would be outside 0..127.
func scale_note(degree: int, octave: int = KEY_OCTAVE) -> int:
	var text := get_key()
	if text == "":
		return -1
	var scale := _scale if key != "" else conductor.scale_of(text)
	var at: Dictionary = scale
	if octave != KEY_OCTAVE:
		at = scale.duplicate()
		# Shifted from the written octave, so that Cb and B# stay where their name puts them.
		at["root_midi"] = int(scale["root_midi"]) + 12 * (octave - _octave_of_key(text))
	var note := CueTheory.degree_to_midi(degree, at)
	return note if note >= 0 and note <= 127 else -1

# The octave number written in a key (DEFAULT_OCTAVE without one).
func _octave_of_key(text: String) -> int:
	var root := text.substr(0, text.find(":"))
	var digits := root.length()
	while digits > 0 and (root[digits - 1] >= "0" and root[digits - 1] <= "9" or root[digits - 1] == "-"):
		digits -= 1
	return root.substr(digits).to_int() if digits < root.length() else CueTheory.DEFAULT_OCTAVE

## Makes the players [method play_quantized] needs for these catalog instruments, so that their
## first note costs no frame time: call it while loading. They stay until the node is freed or
## [member catalog] is replaced. False if the node is not in the tree or a name is unknown.
func prepare_one_shots(instruments: PackedStringArray) -> bool:
	if not is_inside_tree():
		push_warning("CuePlayer: prepare_one_shots() requires the node in the scene tree")
		return false
	var all_made := true
	for instrument: String in instruments:
		all_made = _one_shot_player(instrument) != null and all_made
	return all_made

## Plays one note of the catalog instrument [param instrument], whether or not the cue uses it,
## on the next point of a grid of the music.
##
## [param note] is a MIDI note (60 = C4). [param quant] is "now", "beat", "bar", or "beat/N" for N
## equal parts of a beat (N from 1 to 64): "beat/2" eighths, "beat/4" sixteenths, "beat/3"
## triplets, where the beat is the one counted in the cue's tempo line. The grid is counted from
## the start of the cue, like its patterns.
##
## [param options] may hold any of:
## [br]- "velocity": 0..1 (0.8).
## [br]- "duration": seconds until note-off, above 0 (0.15, at most 30).
## [br]- "max_wait": if the grid point is more than this many seconds away, it is not waited for
## (INF).
## [br]- "play_if_later": play at once when the grid point is too far, or when there is no music to
## take a grid from, instead of not at all (false).
## [br]- "snap": true moves the note into the key in effect on the cycle it starts on (see
## [method get_key]); "chord" to the nearest note of the chord there, or into the key where there
## is no chord (true). Pass false for drums or a fixed pitch. A cue with a key snaps by default.
##
## "now" also plays while the cue is stopped or with none loaded; the other words then only play
## with "play_if_later". Nothing plays while the node is paused. At most as many notes of an
## instrument as it has voices can wait for their grid point, and asking again for a note that
## already waits on the same frame does not double it.
##
## The first call in the frame of [method play] schedules the start of the cue, so that the note
## and the music stay together through a long frame. What is called later in that frame applies
## from after that start: [method set_param] about a quarter of a second in, [method set_state],
## [method stinger] and [method set_tempo] at their next quant point or bar line. To have them
## from the first note, call them before this.
##
## Returns a Dictionary: "scheduled" (bool), "delay" (seconds until the note starts in the mix,
## -1.0 if not scheduled; the output latency comes on top, as for the music), "note" (after
## snapping), "on_grid" (false when it plays at once), "frame" (its frame on [member transport]'s
## clock, -1 while stopped) and "reason": "" or "merged" when scheduled, else "not_in_tree",
## "bad_argument", "bad_quant", "unknown_instrument", "paused", "not_playing", "tape_stop", "too_late", "full"
## or "failed".
func play_quantized(instrument: String, note: int, quant: String = "beat/4", options: Dictionary = {}) -> Dictionary:
	var result: Dictionary = {"scheduled": false, "delay": -1.0, "note": note, "on_grid": false, "frame": -1, "reason": ""}
	if not is_inside_tree():
		return _refused(result, "not_in_tree")
	if note < 0 or note > 127:
		if note == -1:
			_one_shots.warn_once("play_quantized() got the note -1, which scale_note() returns while there is no key (set key, or give the cue one) or for a note outside 0..127")
		else:
			_one_shots.warn_once("play_quantized() needs a note of 0..127, got %d" % note)
		return _refused(result, "bad_argument")
	if _tape_end >= 0:
		return _refused(result, "tape_stop")
	var opts := _one_shots.read_options(options)
	if opts.is_empty():
		return _refused(result, "bad_argument")
	var beats := conductor.beats_per_bar if conductor != null else 4
	var steps := CueOneShots.steps_per_bar(quant, beats)
	if steps < 0:
		_one_shots.warn_once("'%s' is not a quant: use \"now\", \"beat\", \"bar\" or \"beat/N\"" % quant)
		return _refused(result, "bad_quant")
	var mode: Variant = opts["snap"]
	var chord := not mode is bool
	var snaps: bool = chord or mode
	var asked := note
	if snaps:
		# What a refusal reports; a note on the grid is snapped again for the cycle it starts on.
		note = _snapped(asked, NAN, chord)
		result["note"] = note
	if _one_shot_player(instrument) == null:
		return _refused(result, "failed" if catalog.has_instrument(instrument) else "unknown_instrument")
	if not can_process():
		return _refused(result, "paused")
	var running := _playing and is_instance_valid(transport) and transport.has_players()
	if steps > 0 and not running:
		if not bool(opts["play_if_later"]):
			return _refused(result, "not_playing")
		steps = 0
	if steps > 0 and conductor.get_scheduled_to() <= _deck.from_cycle:
		# The first window, before the grid is used: once the music's first notes are queued, a long
		# frame can no longer move cycle 0 away from under this note. Past start_delay_sec, so that
		# cycle 0 is inside the window whatever the lookahead.
		_pump(transport.start_delay_sec + lookahead)

	if _deck.tuned == null and tuning != null:
		_tune_deck(_deck) # no cue is loaded
	_one_shots.players[instrument].tuning = _tuning_of(_deck, instrument)
	var snap := Callable()
	if snaps and (chord or key == "" and conductor != null and conductor.has_keys):
		snap = func(cycle: float) -> int: return _snapped(asked, cycle, chord)
	if not running:
		_follow_cue_tempo(_one_shots.players[instrument])
	var out := _one_shots.play(transport if running else null, instrument, note, steps, opts, snap)
	result["note"] = out["note"]
	var reason: String = out["reason"]
	if reason != "" and reason != "merged":
		return _refused(result, reason)
	result["scheduled"] = true
	result["reason"] = reason
	result["delay"] = float(out["delay"]) / float(out["rate"])
	result["on_grid"] = out["on_grid"]
	result["frame"] = out["frame"]
	return result

## Calls of [method play_quantized] since [method play] that made no sound because too many notes
## of the instrument were already waiting ("full").
func get_dropped_one_shot_count() -> int:
	return _one_shots.dropped

func _refused(result: Dictionary, reason: String) -> Dictionary:
	result["reason"] = reason
	return result

func _one_shot_player(instrument: String) -> AudioSynthPlayer:
	_ensure_catalog()
	_one_shots.drop_freed() # a freed one is made again, and needs the mix settings again
	var known := _one_shots.players.has(instrument) and _one_shots.catalog == catalog
	var player := _one_shots.ensure_player(self, catalog, instrument)
	if player != null and not known:
		_apply_emitter(instrument, player)
		_apply_one_shot_mix()
		_apply_meter(player)
		if not can_process():
			player.stream_paused = true
	return player

# Without music a one-shot goes by the tempo of the cue as it is now: another may have been
# loaded, or set_tempo() called, since its player was made.
func _follow_cue_tempo(player: AudioSynthPlayer) -> void:
	var bpm := SynthTransport.player_tempo(get_tempo()) # 0 with no cue
	if bpm > 0.0 and not is_equal_approx(player.tempo, bpm):
		player.tempo = bpm

func _apply_one_shot_mix() -> void:
	_one_shots.drop_freed()
	for name: String in _one_shots.players:
		var player: AudioSynthPlayer = _one_shots.players[name]
		player.volume_db = _player_db(name)
		_apply_bus(name, player, one_shot_bus if one_shot_bus != &"" else bus)

# Retries held events until they are all sent (true) or the deadline passes (false). The mixer
# makes room by taking events off the queue; events still waiting for their frame do not move.
func _send_held(deadline_msec: int) -> bool:
	while true:
		var held := 0
		for deck: CueDeck in _decks():
			deck.sink.flush()
			held += deck.sink.get_held_count()
		if held == 0:
			return true
		if Time.get_ticks_msec() >= deadline_msec:
			return false
		OS.delay_usec(1000)
	return false

## Sends what was held back, then schedules everything up to the lookahead horizon, or
## `at_least_sec` ahead if that is further, for every cue there is.
func _pump(at_least_sec: float = 0.0) -> void:
	_deck.pump(at_least_sec)
	for old: CueDeck in _old:
		old.pump(at_least_sec)
		old.announce.clear()
	if _next != null:
		_place_next(at_least_sec)
		if _next_committed:
			_next.pump(at_least_sec)
	_upcoming_void = _upcoming_void or _deck.changed
	_deck.changed = false
	_one_shots.follow_tempo(transport)

# Whether the boundary of a waiting change has been heard.
func _boundary_heard() -> bool:
	if _next == null or not _next_committed or not can_process():
		return false
	var heard := _music.advance(transport, calibration_offset_ms)
	return transport.cycle_to_frame(heard) >= transport.cycle_to_frame(_next_at)

func _process(delta: float) -> void:
	if not _track_fades.is_empty():
		_step_fades(delta)
	# What stop() told at once counts for this frame: the next telling waits one.
	var told := _told_by_stop
	_told_by_stop = false
	if _tape_tell:
		_tape_tell = false
		tape_stopped.emit()
		return
	if not _playing or not is_instance_valid(transport): # other code may have freed the children
		if not _playing and _upcoming_void and not told:
			_tell_upcoming()
		return
	_pump()
	_heard()
	# Nothing of this node may be touched after a signal without checking: a handler may free it.
	var run := _run
	var music := _music
	music.dispatch(self)
	if not is_instance_valid(self) or _run != run:
		return
	if _boundary_heard():
		_hand_over()
	if _tell_change != null:
		var to := _tell_change
		_tell_change = null
		cue_changed.emit(to)
		if not is_instance_valid(self) or _run != run:
			return
		_heard()
		music.dispatch(self)
		if not is_instance_valid(self) or _run != run:
			return
	for i in range(_old.size() - 1, -1, -1):
		if _old[i].is_over():
			_free_deck(_old[i])
			_old.remove_at(i)
	if _upcoming_void and not told:
		_tell_upcoming()
		if not is_instance_valid(self) or _run != run:
			return
	if _tape_end >= 0 and transport.now_frame() >= _tape_end:
		stop()
		tape_stopped.emit()

func _get_property_list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _loaded:
		return out
	out.append({"name": "state", "type": TYPE_STRING, "usage": PROPERTY_USAGE_EDITOR,
			"hint": PROPERTY_HINT_ENUM, "hint_string": ",".join(get_state_names())})
	for name: String in get_param_names():
		var limits := get_param_range(name)
		out.append({"name": "params/" + name, "type": TYPE_FLOAT, "usage": PROPERTY_USAGE_EDITOR,
				"hint": PROPERTY_HINT_RANGE, "hint_string": "%f,%f,0.001" % [limits.x, limits.y]})
	return out

# The declared param behind "params/<name>", or "" when there is none.
func _param_of(property: StringName) -> String:
	var path := String(property)
	if not _loaded or not path.begins_with("params/"):
		return ""
	var name := path.trim_prefix("params/")
	return name if (conductor.compiled["params"] as Dictionary).has(name) else ""

func _get(property: StringName) -> Variant:
	if property == &"state":
		return _state_preset if not _playing and _state_preset != "" else get_state()
	var name := _param_of(property)
	if name == "":
		return null
	if not _playing and _param_presets.has(name):
		return _param_presets[name]
	return get_param(name)

func _set(property: StringName, value: Variant) -> bool:
	if property == &"state":
		if not (value is String or value is StringName):
			return false
		_write_state(String(value))
		return true
	var name := _param_of(property)
	if name == "" or not (value is float or value is int):
		return false
	if _playing:
		_change_param(name, float(value))
	else:
		var limits := get_param_range(name)
		_param_presets[name] = clampf(float(value), limits.x, limits.y)
	return true

# With nothing loaded there is nothing to drive, and "" is what "state" reads while stopped.
func _write_state(name: String) -> void:
	if not _loaded or name == "":
		return
	if not (conductor.compiled["states"] as Dictionary).has(name):
		push_warning("CuePlayer: unknown state '%s'" % name)
	elif not _playing:
		_state_preset = name
	elif name != conductor.get_pending_state() or conductor.is_pending_by_rule():
		# An animation may write the same value every frame: asking again for the pending state
		# would move its switch point each time.
		_request_state(name)

## Godot would pause the child players one at a time, and a mix step falling in between leaves
## their clocks a block apart for good. A parent is notified before its children, so pausing all
## of them here under one lock keeps them equal; the children's own pause is then a no-op.
## The transport needs no shift: its clock is the mixed frame count, which stops with the players.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		_set_players_paused(true)
	elif what == NOTIFICATION_UNPAUSED:
		_set_players_paused(false)

func _set_players_paused(paused: bool) -> void:
	_music.forget_mix()
	var all := _live(players.values() + _one_shots.players.values() + [_clock_player])
	for deck: CueDeck in _other_decks():
		all.append_array(deck.all_players())
	if all.is_empty():
		return
	AudioServer.lock()
	_pause_locked(all, paused)
	if not paused and _next != null:
		_measure_next_locked()
	AudioServer.unlock()

# The clocks stand still. A cue whose players were made under a paused tree may have mixed the
# block that fades a pause in, so its distance to the old clock is taken again.
func _measure_next_locked() -> void:
	var offset := _next.transport.now_frame() - transport.now_frame()
	_next.transport.origin_frame += offset - _next.offset
	_next.sink.origin_frame = _next.transport.origin_frame
	_next.offset = offset

func _pause_locked(all: Array, paused: bool) -> void:
	for player: AudioSynthPlayer in all:
		player.stream_paused = paused

func _ready() -> void:
	SynthLive.attach()
	if autoplay and (cue != null or cue_path != ""):
		var ds := load_assigned()
		if _loaded:
			play()
		elif not ds.is_empty():
			push_warning(String(ds[0]["message"]))

func _exit_tree() -> void:
	_halt()

# Removes the nodes of the loaded cue and of the ones that fade or wait. Other children are the user's.
func _unload() -> void:
	var was_playing := _playing
	var own: Array[Node] = []
	for deck: CueDeck in _decks():
		own.append_array(deck.nodes())
	_halt()
	for child: Node in own:
		if not is_instance_valid(child) or child.get_parent() != self:
			continue
		var in_tree := child.is_inside_tree()
		remove_child(child)
		if in_tree:
			child.queue_free()
		elif not child.is_queued_for_deletion():
			child.free()
	var empty := CueDeck.new()
	empty.players = _deck.players
	empty.players.clear()
	empty.pairs = _deck.pairs
	empty.pairs.clear()
	_deck = empty
	_loaded = false
	_playing = false
	_state_preset = ""
	_param_presets.clear()
	# Told on the next frame: a handler must not run in the middle of a load.
	_upcoming_void = was_playing
	notify_property_list_changed()

## The audio server deletes a stopped playback on its next mix step, and nothing
## after that: a playback still in its list when the process quits is a
## GDExtension object that outlives this library, and the engine's leak cleanup
## then deletes it through unloaded code. Wait (bounded) for the mix step that
## reaps the playbacks the transport just stopped.
func _wait_for_reaped_playbacks() -> void:
	var before := _mixed_frames()
	var deadline := Time.get_ticks_msec() + 250
	while Time.get_ticks_msec() < deadline:
		if _mixed_after(before):
			# The reaping is the tail of the mix step that just advanced the clocks.
			OS.delay_usec(2000)
			return
		OS.delay_usec(500)

func _mixed_frames() -> Array[int]:
	var out: Array[int] = []
	for p: AudioSynthPlayer in _playback_owners():
		out.append(p.get_mixed_frames())
	return out

# The players whose playbacks a stop() ends.
func _playback_owners() -> Array:
	var out: Array = []
	for deck: CueDeck in _decks():
		if is_instance_valid(deck.transport):
			out.append_array(deck.transport.players)
	out.append_array(_one_shots.players.values())
	return _live(out)

func _mixed_after(p_frames: Array[int]) -> bool:
	var owners := _playback_owners()
	for i in p_frames.size():
		if (owners[i] as AudioSynthPlayer).get_mixed_frames() > p_frames[i]:
			return true
	return p_frames.is_empty()
