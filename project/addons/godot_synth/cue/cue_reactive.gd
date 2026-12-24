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
## it had before (of a part such as [code]position:y[/code], only that part: the game may move the
## others) is put back when this node leaves the tree, is disabled
## ([constant Node.PROCESS_MODE_DISABLED]) or is pointed elsewhere; what the game itself wrote to it
## in between is lost then (animate a parent node instead, or use [method get_value]). Nothing is
## written in the editor.
## [br]
## [br]Several of these nodes may change one property or uniform, also of a shared material: the value
## from before is theirs together and returns when the last one lets go. While they hold it the one
## with the highest envelope counts, with its own [member minimum] and [member maximum].
## [br]
## [br]While the tree is paused the node pauses like any other. For a cue with
## [member CuePlayer.keep_playing_when_paused], make this node a child of the player or set its
## process mode to Always.

## A note of the chosen instruments is heard: [signal CuePlayer.note_played], filtered.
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

## The notes to come of one player, asked for once for all its followers that rise before the hit.
class Lookahead extends RefCounted:
	# Seconds of music between two questions.
	const EVERY := 0.1
	# Seconds asked for past what the earliest rise needs, EVERY included.
	const SPARE := 0.12

	var owner_id := 0
	var reaches: Dictionary = {}   # follower id -> seconds it rises before a hit
	var notes: Array = []          # the last answer, all instruments
	var from := 0.0                # cycles: what is after this is in the answer
	var version := 0
	var _asked := -INF
	var _next := -INF
	var _reach := 0.0

	# The one of this player, kept on it.
	static func of(music: CuePlayer) -> Lookahead:
		var found: Lookahead = music.get_meta(&"_cue_lookahead") if music.has_meta(&"_cue_lookahead") else null
		if found == null or found.owner_id != music.get_instance_id():
			found = Lookahead.new()
			found.owner_id = music.get_instance_id()
			music.set_meta(&"_cue_lookahead", found)
		return found

	func forget() -> void:
		_next = -INF

	# Asks when it is time: at [param now], in cycles of [param cycle_sec] seconds.
	func update(music: CuePlayer, now: float, cycle_sec: float, frame_sec: float) -> void:
		var reach: float = reaches.values().max()
		if now < _next and now >= _asked and reach <= _reach:
			return
		_asked = now
		_reach = reach
		_next = now + EVERY / cycle_sec
		notes = music.get_upcoming_notes("", (reach + SPARE + frame_sec) / cycle_sec)["notes"]
		# The music moves on while the player is asked.
		var heard := music.get_heard_cycle()
		from = maxf(now, heard) if heard > 0.0 else now
		version += 1

## One property or uniform of one object, for all the nodes that change it.
class Hold extends RefCounted:
	var owner: Object
	var name: StringName
	var uniform := false
	var original: Variant
	var base: Variant              # what the outputs are applied to
	var users: Dictionary = {}     # node id -> [parts below the property, envelope, minimum, maximum]

	# Writes only what is followed: the other parts stay as the game has them.
	func write() -> void:
		if not is_instance_valid(owner) or users.is_empty():
			return
		var winners: Dictionary = {}
		for user: Array in users.values():
			if not winners.has(user[0]) or float(user[1]) > float(winners[user[0]][1]):
				winners[user[0]] = user
		var parts := winners.keys()
		# The whole property before its parts.
		parts.sort()
		var value: Variant = base if winners.has("") else _get_value()
		for part: String in parts:
			var user: Array = winners[part]
			value = _put(value, part.split(":", false), base, lerpf(user[2], user[3], user[1]))
		_set_value(value)

	# Puts the old value of this node's part back, then what the others follow.
	func release(id: int) -> void:
		if not users.has(id):
			return
		var part: String = users[id][0]
		users.erase(id)
		if not is_instance_valid(owner):
			return
		# A uniform that had no value of its own gets none again.
		if part == "" or (users.is_empty() and original == null):
			_set_value(original)
		else:
			_set_value(_old(_get_value(), part.split(":", false), base))
		write()

	func _get_value() -> Variant:
		var value: Variant = (owner as ShaderMaterial).get_shader_parameter(name) if uniform else owner.get(name)
		return base if value == null else value

	# `into` with the part that `parts` names taken from `from`.
	static func _old(into: Variant, parts: PackedStringArray, from: Variant) -> Variant:
		if parts.is_empty():
			return from
		into[parts[0]] = _old(into[parts[0]], parts.slice(1), from[parts[0]])
		return into

	func _set_value(value: Variant) -> void:
		if uniform:
			(owner as ShaderMaterial).set_shader_parameter(name, value)
		else:
			owner.set(name, value)

	# `into` with the part that `parts` names made `from`'s times the output (a number: the output).
	static func _put(into: Variant, parts: PackedStringArray, from: Variant, output: float) -> Variant:
		if not parts.is_empty():
			into[parts[0]] = _put(into[parts[0]], parts.slice(1), from[parts[0]], output)
			return into
		match typeof(from):
			TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4:
				return from * output
			TYPE_COLOR:
				var color: Color = from
				return Color(color.r * output, color.g * output, color.b * output, color.a)
		return output

# [object id, property or uniform, is a uniform] -> Hold
static var _holds: Dictionary = {}

## The player to follow. Empty: the parent, if it is a [CuePlayer].
@export var player: CuePlayer:
	set(value):
		_disconnect_player()
		player = value
		if is_inside_tree() and not Engine.is_editor_hint():
			_connect_player()
		update_configuration_warnings()

@export_group("Notes")
## Catalog names of the instruments to follow, such as "kick". With [member role] empty too, every
## instrument of the cue that makes a sound.
@export var instruments: PackedStringArray = PackedStringArray():
	set(value):
		instruments = value
		_changed_notes()
		update_configuration_warnings()
## Also follow the instruments of this role of the catalog, such as "drums".
@export_custom(PROPERTY_HINT_ENUM_SUGGESTION, "drums,bass,lead,pad,arp,marker") var role: String = "":
	set(value):
		role = value
		_changed_notes()
		update_configuration_warnings()
## Each note peaks at its velocity. Off: every note peaks at 1.
@export var use_velocity: bool = true

@export_group("Envelope")
## How long the rise takes, in milliseconds. 0: full on the hit.
@export_range(0.0, 1000.0, 1.0, "or_greater", "suffix:ms") var attack_ms: float = 0.0
## The time in which the value falls from its peak to 5 % of it, in milliseconds.
@export_range(1.0, 2000.0, 1.0, "or_greater", "suffix:ms") var decay_ms: float = 200.0
## Starts the rise this many milliseconds before the hit (0: the node only listens to the notes as
## they are heard, and asks for none ahead). At [member attack_ms] or more, the peak is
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
		notify_property_list_changed()
		update_configuration_warnings()
## A property of [member target], also a part of one: "energy", "scale", "scale:x", "modulate:a".
## The inspector suggests them. With [member minimum] 0, a "scale" or "modulate" makes the target
## vanish or go black between hits: set it to 1, or somewhat below.
@export var target_property: String = "":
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
var _value: float = 0.0
var _connected: CuePlayer
var _due: Array = []               # [instrument, note, velocity] heard since the last frame
var _pending: Array = []           # notes of the look-ahead, in order: {cycle, note, velocity, instrument, heard}
var _hits: Array = []              # [music seconds, peak] of the notes heard and still fading
var _clock: float = 0.0            # seconds of music heard, the time of _hits
var _position: float = -INF        # heard cycles at the last frame, below 0 in the count-in
var _cycle_sec: float = 0.0        # seconds one cycle lasts, as last measured
var _lookahead: Lookahead
var _seen: int = -1                # the version of its answer that _pending has
var _written: float = -1.0         # the envelope last written, -1: write again
var _holding: Array = []           # [property's, uniform's] key of _holds this node uses, or null
var _names_checked: bool = false

## The envelope now, 0..1, before [member minimum] and [member maximum].
func get_value() -> float:
	return _value

func _ready() -> void:
	set_process(not Engine.is_editor_hint())

func _enter_tree() -> void:
	if not Engine.is_editor_hint():
		_connect_player()

func _notification(what: int) -> void:
	if Engine.is_editor_hint():
		return
	if what == NOTIFICATION_EXIT_TREE or what == NOTIFICATION_DISABLED:
		_forget()
		_restore()

func _exit_tree() -> void:
	_disconnect_player()

func _validate_property(property: Dictionary) -> void:
	if property.name == "target_property":
		property.hint = PROPERTY_HINT_ENUM_SUGGESTION
		property.hint_string = ",".join(_suggestions())

# The float, vector and color properties of the target, and their parts.
func _suggestions() -> PackedStringArray:
	var out := PackedStringArray()
	if not is_instance_valid(target):
		return out
	var parts := {TYPE_VECTOR2: ["x", "y"], TYPE_VECTOR3: ["x", "y", "z"], TYPE_VECTOR4: ["x", "y", "z", "w"], TYPE_COLOR: ["r", "g", "b", "a"]}
	for info: Dictionary in target.get_property_list():
		var type: int = info["type"]
		if int(info["usage"]) & PROPERTY_USAGE_EDITOR and (type == TYPE_FLOAT or parts.has(type)):
			out.append(info["name"])
			for part: String in parts.get(type, []):
				out.append("%s:%s" % [info["name"], part])
	return out

func _changed_notes() -> void:
	_pending.clear()
	_seen = -1
	_names_checked = false

func _forget() -> void:
	_due.clear()
	_hits.clear()
	_leave_lookahead()
	_position = -INF
	_value = 0.0

# The player followed, or null.
func _find_player() -> CuePlayer:
	if is_instance_valid(player):
		return player
	var parent := get_parent()
	return parent as CuePlayer if parent is CuePlayer else null

func _connect_player() -> void:
	var music := _find_player()
	if music != null and is_instance_valid(_connected) and music == _connected:
		return
	_disconnect_player()
	if music == null:
		return
	_changed_notes()
	_position = -INF
	music.note_played.connect(_on_note_played)
	music.state_changed.connect(_on_state_changed)
	_connected = music
	# Runs after the player, so that a note is shown on the frame it is reported.
	process_priority = maxi(process_priority, music.process_priority + 1)

func _disconnect_player() -> void:
	_leave_lookahead()
	if is_instance_valid(_connected) and _connected.note_played.is_connected(_on_note_played):
		_connected.note_played.disconnect(_on_note_played)
		_connected.state_changed.disconnect(_on_state_changed)
	_connected = null

func _on_state_changed(_from: String, _to: String) -> void:
	if _lookahead != null:
		_lookahead.forget()

func _on_note_played(instrument: String, note: int, velocity: float) -> void:
	if can_process() and _follows(_connected, instrument):
		_due.append([instrument, note, velocity])

func _follows(music: CuePlayer, instrument: String) -> bool:
	if instruments.has(instrument):
		return true
	if music.catalog == null:
		return false
	if role != "":
		return music.catalog.role(instrument) == role
	return instruments.is_empty() and not music.catalog.is_silent(instrument)

# A sentence for every name in instruments and role that the catalog does not have.
func _unknown_names(catalog: CueCatalog) -> PackedStringArray:
	var out := PackedStringArray()
	for instrument: String in instruments:
		if not catalog.has_instrument(instrument):
			out.append("Unknown instrument \"%s\"." % instrument)
	if role != "" and not Array(catalog.instrument_names()).any(func(n: String) -> bool: return catalog.role(n) == role):
		out.append("No instrument of the catalog has the role \"%s\"." % role)
	return out

func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	_connect_player()
	var music := _connected if is_instance_valid(_connected) else null
	if music != null and not _names_checked and music.catalog != null:
		_names_checked = true
		for warning: String in _unknown_names(music.catalog):
			push_warning("CueReactive: " + warning)
	var heard := _due
	_due = []
	if music != null and music.is_playing():
		_follow(music, delta)
	else:
		# Stopped: what was heard fades out in the game's time.
		_settle()
		if _lookahead != null:
			_lookahead.forget()
		_position = -INF
		_clock += delta
	for note: Array in heard:
		_hear(note, delta)
	_update_value()
	_take_late_material()
	for note: Array in heard:
		# A handler may remove this node.
		if not is_inside_tree():
			return
		hit.emit(note[0], note[1], note[2])

# Moves on with the heard music.
func _follow(music: CuePlayer, delta: float) -> void:
	var now := _read_position(music)
	if now < _position - _EPS:
		# The cue was started again.
		_settle()
		_position = -INF
	if _position > -INF:
		_clock += maxf(0.0, now - _position) * _cycle_sec
	_position = now
	if anticipate_ms <= 0.0:
		_leave_lookahead()
		return
	if _lookahead == null or _lookahead.owner_id != music.get_instance_id():
		_lookahead = Lookahead.of(music)
		_seen = -1
	_lookahead.reaches[get_instance_id()] = anticipate_ms / 1000.0
	_lookahead.update(music, now, _cycle_sec, delta)
	if _seen == _lookahead.version:
		return
	_seen = _lookahead.version
	var from := maxf(now, _lookahead.from) + _EPS
	_pending = _pending.filter(func(note: Dictionary) -> bool: return float(note["cycle"]) <= from)
	for note: Dictionary in _lookahead.notes:
		if float(note["cycle"]) > from and _follows(music, note["instrument"]):
			_pending.append(note.duplicate())
	_pending.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["cycle"] < b["cycle"])

# The foretold notes that have been heard go on as hits of their own; the rest are dropped.
func _settle() -> void:
	for entry: Dictionary in _pending:
		var since := (_position - float(entry["cycle"])) * _cycle_sec
		if since >= 0.0:
			_hits.append([_clock - since, _peak(entry["velocity"])])
	_pending.clear()

func _leave_lookahead() -> void:
	if _lookahead != null:
		_lookahead.reaches.erase(get_instance_id())
		_lookahead = null
	_pending.clear()

# A note is heard. If the look-ahead told of it, that entry has its exact time and shows it already;
# if not (no look-ahead, a late change, a long frame), it starts here.
func _hear(note: Array, delta: float) -> void:
	for entry: Dictionary in _pending:
		var since := (_position - float(entry["cycle"])) * _cycle_sec
		if since < -0.005:
			break
		if not entry.has("heard") and entry["instrument"] == note[0] and entry["note"] == note[1] and since <= delta + 0.05:
			entry["heard"] = true
			return
	_hits.append([_clock, _peak(note[2])])

func _peak(velocity: float) -> float:
	return clampf(velocity, 0.0, 1.0) if use_velocity else 1.0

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

func _update_value() -> void:
	var attack := attack_ms / 1000.0
	var decay := decay_ms / 1000.0
	var anticipate := anticipate_ms / 1000.0
	var over := maxf(attack, anticipate) - anticipate + Envelope.TAIL * maxf(decay, 0.001)
	while not _hits.is_empty() and _clock - float(_hits[0][0]) > over:
		_hits.pop_front()
	while not _pending.is_empty() and (_position - float(_pending[0]["cycle"])) * _cycle_sec > over:
		_pending.pop_front()
	var value := Envelope.value_at(_hits, _clock, attack, decay, anticipate)
	for note: Dictionary in _pending:
		var since := (_position - float(note["cycle"])) * _cycle_sec
		if since < -anticipate:
			break
		value = maxf(value, _peak(note["velocity"]) * Envelope.shape(since, attack, decay, anticipate))
	var changed := value != _value
	_value = value
	if value != _written:
		_write(value)
	if changed:
		value_changed.emit(value)

static func _is_usable(value: Variant) -> bool:
	return typeof(value) in [TYPE_FLOAT, TYPE_INT, TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR]

func _write(value: float) -> void:
	if not is_instance_valid(target):
		_restore()
		_written = value
		return
	_written = value
	if _holding.is_empty():
		_holding = [_take_property(), _take_uniform()]
	for held: Variant in _holding:
		if held == null:
			continue
		var hold: Hold = _holds[held[0]]
		hold.users[get_instance_id()] = [held[1], value, minimum, maximum]
		hold.write()

# A target may get its material after the first write.
func _take_late_material() -> void:
	if shader_uniform == &"" or _holding.is_empty() or _holding[1] != null or not is_instance_valid(target):
		return
	var held: Variant = _take_uniform()
	if held != null:
		_holding[1] = held
		var hold: Hold = _holds[held[0]]
		hold.users[get_instance_id()] = [held[1], _value, minimum, maximum]
		hold.write()

# [key of the hold, parts below its property] for target_property, or null.
func _take_property() -> Variant:
	if target_property == "":
		return null
	var path := NodePath(target_property).get_as_property_path()
	if not _is_usable(target.get_indexed(path)):
		return null
	var owner: Object = target
	var at := 0
	while at < path.get_subname_count() - 1 and owner.get(path.get_subname(at)) is Object:
		owner = owner.get(path.get_subname(at))
		at += 1
	var first := String(path.get_subname(at))
	var parts := PackedStringArray()
	for i in range(at + 1, path.get_subname_count()):
		parts.append(path.get_subname(i))
	var uniform := owner is ShaderMaterial and first.begins_with("shader_parameter/")
	if uniform:
		first = first.trim_prefix("shader_parameter/")
	return [_hold(owner, StringName(first), uniform), ":".join(parts)]

func _take_uniform() -> Variant:
	if shader_uniform == &"":
		return null
	var material := _find_material()
	return null if material == null else [_hold(material, shader_uniform, true), ""]

# The key of the hold on this property or uniform, made with its present value if nobody has it.
static func _hold(owner: Object, property: StringName, uniform: bool) -> Array:
	var key := [owner.get_instance_id(), property, uniform]
	if not _holds.has(key):
		var hold := Hold.new()
		hold.owner = owner
		hold.name = property
		hold.uniform = uniform
		if uniform:
			var material := owner as ShaderMaterial
			hold.original = material.get_shader_parameter(property)
			hold.base = hold.original
			if hold.base == null and material.shader != null:
				hold.base = RenderingServer.shader_get_parameter_default(material.shader.get_rid(), property)
			if hold.base == null:
				hold.base = _one_of(material, property)
		else:
			hold.original = owner.get(property)
			hold.base = hold.original
		_holds[key] = hold
	return key

# For a uniform without a value to read: white or ones for a color or a vector uniform, else null.
static func _one_of(material: ShaderMaterial, uniform: StringName) -> Variant:
	if material.shader != null:
		for u: Dictionary in material.shader.get_shader_uniform_list():
			if u["name"] == String(uniform):
				var ones := {TYPE_COLOR: Color.WHITE, TYPE_VECTOR2: Vector2.ONE, TYPE_VECTOR3: Vector3.ONE, TYPE_VECTOR4: Vector4.ONE}
				return ones.get(u["type"])
	return null

# Lets go of what this node holds: the last one to do so puts the old value back.
func _restore() -> void:
	for held: Variant in _holding:
		if held == null or not _holds.has(held[0]):
			continue
		var hold: Hold = _holds[held[0]]
		hold.release(get_instance_id())
		if hold.users.is_empty():
			_holds.erase(held[0])
	_holding = []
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
	if not instruments.is_empty() or role != "":
		out.append_array(_unknown_names(CueCatalog.load_project()))
	if not is_instance_valid(target):
		out.append("No target: nothing is changed (get_value() and the signals still work).")
		return out
	if target_property == "" and shader_uniform == &"":
		out.append("Set \"target_property\" or \"shader_uniform\".")
	if target_property != "" and not _is_usable(target.get_indexed(NodePath(target_property).get_as_property_path())):
		out.append("The target has no float, vector or color property \"%s\"." % target_property)
	if shader_uniform != &"":
		var material := _find_material()
		if material == null or material.shader == null:
			out.append("The target has no ShaderMaterial with a shader.")
		elif not material.shader.get_shader_uniform_list().any(func(u: Dictionary) -> bool: return u["name"] == String(shader_uniform)):
			out.append("The shader has no uniform \"%s\"." % shader_uniform)
	return out
