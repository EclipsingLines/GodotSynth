extends SceneTree
# Inspector logic (ranges, ADSR handle maths and dragging), the range hints the stock editors
# rely on, and preset values reading back.
# Run: Godot --headless --path project -s ../tests/test_inspectors.gd
# Exits with code 0 when every check passes, 1 otherwise.

const Math := preload("res://addons/godot_synth/inspectors/inspector_math.gd")
const Drag := preload("res://addons/godot_synth/inspectors/adsr_drag.gd")

const PLOT := Rect2(10.0, 10.0, 300.0, 70.0)
const HIT := 10.0
const THRESHOLD := 4.0

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func property_info(object: Object, name: String) -> Dictionary:
	for info in object.get_property_list():
		if info.name == name:
			return info
	return {}

func test_amount_range() -> void:
	for type: int in [Math.ADDITIVE, Math.ABSOLUTE, Math.GATE]:
		var bounds := Math.amount_range(type, 20.0, 20000.0)
		check("amount range type %d" % type, bounds == Vector2(-19980.0, 19980.0), str(bounds))
	var ratio := Math.amount_range(Math.MULTIPLICATIVE, 20.0, 20000.0)
	check("amount range multiplicative is a ratio", ratio == Vector2(-4.0, 4.0), str(ratio))

# An amount the preset ships with must survive the slider's bounds, both inside
# the normal range and outside it.
func test_preset_amount() -> void:
	var config := VASynthConfiguration.new()
	config.preset = SnareDrumPreset.new()
	var cutoff: ModulatedParameter = config.effect_chain.get_effects()[0].get_parameter("cutoff")
	check("preset amount -1000 loads", cutoff.mod_amount == -1000.0, str(cutoff.mod_amount))

	for limits: Vector2 in [Vector2(20.0, 20000.0), Vector2(0.0, 1.0)]:
		var bounds := Math.amount_range(cutoff.mod_type, limits.x, limits.y)
		var step := Math.step_for(bounds)
		bounds = Math.fit_bounds(bounds, cutoff.mod_amount, step)
		var slider: Range = EditorSpinSlider.new() if ClassDB.can_instantiate("EditorSpinSlider") else HSlider.new()
		slider.step = step
		slider.min_value = bounds.x
		slider.max_value = bounds.y
		slider.set_value_no_signal(cutoff.mod_amount)
		check("-1000 kept by a slider with limits %s" % limits, is_equal_approx(slider.value, -1000.0), "%s in %s" % [slider.value, bounds])
		slider.free()

	var path := "user://test_inspectors.tres"
	ResourceSaver.save(cutoff, path)
	var loaded: ModulatedParameter = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	check("-1000 kept through save and load", loaded.mod_amount == -1000.0, str(loaded.mod_amount))
	DirAccess.remove_absolute(path)

	var inside := Math.fit_bounds(Vector2(-1.0, 1.0), 0.5, 0.0001)
	check("bounds unchanged for a value inside", inside.is_equal_approx(Vector2(-1.0, 1.0)), str(inside))
	var above := Math.fit_bounds(Vector2(0.0, 1.0), 300.0, 0.0001)
	check("bounds widen for a value above", is_equal_approx(above.y, 300.0) and above.x == 0.0, str(above))

func test_pitch() -> void:
	var config := VASynthConfiguration.new()
	var hint: String = property_info(config, "pitch").hint_string
	var parts := hint.split(",")
	check("pitch hint covers -24..24", float(parts[0]) == -24.0 and float(parts[1]) == 24.0, hint)
	check("pitch hint keeps values outside", "or_less" in parts and "or_greater" in parts, hint)

	config.preset = LaserBeamPreset.new()
	var parameter := config.pitch_modulation
	check("preset pitch reads back", config.pitch == parameter.base_value and parameter.mod_min == -48.0 and parameter.mod_max == 48.0,
			"%s %s %s..%s" % [config.pitch, parameter.base_value, parameter.mod_min, parameter.mod_max])
	config.pitch = -12.0
	check("negative pitch is stored", parameter.base_value == -12.0, str(parameter.base_value))

func test_modulation_span() -> void:
	var cases := [
		["additive envelope", Math.modulation_span(0.5, 0.25, Math.ADDITIVE, false, Vector2(0.0, 1.0), 0.0, 1.0), Vector2(0.5, 0.75)],
		["additive LFO", Math.modulation_span(0.5, 0.25, Math.ADDITIVE, false, Vector2(-1.0, 1.0), 0.0, 1.0), Vector2(0.25, 0.75)],
		["negative amount", Math.modulation_span(2000.0, -1000.0, Math.ADDITIVE, false, Vector2(0.0, 1.0), 20.0, 20000.0), Vector2(1000.0, 2000.0)],
		["multiplicative inverted", Math.modulation_span(100.0, -1.0, Math.MULTIPLICATIVE, true, Vector2(0.0, 1.0), 0.0, 200.0), Vector2(0.0, 100.0)],
		["absolute", Math.modulation_span(0.0, 12.0, Math.ABSOLUTE, false, Vector2(0.0, 1.0), -24.0, 24.0), Vector2(0.0, 12.0)],
		["gate", Math.modulation_span(0.2, 0.5, Math.GATE, false, Vector2(0.0, 1.0), 0.0, 1.0), Vector2(0.2, 0.7)],
	]
	for c: Array in cases:
		check("span " + c[0], (c[1] as Vector2).is_equal_approx(c[2]), "%s, expected %s" % [c[1], c[2]])

func test_adsr_handles() -> void:
	var values := {"attack": 0.2, "decay": 0.4, "sustain_level": 0.6, "release": 0.8}
	var plot := Rect2(10.0, 10.0, 300.0, 70.0)
	var span := Math.view_span(values)
	var positions := Math.handle_positions(values, span, plot)
	for handle: String in positions:
		var back := Math.value_from_position(handle, positions[handle], values, span, plot)
		check("round trip " + handle, is_equal_approx(back, values[handle]), "%s, expected %s" % [back, values[handle]])
		check("pick " + handle, Math.pick_handle(positions[handle], positions, 10.0) == handle, handle)
		var low := Math.value_from_position(handle, Vector2(-10000.0, 10000.0), values, span, plot)
		var high := Math.value_from_position(handle, Vector2(10000.0, -10000.0), values, span, plot)
		var limits := Vector2(0.0, 1.0) if handle == "sustain_level" else Vector2(Math.MIN_TIME, Math.MAX_TIME)
		check("clamp " + handle, is_equal_approx(low, limits.x) and is_equal_approx(high, limits.y), "%s..%s" % [low, high])
		# The clamped value must be one the resource accepts unchanged.
		var adsr := ADSR.new()
		adsr.set(handle, low)
		check("resource keeps minimum " + handle, is_equal_approx(adsr.get(handle), low), str(adsr.get(handle)))
	check("no handle far away", Math.pick_handle(Vector2(-100.0, -100.0), positions, 10.0) == "", "picked one")

	var times := Math.label_times(values)
	var expected: Array[float] = [0.1, 0.4, 0.85, 1.5]
	for i in 4:
		check("label %s at its stage middle" % "ADSR"[i], is_equal_approx(times[i], expected[i]), "%s, expected %s" % [times[i], expected[i]])

func envelope(release: float) -> Dictionary:
	return {"attack": 0.2, "decay": 0.4, "sustain_level": 0.6, "release": release}

# A drag that has just grabbed the named handle, and where it grabbed it.
func grab(values: Dictionary, handle: String) -> Array:
	var drag := Drag.new()
	var pos: Vector2 = Math.handle_positions(values, Math.view_span(values), PLOT)[handle]
	drag.start(pos, values, PLOT, HIT, THRESHOLD)
	return [drag, pos]

# The change committed after moving the handle through the given offsets.
func dragged(values: Dictionary, handle: String, offsets: Array[Vector2]) -> Dictionary:
	var grabbed := grab(values, handle)
	var drag: Drag = grabbed[0]
	for offset in offsets:
		drag.move((grabbed[1] as Vector2) + offset, PLOT, true)
	return drag.commit(values)

func test_drag_commit() -> void:
	var values := envelope(0.8)
	var change := dragged(values, "release", [Vector2(-40.0, 0.0)])
	check("drag commits one change", change.get("property") == "release" and change.get("from") == 0.8 and change.get("to", 1.0) < 0.8, str(change))
	check("drag leaves the input alone", values.release == 0.8, str(values))
	change = dragged(values, "sustain_level", [Vector2(0.0, 20.0)])
	check("sustain drag commits", change.get("property") == "sustain_level" and change.get("to", 1.0) < 0.6, str(change))
	check("still click writes nothing", dragged(values, "release", []).is_empty(), "wrote")
	check("no handle, no drag", not Drag.new().start(Vector2(-100.0, -100.0), values, PLOT, HIT, THRESHOLD), "started")

func test_drag_long_stage() -> void:
	var values := envelope(8.0)
	var cases: Dictionary[String, Array] = {
		"1 px outwards": [Vector2(1.0, 0.0)],
		"shaky click": [Vector2(-2.0, 1.0)],
		"there and back": [Vector2(5.0, 0.0), Vector2.ZERO],
		"far outwards": [Vector2(100.0, 0.0)],
	}
	for name: String in cases:
		var offsets: Array[Vector2] = []
		offsets.assign(cases[name])
		var change := dragged(values, "release", offsets)
		check("8 s release kept: " + name, change.is_empty(), str(change))
	var shorter := dragged(values, "release", [Vector2(-40.0, 0.0)])
	check("8 s release can be shortened", shorter.get("to", 9.0) > Math.MAX_TIME and shorter.get("to", 9.0) < 8.0, str(shorter))
	var back := grab(values, "release")
	var drag: Drag = back[0]
	drag.move((back[1] as Vector2) - Vector2(100.0, 0.0), PLOT, true)
	drag.move((back[1] as Vector2) + Vector2(100.0, 0.0), PLOT, true)
	check("8 s release can be dragged back up", drag.values.release == 8.0, str(drag.values.release))
	var short := dragged(envelope(0.8), "release", [Vector2(10000.0, 0.0)])
	check("shorter stage still stops at the range limit", short.get("to") == Math.MAX_TIME, str(short))
	var unsnapped := envelope(0.80001)
	check("exact value when back at the start", dragged(unsnapped, "release", [Vector2(20.0, 0.0), Vector2(0.0, 9.0)]).is_empty(), "snapped")

func test_drag_interrupted() -> void:
	var values := envelope(0.8)
	var grabbed := grab(values, "release")
	var drag: Drag = grabbed[0]
	var pos: Vector2 = grabbed[1]
	drag.move(pos - Vector2(40.0, 0.0), PLOT, true)
	drag.cancel()
	check("cancelled drag commits nothing", not drag.is_active() and drag.commit(values).is_empty(), "wrote")

	grabbed = grab(values, "release")
	drag = grabbed[0]
	drag.move(pos - Vector2(40.0, 0.0), PLOT, true)
	drag.move(pos - Vector2(60.0, 0.0), PLOT, false)
	check("motion without the button cancels", not drag.is_active() and drag.commit(values).is_empty(), "still dragging")

	grabbed = grab(values, "release")
	drag = grabbed[0]
	drag.move(pos - Vector2(40.0, 0.0), PLOT, true)
	drag.start(Vector2(-100.0, -100.0), values, PLOT, HIT, THRESHOLD)
	check("a new click drops the old drag", not drag.is_active() and drag.commit(values).is_empty(), "still dragging")

	# An undo during the drag: of the dragged property, or of another one.
	for property: String in ["release", "attack"]:
		grabbed = grab(values, "release")
		drag = grabbed[0]
		drag.move((grabbed[1] as Vector2) - Vector2(40.0, 0.0), PLOT, true)
		var undone := values.duplicate()
		undone[property] = 0.1
		check("no commit after %s changed" % property, drag.commit(undone).is_empty(), "wrote")
		grabbed = grab(values, "release")
		drag = grabbed[0]
		drag.cancel_if_changed(values)
		check("refresh without a change keeps the drag (%s)" % property, drag.is_active(), "cancelled")
		drag.cancel_if_changed(undone)
		check("refresh after %s changed cancels" % property, not drag.is_active(), "still dragging")

# A right click on a slider sets the value the drag started from.
func test_slider_cancel() -> void:
	var limits := Vector2(-1.0, 1.0)
	var step := Math.step_for(limits)
	var slider := HSlider.new()
	slider.step = step
	var show_value := func(value: float, held: bool) -> void:
		var bounds := Math.slider_bounds(Vector2(slider.min_value, slider.max_value), Math.fit_bounds(limits, value, step), held)
		slider.min_value = bounds.x
		slider.max_value = bounds.y
		slider.set_value_no_signal(value)
	show_value.call(-1000.0, false)
	show_value.call(-895.0, true)
	check("bounds don't shrink while held", is_equal_approx(slider.min_value, -1000.0), str(slider.min_value))
	slider.value = -1000.0
	check("cancel restores -1000", is_equal_approx(slider.value, -1000.0), str(slider.value))
	show_value.call(0.5, false)
	check("bounds refit after release", Vector2(slider.min_value, slider.max_value).is_equal_approx(limits), "%s..%s" % [slider.min_value, slider.max_value])
	slider.free()

func test_source_range() -> void:
	var velocity := VelocityModSource.new()
	check("default velocity range", Math.source_range(velocity) == Vector2(0.0, 1.0), str(Math.source_range(velocity)))
	velocity.min_value = -1.0
	check("velocity range follows its limits", Math.source_range(velocity) == Vector2(-1.0, 1.0), str(Math.source_range(velocity)))
	velocity.min_value = 0.5
	velocity.bipolar = true
	check("bipolar velocity passes through 0", Math.source_range(velocity) == Vector2(0.0, 1.0), str(Math.source_range(velocity)))
	var tracking := KeyboardTrackingModSource.new()
	tracking.min_value = 2.0
	tracking.max_value = -0.5
	check("keyboard tracking range", Math.source_range(tracking) == Vector2(-0.5, 2.0), str(Math.source_range(tracking)))
	var duration := NoteDurationModSource.new()
	duration.min_value = -2.0
	check("note duration range", Math.source_range(duration).x == -2.0, str(Math.source_range(duration)))
	var lfo := LFO.new()
	lfo.amplitude = 0.5
	check("LFO range follows its amplitude", Math.source_range(lfo) == Vector2(-0.5, 0.5), str(Math.source_range(lfo)))
	var expression := SynthExpressionModSource.new()
	expression.min_value = -1.0
	expression.max_value = 3.0
	check("expression range follows its limits", Math.source_range(expression) == Vector2(-1.0, 3.0), str(Math.source_range(expression)))
	check("ADSR range", Math.source_range(ADSR.new()) == Vector2(0.0, 1.0), str(Math.source_range(ADSR.new())))

# The inspectors use the stock editors, so the class hint is what they offer.
# (A -s script can't instantiate the inspector plugins themselves.)
func test_waveforms() -> void:
	var info := property_info(LFO.new(), "wave_type")
	var names: PackedStringArray = info.hint_string.split(",")
	check("17 LFO waveforms offered", info.hint == PROPERTY_HINT_ENUM and names.size() == 17 and names[13] == "Sync Saw" and names[16] == "Pitched Noise", info.hint_string)

func _initialize() -> void:
	test_amount_range()
	test_preset_amount()
	test_pitch()
	test_modulation_span()
	test_adsr_handles()
	test_drag_commit()
	test_drag_long_stage()
	test_drag_interrupted()
	test_slider_cancel()
	test_source_range()
	test_waveforms()
	if failures.is_empty():
		print("All inspector checks passed")
		quit(0)
	else:
		print("%d check(s) failed: %s" % [failures.size(), ", ".join(failures)])
		quit(1)
