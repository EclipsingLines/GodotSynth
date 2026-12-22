extends SceneTree
# The inspector's audition strip: key geometry and mapping, held notes, debounce, change
# detection, the keys and buttons, and the preview player (heard through a capture bus).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_audition.gd
# Exits with code 0 when every check passes, 1 otherwise.

const DIR := "res://addons/godot_synth/audition/"
const Keys := preload(DIR + "audition_keys.gd")
const Notes := preload(DIR + "audition_notes.gd")
const Debounce := preload(DIR + "audition_debounce.gd")
const Changes := preload(DIR + "audition_changes.gd")
const Audition := preload(DIR + "audition_player.gd")
const Strip := preload(DIR + "audition_strip.gd")
const BUS := "AuditionTest"
# Below the engine's 5 s limit on a release, so a stop that cuts nothing still fails.
const DEADLINE_MSEC := 3000

var failures: Array[String] = []
var audition: Audition
var capture := AudioEffectCapture.new()
var wall := 0.0

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func make_config(release: float = 0.05) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.waveform_modulation = ModulatedParameter.new()
	var amplitude := ModulatedParameter.new()
	amplitude.mod_amount = 0.5
	var adsr := ADSR.new()
	adsr.attack = 0.01
	adsr.decay = 0.02
	adsr.sustain_level = 1.0
	adsr.release = release
	amplitude.source = adsr
	config.amplitude_modulation = amplitude
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -24.0
	pitch.mod_max = 24.0
	config.pitch_modulation = pitch
	config.pulse_width_modulation = ModulatedParameter.new()
	config.pulse_width = 0.5
	return config

# Everything stored in the resource and the resources it uses.
func dump(value: Variant) -> Variant:
	if value is Resource:
		var result := {"id": value.get_instance_id()}
		for info: Dictionary in value.get_property_list():
			if info.usage & PROPERTY_USAGE_STORAGE:
				result[info.name] = dump(value.get(info.name))
		return result
	if value is Array:
		return value.map(dump)
	if value is Dictionary:
		var result := {}
		for key: Variant in value:
			result[key] = dump(value[key])
		return result
	return value

# Real time: a SceneTree timer would count a slow frame that came before it.
func seconds(duration: float) -> void:
	var until := Time.get_ticks_msec() + int(duration * 1000.0)
	while Time.get_ticks_msec() < until:
		await process_frame

# Waits for a state. A slow frame only delays it, so the deadline is generous.
func wait_for(condition: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while not condition.call():
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return true

# Listens to the test bus until a sample is louder than `level`. It reads what was
# captured since the last clear_buffer(), so clear before the sound can start.
func heard(level: float = 0.05) -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while Time.get_ticks_msec() < deadline:
		await process_frame
		for frame in capture.get_buffer(capture.get_frames_available()):
			if maxf(absf(frame.x), absf(frame.y)) > level:
				return true
	return false

# Listens until there are `duration` seconds of silence in a row. Counted in mixed
# audio, not wall time: a stalled process must not pass for a silent one.
func silent(duration: float = 0.15) -> bool:
	capture.clear_buffer()
	var needed := int(duration * AudioServer.get_mix_rate())
	var quiet := 0
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while Time.get_ticks_msec() < deadline:
		await process_frame
		for frame in capture.get_buffer(capture.get_frames_available()):
			quiet = quiet + 1 if maxf(absf(frame.x), absf(frame.y)) < 0.001 else 0
			if quiet >= needed:
				return true
	return false

func restart_done() -> bool:
	return not audition.is_restart_pending()

func key_event(code: Key, pressed: bool, echo: bool = false) -> InputEventKey:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	event.echo = echo
	return event

func test_keys() -> void:
	var size := Vector2(300.0, 60.0)
	var whites := 0
	var found := true
	for offset in Keys.KEY_COUNT:
		var rect := Keys.key_rect(offset, size)
		whites += 0 if Keys.is_black(offset) else 1
		# A point only this key covers: near the bottom for white, the middle for black.
		var point := Vector2(rect.get_center().x, rect.size.y * 0.9)
		found = found and Keys.offset_at(point, size) == offset and Rect2(Vector2.ZERO, size).encloses(rect)
	check("25 keys, 15 white", whites == Keys.WHITE_COUNT, str(whites))
	check("every key is hit where it is drawn", found)
	check("outside the strip is no key", Keys.offset_at(Vector2(-1, 10), size) == -1 and Keys.offset_at(Vector2(10, 61), size) == -1)
	check("black keys lie over white ones", Keys.offset_at(Vector2(20, 5), size) == 1 and Keys.offset_at(Vector2(19, 55), size) == 0,
			"%d %d" % [Keys.offset_at(Vector2(20, 5), size), Keys.offset_at(Vector2(19, 55), size)])
	check("zero size has no keys", Keys.offset_at(Vector2.ZERO, Vector2.ZERO) == -1)
	var labels: Array = Keys.COMPUTER_KEYS.keys().map(func(code: int) -> String: return Keys.key_label(code))
	check("every key label is one character", labels.all(func(label: String) -> bool: return label.length() == 1)
			and Keys.key_label(KEY_SEMICOLON) == ";", str(labels))
	check("note names", Keys.note_name(60) == "C4" and Keys.note_name(48) == "C3" and Keys.note_name(61) == "C#4")
	check("key mapping", Keys.note_for_key(KEY_A, 48) == 48 and Keys.note_for_key(KEY_W, 48) == 49
			and Keys.note_for_key(KEY_K, 48) == 60 and Keys.note_for_key(KEY_Q, 48) == -1)
	var steps: Array = Keys.COMPUTER_KEYS.values()
	steps.sort()
	check("computer keys are chromatic", steps == range(steps.size()), str(steps))
	check("octave is limited", Keys.shift_octave(0, -1) == 0 and Keys.shift_octave(96, 1) == 96 and Keys.shift_octave(48, 1) == 60)

func test_bookkeeping() -> void:
	var notes := Notes.new()
	check("press holds", notes.press("mouse", 60, 1.0, "a") and notes.note_of("mouse") == 60)
	check("key repeat is ignored", not notes.press("mouse", 62, 1.0, "b") and notes.note_of("mouse") == 60)
	notes.press("key:1", 60, 1.0, "c")
	check("one lit note for two holders", notes.notes() == [60], str(notes.notes()))
	check("release returns the voice", notes.release("mouse") == "a" and notes.release("mouse") == null)
	check("sources by prefix", notes.sources("key:") == ["key:1"] and notes.sources("midi:").is_empty())

	var debounce := Debounce.new(0.3)
	check("debounce idle", not debounce.advance(1.0))
	debounce.request()
	debounce.advance(0.2)
	debounce.request()
	check("debounce restarts", not debounce.advance(0.2) and debounce.is_pending())
	check("debounce fires once", debounce.advance(0.2) and not debounce.advance(1.0))
	debounce.request()
	debounce.cancel()
	check("debounce cancel", not debounce.advance(1.0))

func change_of(config: SynthConfiguration, edit: Callable) -> Dictionary:
	var before := Changes.take(config)
	edit.call()
	return Changes.diff(before, Changes.take(config))

func test_changes() -> void:
	var config := make_config()
	var nothing := change_of(config, func() -> void: pass)
	check("no edit, no change", not nothing.structural and nothing.live.is_empty(), str(nothing))
	var live := change_of(config, func() -> void: config.pitch = 3.0)
	check("base value is live", not live.structural and live.live == {"pitch": 3.0}, str(live))
	var edits := {
		"waveform shape": func() -> void: config.top_waveform = (config.top_waveform + 1) % 3,
		"mod amount": func() -> void: config.pitch_modulation.mod_amount = 2.0,
		"mod type": func() -> void: config.pitch_modulation.mod_type = 1,
		"invert": func() -> void: config.pitch_modulation.invert_mod = true,
		"new source": func() -> void: config.pitch_modulation.source = LFO.new(),
		"LFO rate": func() -> void: config.pitch_modulation.source.rate = 7.0,
		"ADSR attack": func() -> void: config.amplitude_modulation.source.attack = 0.5,
		"ADSR curve": func() -> void: config.amplitude_modulation.source.release_type = 1,
		"new parameter": func() -> void: config.pitch_modulation = ModulatedParameter.new(),
		"effect chain": func() -> void: config.effect_chain = EffectChain.new(),
		"effect added": func() -> void: config.effect_chain.add_effect(LowPassFilter.new()),
		"master chain": func() -> void: config.master_effect_chain = EffectChain.new(),
		"output bus": func() -> void: config.output_bus = "Elsewhere",
		"update rate": func() -> void: config.mod_update_rate = 4,
		"phase reset": func() -> void: config.reset_phase_on_note = true,
	}
	for what: String in edits:
		var change := change_of(config, edits[what])
		check("structural: " + what, change.structural, str(change))

	var chain := EffectChain.new()
	chain.effects = [null, LowPassFilter.new()]
	config.effect_chain = chain
	var effect := change_of(config, func() -> void: chain.effects[1].cutoff_base_value = 500.0)
	check("effect base value is live, empty slots skipped", not effect.structural and effect.live == {"fx0.cutoff": 500.0}, str(effect))
	var master := EffectChain.new()
	master.effects = [LowPassFilter.new()]
	config.master_effect_chain = master
	var on_master := change_of(config, func() -> void: master.effects[0].cutoff_base_value = 700.0)
	check("master effect base value restarts", on_master.structural and on_master.live.is_empty(), str(on_master))

	config.effect_chain = master
	var on_both := change_of(config, func() -> void: master.effects[0].cutoff_base_value = 900.0)
	check("a chain used in both places restarts", on_both.structural and on_both.live.is_empty(), str(on_both))
	config.master_effect_chain = null

	# The float properties on an effect that mirror a parameter must not read as structural.
	var wrong: Array[String] = []
	var tried := 0
	for type: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if not ClassDB.can_instantiate(type):
			continue
		var instance: Object = ClassDB.instantiate(type)
		var single := EffectChain.new()
		single.effects = [instance]
		config.effect_chain = single
		for key: String in instance.get_parameters():
			var parameter: ModulatedParameter = instance.get_parameters()[key]
			var change := change_of(config, func() -> void: parameter.base_value = parameter.base_value + 0.125)
			tried += 1
			if change.structural or not change.live.has("fx0." + key):
				wrong.append(type + "." + key)
	check("every effect base value is live", tried > 40 and wrong.is_empty(), "%d tried, %s" % [tried, wrong])

func test_player() -> void:
	var config := make_config()
	config.output_bus = BUS
	var before: Variant = dump(config)
	var changes := [0]
	config.changed.connect(func() -> void: changes[0] += 1)
	var buses := AudioServer.bus_count

	check("nothing plays before a note", not audition.get_player().playing)
	audition.note_on("mouse", 60, 1.0)
	check("no sound chosen, no note", audition.lit_notes().is_empty())
	audition.activate(config)
	check("choosing a sound plays nothing", not audition.get_player().playing)
	audition.note_on("mouse", 60, 1.0)
	audition.note_on("mouse", 62, 1.0)
	check("one note per source", audition.lit_notes() == [60], str(audition.lit_notes()))
	check("held note is heard on the configuration's bus", await heard() and audition.get_player().bus == BUS,
			str(audition.get_player().bus))
	audition.note_off("mouse")
	check("released note ends", await silent())

	capture.clear_buffer()
	audition.play_once(60, 1.0)
	check("one-shot lights its key", audition.lit_notes() == [60])
	check("one-shot is heard", await heard())
	check("one-shot releases by itself", await wait_for(func() -> bool: return audition.lit_notes().is_empty()) and await silent())

	capture.clear_buffer()
	audition.set_loop_enabled(true)
	# The gap between two repeats is short.
	check("loop repeats the note", await heard() and await silent(0.05) and await heard())
	audition.stop_all()
	check("stop ends the loop and the player", not audition.loop_enabled and not audition.get_player().playing)

	capture.clear_buffer()
	audition.note_on("mouse", 60, 1.0)
	check("playing again after stop", await heard())
	check("playing does not change the configuration", dump(config) == before and changes[0] == 0, str(changes[0]))
	check("no bus added", AudioServer.bus_count == buses)

	# A base value reaches the held note, without restarting it.
	var amplitude := config.amplitude_modulation
	amplitude.mod_amount = 0.0
	amplitude.base_value = 0.5
	audition.apply_changes()
	await wait_for(restart_done)
	capture.clear_buffer()
	check("held note is back after an edit", await heard())
	var frames := audition.get_player().get_mixed_frames()
	amplitude.base_value = 0.0
	check("base value edit reaches a held note", await silent())
	check("and does not restart it", not audition.is_restart_pending()
			and await wait_for(func() -> bool: return audition.get_player().get_mixed_frames() > frames))
	capture.clear_buffer()
	amplitude.base_value = 0.5
	check("base value raised again is heard", await heard())

	# Anything else waits, then restarts the held note. A second of audio first, so
	# that the new stream's clock is clearly behind the old one.
	var second := int(AudioServer.get_mix_rate())
	await wait_for(func() -> bool: return audition.get_player().get_mixed_frames() > second)
	frames = audition.get_player().get_mixed_frames()
	config.top_waveform = (config.top_waveform + 1) % 3
	# Applied here: waiting a frame could outlast the debounce.
	audition.apply_changes()
	check("structural edit is debounced", audition.is_restart_pending() and audition.get_player().get_mixed_frames() >= frames)
	check("then restarts the held note", await wait_for(restart_done) and audition.get_player().get_mixed_frames() < frames
			and audition.lit_notes() == [60], "%d %d" % [frames, audition.get_player().get_mixed_frames()])
	capture.clear_buffer()
	check("restarted note is heard", await heard())

	# With nothing held the last note is played again.
	audition.note_off("mouse")
	await silent()
	capture.clear_buffer()
	config.reset_phase_on_note = true
	audition.mark_dirty()
	check("edit replays the last note", await wait_for(func() -> bool: return audition.lit_notes() == [60]) and await heard())
	audition.stop_all()
	config.reset_phase_on_note = false
	audition.apply_changes()
	await wait_for(restart_done)
	check("no replay after stop", not audition.get_player().playing and audition.lit_notes().is_empty())

	# A very long release stops at once.
	var slow := make_config(30.0)
	slow.output_bus = BUS
	audition.activate(slow)
	capture.clear_buffer()
	audition.note_on("mouse", 60, 1.0)
	await heard()
	audition.note_off("mouse")
	capture.clear_buffer()
	check("long release rings", await heard(0.02))
	audition.stop_all()
	check("stop cuts a long release", await silent())

	# Half set up sounds. A script error here fails the run through the log.
	var empty := VASynthConfiguration.new()
	audition.activate(empty)
	audition.note_on("mouse", 60, 1.0)
	audition.play_once(64, 1.0)
	await seconds(0.1)
	audition.note_off("mouse")
	var holes := make_config()
	holes.effect_chain = EffectChain.new()
	holes.effect_chain.effects = [null]
	holes.output_bus = "No such bus"
	audition.activate(holes)
	audition.note_on("mouse", 60, 1.0)
	check("missing bus falls back to Master", await wait_for(func() -> bool: return audition.get_player().bus == "Master"),
			audition.get_player().bus)
	audition.clear()
	check("clear lets go of everything", not audition.get_player().playing and audition.get_player().configuration == null
			and audition.get_configuration() == null and audition.lit_notes().is_empty())

func test_limits() -> void:
	var slow := make_config()
	var envelope := slow.amplitude_modulation.source as ADSR
	envelope.attack = 6.0
	check("a long attack reaches its peak", Audition.gate_times(slow).x >= 6.0, str(Audition.gate_times(slow)))
	envelope.attack = 100.0
	check("a gate has an upper limit", Audition.gate_times(slow).x == Audition.MAX_GATE, str(Audition.gate_times(slow)))
	envelope.attack = 0.01
	envelope.decay = 30.0
	check("a long decay does not stretch the gate", Audition.gate_times(slow).x == 4.0, str(Audition.gate_times(slow)))

	var watched := make_config()
	audition.activate(watched)
	var connected := watched.changed.get_connections().size()
	audition.clear()
	check("clear stops watching the sound", connected == 1 and watched.changed.get_connections().is_empty()
			and watched.amplitude_modulation.changed.get_connections().is_empty(), str(connected))

	# With no envelope a released note rings on, so every repeat starts a new stream.
	var endless := make_config()
	endless.output_bus = BUS
	endless.amplitude_modulation.source = null
	audition.activate(endless)
	audition.set_loop_enabled(true)
	var clock: Array[int] = [0]
	check("loop cuts a note that would not end", await wait_for(func() -> bool:
		var previous := clock[0]
		clock[0] = audition.get_player().get_mixed_frames()
		return clock[0] < previous))
	audition.stop_all()

	# More base values than the event queue holds, for every voice.
	var many := make_config()
	many.output_bus = BUS
	many.effect_chain = EffectChain.new()
	for i in 32:
		many.effect_chain.add_effect(LowPassFilter.new())
	audition.activate(many)
	audition.note_on("mouse", 60, 1.0)
	for effect: LowPassFilter in many.effect_chain.effects:
		effect.cutoff_base_value = 500.0
		effect.resonance_base_value += 0.125
	audition.apply_changes()
	check("too many live edits restart instead", audition.is_restart_pending())
	audition.clear()

	var rebuilds := [0]
	var shown := make_config()
	shown.property_list_changed.connect(func() -> void: rebuilds[0] += 1)
	Audition.rebuild_inspector(null)
	Audition.rebuild_inspector(shown)
	check("the inspector is asked to rebuild", await wait_for(func() -> bool: return rebuilds[0] == 1), str(rebuilds))

# Every shipped preset plays, repeats and takes a base value edit, drums that
# fall silent while held included. An error here fails the run through the log.
func test_presets() -> void:
	var tried := 0
	var restarts: Array[String] = []
	for type: String in ClassDB.get_inheriters_from_class("VASynthPreset"):
		if not ClassDB.can_instantiate(type):
			continue
		var config := VASynthConfiguration.new()
		config.preset = ClassDB.instantiate(type)
		audition.activate(config)
		audition.note_on("mouse", 60, 1.0)
		audition.play_once(64, 1.0)
		await process_frame
		var change := change_of(config, func() -> void: config.amplitude = config.amplitude * 0.5 + 0.1)
		if change.structural:
			restarts.append(type)
		audition.apply_changes()
		audition.note_off("mouse")
		audition.stop_all()
		tried += 1
	check("every preset plays and edits", tried > 15 and restarts.is_empty(), "%d tried, %s" % [tried, restarts])
	audition.clear()

func test_strip() -> void:
	var config := make_config()
	config.output_bus = BUS
	var strip := Strip.new(audition, config, 1.0)
	root.add_child(strip)
	strip.size = Vector2(300, 100)
	await process_frame
	var piano := strip.piano
	check("strip chooses its sound", audition.get_configuration() == config)

	check("unrelated key is left alone", not piano.handle_key(key_event(KEY_Q, true)))
	var shortcut := key_event(KEY_S, true)
	shortcut.ctrl_pressed = true
	check("shortcut is left alone", not piano.handle_key(shortcut) and audition.lit_notes().is_empty())
	check("key plays", piano.handle_key(key_event(KEY_A, true)) and audition.lit_notes() == [48], str(audition.lit_notes()))
	check("key repeat is swallowed", piano.handle_key(key_event(KEY_A, true, true)) and audition.lit_notes() == [48])
	piano.handle_key(key_event(KEY_X, true))
	piano.handle_key(key_event(KEY_A, false))
	check("release after an octave change", audition.lit_notes().is_empty() and audition.base_note == 60)
	audition.shift_octave(-1)

	# Keys through the viewport reach the strip only while it has focus.
	root.push_input(key_event(KEY_D, true))
	check("no focus, no note", audition.lit_notes().is_empty())
	piano.grab_focus()
	root.push_input(key_event(KEY_D, true))
	check("focused key plays", audition.lit_notes() == [52], str(audition.lit_notes()))
	piano.release_focus()
	check("lost focus releases", audition.lit_notes().is_empty())
	piano.grab_focus()
	piano.handle_key(key_event(KEY_A, true))
	piano.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	check("window focus loss releases", audition.lit_notes().is_empty())

	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = true
	button.position = Vector2(5, piano.size.y - 5)
	piano._gui_input(button)
	check("mouse press plays", audition.lit_notes() == [48], str(audition.lit_notes()))
	var drag := InputEventMouseMotion.new()
	drag.button_mask = MOUSE_BUTTON_MASK_LEFT
	drag.position = Vector2(piano.size.x - 3, piano.size.y - 5)
	piano._gui_input(drag)
	check("drag moves to the next key", audition.lit_notes() == [72], str(audition.lit_notes()))
	drag.position = Vector2(-20, 0)
	piano._gui_input(drag)
	check("drag off the keys releases", audition.lit_notes().is_empty())
	drag.position = Vector2(5, piano.size.y - 5)
	piano._gui_input(drag)
	button.pressed = false
	piano._gui_input(button)
	check("mouse release stops", audition.lit_notes().is_empty())

	strip.play_button.button_down.emit()
	check("Play holds", audition.lit_notes().size() == 1)
	strip.play_button.button_up.emit()
	check("and lets go", audition.lit_notes().is_empty())

	# MIDI is off until asked for.
	var midi := InputEventMIDI.new()
	midi.message = MIDI_MESSAGE_NOTE_ON
	midi.pitch = 65
	midi.velocity = 100
	audition._input(midi)
	check("MIDI inputs stay shut where opening them would crash", OS.get_name() != "Linux"
			or AudioServer.get_driver_name() != "Dummy" or not Audition.can_open_midi())
	check("MIDI off ignores events", not audition.midi_enabled and audition.lit_notes().is_empty())
	strip.midi_button.button_pressed = true
	audition._input(midi)
	check("MIDI note on", audition.lit_notes() == [65], str(audition.lit_notes()))
	midi.velocity = 0
	audition._input(midi)
	check("MIDI note on with velocity 0 releases", audition.lit_notes().is_empty())
	midi.velocity = 90
	audition._input(midi)
	strip.midi_button.button_pressed = false
	check("turning MIDI off releases", not audition.midi_enabled and audition.lit_notes().is_empty())

	# An inspector that rebuilds keeps the sound going.
	audition.note_on("midi:test", 60, 1.0)
	var again := Strip.new(audition, config, 1.0)
	strip.queue_free()
	root.add_child(again)
	await process_frame
	await process_frame
	check("rebuilt strip keeps the note", audition.get_configuration() == config and audition.lit_notes() == [60])
	again.queue_free()
	await process_frame
	await process_frame
	check("last strip gone, nothing plays", audition.get_configuration() == null and not audition.get_player().playing)

	var third := Strip.new(audition, config, 1.0)
	root.add_child(third)
	audition.note_on("midi:test", 60, 1.0)
	audition.shutdown()
	await process_frame
	await process_frame
	check("shutdown removes strips and sound", not is_instance_valid(third) and not audition.get_player().playing)

func _initialize() -> void:
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, BUS)
	capture.buffer_length = 2.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)
	audition = Audition.new()
	root.add_child(audition)
	_run()

func _run() -> void:
	await process_frame
	test_keys()
	test_bookkeeping()
	test_changes()
	await test_player()
	await test_limits()
	await test_presets()
	await test_strip()
	audition.free()
	# The mix thread drops stopped playbacks, and what their queues hold, a moment later.
	await seconds(0.3)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# A script error stops _run(): don't wait forever.
func _process(delta: float) -> bool:
	wall += delta
	if wall > 90.0:
		print("FAIL test finished in time: timeout")
		quit(1)
		return true
	return false
