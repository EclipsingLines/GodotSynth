@tool
extends Node
# The one preview player behind every audition strip. The plugin owns it, so it
# is never part of the edited scene. It only reads the configuration it plays.
#
# Call mark_dirty() when something may have been edited. Base values reach the
# playing notes at once; any other change restarts the held or last note.

const Notes := preload("audition_notes.gd")
const Debounce := preload("audition_debounce.gd")
const Changes := preload("audition_changes.gd")
const Keys := preload("audition_keys.gd")
const MidiDevices := preload("../midi/synth_midi_devices.gd")
const Thumbnail := preload("../thumbnails/sound_thumbnail.gd")

# Held notes, toggles or the sound itself changed: strips redraw.
signal state_changed
# Something may have been edited: the Look views compare for themselves.
signal marked

const RESTART_DELAY := 0.3
const POLYPHONY := 16
const MIDI_PREFIX := "midi:"
# The longest a one-shot holds its note, for a very slow attack.
const MAX_GATE := 20.0

var base_note := Keys.DEFAULT_BASE_NOTE
var velocity := 0.8
var loop_enabled := false
var midi_enabled := false
var last_note := 60
# What the Look views remember across inspector rebuilds.
var view_memory := {}
# Seconds another version of the sound still plays, see play_other().
var _other_left := 0.0
# The last note of a sound that suggests none of its own.
var _own_note := last_note

var _config: SynthConfiguration
# Values by target name that the sound itself does not hold, such as "pan" or "decay.note":
# every note starts with them.
var _controls := {}
var _player := AudioSynthPlayer.new()
var _held := Notes.new()
var _restart := Debounce.new(RESTART_DELAY)
var _snapshot := {}
var _watched: Array = []
var _strips: Array[Node] = []
var _midi_open := false
var _midi_muted := false
var _once := {} # note -> seconds its key stays lit
var _loaded := false # The player holds the configuration and is running.
var _played := false # A note was played since the sound was chosen or stopped.
var _last_velocity := 0.8
var _dirty := false
var _loop_wait := 0.0


func _init() -> void:
	name = "SynthAuditionPlayer"
	process_mode = Node.PROCESS_MODE_ALWAYS
	_player.polyphony = POLYPHONY
	add_child(_player)


func _ready() -> void:
	# The node starts its stream when it enters the tree. Nothing plays yet.
	_player.stop()


func _exit_tree() -> void:
	set_midi_enabled(false)
	clear()
	view_memory.clear()


func get_configuration() -> SynthConfiguration:
	return _config


func get_player() -> AudioSynthPlayer:
	return _player


# Makes config the sound the keys play.
func activate(config: SynthConfiguration) -> void:
	if config == _config:
		return
	clear()
	_config = config
	# A preset file says which note shows it off.
	if config != null:
		last_note = Thumbnail.note_of(config) if _has_own_note(config) else _own_note
	_take_snapshot()
	state_changed.emit()


# Whether the sound says which note plays it: a preset file, or a drum kit, which
# is silent on other keys.
static func _has_own_note(config: SynthConfiguration) -> bool:
	return config.has_meta("synth_note") or config is SynthDrumKitConfiguration


# Stops everything and lets go of the sound.
func clear() -> void:
	stop_all()
	_unwatch()
	if _config != null and not _has_own_note(_config):
		_own_note = last_note
	_config = null
	_controls.clear()
	_snapshot = {}
	_dirty = false
	if _player.configuration != null:
		_player.configuration = null
		_player.stop()
	state_changed.emit()


# Moves a target of the sound, as a cue would: notes that sound and notes to come.
func set_control(target: String, value: float) -> void:
	if _config == null:
		return
	_controls[target] = value
	if _loaded and _player.has_parameter(target):
		_player.schedule_parameter(target, value, _player.get_mixed_frames())


# The value set_control() gave the target, or null.
func get_control(target: String) -> Variant:
	return _controls.get(target)


func _note_controls() -> Dictionary:
	var usable := {}
	for target: String in _controls:
		if _player.has_parameter(target):
			usable[target] = _controls[target]
	return usable


# A strip is a Node with a get_configuration() method.
func attach(strip: Node) -> void:
	if not _strips.has(strip):
		_strips.append(strip)
	activate(strip.get_configuration())


func detach(strip: Node) -> void:
	_strips.erase(strip)
	# Deferred: an inspector that rebuilds adds the same sound again right away.
	_drop_orphaned.call_deferred()


func _drop_orphaned() -> void:
	if _config == null:
		return
	for strip in _strips:
		if strip.get_configuration() == _config:
			return
	if _strips.is_empty():
		clear()
	else:
		activate(_strips.back().get_configuration())


# Silences and removes everything the strips and inputs made. For plugin removal.
func shutdown() -> void:
	set_midi_enabled(false)
	clear()
	for strip in _strips:
		strip.queue_free()
	_strips.clear()


func note_on(source: String, note: int, note_velocity: float) -> void:
	if _config == null or _held.has(source) or note < 0 or note > 127:
		return
	last_note = note
	_last_velocity = note_velocity
	_played = true
	_loop_wait = _loop_period()
	var voice: SynthNoteContext = null
	if _load():
		voice = _player.schedule_note(note, note_velocity, _player.get_mixed_frames(), -1, _note_controls())
	_held.press(source, note, note_velocity, voice)
	state_changed.emit()


func note_off(source: String) -> void:
	if not _held.has(source):
		return
	var voice: Variant = _held.release(source)
	# After a stop the voice is gone, and releasing it would restart the player.
	if voice != null and _loaded:
		(voice as SynthNoteContext).note_off_deferred()
	_loop_wait = _loop_period()
	state_changed.emit()


# Releases every held note whose source starts with prefix.
func release_sources(prefix: String) -> void:
	for source in _held.sources(prefix):
		note_off(source)


# Plays a note that releases by itself.
func play_once(note: int, note_velocity: float) -> void:
	if _config == null:
		return
	last_note = note
	_last_velocity = note_velocity
	_played = true
	var hold := gate_times(_config).x
	_loop_wait = _loop_period()
	if _load():
		var frame := _player.get_mixed_frames()
		var off := frame + int(hold * AudioServer.get_mix_rate())
		_player.schedule_note(note, note_velocity, frame, off, _note_controls())
		_once[note] = hold
	state_changed.emit()


# Plays one note of another version of the sound, without making it the sound of
# the strips: the next note, edit or Stop goes back to that.
func play_other(config: SynthConfiguration, note: int, note_velocity: float, hold: float,
		seconds: float) -> void:
	stop_all()
	if not is_inside_tree() or config == null or config.create_engine() == null:
		return
	_player.configuration = config
	_player.restart_stream()
	var frame := _player.get_mixed_frames()
	_player.schedule_note(note, note_velocity, frame, frame + int(hold * AudioServer.get_mix_rate()))
	_other_left = seconds


func set_loop_enabled(enabled: bool) -> void:
	if loop_enabled == enabled:
		return
	loop_enabled = enabled
	if enabled and _held.is_empty():
		play_once(last_note, velocity)
	state_changed.emit()


# Cuts every sound, release tails and effects included, and ends the loop.
func stop_all() -> void:
	loop_enabled = false
	_played = false
	_held.clear()
	_once.clear()
	_restart.cancel()
	_cut()
	state_changed.emit()


func shift_octave(octaves: int) -> void:
	base_note = Keys.shift_octave(base_note, octaves)
	state_changed.emit()


func lit_notes() -> Array[int]:
	var lit := _held.notes()
	for note: int in _once:
		if not lit.has(note):
			lit.append(note)
	return lit


# The note a source holds, or -1.
func held_note(source: String) -> int:
	return _held.note_of(source)


# False when the sound has no engine to play it with.
func can_play() -> bool:
	return _config != null and _config.create_engine() != null


func is_restart_pending() -> bool:
	return _restart.is_pending()


# Something may have been edited. The next frame finds out what.
func mark_dirty() -> void:
	_dirty = _config != null
	marked.emit()


# How long a one-shot holds its note and how long a loop waits after it, in
# seconds, going by the amplitude envelope.
static func gate_times(config: SynthConfiguration) -> Vector2:
	var layered := config as SynthLayeredConfiguration
	if layered != null:
		# As long as its slowest layer asks for.
		var longest := Vector2.ZERO
		for layer: SynthLayer in layered.layers:
			if layer != null and layer.configuration != null:
				longest = longest.max(gate_times(layer.configuration))
		if longest != Vector2.ZERO:
			return longest
	var kit := config as SynthDrumKitConfiguration
	if kit != null:
		var longest := Vector2.ZERO
		for piece: SynthDrumKitPiece in kit.pieces:
			if piece != null and piece.configuration != null:
				longest = longest.max(gate_times(piece.configuration))
		if longest != Vector2.ZERO:
			return longest
	var envelope := _envelope(config)
	var recorded := _recorded_seconds(config)
	# A recording is heard whole, unless its envelope ends it first.
	if recorded > 0.0 and (envelope == null or envelope.sustain_level > 0.0):
		var release := 0.4 if envelope == null else clampf(envelope.release + 0.1, 0.2, 1.5)
		return Vector2(clampf(recorded + 0.05, 0.25, MAX_GATE), release)
	if envelope != null:
		# 4 s is enough to hear a sound, unless its attack alone takes longer.
		var longest := clampf(envelope.attack + 0.25, 4.0, MAX_GATE)
		return Vector2(clampf(envelope.attack + envelope.decay + 0.25, 0.25, longest),
				clampf(envelope.release + 0.1, 0.2, 1.5))
	var drawn := _drawn_seconds(config)
	if drawn > 0.0:
		return Vector2(clampf(drawn + 0.1, 0.25, MAX_GATE), 0.4)
	return Vector2(0.6, 0.4)


# How long a sample sound that does not loop plays at its root note, or 0.
static func _recorded_seconds(config: SynthConfiguration) -> float:
	var sampled := config as SynthSampleConfiguration
	if sampled == null or sampled.sample == null:
		return 0.0
	var loops := sampled.loop_mode > SynthSampleConfiguration.LOOP_OFF \
			or sampled.loop_mode == SynthSampleConfiguration.LOOP_FROM_FILE \
			and sampled.sample.loop_mode != AudioStreamWAV.LOOP_DISABLED
	if loops and not sampled.one_shot:
		return 0.0
	var speed := 1.0
	if sampled.granular:
		# A frozen or modulated playhead has no length of its own.
		var modulation := sampled.speed_modulation
		if sampled.speed == 0.0 or modulation != null and modulation.source != null and modulation.mod_amount != 0.0:
			return 0.0
		speed = clampf(absf(sampled.speed), 0.01, 4.0)
	return sampled.sample.get_length() * (1.0 - clampf(sampled.start, 0.0, 1.0)) / speed


# How long one pass of a drawn or stepped amplitude takes, or 0.
static func _drawn_seconds(config: SynthConfiguration) -> float:
	var amplitude: ModulatedParameter = null
	if config != null:
		amplitude = config.get_parameter("amplitude")
	if amplitude == null:
		return 0.0
	if amplitude.source is SynthCurveModSource:
		return (amplitude.source as SynthCurveModSource).duration
	if amplitude.source is SynthStepModSource:
		var steps := amplitude.source as SynthStepModSource
		return steps.steps.size() / steps.rate
	return 0.0


# The amplitude envelope, or null.
static func _envelope(config: SynthConfiguration) -> ADSR:
	var amplitude: ModulatedParameter = null
	if config != null:
		amplitude = config.get_parameter("amplitude")
	return amplitude.source as ADSR if amplitude != null else null


func _loop_period() -> float:
	var times := gate_times(_config)
	return times.x + times.y


func _load() -> bool:
	if _loaded:
		return true
	# The player may hold another version: assigning below takes it back.
	_other_left = 0.0
	if not is_inside_tree() or not can_play():
		return false
	_player.configuration = _config
	_player.restart_stream()
	_loaded = true
	return true


func _cut() -> void:
	if _loaded or _other_left > 0.0:
		_player.stop()
		_loaded = false
		_other_left = 0.0


func _process(delta: float) -> void:
	if _dirty:
		_dirty = false
		apply_changes()
	if _restart.advance(delta):
		_restart_notes()
	if _other_left > 0.0:
		_other_left -= delta
		if _other_left <= 0.0:
			_player.stop()
	var changed := false
	for note: int in _once.keys():
		_once[note] -= delta
		if _once[note] <= 0.0:
			_once.erase(note)
			changed = true
	if loop_enabled and _held.is_empty() and _config != null:
		_loop_wait -= delta
		if _loop_wait <= 0.0:
			# Without an envelope a released note rings on: cut it, or they pile up.
			if _envelope(_config) == null:
				_once.clear()
				_cut()
			play_once(last_note, _last_velocity)
	if changed:
		state_changed.emit()


# Compares the sound with what was last seen and acts on the difference.
func apply_changes() -> void:
	if _config == null:
		return
	var previous := _snapshot
	_take_snapshot()
	var change := Changes.diff(previous, _snapshot)
	var live: Dictionary = change.live
	# Each takes one queued event per voice. What does not fit would be dropped.
	if _loaded and live.size() * POLYPHONY > _player.get_free_event_slots():
		change.structural = true
	elif _loaded:
		var frame := _player.get_mixed_frames()
		for parameter: String in live:
			# Never set_parameter(): it writes into the configuration.
			_player.schedule_parameter(parameter, live[parameter], frame)
	if change.structural:
		_restart.request()
		state_changed.emit()


func _restart_notes() -> void:
	_once.clear()
	_cut()
	if not _held.is_empty():
		for source in _held.sources():
			var entry := _held.entry(source)
			_held.release(source)
			note_on(source, entry.note, entry.velocity)
	elif _played:
		play_once(last_note, _last_velocity)


func _take_snapshot() -> void:
	_snapshot = Changes.take(_config)
	_unwatch()
	_watched = _snapshot.resources
	for resource: Resource in _watched:
		resource.changed.connect(mark_dirty)


func _unwatch() -> void:
	for resource: Resource in _watched:
		if resource.changed.is_connected(mark_dirty):
			resource.changed.disconnect(mark_dirty)
	_watched = []


# An inspector keeps what it showed when a plugin is added. This makes it build again.
static func rebuild_inspector(edited: Object) -> void:
	if edited != null:
		edited.notify_property_list_changed.call_deferred()


static func can_open_midi() -> bool:
	return MidiDevices.can_open()


func set_midi_enabled(enabled: bool) -> void:
	if midi_enabled == enabled:
		return
	midi_enabled = enabled
	if enabled:
		MidiDevices.acquire()
		_midi_open = true
	else:
		release_sources(MIDI_PREFIX)
		if _midi_open:
			MidiDevices.release()
			_midi_open = false
	state_changed.emit()


# While muted no MIDI key starts a note here; letting one go still ends it. For a take in the Cue
# dock, which sounds the keys itself.
func set_midi_muted(muted: bool) -> void:
	_midi_muted = muted
	if muted:
		release_sources(MIDI_PREFIX)


func _input(event: InputEvent) -> void:
	var midi := event as InputEventMIDI
	if midi == null or not midi_enabled:
		return
	var source := "%s%d:%d" % [MIDI_PREFIX, midi.channel, midi.pitch]
	if midi.message == MIDI_MESSAGE_NOTE_ON and midi.velocity > 0:
		if _midi_muted:
			return
		note_off(source)
		note_on(source, midi.pitch, midi.velocity / 127.0)
	elif midi.message == MIDI_MESSAGE_NOTE_OFF or midi.message == MIDI_MESSAGE_NOTE_ON:
		note_off(source)
