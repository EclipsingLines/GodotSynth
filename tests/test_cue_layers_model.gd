extends SceneTree
# The sound of layers, crossfades and bound gains against a model of the documented rules, over
# random switches, params, window lengths, tempo changes and long frames (fixed seeds).
# Run: bash tests/verify.sh --no-build tests/test_cue_layers_model.gd
#
# Every group (a state or a layer) is rendered on its own, once as the cue has it and once with
# all gains held at 1 and the same events. The first must be the second times the model's gain.
# Around a long frame and a tempo change the two may differ; there, and everywhere, the sound
# must not step. A last run plays on a CuePlayer with a long frame in the middle of a fade.

const ParserScript = preload("res://addons/godot_synth/cue/cue_parser.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const ScanScript = preload("res://addons/godot_synth/cue/cue_scan.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const OfflineSinkScript = preload("res://addons/godot_synth/cue/cue_offline_sink.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const ConductorScript = preload("res://addons/godot_synth/cue/cue_conductor.gd")

const SR := 22050
const CPS := 1.0              # at "tempo 240"
const CYCLES := 9.0
const SHORT := 256            # frames: the shortest ramp of the rules
const AHEAD := 0.25           # cycles a window reaches past the audio, more than it advances
const TEMPO_SLACK := 0.4      # cycles around a tempo change that are not compared
const SEEDS: Array[int] = [1, 2, 3, 4]

const CUE := """tempo 240
param p 0..1 = 0
param v 0..1 = 1
state a:
  note("45*8").s("bass")
  layer l when p > 0.5 margin 0.1 fade 1.5:
    note("57*8").s("lead")
state b:
  note("48*8").s("bass")
  layer l when p < 0.4 margin 0.1 fade 0.5:
    note("69*8").s("lead")
state x:
  silence
transition a -> b on beat fade 0.75 sync
transition b -> a on now fade 1.5
transition a -> x on now
transition x -> a on beat fade 0.5
transition b -> x on beat fade 2
transition x -> b on now
bind bass.gain <- v 0.2..1
bind lead.gain <- v 0.3..1
"""

# A gain over the cycles: points joined by straight lines, two on one cycle being a step.
class Line:
	var at: PackedFloat64Array = [0.0]
	var gain: PackedFloat64Array = [1.0]

	func value(c: float) -> float:
		var i := at.size() - 1
		while i > 0 and at[i] > c:
			i -= 1
		if i == at.size() - 1 or at[i + 1] <= at[i]:
			return gain[i]
		return lerpf(gain[i], gain[i + 1], clampf((c - at[i]) / (at[i + 1] - at[i]), 0.0, 1.0))

	# From `from` on, towards `to` until `end` (a step when end <= from).
	func ramp(from: float, to: float, end: float) -> void:
		var now := value(from)
		while at.size() > 0 and at[at.size() - 1] > from:
			at.remove_at(at.size() - 1)
			gain.remove_at(gain.size() - 1)
		at.append(from)
		gain.append(now)
		at.append(maxf(from, end))
		gain.append(to)

	# Drops what has not begun by `c`: the piece that has begun runs to its end.
	func cut(c: float) -> void:
		var i := 1
		while i < at.size() and at[i] < c:
			i += 1
		at.resize(mini(at.size(), i + 1))
		gain.resize(at.size())

# The documented rules, one window at a time. It knows nothing of the conductor.
class Model:
	var transport: SynthTransport
	var state_gain := {"a": Line.new(), "b": Line.new(), "x": Line.new()}
	var layer_gain := {"a#l": Line.new(), "b#l": Line.new()}
	var bass := Line.new()
	var lead := Line.new()
	var params := {"p": 0.0, "v": 1.0}
	var on := {"a#l": false, "b#l": false}
	var current := "a"
	var playing_until := {"a": INF, "b": -INF, "x": -INF}
	var entered := {"a": true}
	var pending := {}
	var done := 0.0
	var first := true
	var known_steps: Array[float] = []   # cycles, see _switch()

	func _init(p_transport: SynthTransport) -> void:
		transport = p_transport

	func set_state(name: String) -> void:
		if name == current:
			pending = {}
			return
		# [quant in cycles (0: now), fade]
		var rules := {"a>b": [0.25, 0.75], "b>a": [0.0, 1.5], "a>x": [0.0, 0.0], "x>a": [0.25, 0.5], "b>x": [0.25, 2.0], "x>b": [0.0, 0.0]}
		var rule: Array = rules[current + ">" + name]
		var quant: float = rule[0]
		pending = {"to": name, "t": done if quant == 0.0 else ceilf(done / quant - 1.0e-9) * quant, "fade": rule[1]}

	func cycles_of(frames: int, at: float) -> float:
		return float(frames) / maxi(1, transport.cycle_to_frame(at + 1.0) - transport.cycle_to_frame(at))

	func window(from: float, to: float) -> void:
		var switching: bool = not pending.is_empty() and pending["t"] < to
		_layers(from, switching)
		if switching:
			_switch(from)
		_binds(from, to)
		first = false
		done = to

	func _layers(from: float, switching: bool) -> void:
		for group: String in layer_gain:
			var state := group.get_slice("#", 0)
			var was: bool = on[group]
			var p: float = params["p"]
			if group == "a#l":
				on[group] = p > 0.5 or (was and p > 0.4 + 1.0e-6)
			else:
				on[group] = p < 0.4 or (was and p < 0.5 - 1.0e-6)
			var target := 1.0 if on[group] else 0.0
			var line: Line = layer_gain[group]
			if first:
				line.ramp(from, target, from)
				continue
			var entering: bool = switching and pending["to"] == state
			var look: float = pending["t"] if entering else from
			if state == current or playing_until[state] > look:
				if on[group] != was:
					var rate := 1.5 if group == "a#l" else 0.5
					line.ramp(from, target, from + maxf(absf(target - line.value(from)) * rate, cycles_of(SHORT, from)))
				continue
			var unfinished: bool = line.gain[line.gain.size() - 1] != target or line.at[line.at.size() - 1] > look
			if on[group] == was and not (entering and unfinished):
				continue
			if not entered.has(state) or (state_gain[state] as Line).value(look) <= 1.0e-6:
				line.ramp(look, target, look)
			else:
				line.ramp(from, target, from + cycles_of(SHORT, from))

	func _switch(from: float) -> void:
		var t: float = pending["t"]
		var to: String = pending["to"]
		var fade: float = pending["fade"]
		var old := current
		var up: Line = state_gain[to]
		var down: Line = state_gain[old]
		var got := up.value(t)
		var goes_on: bool = playing_until[to] > from and got > 1.0e-6
		var left := down.value(t)
		up.cut(t)
		down.cut(t)
		if fade > 0.0:
			if not goes_on:
				# A state left by a hard cut and entered with a fade while its notes still ring
				# goes to 0 at once, as it did before layers.
				if got > 0.0:
					known_steps.append(t)
				up.ramp(t, 0.0, t)
			var start := asin(minf(got, 1.0)) if goes_on else 0.0
			for i: int in range(1, 17):
				var x := i / 16.0
				var c0 := t + fade * (i - 1) / 16.0
				var c1 := t + fade * i / 16.0
				up.ramp(c0, 1.0 if i == 16 else sin(start + (PI / 2.0 - start) * x), c1)
				down.ramp(c0, 0.0 if i == 16 else left * cos(x * PI / 2.0), c1)
		elif goes_on:
			up.ramp(t, 1.0, t + cycles_of(SHORT, t))
		else:
			up.ramp(t, 1.0, t)
		playing_until[old] = t + fade
		playing_until[to] = INF
		entered[to] = true
		current = to
		pending = {}

	func _binds(from: float, to: float) -> void:
		var window := transport.cycle_to_frame(to) - transport.cycle_to_frame(from)
		for bind: Array in [[bass, 0.2], [lead, 0.3]]:
			var line: Line = bind[0]
			var want := lerpf(bind[1], 1.0, params["v"])
			if first:
				line.ramp(from, want, from)
			elif want != line.gain[line.gain.size() - 1]:
				line.ramp(from, want, from + cycles_of(maxi(SHORT, window), from))

	func gain(group: String, c: float) -> float:
		var state := group.get_slice("#", 0)
		var out: float = (state_gain[state] as Line).value(c)
		if group.contains("#"):
			out *= (layer_gain[group] as Line).value(c)
			return out * lead.value(c)
		return out * bass.value(c)

# Only one group has players: what is sent to the others goes nowhere.
class Only extends OfflineSinkScript:
	func _warn_unknown(_name: String) -> void:
		pass

class Flat extends Only:
	func _group_ramp(group: String, _gain: float, frame: int, ramp_frames: int, stage: int) -> void:
		super(group, 1.0, frame, ramp_frames, stage)

	func level_gain_ramp(track: String, _gain: float, frame: int, ramp_frames: int) -> void:
		super(track, 1.0, frame, ramp_frames)

# A held note fades out over 2 cycles, and the frame that asks for it lasts 700 ms. The fade
# must end where the music has it, without a step.
class Live extends Node:
	const LOOKAHEAD := 0.3
	const CUE := """tempo 240
param p 0..1 = 1
state a:
  layer l when p > 0.5 fade 2:
    note("57").s("lead").slow(8)
"""
	var test: SceneTree
	var player: PlayerScript
	var capture := AudioEffectCapture.new()
	var captured := PackedVector2Array()
	var changed_at := -1.0     # the cycle the change is applied at
	var waited := 0.0
	var started := false

	func _init(p_test: SceneTree) -> void:
		test = p_test

	func _ready() -> void:
		AudioServer.add_bus()
		AudioServer.set_bus_name(AudioServer.bus_count - 1, "stalled")
		capture.buffer_length = 8.0
		AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)
		player = PlayerScript.new()
		add_child(player)
		player.bus = &"stalled"
		player.lookahead = LOOKAHEAD
		player.load_source(CUE)

	func _process(delta: float) -> void:
		waited += minf(delta, 0.1)
		var available := capture.get_frames_available()
		if available > 0:
			captured.append_array(capture.get_buffer(available))
		if not started:
			if waited < 0.2:
				return
			capture.clear_buffer()
			captured.clear()
			player.play()
			started = true
			return
		var at := player.get_current_cycle()
		if changed_at < 0.0 and at > 0.5:
			changed_at = player.conductor.get_scheduled_to()
			player.set_param("p", 0.0)
			OS.delay_msec(700)
		elif (at > 3.4 and changed_at >= 0.0) or waited > 30.0:
			judge()
			player.stop()
			test.finish()

	func judge() -> void:
		var rate := AudioServer.get_mix_rate()
		var begin := 0
		while begin < captured.size() and captured[begin] == Vector2.ZERO:
			begin += 1
		# Loudness and largest step between two cycles of the music.
		var peak := func(from: float, to: float, step: bool) -> float:
			var out := 0.0
			for i: int in range(begin + maxi(1, roundi(from * rate)), mini(captured.size(), begin + roundi(to * rate))):
				out = maxf(out, absf(captured[i].x - (captured[i - 1].x if step else 0.0)))
			return out
		var end := changed_at + 2.0
		var before: float = peak.call(end - 0.3, end - 0.1, false)
		var after: float = peak.call(end + 0.05, end + 0.4, false)
		test.check("live: after a long frame the fade ends on time", changed_at >= 0.0 and before > 0.001 and after < 1.0e-5, "peak %f before the end, %f after" % [before, after])
		var usual: float = peak.call(0.1, 0.5, true)
		var worst: float = peak.call(0.5, end + 0.4, true)
		test.check("live: and without a step", worst < usual + 0.003, "%f, %f before" % [worst, usual])

var catalog: CueCatalog
var failures: Array[String] = []

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

# What happens before each window: the frames the audio runs on alone first (a long frame) and
# the calls of the game.
func script_of(seed_value: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var out: Array = []
	for i: int in range(400):
		var tick := {"advance": [1.0 / 64.0, 1.0 / 32.0, 0.07, 0.2][rng.randi() % 4], "stall": 0.0, "calls": []}
		if i > 4:
			if rng.randf() < 0.12:
				tick["calls"].append(["p", [0.0, 0.2, 0.4, 0.45, 0.5, 0.55, 0.8, 1.0][rng.randi() % 8]])
			if rng.randf() < 0.05:
				tick["calls"].append(["v", [0.0, 0.25, 0.5, 1.0][rng.randi() % 4]])
			if rng.randf() < 0.1:
				tick["calls"].append(["state", ["a", "b", "x"][rng.randi() % 3]])
			if rng.randf() < 0.015:
				tick["calls"].append(["tempo", [0.6, 1.0, 1.7, 3.0][rng.randi() % 4]])
			if rng.randf() < 0.02:
				tick["stall"] = 0.2 + rng.randf() * 0.6
		out.append(tick)
	return out

# Renders `group` of the script. `model` (with its own transport) follows the same windows and
# calls, and `unsure` collects the [from, to] cycles that are not compared.
func render(script: Array, group: String, flat: bool, transport: SynthTransport, model: Model, unsure: Array) -> PackedVector2Array:
	var parsed: Dictionary = ParserScript.parse(CUE)
	var scan: Dictionary = ScanScript.instruments(parsed["ast"])
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var sink: Only = Flat.new(mixer) if flat else Only.new(mixer)
	for key: String in scan:
		sink.register_group(key)
	for instrument: String in scan[group]:
		sink.register_track(group, instrument, mixer.add_track(catalog.create_configuration(instrument), catalog.polyphony(instrument)))
	transport.reset_tempo(CPS)
	var conductor := ConductorScript.new(LibScript.compile(parsed["ast"], 0), catalog, sink, transport.cycle_to_frame, scan)
	conductor.start()
	var out := PackedVector2Array()
	var done := 0.0
	for tick: Dictionary in script:
		if transport.frame_to_cycle(out.size()) >= CYCLES:
			break
		for call: Array in tick["calls"]:
			match call[0]:
				"state":
					conductor.set_state(call[1])
					if model != null:
						model.set_state(call[1])
				"tempo":
					transport._scheduled_to = done   # the windows here are not from poll_window()
					transport.set_cps(call[1])
					unsure.append([ceilf(done) - TEMPO_SLACK, ceilf(done) + TEMPO_SLACK])
				_:
					conductor.set_param(call[0], call[1])
					if model != null:
						model.params[call[0]] = call[1]
		if tick["stall"] > 0.0:
			out.append_array(mixer.render(roundi(float(tick["stall"]) * SR)))
		var to := transport.frame_to_cycle(out.size()) + AHEAD
		if to > done:
			if tick["stall"] > 0.0:
				unsure.append([done, to])
			conductor.process_window(done, to)
			if model != null:
				model.window(done, to)
			done = to
		var next := transport.cycle_to_frame(transport.frame_to_cycle(out.size()) + float(tick["advance"]))
		out.append_array(mixer.render(maxi(1, next - out.size())))
	return out

func largest_step(frames: PackedVector2Array, but_at: Array[int] = []) -> float:
	var out := 0.0
	for i: int in range(1, frames.size()):
		if i in but_at:
			continue
		out = maxf(out, absf(frames[i].x - frames[i - 1].x))
	return out

func _initialize() -> void:
	catalog = CatalogScript.load_default()
	var transport := SynthTransport.new()
	transport.sample_rate = SR
	var compared := 0
	var stalls := 0
	for seed_value: int in SEEDS:
		var script := script_of(seed_value)
		for group: String in ["a", "a#l", "b", "b#l"]:
			var model := Model.new(transport)
			var unsure: Array = []
			var got := render(script, group, false, transport, model, unsure)
			var reference := render(script, group, true, transport, null, [])
			var worst := 0.0
			var worst_at := 0.0
			var audible := 0
			# The frames' cycles under the tempo map as the run left it.
			for i: int in range(got.size()):
				var c := transport.frame_to_cycle(i)
				if unsure.any(func(span: Array) -> bool: return c >= span[0] and c <= span[1]):
					continue
				var want := reference[i] * model.gain(group, c)
				var error := maxf(absf(got[i].x - want.x), absf(got[i].y - want.y))
				if error > worst:
					worst = error
					worst_at = c
				audible += 1 if want != Vector2.ZERO else 0
			compared += audible
			stalls += script.filter(func(tick: Dictionary) -> bool: return tick["stall"] > 0.0).size()
			check("seed %d, %s: the gain is the model's" % [seed_value, group], worst < 2.0e-3, "%f at cycle %f" % [worst, worst_at])
			var known: Array[int] = []
			for c: float in model.known_steps:
				known.append(transport.cycle_to_frame(c))
			var steps := largest_step(got, known)
			check("seed %d, %s: no step" % [seed_value, group], steps < largest_step(reference) * 1.05 + 0.003, "%f, %f without gains" % [steps, largest_step(reference)])
	check("the runs had sound to compare and long frames", compared > 20 * SR and stalls > 8, "%d samples, %d long frames" % [compared, stalls])
	transport.free()
	root.add_child.call_deferred(Live.new(self))

func finish() -> void:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
