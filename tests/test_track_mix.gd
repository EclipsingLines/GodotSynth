extends SceneTree
# CuePlayer.set_track_volume(), set_track_muted() and set_track_bus(). Most fades are stepped by
# calling _advance_fades() by hand, and every wait for sound is counted on the audio clock, so the
# checks do not depend on the machine's speed. test_fade_clock() runs real frames and compares a
# fade with the real time that passed, which a slow machine cannot break.
# Run: bash tests/verify.sh --no-build tests/test_track_mix.gd

const BLOCK := 512
# The largest change of slope between neighbouring samples. A held 110 Hz sine gives 0.0001,
# a change over one mix block under 0.005, a jump of the volume 0.03 and more.
const CLICK := 0.01
const SINE_PATH := "res://.godot/test_track_mix_sine.tres"
const SOURCE := """tempo 120
param p 0..1 = 0
state one:
  note("45").s("tone").slow(8)
  note("57").s("other").slow(8)
  layer extra when p > 0.5:
    note("45").s("tone").slow(8)
state two:
  note("52").s("tone").slow(8)
"""
const LATER := """tempo 120
state later:
  note("45").s("tone").slow(8)
  note("57").s("other").slow(8)
"""

var failures: Array[String] = []
var reference: AudioSynthPlayer      # the audio clock: a player that stays silent
var captures: Dictionary = {}        # bus name -> AudioEffectCapture
var catalog: CueCatalog
var wall_start := 0

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func _initialize() -> void:
	wall_start = Time.get_ticks_msec()
	_run.call_deferred()

func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - wall_start > 200000:
		check("test finished in time", false, "timeout")
		quit(1)
	return false

func _run() -> void:
	setup()
	if failures.is_empty():
		test_before_load()
		test_while_playing()
		test_fades()
		test_refused()
		test_bus()
		await test_change_cue()
		await test_one_shots()
		await test_real_frames()
		await test_fade_clock()
		await test_sound()
		await test_emitter()
	DirAccess.remove_absolute(SINE_PATH)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

# ---------------------------------------------------------------------------

func setup() -> void:
	var sound := VASynthConfiguration.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.4
	amp.mod_amount = 0.0
	sound.amplitude_modulation = amp
	sound.waveform_modulation = ModulatedParameter.new()
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	sound.pulse_width_modulation = width
	sound.top_waveform = 0
	sound.middle_waveform = 0
	sound.bottom_waveform = 0
	check("test sound saved", ResourceSaver.save(sound, SINE_PATH) == OK, SINE_PATH)
	catalog = CueCatalog.from_dict({"version": 1, "instruments": {
		"tone": {"config": SINE_PATH}, "other": {"config": SINE_PATH}}})
	for bus_name: String in ["Music", "Track", "Shots", "Host"]:
		AudioServer.add_bus()
		var index := AudioServer.bus_count - 1
		AudioServer.set_bus_name(index, bus_name)
		var capture := AudioEffectCapture.new()
		capture.buffer_length = 8.0
		AudioServer.add_bus_effect(index, capture)
		captures[bus_name] = capture
	reference = AudioSynthPlayer.new()
	reference.configuration = VASynthConfiguration.new()
	root.add_child(reference)
	reference.restart_stream()

func make() -> CuePlayer:
	var cp := CuePlayer.new()
	cp.catalog = catalog
	cp.bus = &"Music"
	root.add_child(cp)
	return cp

func drop(cp: CuePlayer) -> void:
	cp.stop()
	cp.free()

# Every player of the instrument: the cue's, those of other decks and the one-shot one.
func of(cp: CuePlayer, instrument: String) -> Array:
	var out: Array = []
	for deck: CueDeck in cp._playing_decks():
		for track: String in deck.players:
			if track.get_slice("/", 1) == instrument and is_instance_valid(deck.players[track]):
				out.append(deck.players[track])
	if cp._one_shots.players.has(instrument):
		out.append(cp._one_shots.players[instrument])
	return out

func at_db(cp: CuePlayer, instrument: String, db: float) -> bool:
	var found := of(cp, instrument)
	return not found.is_empty() and found.all(func(p: AudioSynthPlayer) -> bool: return absf(p.volume_db - db) < 0.001)

func on_bus(cp: CuePlayer, instrument: String, bus_name: StringName) -> bool:
	var found := of(cp, instrument)
	return not found.is_empty() and found.all(func(p: AudioSynthPlayer) -> bool: return p.bus == bus_name)

func silent(cp: CuePlayer, instrument: String) -> bool:
	var found := of(cp, instrument)
	return not found.is_empty() and found.all(func(p: AudioSynthPlayer) -> bool: return db_to_linear(p.volume_db) < 1.0e-6)

func volumes(cp: CuePlayer, instrument: String) -> String:
	return str(of(cp, instrument).map(func(p: AudioSynthPlayer) -> String: return "%.2f %s" % [p.volume_db, p.bus]))

# ---------------------------------------------------------------------------

func test_before_load() -> void:
	var cp := make()
	check("before load: volume, mute and bus are taken", cp.set_track_volume("tone", -6.0)
			and cp.set_track_muted("other", true, 0.0) and cp.set_track_bus("tone", &"Track"), "")
	cp.load_source(SOURCE)
	check("before load: every group of the instrument has them", of(cp, "tone").size() == 3
			and at_db(cp, "tone", -6.0) and on_bus(cp, "tone", &"Track"), volumes(cp, "tone"))
	check("before load: a muted one is silent, on the cue's bus", silent(cp, "other") and on_bus(cp, "other", &"Music"),
			volumes(cp, "other"))
	cp.load_source(LATER)
	check("a cue loaded later has them", at_db(cp, "tone", -6.0) and on_bus(cp, "tone", &"Track") and silent(cp, "other"),
			volumes(cp, "tone") + volumes(cp, "other"))
	cp.set_track_volume("tone", 0.0)
	cp.set_track_muted("other", false, 0.0)
	cp.set_track_bus("tone", &"")
	check("back to the defaults", at_db(cp, "tone", 0.0) and at_db(cp, "other", 0.0) and on_bus(cp, "tone", &"Music")
			and cp.get_track_bus("tone") == &"" and not cp.is_track_muted("other"), volumes(cp, "tone"))
	drop(cp)

	# Nothing set: volume_db and bus as they were before there were track settings.
	cp = make()
	cp.bus = &""
	cp.volume_db = -7.5
	cp.load_source(SOURCE)
	var plain := func() -> bool: return cp.players.values().all(func(p: AudioSynthPlayer) -> bool:
		return p.volume_db == -7.5 and p.bus == StringName(p.configuration.output_bus))
	check("untouched: volume_db and the configuration's bus", plain.call(), volumes(cp, "tone"))
	cp.volume_db = -7.5
	cp.bus = &""
	check("untouched: the same after the setters", plain.call(), volumes(cp, "tone"))
	drop(cp)

func test_while_playing() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	cp.play()
	cp.set_track_volume("tone", -12.0)
	check("playing: all groups of the instrument", at_db(cp, "tone", -12.0), volumes(cp, "tone"))
	check("playing: others are untouched", at_db(cp, "other", 0.0) and on_bus(cp, "other", &"Music"), volumes(cp, "other"))
	cp.volume_db = -3.0
	check("volume_db adds to the track", at_db(cp, "tone", -15.0) and at_db(cp, "other", -3.0), volumes(cp, "tone"))
	check("getter", cp.get_track_volume("tone") == -12.0 and cp.get_track_volume("other") == 0.0, str(cp.get_track_volume("tone")))

	cp.set_track_muted("tone", true, 0.0)
	check("muted", silent(cp, "tone") and cp.is_track_muted("tone") and cp.get_track_volume("tone") == -12.0, volumes(cp, "tone"))
	cp.set_track_volume("tone", -9.0)
	cp.volume_db = 0.0
	check("muted: a new volume waits", silent(cp, "tone") and cp.get_track_volume("tone") == -9.0, volumes(cp, "tone"))
	cp.set_track_muted("tone", false, 0.0)
	check("unmuted: at the volume", at_db(cp, "tone", -9.0), volumes(cp, "tone"))

	cp.volume_db = 24.0
	cp.set_track_volume("tone", -80.0)
	check("-80 is silent whatever volume_db adds", silent(cp, "tone") and cp.get_track_volume("tone") == -80.0, volumes(cp, "tone"))
	cp.volume_db = 0.0
	cp.set_track_volume("tone", -500.0)
	check("clamped below", cp.get_track_volume("tone") == -80.0, str(cp.get_track_volume("tone")))
	cp.set_track_volume("tone", 100.0)
	check("clamped above", cp.get_track_volume("tone") == 24.0 and at_db(cp, "tone", 24.0), str(cp.get_track_volume("tone")))

	cp.set_track_volume("tone", -5.0)
	var saved := cp.get_position_data()
	cp.stop()
	cp.play()
	cp.play_from(saved)
	check("kept over stop, play and play_from", at_db(cp, "tone", -5.0), volumes(cp, "tone"))

	(of(cp, "tone")[0] as Node).free()
	cp.set_track_volume("tone", -8.0, 1.0)
	cp.set_track_bus("tone", &"Track")
	cp.volume_db = -1.0
	cp.bus = &"Shots"
	cp.set_process(false)
	cp._advance_fades(2.0)
	check("a freed player is left out", at_db(cp, "tone", -9.0) and on_bus(cp, "tone", &"Track"), volumes(cp, "tone"))
	drop(cp)

# Fades stepped by hand.
func test_fades() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	cp.set_process(false)
	cp.play()
	check("fade: starts where it is", cp.set_track_volume("tone", -12.0, 1.0) and at_db(cp, "tone", 0.0)
			and cp.get_track_volume("tone") == -12.0, volumes(cp, "tone"))
	cp._advance_fades(0.5)
	var half := linear_to_db((1.0 + db_to_linear(-12.0)) / 2.0)
	check("fade: halfway in amplitude", at_db(cp, "tone", half) and at_db(cp, "other", 0.0), volumes(cp, "tone"))
	cp.set_track_volume("tone", -12.0, 1.0)
	cp._advance_fades(0.25)
	check("fade: asking again for the same target does not start it over",
			at_db(cp, "tone", linear_to_db(lerpf(1.0, db_to_linear(-12.0), 0.75))), volumes(cp, "tone"))
	cp.volume_db = -2.0
	cp.bus = &"Shots"
	check("fade: volume_db and bus change in the middle of it", on_bus(cp, "tone", &"Shots")
			and at_db(cp, "tone", -2.0 + linear_to_db(lerpf(1.0, db_to_linear(-12.0), 0.75))), volumes(cp, "tone"))
	cp._advance_fades(5.0)
	check("fade: ends exactly", at_db(cp, "tone", -14.0) and cp._track_fades.is_empty(), volumes(cp, "tone"))
	cp.volume_db = 0.0

	cp.set_track_volume("tone", 0.0, 1.0)
	var last := db_to_linear(-12.0)
	var rising := true
	for i in 10:
		cp._advance_fades(0.1)
		var now := db_to_linear((of(cp, "tone")[0] as AudioSynthPlayer).volume_db)
		rising = rising and now > last - 1.0e-6
		last = now
	cp._advance_fades(0.001) # the sum of ten steps may fall short of 1 by rounding
	check("fade: monotonic to the end", rising and at_db(cp, "tone", 0.0), volumes(cp, "tone"))

	# Restarted in the middle: from where it is, towards the new target.
	cp.set_track_volume("tone", -80.0, 1.0)
	cp._advance_fades(0.5)
	cp.set_track_volume("tone", 6.0, 1.0)
	check("fade restarted: no jump", at_db(cp, "tone", linear_to_db(0.5)), volumes(cp, "tone"))
	cp._advance_fades(0.5)
	check("fade restarted: halfway to the new target", at_db(cp, "tone", linear_to_db((0.5 + db_to_linear(6.0)) / 2.0)),
			volumes(cp, "tone"))
	cp._advance_fades(0.5)
	cp.set_track_volume("tone", -4.0)

	cp.set_track_muted("tone", true, 1.0)
	cp._advance_fades(0.5)
	var muting := db_to_linear(-4.0) / 2.0
	check("mute fades", at_db(cp, "tone", linear_to_db(muting)), volumes(cp, "tone"))
	cp.set_track_volume("tone", 0.0)
	check("a volume set while muting does not cut the fade", at_db(cp, "tone", linear_to_db(muting)), volumes(cp, "tone"))
	cp.set_track_muted("tone", false, 1.0)
	check("unmute during a mute: no jump", at_db(cp, "tone", linear_to_db(muting)), volumes(cp, "tone"))
	cp._advance_fades(0.5)
	check("unmute during a mute: towards the volume", at_db(cp, "tone", linear_to_db((muting + 1.0) / 2.0)), volumes(cp, "tone"))
	cp._advance_fades(0.5)
	cp.set_track_muted("tone", true)
	cp._advance_fades(1.0)
	check("mute ends silent", silent(cp, "tone"), volumes(cp, "tone"))
	cp.set_track_muted("tone", false)
	cp._advance_fades(1.0)
	check("unmute ends at 0 dB", at_db(cp, "tone", 0.0), volumes(cp, "tone"))

	# A fade to the same target that would end later than asked for gives way.
	cp.set_track_volume("tone", -80.0, 5.0)
	cp._advance_fades(0.5)
	cp.set_track_muted("tone", true)
	cp._advance_fades(0.05)
	check("mute during a slow fade to silence", silent(cp, "tone") and cp._track_fades.is_empty(), volumes(cp, "tone"))
	cp.set_track_muted("tone", false, 0.0)
	cp.set_track_volume("tone", 0.0)
	cp.set_track_volume("tone", -12.0, 5.0)
	cp._advance_fades(1.0)
	var from := db_to_linear((of(cp, "tone")[0] as AudioSynthPlayer).volume_db)
	cp.set_track_volume("tone", -12.0, 1.0)
	cp._advance_fades(0.5)
	check("a shorter repeated call: from where it is",
			at_db(cp, "tone", linear_to_db((from + db_to_linear(-12.0)) / 2.0)), volumes(cp, "tone"))
	cp.set_track_volume("tone", -12.0, 9.0)
	cp._advance_fades(0.5)
	check("a shorter repeated call wins, a longer one after it does not", at_db(cp, "tone", -12.0)
			and cp._track_fades.is_empty(), volumes(cp, "tone"))
	cp.set_track_volume("tone", 0.0)
	for i in 11:
		cp.set_track_volume("tone", -12.0, 1.0)
		cp._advance_fades(0.1)
	check("the same call on every frame arrives", at_db(cp, "tone", -12.0) and cp._track_fades.is_empty(), volumes(cp, "tone"))

	for how: String in ["stop", "play", "load"]:
		cp.set_track_volume("tone", 0.0)
		cp.set_track_volume("tone", -10.0, 30.0)
		match how:
			"stop":
				cp.stop()
			"play":
				cp.play()
			"load":
				cp.load_source(LATER)
		check("fade: %s ends it at the target" % how, at_db(cp, "tone", -10.0) and cp._track_fades.is_empty(), volumes(cp, "tone"))
	cp.set_track_volume("tone", -20.0, 30.0)
	cp.play()
	check("fade asked while stopped: play() starts at the target", at_db(cp, "tone", -20.0), volumes(cp, "tone"))
	drop(cp)

func test_refused() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	print("(expected: warnings for an unknown instrument and for values that are not numbers)")
	check("unknown instrument", not cp.set_track_volume("nothing", -6.0) and not cp.set_track_muted("nothing", true)
			and not cp.set_track_bus("nothing", &"Track"), "")
	check("unknown instrument: nothing is kept", cp.get_track_volume("nothing") == 0.0 and not cp.is_track_muted("nothing")
			and cp.get_track_bus("nothing") == &"", "")
	check("NaN and INF", not cp.set_track_volume("tone", NAN) and not cp.set_track_volume("tone", INF)
			and not cp.set_track_volume("tone", -INF) and not cp.set_track_volume("tone", -6.0, NAN)
			and not cp.set_track_muted("tone", true, INF), "")
	check("NaN and INF change nothing", at_db(cp, "tone", 0.0) and not cp.is_track_muted("tone"), volumes(cp, "tone"))
	cp.set_track_volume("tone", -6.0, -1.0)
	check("a negative fade is none", at_db(cp, "tone", -6.0), volumes(cp, "tone"))
	drop(cp)

func test_bus() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	cp.set_track_bus("tone", &"Track")
	check("track bus: all groups, others stay", on_bus(cp, "tone", &"Track") and on_bus(cp, "other", &"Music")
			and cp.get_track_bus("tone") == &"Track", volumes(cp, "tone"))
	cp.bus = &"Shots"
	check("track bus wins over bus", on_bus(cp, "tone", &"Track") and on_bus(cp, "other", &"Shots"), volumes(cp, "tone"))
	cp.set_track_bus("tone", &"")
	check("&\"\" gives it back to bus", on_bus(cp, "tone", &"Shots"), volumes(cp, "tone"))
	cp.set_track_bus("tone", &"Track")
	cp.bus = &""
	cp.set_track_bus("tone", &"")
	check("&\"\" gives it back to the configuration", on_bus(cp, "tone", &"Master"), volumes(cp, "tone"))
	drop(cp)

func test_change_cue() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	cp.play()
	var to := CueFile.new()
	to.source = LATER
	cp.change_cue(to, {"at": "4 bars"})
	check("change: a cue waits", cp._next != null, "")
	cp.set_track_volume("tone", -6.0)
	cp.set_track_bus("tone", &"Track")
	check("change: the current and the waiting cue", of(cp, "tone").size() == 4 and at_db(cp, "tone", -6.0)
			and on_bus(cp, "tone", &"Track"), volumes(cp, "tone"))
	drop(cp)

	cp = make()
	cp.load_source(SOURCE)
	cp.set_track_volume("tone", -4.0)
	cp.play()
	cp.change_cue(to, {"at": "now", "fade": 16})
	var deadline := Time.get_ticks_msec() + 10000
	while cp._old.is_empty() and Time.get_ticks_msec() < deadline:
		await process_frame
	check("change: the old cue fades", not cp._old.is_empty(), "")
	check("change: a cue built by it has the settings", of(cp, "tone").size() == 4 and at_db(cp, "tone", -4.0), volumes(cp, "tone"))
	cp.set_track_muted("tone", true, 0.0)
	check("change: the old cue and the new one", silent(cp, "tone"), volumes(cp, "tone"))
	drop(cp)

func test_one_shots() -> void:
	var cp := make()
	cp.set_track_volume("tone", -6.0)
	cp.set_track_bus("tone", &"Track")
	cp.one_shot_bus = &"Shots"
	cp.prepare_one_shots(PackedStringArray(["tone", "other"]))
	check("one-shot: made with the settings", at_db(cp, "tone", -6.0) and on_bus(cp, "tone", &"Track"), volumes(cp, "tone"))
	check("one-shot: without one, one_shot_bus", on_bus(cp, "other", &"Shots") and at_db(cp, "other", 0.0), volumes(cp, "other"))
	cp.set_track_bus("tone", &"")
	check("one-shot: given back to one_shot_bus", on_bus(cp, "tone", &"Shots"), volumes(cp, "tone"))
	cp.set_track_bus("tone", &"Track")
	cp.one_shot_bus = &""
	cp.one_shot_bus = &"Shots"
	cp.volume_db = -1.0
	check("one-shot: its bus stays through one_shot_bus and volume_db", on_bus(cp, "tone", &"Track") and at_db(cp, "tone", -7.0),
			volumes(cp, "tone"))
	cp.set_track_muted("tone", true, 0.0)
	check("one-shot: muted", silent(cp, "tone") and cp.play_quantized("tone", 60, "now")["scheduled"], volumes(cp, "tone"))
	drop(cp)

# The real frames step a fade, and a paused tree holds it.
func test_real_frames() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	cp.set_track_volume("tone", -12.0, 1.0)
	paused = true
	for i in 10:
		await process_frame
	check("a paused tree holds a fade", at_db(cp, "tone", 0.0), volumes(cp, "tone"))
	paused = false
	var deadline := Time.get_ticks_msec() + 15000
	while not cp._track_fades.is_empty() and Time.get_ticks_msec() < deadline:
		await process_frame
	check("frames take a fade to its end", at_db(cp, "tone", -12.0), volumes(cp, "tone"))
	drop(cp)

# A fade of one second to silence in real frames. scales[n] is set as time_scale in frame n, the
# last one stays: after the frame's delta was made and before the node processes, as a physics
# step or a signal of the game would do it. No frame may find the fade ahead of real time.
func fade_in_real_time(cp: CuePlayer, name: String, scales: Dictionary) -> void:
	cp.set_track_volume("tone", 0.0)
	var start := Time.get_ticks_usec()
	cp.set_track_volume("tone", -80.0, 1.0)
	var ahead := ""
	var frame := 0
	while cp._track_fades.has("tone") and Time.get_ticks_usec() - start < 15_000_000:
		await process_frame
		var since := float(Time.get_ticks_usec() - start) / 1_000_000.0
		var passed := float(cp._track_fades["tone"]["passed"]) if cp._track_fades.has("tone") else 1.0
		if ahead == "" and passed > since + 0.001:
			ahead = "frame %d: %f s of the fade after %f s" % [frame, passed, since]
		if scales.has(frame):
			Engine.time_scale = scales[frame]
		frame += 1
	Engine.time_scale = 1.0
	check(name, ahead == "" and silent(cp, "tone") and cp._track_fades.is_empty(), ahead + " " + volumes(cp, "tone"))

func test_fade_clock() -> void:
	var cp := make()
	cp.load_source(SOURCE)
	var max_fps := Engine.max_fps
	Engine.max_fps = 30   # frames long enough that a delta divided by the wrong scale shows
	for i in 3:
		await process_frame
	await fade_in_real_time(cp, "time_scale down and back up during a fade", {3: 0.05, 8: 0.01, 13: 0.0, 18: 1.0})
	Engine.time_scale = 0.0
	await fade_in_real_time(cp, "a fade at time_scale 0 from the start", {0: 0.0})

	# The time under a paused tree does not count, also not as one long frame.
	cp.set_track_volume("tone", 0.0)
	cp.set_track_volume("tone", -80.0, 5.0)
	for i in 3:
		await process_frame
	var before := float(cp._track_fades["tone"]["passed"])
	paused = true
	var until := Time.get_ticks_msec() + 500
	while Time.get_ticks_msec() < until:
		await process_frame
	var resumed := Time.get_ticks_usec()
	paused = false
	for i in 3:
		await process_frame
	var since := float(Time.get_ticks_usec() - resumed) / 1_000_000.0
	var moved := float(cp._track_fades["tone"]["passed"]) - before
	check("a pause does not count", before > 0.0 and moved > 0.0 and moved <= since + 0.001,
			"moved %f s in %f s after the pause" % [moved, since])
	Engine.max_fps = max_fps
	drop(cp)

# ---------------------------------------------------------------------------

func wait(p_blocks: int = 16) -> void:
	for i in 3:
		await physics_frame
		await process_frame
	await until_blocks(p_blocks)

func until_blocks(p_blocks: int) -> void:
	var until := reference.get_mixed_frames() + p_blocks * BLOCK
	while reference.get_mixed_frames() < until:
		await process_frame

func clear_captures() -> void:
	AudioServer.lock()
	for name: String in captures:
		(captures[name] as AudioEffectCapture).clear_buffer()
	AudioServer.unlock()

func captured(bus_name: String) -> PackedVector2Array:
	var capture := captures[bus_name] as AudioEffectCapture
	return capture.get_buffer(capture.get_frames_available())

# The RMS of a bus over the next blocks.
func level(bus_name: String, p_blocks: int = 40) -> float:
	clear_captures()
	await until_blocks(p_blocks)
	var data := captured(bus_name)
	var sum := 0.0
	for v: Vector2 in data:
		sum += v.x * v.x
	return sqrt(sum / maxi(1, data.size()))

func bend(data: PackedVector2Array) -> float:
	var worst := 0.0
	for i in range(2, data.size()):
		var change := data[i] - 2.0 * data[i - 1] + data[i - 2]
		worst = maxf(worst, maxf(absf(change.x), absf(change.y)))
	return worst

# No step in the sound of a bus while the action and what follows it are heard.
func smooth(name: String, bus_name: String, action: Callable, p_blocks: int = 24) -> void:
	clear_captures()
	await until_blocks(4)
	action.call()
	await wait(p_blocks)
	var data := captured(bus_name)
	var step := bend(data)
	check("no click: " + name, step < CLICK and data.size() > 4 * BLOCK, str(step))

const HELD := """tempo 120
state one:
  note("45").s("tone").slow(16)
"""

func test_sound() -> void:
	var cp := make()
	cp.load_source(HELD)
	cp.set_track_bus("tone", &"Track")
	cp.play()
	await wait(48)
	var full: float = await level("Track")
	check("heard on the track's bus only", full > 0.1 and await level("Music", 8) == 0.0, str(full))
	await smooth("volume down at once", "Track", cp.set_track_volume.bind("tone", -12.0))
	var low: float = await level("Track")
	check("12 dB lower", absf(linear_to_db(low / full) + 12.0) < 0.3, "%f dB" % linear_to_db(low / full))
	await smooth("volume up at once", "Track", cp.set_track_volume.bind("tone", 0.0))
	await smooth("mute at once", "Track", cp.set_track_muted.bind("tone", true, 0.0))
	check("muted: nothing is heard", await level("Track", 8) < 0.0001, "")
	await smooth("unmute at once", "Track", cp.set_track_muted.bind("tone", false, 0.0))
	await smooth("mute with the default fade", "Track", cp.set_track_muted.bind("tone", true))
	await smooth("unmute with the default fade", "Track", cp.set_track_muted.bind("tone", false))
	await smooth("a fade of half a second", "Track", cp.set_track_volume.bind("tone", -30.0, 0.5), 64)
	cp.set_track_volume("tone", 0.0)
	await wait()
	cp.set_track_bus("tone", &"Shots")
	await wait(24)
	check("moved to the new bus", await level("Shots", 8) > 0.1 and await level("Track", 8) < 0.0001, "")
	cp.set_track_muted("tone", true, 0.0)
	await wait()
	await smooth("another bus while muted", "Track", cp.set_track_bus.bind("tone", &"Track"))
	await smooth("and unmuted there", "Track", cp.set_track_muted.bind("tone", false))
	drop(cp)

func test_emitter() -> void:
	var listener := AudioListener2D.new()
	root.add_child(listener)
	listener.make_current()
	var host := AudioStreamPlayer2D.new()
	host.bus = &"Host"
	root.add_child(host)
	var cp := make()
	cp.load_source(HELD)
	cp.set_track_emitter("tone", host)
	cp.set_track_bus("tone", &"Track")
	cp.play()
	await wait(48)
	var full: float = await level("Host")
	check("emitter: its bus, not the track's", full > 0.01 and await level("Track", 8) == 0.0, str(full))
	await smooth("volume on an emitter at once", "Host", cp.set_track_volume.bind("tone", -12.0))
	var low: float = await level("Host")
	check("emitter: the track volume counts on top", absf(linear_to_db(low / full) + 12.0) < 0.3,
			"%f dB" % linear_to_db(low / full))
	await smooth("mute on an emitter", "Host", cp.set_track_muted.bind("tone", true, 0.0))
	check("emitter: muted", await level("Host", 8) < 0.0001, "")
	await smooth("fade in on an emitter", "Host", func() -> void:
		cp.set_track_muted("tone", false, 0.3), 48)
	cp.set_track_emitter("tone", null)
	await wait()
	check("emitter removed: the track's bus", await level("Track", 8) > 0.01, "")
	drop(cp)
	host.free()
	listener.free()
