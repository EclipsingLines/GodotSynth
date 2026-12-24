extends SceneTree
# What the synths cost: AudioSynthPlayer.get_stats(), SynthStats.get_totals(),
# SynthMonitors and SynthStatsOverlay. Waits are counted on the audio clock, and
# loads are only compared with each other, so the machine's speed does not matter.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_synth_stats.gd

const BLOCK := 512
const SINE := 0
const SUPER_SAW := 8
const COUNTERS: Array[String] = ["stolen_notes", "late_events", "clipped_samples", "non_finite_samples", "ramp_overflows"]

var failures: Array[String] = []
var reference: AudioSynthPlayer # the audio clock: a player that plays no note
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

func make_config(waveform: int = SINE, level: float = 0.02) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	var amp := ModulatedParameter.new()
	amp.base_value = level
	sound.amplitude_modulation = amp
	sound.waveform_modulation = ModulatedParameter.new()
	sound.pitch_modulation = ModulatedParameter.new()
	var width := ModulatedParameter.new()
	width.base_value = 0.5
	sound.pulse_width_modulation = width
	sound.top_waveform = waveform
	sound.middle_waveform = waveform
	sound.bottom_waveform = waveform
	return sound

func make_synth(sound: VASynthConfiguration, polyphony: int = 8) -> AudioSynthPlayer:
	var synth := AudioSynthPlayer.new()
	synth.configuration = sound
	synth.polyphony = polyphony
	root.add_child(synth)
	return synth

func hold(synth: AudioSynthPlayer, notes: int) -> Array[SynthNoteContext]:
	var held: Array[SynthNoteContext] = []
	for i in notes:
		var context := synth.get_context()
		context.note_on(40 + i, 1.0)
		held.append(context)
	return held

# p_blocks mix steps, and a frame.
func wait(p_blocks: int = 16) -> void:
	var until := reference.get_mixed_frames() + p_blocks * BLOCK
	while reference.get_mixed_frames() < until:
		await process_frame
	await process_frame

func wait_msec(p_msec: int) -> void:
	var until := Time.get_ticks_msec() + p_msec
	while Time.get_ticks_msec() < until:
		await process_frame

func all_finite(stats: Dictionary) -> bool:
	for key: String in stats:
		var value: float = stats[key]
		if not is_finite(value) or value < 0.0:
			return false
	return true

func silent_load(stats: Dictionary) -> bool:
	return stats["dsp_load"] == 0.0 and stats["dsp_load_peak"] == 0.0 and stats["voices"] == 0

func _run() -> void:
	test_never_played()
	test_offline()
	reference = make_synth(make_config())
	await wait()
	await test_voices_and_load()
	await test_totals_and_counters()
	await test_pause_and_stop()
	await test_counters_of_idle_players()
	await test_positional()
	await test_monitors()
	await test_overlay()
	await test_overlay_layout()
	# Left in place on purpose: quitting with monitors added must be quiet.
	SynthMonitors.add()
	reference.queue_free()
	await process_frame
	quit(0 if failures.is_empty() else 1)

func test_never_played() -> void:
	var synth := AudioSynthPlayer.new()
	var stats := synth.get_stats()
	check("a player that never played", silent_load(stats) and stats["polyphony"] == 8 and stats["late_events"] == 0
			and synth.get_dsp_load() == 0.0 and synth.get_dsp_load_peak() == 0.0 and synth.get_active_voice_count() == 0, str(stats))
	check("asking starts no playback", not synth.has_stream_playback(), "has_stream_playback %s" % synth.has_stream_playback())
	synth.free()
	var totals := SynthStats.get_totals()
	check("totals with no synth", silent_load(totals) and totals["playbacks"] == 0 and all_finite(totals), str(totals))

func test_offline() -> void:
	var before := SynthStats.get_totals()
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = 44100
	playback.render_offline(0)
	# Loud enough to clip: an offline render's counters are not the game's.
	for i in 8:
		playback.queue_note(make_config(SINE, 1.0), 60, 1.0)
	playback.render_offline(22050)
	var totals := SynthStats.get_totals()
	# More events than the queue takes: refusals count as late, before any render.
	var unrendered := SynthAudioStreamPlayback.new()
	for i in 5000:
		unrendered.release_all()
	var refused := unrendered.get_late_event_count()
	check("a playback not yet rendered is not in the totals", refused > 0 and SynthStats.get_totals() == before,
			"refused %d, totals %s" % [refused, SynthStats.get_totals()])
	unrendered.render_offline(64)
	unrendered = null
	check("freeing an offline playback adds nothing", SynthStats.get_totals() == before, str(SynthStats.get_totals()))
	check("offline render has no load", playback.get_dsp_load() == 0.0 and playback.get_dsp_load_peak() == 0.0,
			"load %f" % playback.get_dsp_load())
	check("offline voices are still counted by the playback", playback.get_active_voice_count() == 8, str(playback.get_active_voice_count()))
	check("offline render leaves the totals alone", playback.get_clipped_sample_count() > 0 and totals == before,
			"clipped %d, totals %s" % [playback.get_clipped_sample_count(), totals])

func test_voices_and_load() -> void:
	var sound := make_config(SUPER_SAW, 0.01)
	var synth := make_synth(sound, 32)
	await wait(8)
	var one := hold(synth, 1)
	await wait(130)
	var light := synth.get_stats()
	check("one held note", light["voices"] == 1 and synth.get_active_voice_count() == 1 and light["polyphony"] == 32, str(light))
	check("a sounding synth has a load", light["dsp_load"] > 0.0 and light["dsp_load_peak"] > 0.0 and all_finite(light), str(light))
	var many := hold(synth, 31)
	await wait(130)
	var heavy := synth.get_stats()
	check("32 held notes", heavy["voices"] == 32, str(heavy["voices"]))
	check("32 voices cost more than one", heavy["dsp_load"] > light["dsp_load"] * 3.0, "%f against %f" % [heavy["dsp_load"], light["dsp_load"]])
	# The scale: the same notes rendered offline, timed here. Both runs are on this
	# machine at about the same moment, so only the unit has to match.
	var share := offline_share(sound, 32)
	# The peak is one block, which a busy machine can stall: the lowest of a few
	# readings, each from other blocks, and a wider factor above.
	var peak: float = heavy["dsp_load_peak"]
	for i in 3:
		await wait(int(1.2 * AudioServer.get_mix_rate() / BLOCK))
		peak = minf(peak, synth.get_dsp_load_peak())
	check("a load of 1 is all of the time there is", heavy["dsp_load"] > share / 5.0 and heavy["dsp_load"] < share * 5.0,
			"live %f, offline %f" % [heavy["dsp_load"], share])
	check("the peak is on the same scale", peak > share / 5.0 and peak < share * 20.0, "peak %f, offline %f" % [peak, share])
	AudioServer.lock()
	var first := synth.get_stats()
	var second := synth.get_stats()
	AudioServer.unlock()
	check("reading the peak does not reset it", first["dsp_load_peak"] == second["dsp_load_peak"] and first["dsp_load_peak"] > 0.0,
			"%f, %f" % [first["dsp_load_peak"], second["dsp_load_peak"]])
	var before := synth.get_stats()
	var released_at := reference.get_mixed_frames()
	release(one + many)
	await wait_for_silence(synth)
	# A block without voices has been mixed, and the load has only begun to fall.
	await wait(2)
	AudioServer.lock()
	var after := synth.get_stats()
	var seconds := float(reference.get_mixed_frames() - released_at) / AudioServer.get_mix_rate()
	AudioServer.unlock()
	check("released notes are gone", after["voices"] == 0, str(after["voices"]))
	var floor_load: float = before["dsp_load"] * 0.5 * exp(-seconds / 0.3)
	check("the load is smoothed", after["dsp_load"] > floor_load,
			"%f, %.3f s after %f" % [after["dsp_load"], seconds, before["dsp_load"]])
	# Two seconds of audio later both windows of the peak have rolled over. A busy
	# machine can stall a silent block, so a later reading counts too.
	await wait(int(2.0 * AudioServer.get_mix_rate() / BLOCK))
	var deadline := Time.get_ticks_msec() + 8000
	while synth.get_dsp_load_peak() >= before["dsp_load_peak"] * 0.3 and Time.get_ticks_msec() < deadline:
		await process_frame
	check("the peak falls again", synth.get_dsp_load_peak() < before["dsp_load_peak"] * 0.3,
			"%f after %f" % [synth.get_dsp_load_peak(), before["dsp_load_peak"]])

	# Paused while the meter still remembers the heavy blocks: they are forgotten.
	var again := hold(synth, 32)
	await wait(130)
	var busy := synth.get_dsp_load()
	release(again)
	await wait_for_silence(synth)
	synth.stream_paused = true
	await wait_msec(800)
	synth.stream_paused = false
	await wait(4)
	check("after a pause the load starts over", synth.get_dsp_load() > 0.0 and synth.get_dsp_load() < busy * 0.1,
			"%f, before the pause %f" % [synth.get_dsp_load(), busy])
	synth.queue_free()
	await wait(8)

func release(held: Array[SynthNoteContext]) -> void:
	for context in held:
		context.note_off(context.get_absolute_time())

func wait_for_silence(synth: AudioSynthPlayer) -> void:
	var deadline := Time.get_ticks_msec() + 20000
	while synth.get_active_voice_count() > 0 and Time.get_ticks_msec() < deadline:
		await process_frame

# The time p_notes of a sound take to render offline, as a share of their length.
func offline_share(sound: VASynthConfiguration, p_notes: int) -> float:
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = AudioServer.get_mix_rate()
	for i in p_notes:
		playback.queue_note(sound, 40 + i, 1.0)
	playback.render_offline(BLOCK)
	var began := Time.get_ticks_usec()
	playback.render_offline(int(AudioServer.get_mix_rate()))
	return float(Time.get_ticks_usec() - began) / 1e6

# The sums the totals have to be, read while the audio thread stands still.
func compare_totals(synths: Array[AudioSynthPlayer], freed: Dictionary) -> String:
	AudioServer.lock()
	var totals := SynthStats.get_totals()
	var sum: Dictionary = freed.duplicate()
	for key: String in ["dsp_load", "dsp_load_peak", "voices", "pending_events"]:
		sum[key] = 0
	for synth in synths:
		var stats := synth.get_stats()
		for key: String in sum:
			sum[key] += stats[key]
	AudioServer.unlock()
	var wrong: PackedStringArray = []
	for key: String in sum:
		if not is_equal_approx(totals[key], sum[key]):
			wrong.append("%s %s, players %s" % [key, totals[key], sum[key]])
	if totals["playbacks"] != synths.size():
		wrong.append("playbacks %d, players %d" % [totals["playbacks"], synths.size()])
	return ", ".join(wrong)

func test_totals_and_counters() -> void:
	# What earlier tests' players left behind.
	var earlier := SynthStats.get_totals()
	var freed: Dictionary = {}
	for key in COUNTERS:
		freed[key] = earlier[key]
	var a := make_synth(make_config(SINE, 1.0), 2)
	var b := make_synth(make_config(SINE, 0.5), 8)
	await wait(8)
	hold(a, 5) # 3 stolen
	hold(b, 8) # loud enough to clip
	b.schedule_note(72, 0.5, 0, -1) # frame 0 is long past: late
	await wait(32)
	var stats_a := a.get_stats()
	var stats_b := b.get_stats()
	check("counters agree with the getters",
			stats_a["stolen_notes"] == a.get_stolen_note_count() and stats_a["stolen_notes"] >= 3
			and stats_b["late_events"] == b.get_late_event_count() and stats_b["late_events"] > 0
			and stats_b["clipped_samples"] == b.get_clipped_sample_count() and stats_b["clipped_samples"] > 0
			and stats_b["non_finite_samples"] == b.get_non_finite_sample_count()
			and stats_b["ramp_overflows"] == b.get_ramp_overflow_count(), "%s / %s" % [stats_a, stats_b])
	var synths: Array[AudioSynthPlayer] = [reference, a, b]
	var wrong := compare_totals(synths, freed)
	check("totals are the sum of the players", wrong.is_empty(), wrong)

	var before := SynthStats.get_totals()
	a.queue_free()
	await wait_msec(700)
	await wait(8)
	var after := SynthStats.get_totals()
	var fell: PackedStringArray = []
	for key in COUNTERS:
		if after[key] < before[key]:
			fell.append("%s %d -> %d" % [key, before[key], after[key]])
	check("totals do not fall when a player is freed", fell.is_empty() and after["stolen_notes"] >= 3, ", ".join(fell))
	check("a freed player's voices leave the totals", after["voices"] == b.get_active_voice_count() and after["playbacks"] == 2, str(after))
	b.queue_free()
	await wait(8)

func test_pause_and_stop() -> void:
	var synth := make_synth(make_config())
	await wait(8)
	hold(synth, 4)
	await wait(32)
	synth.stream_paused = true
	check("paused: the player reads 0 at once", silent_load(synth.get_stats()), str(synth.get_stats()))
	await wait_msec(800)
	var totals := SynthStats.get_totals()
	check("paused: the totals read 0 for it", totals["voices"] == 0 and totals["playbacks"] == 1, str(totals))
	synth.stream_paused = false
	await wait(32)
	check("resumed: the voices are back", synth.get_active_voice_count() == 4 and synth.get_dsp_load() > 0.0, str(synth.get_stats()))
	synth.stop()
	check("stopped: the player reads 0 at once", silent_load(synth.get_stats()), str(synth.get_stats()))
	await wait_msec(800)
	totals = SynthStats.get_totals()
	check("stopped: the totals read 0 for it", totals["voices"] == 0 and totals["playbacks"] == 1, str(totals))
	synth.queue_free()
	await wait(8)

# A player that no longer renders keeps its counters in the totals, also once freed.
func test_counters_of_idle_players() -> void:
	for how: String in ["paused", "stopped"]:
		var synth := make_synth(make_config(), 2)
		await wait(8)
		hold(synth, 5)
		await wait(16)
		var before: int = SynthStats.get_totals()["stolen_notes"]
		var own := synth.get_stolen_note_count()
		if how == "paused":
			synth.stream_paused = true
		else:
			synth.stop()
		await wait_msec(800)
		var idle: int = SynthStats.get_totals()["stolen_notes"]
		synth.queue_free()
		await wait_msec(300)
		await wait(8)
		var after: int = SynthStats.get_totals()["stolen_notes"]
		check("a %s player keeps its counters" % how, own >= 3 and idle == before and after == before,
				"own %d, totals %d, then %d, freed %d" % [own, before, idle, after])

func test_positional() -> void:
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.make_current()
	var host := AudioStreamPlayer3D.new()
	host.position = Vector3(0, 0, -2)
	root.add_child(host)
	var earlier := SynthStats.get_totals()
	var freed: Dictionary = {}
	for key in COUNTERS:
		freed[key] = earlier[key]
	var synth := make_synth(make_config())
	synth.set_host(host)
	await wait(8)
	hold(synth, 3)
	await wait(64)
	var stats := synth.get_stats()
	check("positional: voices and load", stats["voices"] == 3 and stats["dsp_load"] > 0.0, str(stats))
	var synths: Array[AudioSynthPlayer] = [reference, synth]
	var wrong := compare_totals(synths, freed)
	check("positional: counted once", wrong.is_empty(), wrong)
	synth.queue_free()
	host.queue_free()
	camera.queue_free()
	await wait(8)

func test_monitors() -> void:
	SynthMonitors.remove() # nothing there yet
	SynthMonitors.add()
	SynthMonitors.add()
	var synth := make_synth(make_config())
	await wait(8)
	hold(synth, 2)
	await wait(32)
	var ids: Array[StringName] = [SynthMonitors.DSP_LOAD, SynthMonitors.VOICES, SynthMonitors.STOLEN_NOTES,
			SynthMonitors.LATE_EVENTS, SynthMonitors.CLIPPED_SAMPLES]
	var missing := ids.filter(func(id: StringName) -> bool: return not Performance.has_custom_monitor(id))
	check("monitors are added", missing.is_empty(), str(missing))
	var voices: float = Performance.get_custom_monitor(SynthMonitors.VOICES)
	var load_percent: float = Performance.get_custom_monitor(SynthMonitors.DSP_LOAD)
	check("monitors read the totals", voices == 2.0 and load_percent > 0.0
			and Performance.get_custom_monitor(SynthMonitors.STOLEN_NOTES) == float(SynthStats.get_totals()["stolen_notes"]),
			"voices %f, load %f %%" % [voices, load_percent])
	AudioServer.lock()
	var shown: float = Performance.get_custom_monitor(SynthMonitors.DSP_LOAD)
	var total: float = SynthStats.get_totals()["dsp_load"]
	AudioServer.unlock()
	check("the load monitor is in percent", total > 0.0 and is_equal_approx(shown, total * 100.0), "%f for a load of %f" % [shown, total])
	SynthMonitors.remove()
	SynthMonitors.remove()
	check("monitors are removed", ids.all(func(id: StringName) -> bool: return not Performance.has_custom_monitor(id)), "")
	synth.queue_free()
	await wait(8)

func test_overlay() -> void:
	var synth := make_synth(make_config())
	await wait(8)
	hold(synth, 3)
	await wait(32)
	var overlay := SynthStatsOverlay.new()
	overlay.warning_load = 1000.0
	root.add_child(overlay)
	check("overlay shows the voices", overlay.get_text().contains("voices 3") and overlay.get_text().contains("synth load"), overlay.get_text())
	check("overlay is within its limit", not overlay.is_warning(), overlay.get_text())
	check("overlay takes no input", overlay.mouse_filter == Control.MOUSE_FILTER_IGNORE, str(overlay.mouse_filter))
	check("overlay has a size", overlay.size.x > 50.0 and overlay.size.y > 30.0, str(overlay.size))
	overlay.warning_load = 0.0
	overlay.refresh()
	check("overlay warns above the limit", overlay.is_warning(), overlay.get_text())
	# The synth plays on while the tree is paused, so that there is news to show.
	synth.process_mode = Node.PROCESS_MODE_ALWAYS
	paused = true
	hold(synth, 1)
	await wait_msec(800)
	check("overlay updates in a paused tree", overlay.get_text().contains("voices 4"), overlay.get_text())
	paused = false
	synth.process_mode = Node.PROCESS_MODE_INHERIT
	for scale: float in [0.0, 0.1]:
		Engine.time_scale = scale
		var expected := "voices %d" % (5 if scale == 0.0 else 6)
		hold(synth, 1)
		await wait_msec(800)
		check("overlay updates at time_scale %s" % scale, overlay.get_text().contains(expected), overlay.get_text())
	Engine.time_scale = 1.0
	var draws: Array[int] = [0]
	overlay.draw.connect(func() -> void: draws[0] += 1)
	overlay.updates_per_second = 0.5
	overlay.refresh()
	for property: String in ["text_color", "warning_color", "background_color"]:
		await process_frame
		await process_frame
		# The load changes the text now and then, so a refresh may redraw as well.
		var drawn := draws[0]
		overlay.set(property, Color.GREEN)
		await process_frame
		await process_frame
		check("a new %s is drawn" % property, draws[0] > drawn, "%d draws" % draws[0])
	var large := overlay.size
	overlay.font_size = 8
	await process_frame
	check("a smaller font shrinks the panel", overlay.size.x < large.x and overlay.size.y < large.y, "%s from %s" % [overlay.size, large])
	overlay.hide()
	check("hidden overlay does not process", not overlay.is_processing(), str(overlay.is_processing()))
	var text := overlay.get_text()
	hold(synth, 1)
	await wait(32)
	check("hidden overlay does not read", overlay.get_text() == text, overlay.get_text())
	overlay.show()
	check("shown overlay reads at once", overlay.is_processing() and overlay.get_text().contains("voices 7"), overlay.get_text())
	overlay.queue_free()
	synth.queue_free()
	await wait(8)

# The size and layout the user gives the overlay are left as they are.
func test_overlay_layout() -> void:
	var parent := Control.new()
	parent.size = Vector2(1152, 648)
	root.add_child(parent)

	var corner := SynthStatsOverlay.new()
	corner.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	corner.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	corner.grow_vertical = Control.GROW_DIRECTION_BEGIN
	parent.add_child(corner)
	var wide := SynthStatsOverlay.new()
	wide.set_anchors_preset(Control.PRESET_TOP_WIDE)
	parent.add_child(wide)
	var minimum := SynthStatsOverlay.new()
	minimum.custom_minimum_size = Vector2(400, 0)
	parent.add_child(minimum)
	var sized := SynthStatsOverlay.new()
	sized.size = Vector2(500, 200)
	parent.add_child(sized)
	await process_frame
	await process_frame
	var small := corner.size
	for overlay: SynthStatsOverlay in [corner, wide, minimum, sized]:
		overlay.font_size = 28
	await process_frame
	await process_frame
	check("a corner panel grows inwards", corner.size.x > small.x and corner.size.y > small.y
			and corner.get_rect().end.is_equal_approx(parent.size), "%s, was %s wide" % [corner.get_rect(), small])
	check("a wide preset stays wide", wide.size.x == parent.size.x, str(wide.get_rect()))
	check("the user's minimum size is kept", minimum.custom_minimum_size == Vector2(400, 0) and minimum.size.x >= 400.0,
			"%s, size %s" % [minimum.custom_minimum_size, minimum.size])
	check("the user's size is kept", sized.size == Vector2(500, 200) and sized.custom_minimum_size == Vector2.ZERO, str(sized.size))
	parent.queue_free()
	await process_frame
