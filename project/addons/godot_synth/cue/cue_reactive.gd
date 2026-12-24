@tool
@icon("res://addons/godot_synth/icons/synth_player.svg")
class_name CueReactive
extends Node
## Makes a property or a shader uniform follow the notes of a [CuePlayer]: a light that flashes with
## the kick, a sprite that bounces with the drums. No code and no audio analysis.
##
## Each note of the chosen instruments raises an envelope from 0 to 1 (or to the note's velocity)
## that then falls again. It is timed by the music as it is heard ([method CuePlayer.get_heard_cycle]),
## so it does not lag behind, and because a cue knows its notes ahead, [member anticipate_ms] can
## start the rise before the hit. Overlapping notes do not add up: the highest one counts.
## [br]
## [br]The envelope, 0..1, is written to [member target] as follows. A float ([member target_property]
## such as [code]energy[/code], [code]scale:x[/code] or [code]modulate:a[/code], or a float uniform)
## goes from [member minimum] to [member maximum]. A vector or a color is the target's own value
## times that number (a color keeps its alpha): [code]scale[/code] with 1 and 1.3 grows by 30 % on a hit.
## [br]
## [br]While no note sounds, and after the music stops, the target is at [member minimum]. The value
## it had before is put back when this node leaves the tree, is disabled
## ([constant Node.PROCESS_MODE_DISABLED]) or is pointed elsewhere. Nothing is written in the editor.
## [br]
## [br]While the tree is paused the node pauses like any other. For a cue with
## [member CuePlayer.keep_playing_when_paused], make this node a child of the player or set its
## process mode to Always.

## A note of the chosen instruments is heard. Comes with the same timing as the envelope. Notes
## missed in a very long frame may be left out: for gameplay use [signal CuePlayer.note_played].
signal hit(instrument: String, note: int, velocity: float)
## The envelope ([method get_value]) changed.
signal value_changed(value: float)

## The envelope as a function of time, apart from the node so that it can be tested on its own.
class Envelope extends RefCounted:
	## Below this much of a peak a hit is over: this many decay times after the peak.
	const TAIL := 2.4

	## The level, 0..1, [param since] seconds after a hit (negative: before it). The rise is linear,
	## starts [param anticipate] seconds before the hit and takes the longer of [param attack] and
	## [param anticipate]; then it falls to 5 % in [param decay] seconds, exponentially.
	static func shape(since: float, attack: float, decay: float, anticipate: float) -> float:
		var at := since + anticipate
		var rise := maxf(attack, anticipate)
		if at < 0.0:
			return 0.0
		if at < rise:
			return at / rise
		var fallen := (at - rise) / maxf(decay, 0.001)
		return exp(-3.0 * fallen) if fallen < TAIL else 0.0

	## The level at [param time] of [param hits], each [time, peak]: the highest of them.
	static func value_at(hits: Array, time: float, attack: float, decay: float, anticipate: float) -> float:
		var value := 0.0
		for h: Array in hits:
			value = maxf(value, float(h[1]) * shape(time - float(h[0]), attack, decay, anticipate))
		return value

## The player to follow. Empty: the parent, if it is a [CuePlayer].
@export var player: CuePlayer:
	set(value):
		_disconnect_player()
		player = value
		_stale = true
		update_configuration_warnings()

@export_group("Notes")
## Catalog names of the instruments to follow, such as "kick". With [member role] empty too, every
## instrument of the cue that makes a sound.
@export var instruments: PackedStringArray = PackedStringArray():
	set(value):
		instruments = value
		_stale = true
		update_configuration_warnings()
## Also follow the instruments of this role of the catalog, such as "drums".
@export_custom(PROPERTY_HINT_ENUM_SUGGESTION, "drums,bass,lead,pad,arp,marker") var role: String = "":
	set(value):
		role = value
		_stale = true
		update_configuration_warnings()
## Each note peaks at its velocity. Off: every note peaks at 1.
@export var use_velocity: bool = true

@export_group("Envelope")
## How long the rise takes, in milliseconds. 0: full on the hit.
@export_range(0.0, 1000.0, 1.0, "or_greater", "suffix:ms") var attack_ms: float = 0.0
## The time in which the value falls from its peak to 5 % of it, in milliseconds.
@export_range(1.0, 2000.0, 1.0, "or_greater", "suffix:ms") var decay_ms: float = 200.0
## Starts the rise this many milliseconds before the hit. At [member attack_ms] or more, the peak is
## on the hit and the rise takes this long. A note that is only known later than that (after a state
## switch or a changed param) rises from where it then is.
@export_range(0.0, 500.0, 1.0, "suffix:ms") var anticipate_ms: float = 0.0

@export_group("Output")
## The node to change. A material is changed where it is: every node that shares it changes too
## (make it unique, or "Local to Scene", if only one should).
@export var target: Node:
	set(value):
		_restore()
		target = value
		update_configuration_warnings()
## A property of [member target], also a part of one: "energy", "scale", "scale:x", "modulate:a".
@export var target_property: NodePath:
	set(value):
		_restore()
		target_property = value
		update_configuration_warnings()
## A uniform of the target's [ShaderMaterial] to set, besides or instead of [member target_property]:
## the material of a CanvasItem or FogVolume, the material override or first surface's material of
## a 3D mesh, or the sky material of a WorldEnvironment.
@export var shader_uniform: StringName = &"":
	set(value):
		_restore()
		shader_uniform = value
		update_configuration_warnings()
## The output without a note.
@export var minimum: float = 0.0:
	set(value):
		minimum = value
		_written = -1.0
## The output at a peak of 1.
@export var maximum: float = 1.0:
	set(value):
		maximum = value
		_written = -1.0

# Cycles: what float rounding and whole frames can put a position behind an onset that is due.
const _EPS := 2.0e-5
# Seconds asked for past what anticipation needs.
const _SPARE_SEC := 0.25
# Cycles between two questions to the player. Asked often for little, each costs less.
const _ASK_EVERY := 0.25

# The answers of this frame, for the other followers of the same player: all of them ask at once.
static var _answers: Dictionary = {}
static var _answers_at: Array = []
static var _queried: bool = false

var _value: float = 0.0
var _connected: CuePlayer
var _stale: bool = true            # the upcoming notes have to be asked for again
var _pending: Array = []           # {cycle, note, velocity, instrument}, not heard yet, in order
var _hits: Array = []              # [music seconds, peak] of the notes heard and still fading
var _clock: float = 0.0            # seconds of music heard, the time of _hits
var _position: float = -INF        # heard cycles at the last frame, below 0 in the count-in
var _cycle_sec: float = 0.0        # seconds one cycle lasts, as last measured
var _ask_at: float = 0.0           # the position at which to ask again
var _queue := PackedStringArray()  # instruments still to ask about, a frame apart
var _written: float = -1.0         # the envelope last written, -1: write again
# What was there before the first write.
var _property_held: bool = false
var _property_before: Variant
var _material: ShaderMaterial
var _uniform: StringName
var _uniform_before: Variant
var _uniform_base: Variant

## The envelope now, 0..1, before [member minimum] and [member maximum].
func get_value() -> float:
	return _value

func _ready() -> void:
	set_process(not Engine.is_editor_hint())

func _notification(what: int) -> void:
	if Engine.is_editor_hint():
		return
	if what == NOTIFICATION_EXIT_TREE or what == NOTIFICATION_DISABLED:
		_forget()
		_restore()

func _exit_tree() -> void:
	_disconnect_player()

func _forget() -> void:
	_pending.clear()
	_queue.clear()
	_hits.clear()
	_position = -INF
	_value = 0.0
	_stale = true

# The player followed, or null.
func _find_player() -> CuePlayer:
	if is_instance_valid(player):
		return player
	var parent := get_parent()
	return parent as CuePlayer if parent is CuePlayer else null

func _on_upcoming_changed() -> void:
	_stale = true
	_answers_at.clear()

func _disconnect_player() -> void:
	if is_instance_valid(_connected) and _connected.upcoming_notes_changed.is_connected(_on_upcoming_changed):
		_connected.upcoming_notes_changed.disconnect(_on_upcoming_changed)
	_connected = null

func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	var music := _find_player()
	if music != _connected or not is_instance_valid(_connected):
		_disconnect_player()
		if music != null:
			music.upcoming_notes_changed.connect(_on_upcoming_changed)
			_connected = music
		_pending.clear()
		_position = -INF
		_stale = true
	var due: Array = []
	if music != null and music.is_playing():
		due = _follow(music)
	else:
		# Stopped: what was heard fades out in the game's time.
		_pending.clear()
		_position = -INF
		_stale = true
		_clock += delta
	_update_value()
	for note: Dictionary in due:
		# A handler may remove this node.
		if not is_inside_tree():
			return
		hit.emit(note["instrument"], note["note"], note["velocity"])

# Moves on with the heard music; returns the notes that are now heard.
func _follow(music: CuePlayer) -> Array:
	var now := _read_position(music)
	if now < _position - _EPS:
		# The cue was started again.
		_pending.clear()
		_stale = true
		_position = -INF
	if _position > -INF:
		_clock += maxf(0.0, now - _position) * _cycle_sec
	_position = now
	var due: Array = []
	while not _pending.is_empty() and float(_pending[0]["cycle"]) <= now + _EPS:
		var note: Dictionary = _pending.pop_front()
		var peak := clampf(note["velocity"], 0.0, 1.0) if use_velocity else 1.0
		_hits.append([_clock - maxf(0.0, now - float(note["cycle"])) * _cycle_sec, peak])
		due.append(note)
	_ask(music, now)
	return due

# The heard position in cycles. CuePlayer gives 0 until cycle 0 is heard: the time left to it says
# how far before it the music is. The same time to a later bar line gives the length of a cycle,
# through tempo changes.
func _read_position(music: CuePlayer) -> float:
	var cycle := music.get_heard_cycle()
	var to_bar := music.get_time_to_next("bar")
	if _cycle_sec <= 0.0:
		_cycle_sec = 240.0 / maxf(music.get_tempo(), 1.0)
	if not is_finite(to_bar):
		return cycle
	if cycle <= 0.0:
		return -to_bar / _cycle_sec
	var left := ceilf(cycle - 1.0e-6) - cycle
	# Too close to the line to divide by.
	if left > 0.05:
		_cycle_sec = to_bar / left
	return cycle

# Takes the notes to come from the player: a query of its patterns, so not for every frame. After a
# change every instrument at once; to look further ahead, one query a frame for all followers, as
# what is known reaches far enough to wait for that.
func _ask(music: CuePlayer, now: float) -> void:
	var all := _stale
	if _stale or now >= _ask_at:
		_stale = false
		_ask_at = now + _ASK_EVERY
		_queue = _followed(music)
		if all:
			_pending = _pending.filter(func(note: Dictionary) -> bool:
				return float(note["cycle"]) <= now + _EPS or _queue.has(note["instrument"]))
	var cycles := (anticipate_ms / 1000.0 + _SPARE_SEC) / _cycle_sec + _ASK_EVERY
	while not _queue.is_empty():
		var at := [Engine.get_process_frames(), music.get_instance_id(), music.get_current_cycle()]
		if at != _answers_at:
			_answers_at = at
			_answers = {}
			_queried = false
		var instrument := _queue[0]
		var answer: Array = _answers.get(instrument, [-1.0, []])
		if float(answer[0]) < cycles:
			if _queried and not all:
				return
			_queried = true
			answer = [cycles, music.get_upcoming_notes(instrument, cycles)["notes"]]
			_answers[instrument] = answer
		_queue.remove_at(0)
		_take(music, instrument, answer[1], now)

# Puts an answer in the place of what was known of the instrument.
func _take(music: CuePlayer, instrument: String, notes: Array, now: float) -> void:
	# The music moves on while the player is asked: what has just come to be heard is in no later
	# answer, so it stays from the old list.
	var heard := music.get_heard_cycle()
	var from := (maxf(now, heard) if heard > 0.0 else now) + _EPS
	_pending = _pending.filter(func(note: Dictionary) -> bool:
		return note["instrument"] != instrument or float(note["cycle"]) <= from)
	for note: Dictionary in notes:
		if float(note["cycle"]) > from:
			var own := note.duplicate()
			own["instrument"] = instrument
			_pending.append(own)
	_pending.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["cycle"] < b["cycle"])

# The instruments of the loaded cue that are followed.
func _followed(music: CuePlayer) -> PackedStringArray:
	var out := PackedStringArray()
	var catalog := music.catalog
	if catalog == null:
		return out
	var all := instruments.is_empty() and role == ""
	for group: Variant in music.pairs:
		for name: String in music.pairs[group]:
			if out.has(name):
				continue
			if instruments.has(name) or (role != "" and catalog.role(name) == role) or (all and not catalog.is_silent(name)):
				out.append(name)
	return out

func _update_value() -> void:
	var attack := attack_ms / 1000.0
	var decay := decay_ms / 1000.0
	var anticipate := anticipate_ms / 1000.0
	var over := maxf(attack, anticipate) - anticipate + Envelope.TAIL * maxf(decay, 0.001)
	while not _hits.is_empty() and _clock - float(_hits[0][0]) > over:
		_hits.pop_front()
	var value := Envelope.value_at(_hits, _clock, attack, decay, anticipate)
	for note: Dictionary in _pending:
		var since := (_position - float(note["cycle"])) * _cycle_sec
		if since < -anticipate:
			break
		var peak := clampf(note["velocity"], 0.0, 1.0) if use_velocity else 1.0
		value = maxf(value, peak * Envelope.shape(since, attack, decay, anticipate))
	var changed := value != _value
	_value = value
	if value != _written:
		_write(value)
	if changed:
		value_changed.emit(value)

func _write(value: float) -> void:
	_written = value
	if not is_instance_valid(target):
		return
	var output := lerpf(minimum, maximum, value)
	if not target_property.is_empty():
		var path := target_property.get_as_property_path()
		if not _property_held:
			_property_before = target.get_indexed(path)
			_property_held = _is_usable(_property_before)
		if _property_held:
			target.set_indexed(path, _scaled(_property_before, output))
	if shader_uniform != &"":
		if _material == null:
			_material = _find_material()
			if _material != null:
				_uniform = shader_uniform
				_uniform_before = _material.get_shader_parameter(_uniform)
				_uniform_base = _uniform_before
				if _uniform_base == null and _material.shader != null:
					_uniform_base = RenderingServer.shader_get_parameter_default(_material.shader.get_rid(), _uniform)
				if _uniform_base == null:
					_uniform_base = _one_of(_material, _uniform)
		if _material != null:
			_material.set_shader_parameter(_uniform, _scaled(_uniform_base, output))

# For a uniform without a value to read: white or ones for a color or a vector uniform, else null.
static func _one_of(material: ShaderMaterial, uniform: StringName) -> Variant:
	if material.shader != null:
		for u: Dictionary in material.shader.get_shader_uniform_list():
			if u["name"] == String(uniform):
				var ones := {TYPE_COLOR: Color.WHITE, TYPE_VECTOR2: Vector2.ONE, TYPE_VECTOR3: Vector3.ONE, TYPE_VECTOR4: Vector4.ONE}
				return ones.get(u["type"])
	return null

static func _is_usable(value: Variant) -> bool:
	return typeof(value) in [TYPE_FLOAT, TYPE_INT, TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR]

# The value to write where `before` was: the number itself, or a vector or color times it.
static func _scaled(before: Variant, output: float) -> Variant:
	match typeof(before):
		TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4:
			return before * output
		TYPE_COLOR:
			var color: Color = before
			return Color(color.r * output, color.g * output, color.b * output, color.a)
	return output

# Puts back what was there before the first write.
func _restore() -> void:
	if _property_held and is_instance_valid(target):
		target.set_indexed(target_property.get_as_property_path(), _property_before)
	if _material != null:
		_material.set_shader_parameter(_uniform, _uniform_before)
	_property_held = false
	_property_before = null
	_material = null
	_uniform_before = null
	_uniform_base = null
	_written = -1.0

func _find_material() -> ShaderMaterial:
	if not is_instance_valid(target):
		return null
	var found: Variant = null
	if target is CanvasItem or target is FogVolume:
		found = target.get("material")
	elif target is GeometryInstance3D:
		found = (target as GeometryInstance3D).material_override
		var mesh := target as MeshInstance3D
		if found == null and mesh != null and mesh.mesh != null and mesh.mesh.get_surface_count() > 0:
			found = mesh.get_active_material(0)
	elif target is WorldEnvironment:
		var environment := (target as WorldEnvironment).environment
		if environment != null and environment.sky != null:
			found = environment.sky.sky_material
	return found as ShaderMaterial

func _get_configuration_warnings() -> PackedStringArray:
	var out := PackedStringArray()
	if _find_player() == null:
		out.append("No CuePlayer: set \"player\" or make this node a child of one.")
	if not is_instance_valid(target):
		out.append("No target: nothing is changed (get_value() and the signals still work).")
		return out
	if target_property.is_empty() and shader_uniform == &"":
		out.append("Set \"target_property\" or \"shader_uniform\".")
	if not target_property.is_empty() and not _is_usable(target.get_indexed(target_property.get_as_property_path())):
		out.append("The target has no float, vector or color property \"%s\"." % target_property)
	if shader_uniform != &"":
		var material := _find_material()
		if material == null or material.shader == null:
			out.append("The target has no ShaderMaterial with a shader.")
		elif not material.shader.get_shader_uniform_list().any(func(u: Dictionary) -> bool: return u["name"] == String(shader_uniform)):
			out.append("The shader has no uniform \"%s\"." % shader_uniform)
	return out
