extends SceneTree
# CueReactive: the envelope, its timing against the heard music on a clock the test moves (as in
# test_music_clock.gd), the filters, the targets and what is put back.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_cue_reactive.gd

const PlayerScript := preload("res://addons/godot_synth/cue/cue_player.gd")
const Reactive := preload("res://addons/godot_synth/cue/cue_reactive.gd")
const RATE := 44100
const BEAT := """tempo 240
state a:
  s("kick*4")
  s("hat*2").gain(0.5)
  n("0 3").scale("D2:minor").s("bass")
state b:
  s("snare*4")
transition a -> b on bar
"""
const SHADER := """shader_type canvas_item;
uniform float glow = 0.25;
uniform vec4 tint : source_color = vec4(1.0);
void fragment() { COLOR = tint * glow; }
"""

var failures: Array[String] = []
var clock := 0
var cp = null
var nodes: Array = []
var hits: Array = []   # {instrument, note, velocity, frame (of the clock, from cycle 0)}
var _started := false

func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func fake_clock() -> int:
	return clock

func fake_mix_times() -> Vector2:
	return Vector2.ZERO

func fake_ticks() -> int:
	return 1_000_000 + roundi(clock * 1000000.0 / RATE)

func _initialize() -> void:
	pass

# In the first frame, not in _initialize(): nodes are only fully in the tree from then on.
func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_test_envelope()
	_test_timing()
	_test_anticipation()
	_test_filters()
	_test_frame_rates()
	_test_state_switch()
	_test_targets()
	_test_restore()
	_test_warnings()
	_drop()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true

# --- helpers ---

func _drop() -> void:
	for n: Variant in nodes:
		if is_instance_valid(n):
			n.free()
	nodes.clear()
	if is_instance_valid(cp):
		cp.free()

func _make(source: String = BEAT) -> void:
	_drop()
	clock = 0
	hits.clear()
	cp = PlayerScript.new()
	root.add_child(cp)
	cp.set_process(false)
	var diagnostics: Array = cp.load_source(source)
	if not cp.is_loaded():
		check("cue loads", false, str(diagnostics))
		return
	cp.transport.frame_source = fake_clock
	cp._music.mix_times_source = fake_mix_times
	cp._music.ticks_source = fake_ticks

# A follower of the player, processed by hand.
func _add(settings: Dictionary = {}) -> Node:
	var node: Node = Reactive.new()
	node.player = cp
	for key: String in settings:
		node.set(key, settings[key])
	root.add_child(node)
	node.set_process(false)
	node.hit.connect(func(instrument: String, note: int, velocity: float) -> void:
		hits.append({"instrument": instrument, "note": note, "velocity": velocity,
				"frame": clock - cp.transport.origin_frame, "node": node}))
	nodes.append(node)
	return node

func _play() -> void:
	clock = 0
	cp.play()
	cp._music.latency_sec = 0.0

# One game frame, `by` audio frames after the last.
func _step(by: int) -> void:
	clock += by
	cp._process(0.0)
	for n: Variant in nodes:
		if is_instance_valid(n) and n is Reactive and n.is_inside_tree() and n.can_process():
			n._process(by / float(RATE))

# The clock's reading at `frame` of the music.
func _at(frame: int) -> int:
	return frame - (clock - cp.transport.origin_frame)

# Frames of the music up to `end`, `by` at a time: [frame, value] of each.
func _trace(node: Node, end: int, by: int) -> Array:
	var out: Array = []
	while clock - cp.transport.origin_frame < end:
		_step(by)
		out.append([clock - cp.transport.origin_frame, node.get_value()])
	return out

# Each onset frame: full on the first game frame at or after it, not before it.
func _check_peaks(label: String, trace: Array, onsets: Array, by: int) -> void:
	var bad := ""
	var floor_value := 0.8 * exp(-3.0 * (by + 2.0) / RATE / 0.1)
	for onset: int in onsets:
		var first := -1
		for i in trace.size():
			if trace[i][0] >= onset - 1:
				first = i
				break
		if first < 0 or trace[first][1] < floor_value:
			bad = "at %d: %s" % [onset, trace[first] if first >= 0 else "no frame"]
			break
		if first > 0 and trace[first - 1][0] > 0 and trace[first - 1][1] > 0.2:
			bad = "before %d: %s" % [onset, trace[first - 1]]
			break
	check(label, bad == "" and not onsets.is_empty(), bad if bad != "" else "%d hits" % onsets.size())

# --- tests ---

func _test_envelope() -> void:
	var e := Reactive.Envelope
	check("envelope: nothing before the hit, full on it", e.shape(-0.001, 0.0, 0.2, 0.0) == 0.0 and e.shape(0.0, 0.0, 0.2, 0.0) == 1.0)
	check("envelope: 5 % after the decay time", absf(e.shape(0.2, 0.0, 0.2, 0.0) - exp(-3.0)) < 1.0e-6 and e.shape(1.0, 0.0, 0.2, 0.0) == 0.0,
			str(e.shape(0.2, 0.0, 0.2, 0.0)))
	check("envelope: linear attack", absf(e.shape(0.025, 0.1, 0.2, 0.0) - 0.25) < 1.0e-6 and e.shape(0.1, 0.1, 0.2, 0.0) == 1.0)
	check("envelope: anticipation peaks on the hit", absf(e.shape(-0.05, 0.0, 0.2, 0.1) - 0.5) < 1.0e-6 and e.shape(0.0, 0.0, 0.2, 0.1) == 1.0
			and e.shape(-0.11, 0.0, 0.2, 0.1) == 0.0)
	check("envelope: anticipation shorter than the attack", absf(e.shape(0.0, 0.1, 0.2, 0.04) - 0.4) < 1.0e-6 and e.shape(0.06, 0.1, 0.2, 0.04) > 0.999)
	var v := e.value_at([[0.0, 0.8], [0.01, 0.6], [0.02, 0.9]], 0.02, 0.0, 0.2, 0.0)
	check("envelope: the highest counts, no sum", absf(v - 0.9) < 1.0e-6, str(v))

func _test_timing() -> void:
	_make()
	var node := _add({"instruments": PackedStringArray(["kick"]), "decay_ms": 100.0})
	_play()
	var trace := _trace(node, roundi(2.9 * RATE), 735)
	var onsets: Array = []
	for i in 12:
		onsets.append(cp.transport.cycle_to_frame(i / 4.0))
	_check_peaks("peak at the heard time of each hit, from cycle 0", trace, onsets, 735)
	check("hit signal once per note", hits.size() == 12 and hits[0]["instrument"] == "kick", str(hits.size()))
	# Latency: the light waits for the speakers.
	_make()
	node = _add({"instruments": PackedStringArray(["kick"]), "decay_ms": 100.0})
	_play()
	cp._music.latency_sec = 0.1
	trace = _trace(node, roundi(1.9 * RATE), 735)
	_check_peaks("output latency delays the peak", trace, onsets.slice(0, 7).map(func(f: int) -> int: return f + 4410), 735)
	# A tempo change, applied from the next bar line.
	_make()
	node = _add({"instruments": PackedStringArray(["kick"]), "decay_ms": 100.0})
	_play()
	trace = _trace(node, roundi(1.2 * RATE), 735)
	cp.set_tempo(96.0)
	trace.append_array(_trace(node, roundi(7.0 * RATE), 735))
	onsets = []
	for i in range(8, 16):
		onsets.append(cp.transport.cycle_to_frame(i / 4.0))
	check("the tempo did change", onsets[7] - onsets[6] > 20000, str(onsets))
	_check_peaks("peak on the hit after a tempo change", trace.filter(func(s: Array) -> bool: return s[0] > RATE), onsets, 735)
	var at: int = onsets[7]
	var later: Array = trace.filter(func(s: Array) -> bool: return s[0] >= at + 4410)[0]
	var want: float = 0.8 * exp(-3.0 * (later[0] - at) / RATE / 0.1)   # the kick has velocity 0.8
	check("the decay is in seconds at the new tempo", absf(later[1] - want) < 0.005, "%f %f" % [later[1], want])

func _test_anticipation() -> void:
	_make()
	var node := _add({"instruments": PackedStringArray(["kick"]), "anticipate_ms": 100.0, "attack_ms": 100.0, "decay_ms": 50.0})
	_play()
	var beat := RATE / 4
	_trace(node, beat - 6000, 735)
	_step(_at(beat - 4410 - 100))
	check("anticipation: not before its time", node.get_value() < 0.01, str(node.get_value()))
	_step(_at(beat - 2205))
	check("anticipation: half way up half way there", absf(node.get_value() - 0.4) < 0.01, str(node.get_value()))
	_step(_at(beat))
	check("anticipation: the peak is on the hit", absf(node.get_value() - 0.8) < 0.001, str(node.get_value()))
	check("anticipation: the signal is on the hit", hits.size() == 2 and absi(hits[1]["frame"] - beat) <= 1, str(hits))
	# Across a bar line, where the notes were asked for long before.
	_step(_at(RATE - 2205))
	check("anticipation across a bar line", absf(node.get_value() - 0.4) < 0.01, str(node.get_value()))

func _test_filters() -> void:
	var heard := func(settings: Dictionary) -> Array:
		_make()
		var node := _add(settings)
		_play()
		_trace(node, RATE - 2000, 735)
		var names: Array = []
		for h: Dictionary in hits:
			if not names.has(h["instrument"]):
				names.append(h["instrument"])
		names.sort()
		return names
	check("no filter: every instrument", heard.call({}) == ["bass", "hat", "kick"], str(heard.call({})))
	check("instruments", heard.call({"instruments": PackedStringArray(["bass"])}) == ["bass"])
	check("role", heard.call({"role": "drums"}) == ["hat", "kick"])
	check("role and instruments together", heard.call({"role": "drums", "instruments": PackedStringArray(["bass"])}) == ["bass", "hat", "kick"])
	_make()
	var soft := _add({"instruments": PackedStringArray(["hat"])})
	var full := _add({"instruments": PackedStringArray(["hat"]), "use_velocity": false})
	_play()
	_step(0)
	_step(_at(0))
	check("velocity is the peak", absf(soft.get_value() - 0.4) < 0.001 and absf(full.get_value() - 1.0) < 0.001,
			"%f %f" % [soft.get_value(), full.get_value()])
	check("two nodes on one player both get the hits", hits.size() == 2, str(hits.size()))

func _test_frame_rates() -> void:
	var run := func(by: int) -> Array:
		_make()
		var node := _add({"role": "drums", "anticipate_ms": 80.0, "decay_ms": 300.0})
		_play()
		var out: Array = []
		for i in range(1, 30):
			while clock - cp.transport.origin_frame < i * 4000:
				_step(mini(by, _at(i * 4000)))
			out.append(node.get_value())
		return out
	var slow: Array = run.call(1470)
	var fast: Array = run.call(306)
	var worst := 0.0
	for i in slow.size():
		worst = maxf(worst, absf(slow[i] - fast[i]))
	check("30 and 144 fps: the same values at the same times", worst < 0.001 and slow.max() > 0.5 and slow.min() < 0.3,
			"%f %f %f" % [worst, slow.min(), slow.max()])

func _test_state_switch() -> void:
	_make()
	var node := _add({"role": "drums", "anticipate_ms": 100.0, "decay_ms": 30.0})
	_play()
	_trace(node, RATE / 2, 735)
	cp.set_state("b")
	_trace(node, RATE - 2646, 735)
	_step(_at(RATE - 2205))
	check("state switch: the new state's hit is anticipated", absf(node.get_value() - 0.4) < 0.01, str(node.get_value()))
	hits.clear()
	_trace(node, 2 * RATE - 2000, 735)
	var names: Array = hits.map(func(h: Dictionary) -> String: return h["instrument"])
	check("state switch: only the new state's notes, each once", names == ["snare", "snare", "snare", "snare"], str(names))
	# Started again while playing.
	_play()
	hits.clear()
	_trace(node, RATE - 2000, 735)
	check("play() again starts over", hits.size() == 6, str(hits.size()))

func _test_targets() -> void:
	_make()
	var sprite := Sprite2D.new()
	sprite.scale = Vector2(2.0, 3.0)
	sprite.modulate = Color(0.5, 1.0, 1.0, 0.5)
	var light := PointLight2D.new()
	light.energy = 7.0
	var rect := ColorRect.new()
	var material := ShaderMaterial.new()
	material.shader = Shader.new()
	material.shader.code = SHADER
	rect.material = material
	var mesh := MeshInstance3D.new()
	mesh.mesh = QuadMesh.new()
	var surface := ShaderMaterial.new()
	surface.shader = Shader.new()
	surface.shader.code = "shader_type spatial; uniform float glow = 0.25; uniform vec3 tint = vec3(0.2, 0.4, 0.6); void fragment() { ALBEDO = tint * glow; }"
	mesh.mesh.surface_set_material(0, surface)
	for n: Node in [sprite, light, rect, mesh]:
		root.add_child(n)
		nodes.append(n)
	var kick := {"instruments": PackedStringArray(["kick"]), "use_velocity": false}
	var energy := _add(kick.merged({"target": light, "target_property": ^"energy", "minimum": 1.0, "maximum": 3.0}))
	_add(kick.merged({"target": sprite, "target_property": ^"scale", "minimum": 1.0, "maximum": 1.5}))
	_add(kick.merged({"target": sprite, "target_property": ^"modulate", "minimum": 0.5, "maximum": 1.0}))
	_add(kick.merged({"target": sprite, "target_property": ^"position:x", "maximum": 10.0}))
	_add(kick.merged({"target": rect, "shader_uniform": &"glow", "minimum": 0.1, "maximum": 0.9}))
	_add(kick.merged({"target": mesh, "shader_uniform": &"glow"}))
	_add(kick.merged({"target": mesh, "shader_uniform": &"tint", "maximum": 2.0}))
	_step(0)
	check("a color keeps its alpha at any factor", sprite.modulate.is_equal_approx(Color(0.25, 0.5, 0.5, 0.5)), str(sprite.modulate))
	check("before the music: the minimum", light.energy == 1.0 and is_equal_approx(material.get_shader_parameter("glow"), 0.1), str(light.energy))
	_play()
	_step(0)
	_step(_at(0))
	check("float property", is_equal_approx(light.energy, 3.0), str(light.energy))
	check("vector property: its own value times the output", sprite.scale.is_equal_approx(Vector2(3.0, 4.5)), str(sprite.scale))
	check("color property: alpha kept", sprite.modulate.is_equal_approx(Color(0.5, 1.0, 1.0, 0.5)), str(sprite.modulate))
	check("sub-property", is_equal_approx(sprite.position.x, 10.0), str(sprite.position))
	check("shader uniform", is_equal_approx(material.get_shader_parameter("glow"), 0.9), str(material.get_shader_parameter("glow")))
	check("a mesh's surface material", is_equal_approx(surface.get_shader_parameter("glow"), 1.0), str(surface.get_shader_parameter("glow")))
	var tint: Variant = surface.get_shader_parameter("tint")
	check("a vector uniform stays a vector", tint is Vector3 and tint.length() > 1.0, str(tint))
	_step(_at(8000))
	var between: float = 1.0 + 2.0 * energy.get_value()
	check("mapped between minimum and maximum", is_equal_approx(light.energy, between) and between > 1.1 and between < 2.9, str(light.energy))
	# Stopped: the envelope falls in the game's time, then the minimum stays.
	cp.stop()
	var changes: Array = []
	energy.value_changed.connect(func(v: float) -> void: changes.append(v))
	var before: float = energy.get_value()
	_step(2000)
	check("stopped: it keeps falling", energy.get_value() < before and energy.get_value() > 0.0, "%f %f" % [before, energy.get_value()])
	for i in 60:
		_step(2000)
	check("stopped: at the minimum", energy.get_value() == 0.0 and light.energy == 1.0 and changes.back() == 0.0, str(light.energy))
	light.energy = 5.0
	_step(2000)
	check("at rest nothing is written", light.energy == 5.0)

func _test_restore() -> void:
	_make()
	var light := PointLight2D.new()
	light.energy = 7.0
	var other := PointLight2D.new()
	other.energy = 9.0
	var rect := ColorRect.new()
	var material := ShaderMaterial.new()
	material.shader = Shader.new()
	material.shader.code = SHADER
	rect.material = material
	for n: Node in [light, other, rect]:
		root.add_child(n)
		nodes.append(n)
	var node := _add({"target": light, "target_property": ^"energy"})
	var glow := _add({"target": rect, "shader_uniform": &"glow"})
	_play()
	_step(0)
	_step(_at(0))
	node.process_mode = Node.PROCESS_MODE_DISABLED
	check("disabled: the property is put back", light.energy == 7.0 and node.get_value() == 0.0, str(light.energy))
	node.process_mode = Node.PROCESS_MODE_INHERIT
	_step(100)
	check("enabled again: it follows", light.energy != 7.0, str(light.energy))
	node.target = other
	check("another target: the old one is put back", light.energy == 7.0, str(light.energy))
	_step(100)
	root.remove_child(node)
	root.remove_child(glow)
	check("leaving the tree: put back", other.energy == 9.0 and material.get_shader_parameter("glow") == null,
			"%f %s" % [other.energy, material.get_shader_parameter("glow")])
	root.add_child(node)
	root.add_child(glow)
	var errors := ErrorCount.new()
	OS.add_logger(errors)
	_step(100)
	other.free()
	rect.free()
	_step(100)
	_step(RATE)
	cp.free()
	for i in 3:
		node._process(0.1)
		glow._process(0.1)
	node.free()
	OS.remove_logger(errors)
	check("freed target and player: no errors", errors.errors == 0, str(errors.messages))
	# The parent is the player when none is set.
	_make()
	var child: Node = Reactive.new()
	cp.add_child(child)
	child.set_process(false)
	_play()
	_step(0)
	child._process(0.0)
	_step(_at(0))
	child._process(0.0)
	check("the parent player is followed", child.get_value() > 0.7, str(child.get_value()))

func _test_warnings() -> void:
	_make()
	var node: Node = Reactive.new()
	nodes.append(node)
	root.add_child(node)
	var has := func(part: String) -> bool:
		return Array(node._get_configuration_warnings()).any(func(w: String) -> bool: return part in w)
	check("warns: no player and no target", has.call("CuePlayer") and has.call("No target"))
	node.player = cp
	var light := PointLight2D.new()
	nodes.append(light)
	root.add_child(light)
	node.target = light
	check("warns: nothing to set", has.call("target_property") and not has.call("CuePlayer"))
	node.target_property = ^"brightness"
	check("warns: unknown property", has.call("brightness"))
	node.target_property = ^"energy"
	check("no warning for a good setup", node._get_configuration_warnings().is_empty(), str(node._get_configuration_warnings()))
	node.shader_uniform = &"glow"
	check("warns: no shader material", has.call("ShaderMaterial"))

class ErrorCount extends Logger:
	var errors := 0
	var messages: Array[String] = []
	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		errors += 1
		messages.append(code + " " + rationale)
