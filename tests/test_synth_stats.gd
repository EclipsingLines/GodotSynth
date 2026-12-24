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
	await test_positional()
	await test_monitors()
	await test_overlay()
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
	AudioServer.lock()
	var first := synth.get_stats()
	var second := synth.get_stats()
	AudioServer.unlock()
	check("reading the peak does not reset it", first["dsp_load_peak"] == second["dsp_load_peak"] and first["dsp_load_peak"] > 0.0,
			"%f, %f" % [first["dsp_load_peak"], second["dsp_load_peak"]])
	for context in one + many:
		context.note_off(context.get_absolute_time())
	await wait(64)
	check("released notes are gone", synth.get_active_voice_count() == 0, str(synth.get_active_voice_count()))
	synth.queue_free()
	await wait(8)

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
	hold(synth, 1)
	paused = true
	await wait_msec(800)
	paused = false
	await wait(32)
	await wait_msec(600)
	check("overlay updates by itself", overlay.get_text().contains("voices 4"), overlay.get_text())
	overlay.hide()
	check("hidden overlay does not process", not overlay.is_processing(), str(overlay.is_processing()))
	var text := overlay.get_text()
	hold(synth, 1)
	await wait(32)
	check("hidden overlay does not read", overlay.get_text() == text, overlay.get_text())
	overlay.show()
	check("shown overlay reads at once", overlay.is_processing() and overlay.get_text().contains("voices 5"), overlay.get_text())
	overlay.queue_free()
	synth.queue_free()
	await wait(8)
