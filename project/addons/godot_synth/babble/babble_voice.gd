class_name BabbleVoice
extends Node
## A character that babbles its dialogue: one short voiced sound per syllable,
## while the text appears.
##
## It does not try to be intelligible speech. Add the node and call [method say];
## nothing else needs setting up. [method say_into] also reveals the text in a
## [RichTextLabel] or [Label] in step with the voice.
## [codeblock]
## var voice := BabbleVoice.new()
## voice.character = BabbleCharacter.child()
## add_child(voice)
## voice.say_into($RichTextLabel, "Hello there! Ready?")
## await voice.finished
## [/codeblock]
## Notes are queued on the audio clock a short way ahead, so a slow game frame
## does not make the voice stutter; a frame longer than that makes it pause.
## Pausing the [SceneTree] pauses the voice and its signals together (give the
## node [constant Node.PROCESS_MODE_ALWAYS] to talk in a pause menu). Each voice
## plays on two [AudioSynthPlayer] children of its own, without position.
## Without the native library the node warns once and stays silent: nothing is
## revealed step by step, and [signal finished] comes at once.

## A syllable is being heard. [param index] counts from 0 within the line, and
## [param char_from] up to (not including) [param char_to] are its characters in
## the string given to [method say]. Output latency is taken into account.
signal syllable(index: int, char_from: int, char_to: int)
## The line has been spoken to its end. Not emitted when [method stop] or another
## [method say] cuts it off.
signal finished

const TextScript = preload("res://addons/godot_synth/babble/babble_text.gd")
const LevelScript = preload("res://addons/godot_synth/babble/babble_level.gd")

## How far ahead of the audio clock notes are queued, in seconds.
const LOOKAHEAD := 0.5
## The delay before the first note of a line, in seconds.
const LEAD := 0.06
## Most syllables queued and not yet heard. Below the voice count, so that no
## queued note takes another's voice.
const MAX_QUEUED := 10
const POLYPHONY := 16
## Fastest babble, in syllables per second.
const MAX_SPEED := 14.0
## Length of the fade that stops a line, in seconds.
const FADE := 0.015

const _RELEASE := 0.025
const _NOISE_ONSET := 0.022
# The formant filter passes only a small part of the oscillator, so the voice is
# turned up by this much. Each note's velocity then aims it at _TARGET_RMS
# (measured after the volume), whatever its pitch and vowel.
const _MAKEUP_DB := 18.0
const _TARGET_RMS := 0.165
const _WAVES: Array[int] = [2, 3, 1, 6] # WaveHelper.WaveType per Tone
const _NOISE_WAVE := 7

## Who is talking. [code]null[/code] is [method BabbleCharacter.adult]. A change
## takes effect with the next line.
@export var character: BabbleCharacter
## Volume in dB, on top of the character's. A change applies at once.
@export_range(-60.0, 12.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = value
		_apply_volume()
## Multiplies the character's speed. A change applies to the syllables not yet
## queued, at most [constant LOOKAHEAD] seconds later.
@export_range(0.25, 4.0, 0.01) var speed_scale: float = 1.0
## The audio bus the voice plays on. A change applies with the next line.
@export var bus: StringName = &"Master"
## Treat BBCode tags in the text as [RichTextLabel] does: they make no sound.
## [method say_into] sets this from the label.
@export var skip_bbcode: bool = false

static var _warned: bool = false

var _players: Array[Node] = []
# Per player: "used" (notes queued since it was last clean), "first" (frame of
# the earliest of them), "fade_end" (frame at which a fade-out is over, or -1).
var _states: Array[Dictionary] = []
var _current: int = 0

var _speaking: bool = false
var _line: int = 0 # changes whenever a line starts or ends
var _syllables: Array[Dictionary] = []
var _next: int = 0 # first syllable not yet queued
var _next_frame: int = -1
var _end_frame: int = 0
var _queued: Array[Dictionary] = [] # queued and not yet heard
var _voice: BabbleCharacter # the running line's copy of the character
var _rng := RandomNumberGenerator.new()
var _latency: float = 0.0
var _label: Control


## Speaks [param text], replacing whatever was being said.
func say(text: String) -> void:
	_release_label()
	_start(text, skip_bbcode)


## Speaks [param text] and reveals it in [param label], a [RichTextLabel] or a
## [Label], syllable by syllable. The rest shows when the line ends or stops.
func say_into(label: Control, text: String) -> void:
	if not (label is RichTextLabel or label is Label):
		push_warning("BabbleVoice: say_into() needs a RichTextLabel or a Label.")
		say(text)
		return
	_release_label()
	var bbcode: bool = label is RichTextLabel and (label as RichTextLabel).bbcode_enabled
	label.set(&"text", text)
	label.set(&"visible_characters", 0)
	_label = label
	_start(text, bbcode)
	if bbcode:
		TextScript.place_in_label(_syllables, text, (label as RichTextLabel).get_parsed_text())
	if not _speaking:
		_release_label()


## Stops talking, with a fade too short to hear as one.
func stop() -> void:
	_release_label()
	if not _speaking:
		return
	_end_line()
	_retire()


## Whether a line is being spoken (or waits for the tree to be unpaused).
func is_speaking() -> bool:
	return _speaking


func _start(text: String, bbcode: bool) -> void:
	if _speaking:
		_end_line()
		_retire()
	if not _has_library():
		_release_label()
		finished.emit.call_deferred()
		return
	_voice = (character if character != null else BabbleCharacter.adult()).duplicate()
	_syllables = TextScript.parse(text, bbcode)
	_rng.seed = (text.hash() << 24) ^ _voice.voice_seed
	for s: Dictionary in _syllables:
		# Drawn now, so that the melody does not depend on frame timing.
		s["jitter"] = _rng.randf_range(-1.0, 1.0)
	_next = 0
	_next_frame = -1
	_end_frame = -1
	_speaking = true
	_line += 1
	_latency = AudioServer.get_output_latency()


func _end_line() -> void:
	_speaking = false
	_line += 1
	_queued.clear()
	_syllables = []


func _process(_delta: float) -> void:
	for i in _players.size():
		if _states[i]["fade_end"] >= 0 and _players[i].get_mixed_frames() >= _states[i]["fade_end"]:
			_reset_player(i)
	if not _speaking:
		return
	if _players.is_empty():
		_make_players()
	if _next_frame < 0:
		_prepare_player()
	_queue_ahead()
	_report_heard()


func _notification(what: int) -> void:
	if what == NOTIFICATION_EXIT_TREE:
		_release_label()
		if _speaking:
			_end_line()
		# The players' streams stop with the tree: restart them before using them.
		for state: Dictionary in _states:
			state["used"] = true
			state["fade_end"] = -1


static func _has_library() -> bool:
	if ClassDB.class_exists(&"AudioSynthPlayer") and ClassDB.class_exists(&"FormantFilter"):
		return true
	if not _warned:
		_warned = true
		push_warning("BabbleVoice: the Godot Synth native library is not loaded, so characters stay silent.")
	return false


func _make_players() -> void:
	for i in 2:
		var player: Node = ClassDB.instantiate(&"AudioSynthPlayer")
		player.set(&"polyphony", POLYPHONY)
		add_child(player, false, Node.INTERNAL_MODE_BACK)
		_players.append(player)
		_states.append({"used": false, "first": 0, "fade_end": -1, "sound": []})


# Makes the current player ready for the line that is starting.
func _prepare_player() -> void:
	if _states[_current]["used"]:
		_reset_player(_current)
	var player := _players[_current]
	var sound: Array = [_voice.tone, _voice.brightness, _voice.breathiness]
	if _states[_current]["sound"] != sound:
		player.set(&"configuration", _make_configuration(_voice))
		_states[_current]["sound"] = sound
	player.set(&"bus", bus)
	_apply_volume()


func _make_configuration(voice: BabbleCharacter) -> Resource:
	var envelope: Resource = ClassDB.instantiate(&"ADSR")
	envelope.set(&"attack", 0.008)
	envelope.set(&"decay", 0.06)
	envelope.set(&"sustain_level", 0.7)
	envelope.set(&"release", _RELEASE)
	var amplitude := _parameter(0.0, 0.0, 1.0)
	amplitude.set(&"source", envelope)
	amplitude.set(&"mod_amount", 1.0)
	amplitude.set(&"mod_type", 2) # absolute
	var formant: Resource = ClassDB.instantiate(&"FormantFilter")
	var lowpass: Resource = ClassDB.instantiate(&"LowPassFilter")
	lowpass.set(&"cutoff_base_value", _cutoff(voice))
	var chain: Resource = ClassDB.instantiate(&"EffectChain")
	chain.call(&"add_effect", formant)
	chain.call(&"add_effect", lowpass)
	var config: Resource = ClassDB.instantiate(&"VASynthConfiguration")
	config.set(&"waveform_modulation", _parameter(_waveform(voice), 0.0, 1.0))
	config.set(&"amplitude_modulation", amplitude)
	config.set(&"pitch_modulation", _parameter(0.0, -24.0, 24.0))
	config.set(&"pulse_width_modulation", _parameter(0.2 if voice.tone == BabbleCharacter.Tone.NASAL else 0.5, 0.0, 1.0))
	config.set(&"bottom_waveform", _WAVES[voice.tone])
	config.set(&"middle_waveform", _WAVES[voice.tone])
	config.set(&"top_waveform", _NOISE_WAVE)
	config.set(&"effect_chain", chain)
	return config


static func _parameter(base: float, low: float, high: float) -> Resource:
	var p: Resource = ClassDB.instantiate(&"ModulatedParameter")
	p.set(&"mod_min", low)
	p.set(&"mod_max", high)
	p.set(&"base_value", base)
	return p


static func _cutoff(voice: BabbleCharacter) -> float:
	return 1200.0 * pow(10.0, clampf(voice.brightness, 0.0, 1.0))


# Waveform position: 0.5 is the tone alone, 1 noise alone.
static func _waveform(voice: BabbleCharacter) -> float:
	return 0.5 + 0.3 * clampf(voice.breathiness, 0.0, 1.0)


func _apply_volume() -> void:
	if _voice == null:
		return
	for player in _players:
		player.set(&"volume_db", volume_db + _voice.volume_db + _MAKEUP_DB)


# Queues the syllables that fall within the window.
func _queue_ahead() -> void:
	var player := _players[_current]
	var rate := AudioServer.get_mix_rate()
	var now: int = player.get_mixed_frames()
	if _next >= _syllables.size():
		if _end_frame < 0: # a line with nothing to say
			_end_frame = now + roundi(LEAD * rate)
		return
	# At the start, or after a frame so long that the queue ran dry: go on from here.
	if _next_frame < now + roundi(0.02 * rate):
		_next_frame = now + roundi(LEAD * rate)
	while _next < _syllables.size() and _queued.size() < MAX_QUEUED and _next_frame < now + roundi(LOOKAHEAD * rate):
		var s := _syllables[_next]
		var pace := clampf(_voice.speed * speed_scale, 0.5, MAX_SPEED)
		var period: float = s["length"] / pace
		# The gap leaves room for the release, also at the highest speed.
		var gap := maxf(0.18 * period, _RELEASE + 0.003)
		var on := _next_frame
		var off := on + roundi((period - gap) * rate)
		if not _queue_note(player, s, on, off, rate):
			return # no room in the event queue: the next frame tries again
		if not _states[_current]["used"]:
			_states[_current]["used"] = true
			_states[_current]["first"] = on
		_queued.append({"index": _next, "on": on, "off": off, "note": s["note"], "from": s["from"],
				"to": s["to"], "shown": s["shown"]})
		# Pauses shrink and grow with the speed, 7 syllables a second being normal.
		_next_frame = off + roundi((gap + s["pause"] * 7.0 / pace) * rate)
		_end_frame = off + roundi(_RELEASE * rate)
		_next += 1


func _queue_note(player: Node, s: Dictionary, on: int, off: int, rate: float) -> bool:
	var pitch: float = _voice.base_pitch + s["tone"] + s["jitter"] * _voice.pitch_variation
	var note := clampi(roundi(pitch), 0, 127)
	var onset: int = s["onset"]
	var strength: float = s["stress"]
	if onset == TextScript.Onset.SOFT:
		strength *= 0.85
	elif onset == TextScript.Onset.HARD:
		strength *= 1.12
	var expected := LevelScript.rms(440.0 * pow(2.0, (pitch - 69.0) / 12.0), s["vowel"], _voice.tone,
			_cutoff(_voice), rate) * (1.0 - 0.6 * clampf(_voice.breathiness, 0.0, 1.0))
	var velocity := clampf(strength * _TARGET_RMS / maxf(expected * db_to_linear(_MAKEUP_DB), 0.001), 0.02, 1.0)
	var noisy := onset == TextScript.Onset.NOISY
	# A control stays on its voice, so every note sends all of them.
	var controls := {
		"pitch": pitch - note,
		"waveform": 0.9 if noisy else _waveform(_voice),
		"fx0.vowel_position": s["vowel"],
	}
	# Room for the note and for the parameter change after a noisy onset.
	if player.get_free_event_slots() < 3 + controls.size() + POLYPHONY:
		return false
	if player.schedule_note(note, velocity, on, off, controls) == null:
		return false
	s["note"] = {"note": note, "velocity": velocity, "controls": controls}
	if noisy:
		player.schedule_parameter("waveform", _waveform(_voice), on + roundi(_NOISE_ONSET * rate))
	return true


# Emits the signals of the syllables that have reached the speakers.
func _report_heard() -> void:
	var player := _players[_current]
	var rate := AudioServer.get_mix_rate()
	var lag := _latency - clampf(AudioServer.get_time_since_last_mix(), 0.0, _latency)
	var heard: int = player.get_mixed_frames() - roundi(lag * rate)
	var line := _line
	while not _queued.is_empty() and _queued[0]["on"] <= heard:
		var q: Dictionary = _queued.pop_front()
		if is_instance_valid(_label):
			_label.set(&"visible_characters", q["shown"])
		syllable.emit(q["index"], q["from"], q["to"])
		if line != _line:
			return # a handler stopped or replaced the line
	if _next >= _syllables.size() and _queued.is_empty() and _end_frame >= 0 and heard >= _end_frame:
		_end_line()
		# Everything queued has sounded: the player is clean again.
		_states[_current]["used"] = false
		_release_label()
		finished.emit()


# Silences the current player's line and moves to the other player.
func _retire() -> void:
	if _players.is_empty() or not _states[_current]["used"]:
		return
	var player := _players[_current]
	var rate := AudioServer.get_mix_rate()
	AudioServer.lock()
	var now: int = player.get_mixed_frames()
	if now < _states[_current]["first"]:
		_reset_player(_current) # nothing of it has sounded yet
		AudioServer.unlock()
		return
	player.schedule_gain_ramp(0.0, now, roundi(FADE * rate))
	_states[_current]["fade_end"] = now + roundi((FADE + 0.02) * rate)
	AudioServer.unlock()
	_current = 1 - _current
	if _states[_current]["used"]:
		_reset_player(_current)


# Drops everything a player holds and puts its gain back to 1.
func _reset_player(i: int) -> void:
	_players[i].restart_stream()
	_states[i]["used"] = false
	_states[i]["fade_end"] = -1


func _release_label() -> void:
	if is_instance_valid(_label):
		_label.set(&"visible_characters", -1)
	_label = null
