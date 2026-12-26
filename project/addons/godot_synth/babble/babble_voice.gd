class_name BabbleVoice
extends Node
## A character that babbles its dialogue: one short voiced sound per syllable,
## while the text appears.
##
## It does not try to be intelligible speech. A character whose tone is
## [constant BabbleCharacter.THROAT] speaks with the formant engine and its
## consonants sound different from one another. Add the node and call [method say];
## nothing else needs setting up. [method say_into] also reveals the text in a
## [RichTextLabel] or [Label] in step with the voice. A label belongs to the last
## voice that called say_into() on it: an earlier one goes on speaking, but leaves
## the label alone.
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
## [br][br]
## A voice that leaves the tree while speaking is cut off. If it is added again
## (as by reparenting), [signal finished] comes then, so that an
## [code]await[/code] does not hang. A voice that is freed, or stays outside the
## tree, emits nothing.

## A syllable is being heard. [param index] counts from 0 within the line, and
## [param char_from] up to (not including) [param char_to] are its characters in
## the string given to [method say] (for a translation key given to
## [method say_into]: the translation). Output latency is taken into account.
signal syllable(index: int, char_from: int, char_to: int)
## The line has been spoken to its end, or was cut off by the voice leaving the
## tree (see above). Not emitted when [method stop] or another [method say] cuts
## it off.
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
# The formant filter passes only a small part of the oscillator, so the voice is
# turned up by this much. Each note's velocity then aims it at _TARGET_RMS
# (measured after the volume), whatever its pitch and vowel.
const _MAKEUP_DB := 18.0
const _TARGET_RMS := 0.155
const _WAVES: Array[int] = [2, 3, 1, 6] # WaveHelper.WaveType per Tone, THROAT apart
# A throat is turned up by less, and inside its player, before a soft limit: its
# peaks grow as the voice gets lower, smaller or rougher, and the limit rounds
# the ones that would pass full scale. The formant engine holds every note at
# _THROAT_RMS (at velocity 1, the envelope's sustain included), whatever its
# pitch, vowel and size. A throat's pulses have high peaks, so it is aimed a
# little under that level (_THROAT_RMS is set above the measured 0.112).
# Consonants lower a line's level further.
const _THROAT_MAKEUP_DB := 9.0
const _THROAT_RMS := 0.14
const _THROAT_MOST := 0.72 # velocity
# Taken off a throat's volume: the soft limit reaches full scale for huge peaks.
const _THROAT_CEILING_DB := -0.1
# The expression slots that shape a throat's consonants, on one note. Not slot
# 0: that is the articulation, which a voice keeps from note to note.
const _CLOSE := 1
const _HISS := 2
const _NOSE := 3
# Most expression events of one syllable.
const _SHAPES := 6
# The player moves a note's expression in steps of this many frames of its own
# clock: a throat's notes start on one, so that a line is the same every time.
const _GRID := 16
# How much each onset (none, soft, hard, noisy) changes the loudness.
const _ONSET_STRENGTH: Array[float] = [1.0, 0.85, 1.12, 1.0]
const _SCALE: Array[int] = [0, 2, 4, 7, 9] # pentatonic, in semitones
# The pitches that can be made equally loud. A line that would leave them is
# moved as a whole.
const _MIN_NOTE := 30.0
const _MAX_NOTE := 81.0
# Label metadata: the voice that called say_into() on it last.
const _OWNER := &"_babble_voice"

## Who is talking. [code]null[/code] is [method BabbleCharacter.adult]. A change
## takes effect with the next line.
@export var character: BabbleCharacter
## Volume in dB, on top of the character's. A change applies at once.
@export_range(-60.0, 0.0, 0.1, "suffix:dB") var volume_db: float = 0.0:
	set(value):
		volume_db = BabbleCharacter.finite(value, 0.0, -60.0, 0.0)
		_apply_volume()
## Multiplies the character's speed. A change applies to the syllables not yet
## queued, at most [constant LOOKAHEAD] seconds later.
@export_range(0.25, 4.0, 0.01) var speed_scale: float = 1.0:
	set(value):
		speed_scale = BabbleCharacter.finite(value, 1.0, 0.25, 4.0)
## The audio bus the voice plays on. A change applies with the next line.
@export var bus: StringName = &"Master"
## Treat BBCode tags in the text as [RichTextLabel] does: they make no sound.
## [method say_into] sets this from the label.
@export var skip_bbcode: bool = false

static var _warned: bool = false

var _players: Array[Node] = []
# Per player: "used" (notes queued since it was last clean), "first" (frame of
# the earliest of them), "gain" (the one its output stage was last sent), "fade_end" (frame at which a fade-out is over, or -1),
# "sound" (what its configuration was built for), "volume" (its line's character).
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
var _noise_seed: int = 0 # of the line: a throat's noise is the same every time
var _latency: float = 0.0
var _label: Control
var _cut: int = -1 # _line when leaving the tree cut the line off


## Speaks [param text], replacing whatever was being said.
func say(text: String) -> void:
	_release_label()
	_start(text, skip_bbcode)


## Speaks [param text] and reveals it in [param label], a [RichTextLabel] or a
## [Label], syllable by syllable. The rest shows when the line ends or stops. If
## [param text] is a translation key, the translation the label shows is spoken.
func say_into(label: Control, text: String) -> void:
	if not (label is RichTextLabel or label is Label):
		push_warning("BabbleVoice: say_into() needs a RichTextLabel or a Label.")
		say(text)
		return
	_release_label()
	var bbcode: bool = label is RichTextLabel and (label as RichTextLabel).bbcode_enabled
	label.set(&"text", text)
	label.set(&"visible_characters", 0)
	label.set_meta(_OWNER, get_instance_id())
	_label = label
	var spoken := label.atr(text)
	_start(spoken, bbcode)
	if bbcode:
		TextScript.place_in_label(_syllables, spoken, (label as RichTextLabel).get_parsed_text())
	if not _speaking:
		_release_label()


## Stops talking, with a fade too short to hear as one.
func stop() -> void:
	_release_label()
	_cut = -1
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
	_voice = (character if character != null else BabbleCharacter.adult()).sanitized()
	_syllables = TextScript.parse(text, bbcode)
	_rng.seed = (text.hash() << 24) ^ _voice.voice_seed
	_compose()
	_noise_seed = (text.hash() << 8) ^ _voice.voice_seed
	_next = 0
	_next_frame = -1
	_end_frame = -1
	_speaking = true
	_line += 1
	_latency = AudioServer.get_output_latency()


# Gives every syllable its pitch above the base: a walk on the scale, often the
# same note or one step on, now and then a leap, drawn to the middle. The ends of
# sentences hold the walk and add their own steps, and it goes on from there.
# Drawn now, so that the melody does not depend on frame timing.
func _compose() -> void:
	var reach := _voice.pitch_variation + 1.0 if _voice.pitch_variation > 0.0 else 0.0
	var low := 0
	var high := 0
	while -_semitones(low - 1) <= reach:
		low -= 1
	while _semitones(high + 1) <= reach:
		high += 1
	var degree := 0
	var lowest := 0
	var highest := 0
	var before := 0 # the tone steps of the syllable before, and its pause
	var pause := 0.0
	var sung := 0 # the degree of the syllable before
	for s: Dictionary in _syllables:
		if before != 0 and (s["tone"] == 0 or pause >= TextScript.PAUSE_STOP):
			degree = clampi(degree + before, low, high)
		before = s["tone"]
		pause = s["pause"]
		if s["tone"] == 0:
			var chance := _rng.randf()
			var step := 0 if chance < 0.35 else (2 if chance > 0.9 else 1)
			if _rng.randf() < 0.5 + float(degree) / (high - low + 1):
				step = -step
			if degree + step < low or degree + step > high:
				step = -step
			degree = clampi(degree + step, low, high)
		# At most three scale steps from the note before, also between sentences.
		sung = clampi(degree + s["tone"], sung - 3, sung + 3)
		s["semitones"] = _semitones(sung)
		lowest = mini(lowest, s["semitones"])
		highest = maxi(highest, s["semitones"])
	_voice.base_pitch = clampf(_voice.base_pitch, _MIN_NOTE - lowest, _MAX_NOTE - highest)


static func _semitones(degree: int) -> int:
	return 12 * floori(degree / 5.0) + _SCALE[posmod(degree, 5)]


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
	if _next_frame < 0:
		_prepare_player()
	_queue_ahead()
	_report_heard()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_ENTER_TREE:
			if _cut == _line:
				_finish_cut.call_deferred()
		NOTIFICATION_EXIT_TREE:
			_release_label()
			if _speaking:
				_end_line()
				_cut = _line
			# The players' streams stop with the tree: restart them before using them.
			for state: Dictionary in _states:
				state["used"] = true
				state["fade_end"] = -1
		NOTIFICATION_PREDELETE:
			_release_label() # also for a voice that never entered the tree


func _finish_cut() -> void:
	if _cut == _line: # no other line since
		_cut = -1
		finished.emit()


static func _has_library() -> bool:
	if ClassDB.class_exists(&"AudioSynthPlayer") and ClassDB.class_exists(&"FormantFilter") \
			and ClassDB.class_exists(&"SynthFormantConfiguration"):
		return true
	if not _warned:
		_warned = true
		push_warning("BabbleVoice: the Godot Synth native library is not loaded, so characters stay silent.")
	return false


# Makes the current player ready for the line that is starting.
func _prepare_player() -> void:
	while _players.size() < 2:
		var added: Node = ClassDB.instantiate(&"AudioSynthPlayer")
		added.set(&"polyphony", POLYPHONY)
		add_child(added, false, Node.INTERNAL_MODE_BACK)
		_players.append(added)
		_states.append({"used": false, "first": 0, "fade_end": -1, "sound": [], "volume": 0.0, "gain": 1.0})
	if _states[_current]["used"]:
		_reset_player(_current)
	var player := _players[_current]
	var sound: Array = [_voice.tone, _voice.brightness, _voice.breathiness]
	var throat := _voice.tone == BabbleCharacter.Tone.THROAT
	if throat:
		sound.append_array([_voice.size, _voice.tension, _voice.growl])
	if _states[_current]["sound"] != sound:
		player.set(&"configuration", _make_configuration(_voice))
		_states[_current]["sound"] = sound
	player.set(&"bus", bus)
	# A throat's makeup is a gain ahead of its soft limit, so that no volume (none
	# is above 0 dB) takes the player past full scale.
	var gain := db_to_linear(_THROAT_MAKEUP_DB) if throat else 1.0
	if _states[_current]["gain"] != gain:
		player.call(&"schedule_gain_ramp", gain, player.call(&"get_mixed_frames"), 0)
		_states[_current]["gain"] = gain
	# _apply_volume() adds _MAKEUP_DB to this.
	_states[_current]["volume"] = _voice.volume_db + (_THROAT_CEILING_DB - _MAKEUP_DB if throat else 0.0)
	_apply_volume()


static func _make_configuration(voice: BabbleCharacter) -> Resource:
	if voice.tone == BabbleCharacter.Tone.THROAT:
		return _make_throat(voice)
	var envelope := _new(&"ADSR", {"attack": 0.008, "decay": 0.06, "sustain_level": 0.7, "release": _RELEASE})
	var chain := _new(&"EffectChain")
	chain.call(&"add_effect", _new(&"FormantFilter"))
	chain.call(&"add_effect", _new(&"LowPassFilter", {"cutoff_base_value": _cutoff(voice)}))
	# mod_type 2 is absolute: the envelope is the amplitude.
	var amplitude := _new(&"ModulatedParameter", {"mod_min": 0.0, "mod_max": 1.0, "source": envelope, "mod_amount": 1.0, "mod_type": 2})
	return _new(&"VASynthConfiguration", {
		"waveform_modulation": _parameter(_waveform(voice)), "amplitude_modulation": amplitude,
		"pitch_modulation": _parameter(0.0, -24.0, 24.0),
		"pulse_width_modulation": _parameter(0.2 if voice.tone == BabbleCharacter.Tone.NASAL else 0.5),
		"bottom_waveform": _WAVES[voice.tone], "middle_waveform": _WAVES[voice.tone], "top_waveform": 7, # noise
		"effect_chain": chain,
	})


# The formant engine, its mouth, nose and hiss each moved by one expression
# slot of a note, so that a consonant does not touch the other voices.
static func _make_throat(voice: BabbleCharacter) -> Resource:
	var envelope := _new(&"ADSR", {"attack": 0.008, "decay": 0.06, "sustain_level": 0.7, "release": _RELEASE})
	var amplitude := _new(&"ModulatedParameter", {"mod_min": 0.0, "mod_max": 1.0, "source": envelope, "mod_amount": 1.0, "mod_type": 2})
	var chain := _new(&"EffectChain")
	chain.call(&"add_effect", _new(&"LowPassFilter", {"cutoff_base_value": 2500.0 * pow(8.0, voice.brightness)}))
	var shaped := func(slot: int, base: float, amount: float) -> Resource:
		return _new(&"ModulatedParameter", {"mod_min": 0.0, "mod_max": 1.0, "base_value": base, "mod_amount": amount,
				"source": _new(&"SynthExpressionModSource", {"slot": slot})})
	return _new(&"SynthFormantConfiguration", {
		"size": voice.size, "tension": voice.tension, "breath": voice.breathiness, "growl": voice.growl,
		"vibrato": 0.1, "amplitude_modulation": amplitude,
		"mouth_modulation": shaped.call(_CLOSE, 1.0, -1.0), "hiss_modulation": shaped.call(_HISS, 0.0, 1.0),
		"nasal_modulation": shaped.call(_NOSE, 0.0, 1.0),
		"effect_chain": chain,
		# The limit for the peaks, after the makeup gain.
		"soft_clip": true,
	})


# A new object of a class of the native library, which may be missing.
static func _new(type: StringName, properties: Dictionary = {}) -> Resource:
	var resource: Resource = ClassDB.instantiate(type)
	for property: String in properties:
		resource.set(property, properties[property])
	return resource


static func _parameter(base: float, low: float = 0.0, high: float = 1.0) -> Resource:
	return _new(&"ModulatedParameter", {"mod_min": low, "mod_max": high, "base_value": base})


static func _cutoff(voice: BabbleCharacter) -> float:
	return 1200.0 * pow(10.0, voice.brightness)


# Waveform position: 0.5 is the tone alone, 1 noise alone.
static func _waveform(voice: BabbleCharacter) -> float:
	return 0.5 + 0.3 * voice.breathiness


func _apply_volume() -> void:
	# A line that is fading out keeps its own character's volume.
	for i in _players.size():
		_players[i].set(&"volume_db", volume_db + _states[i]["volume"] + _MAKEUP_DB)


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
		var throat := _voice.tone == BabbleCharacter.Tone.THROAT
		var on := _next_frame
		if throat:
			on = (on + _GRID - 1) / _GRID * _GRID
		var off := on + roundi((period - gap) * rate)
		var pitch: float = _voice.base_pitch + s["semitones"]
		var note := clampi(roundi(pitch), 0, 127)
		var onset: int = s["onset"]
		var expected: float
		if throat:
			# Breath is quieter than voice in the formant engine.
			var air := sin(0.5 * PI * _voice.breathiness)
			expected = _THROAT_RMS * sqrt(1.0 - 0.64 * air * air)
		else:
			expected = LevelScript.rms(440.0 * pow(2.0, (pitch - 69.0) / 12.0), s["vowel"], _voice.tone,
					_cutoff(_voice), rate) * (1.0 - 0.6 * _voice.breathiness)
		var velocity := clampf(s["stress"] * _ONSET_STRENGTH[onset] * _TARGET_RMS
				/ maxf(expected * db_to_linear(_THROAT_MAKEUP_DB if throat else _MAKEUP_DB), 0.001),
				0.02, _THROAT_MOST if throat else 1.0)
		var noisy := onset == TextScript.Onset.NOISY and not throat
		# A control stays on its voice, so every note sends all of them.
		var controls := {"pitch": pitch - note}
		if throat:
			controls["vowel"] = s["vowel"]
			controls["hiss_tone"] = s["hiss_tone"]
			controls["seed"] = 1 + posmod(hash([_noise_seed, _next]), 16777213)
		else:
			controls["waveform"] = BabbleCharacter.HISS_WAVEFORM if noisy else _waveform(_voice)
			controls["fx0.vowel_position"] = s["vowel"]
		# Room for the note and for what shapes its consonant or follows a noisy
		# onset. Without it the next frame tries again.
		if player.get_free_event_slots() < 3 + controls.size() + (_SHAPES if throat else 0) + POLYPHONY:
			return
		var context: RefCounted = player.schedule_note(note, velocity, on, off, controls)
		if context == null:
			return
		if noisy:
			player.schedule_parameter("waveform", _waveform(_voice), on + roundi(BabbleCharacter.HISS_SECONDS * rate))
		if throat:
			_shape(player, context, s, on, off, rate)
		s.merge({"index": _next, "on": on, "off": off, "velocity": velocity, "pitch": pitch}, true)
		if not _states[_current]["used"]:
			_states[_current]["used"] = true
			_states[_current]["first"] = on
		_queued.append(s)
		# Pauses shrink and grow with the speed, 7 syllables a second being normal.
		_next_frame = off + roundi((gap + s["pause"] * 7.0 / pace) * rate)
		_end_frame = off + roundi(_RELEASE * rate)
		_next += 1


# The consonant at the start of a throat's note: the mouth, nose and hiss are
# put where it is made, held, and let go. It takes less than the whole note, at
# any speed.
func _shape(player: Node, context: RefCounted, s: Dictionary, on: int, off: int, rate: float) -> void:
	var seconds := (off - on) / rate
	var voiced: bool = s["voiced"]
	# Holds a slot at `value` for `hold` seconds, then brings it to 0 in `release`.
	var shape := func(slot: int, value: float, hold: float, release: float) -> void:
		var let_go := on + roundi(hold * rate)
		player.schedule_note_expression(context, slot, value, on)
		player.schedule_note_expression(context, slot, 0.0, let_go, roundi(release * rate))
	match s["consonant"]:
		TextScript.Consonant.HUM:
			var hold := minf(0.065, 0.35 * seconds)
			shape.call(_CLOSE, 1.0, hold, 0.012)
			shape.call(_NOSE, 1.0, hold, 0.02)
		TextScript.Consonant.GLIDE:
			shape.call(_CLOSE, 0.55, minf(0.015, 0.15 * seconds), minf(0.07, 0.35 * seconds))
		TextScript.Consonant.POP:
			var hold := minf(0.035, 0.3 * seconds)
			shape.call(_CLOSE, 1.0, hold, 0.008)
			if not voiced:
				var burst := on + roundi(hold * rate)
				player.schedule_note_expression(context, _HISS, 0.4, burst)
				player.schedule_note_expression(context, _HISS, 0.0, burst + 1, roundi(minf(0.03, 0.25 * seconds) * rate))
		TextScript.Consonant.HISS:
			var hold := minf(0.07, 0.35 * seconds)
			shape.call(_CLOSE, 0.75 if voiced else 1.0, hold, 0.012)
			shape.call(_HISS, 0.35 if voiced else 0.6, hold, 0.012)


# Emits the signals of the syllables that have reached the speakers.
func _report_heard() -> void:
	var player := _players[_current]
	var rate := AudioServer.get_mix_rate()
	var lag := _latency - clampf(AudioServer.get_time_since_last_mix(), 0.0, _latency)
	var heard: int = player.get_mixed_frames() - roundi(lag * rate)
	var line := _line
	while not _queued.is_empty() and _queued[0]["on"] <= heard:
		var q: Dictionary = _queued.pop_front()
		if _owns_label():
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
	# Outside the tree the players cannot play: the next line restarts them.
	if not is_inside_tree() or _players.is_empty() or not _states[_current]["used"]:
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
	_states[i]["gain"] = 1.0
	_states[i]["used"] = false
	_states[i]["fade_end"] = -1


func _owns_label() -> bool:
	return is_instance_valid(_label) and _label.get_meta(_OWNER, 0) == get_instance_id()


func _release_label() -> void:
	if _owns_label():
		_label.set(&"visible_characters", -1)
		_label.remove_meta(_OWNER)
	_label = null
