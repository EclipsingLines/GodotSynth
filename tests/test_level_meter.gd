extends SceneTree
# Level meters (AudioSynthPlayer, SynthAudioStreamPlayback, CuePlayer) and SynthLevelModSource.
# Run: bash tests/verify.sh --no-build tests/test_level_meter.gd

const SR := 44100
const AMP := 0.4
const RMS := AMP / sqrt(2.0)
const BUS := "meter_test"

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

# --- Sounds ---------------------------------------------------------------------

func follow(low := 0.0, high := 1.0, sensitivity := 1.0, what := SynthLevelModSource.FOLLOW_LEVEL) -> SynthLevelModSource:
	var source := SynthLevelModSource.new()
	source.min_value = low
	source.max_value = high
	source.sensitivity = sensitivity
	source.follow = what
	return source

func drive(p: ModulatedParameter, source: ModulationSource, amount := 1.0, base := 0.0) -> void:
	p.base_value = base
	p.source = source
	p.mod_amount = amount

func gain_effect(gain: float, source: ModulationSource = null) -> ClipDistortion:
	var d := ClipDistortion.new()
	d.get_parameter("drive").base_value = 1.0
	d.get_parameter("mix").base_value = 1.0
	d.get_parameter("output_gain").base_value = gain
	d.get_parameter("output_gain").mod_max = 1.0
	if source != null:
		drive(d.get_parameter("output_gain"), source)
	return d

func chain_of(effects: Array) -> EffectChain:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	return chain

# A sine of peak AMP through `voice` effects, then `master` ones.
func patch(voice: Array = [], master: Array = [], amplitude := AMP) -> VASynthConfiguration:
	var c := VASynthConfiguration.new()
	c.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.mod_amount = amplitude
	var adsr := ADSR.new()
	adsr.attack = 0.001
	adsr.decay = 0.001
	adsr.sustain_level = 1.0
	adsr.release = 0.001
	amp.source = adsr
	c.amplitude_modulation = amp
	var pitch := ModulatedParameter.new()
	pitch.mod_max = 24.0
	c.pitch_modulation = pitch
	var pw := ModulatedParameter.new()
	pw.base_value = 0.5
	c.pulse_width_modulation = pw
	c.bottom_waveform = 0
	c.middle_waveform = 0
	c.top_waveform = 0
	if not voice.is_empty():
		c.effect_chain = chain_of(voice)
	if not master.is_empty():
		c.master_effect_chain = chain_of(master)
	return c

func note_of(hz: float) -> float:
	return 69.0 + 12.0 * log(hz / 440.0) / log(2.0)

func playback(meter := true) -> SynthAudioStreamPlayback:
	var p := SynthAudioStreamPlayback.new()
	p.sample_rate = SR
	p.set_meter_enabled(meter)
	return p

# Renders up to frame `to` in blocks of `block`.
func run(p: SynthAudioStreamPlayback, to: int, block := 512) -> PackedVector2Array:
	var out := PackedVector2Array()
	while p.get_mixed_frames() < to:
		out.append_array(p.render_offline(mini(block, to - p.get_mixed_frames())))
	return out

func readings(p: SynthAudioStreamPlayback) -> Array[float]:
	return [p.get_level(), p.get_peak(), p.get_band_level(0), p.get_band_level(1), p.get_band_level(2)]

func silent(p: SynthAudioStreamPlayback) -> bool:
	return readings(p).max() == 0.0

# --- Meter ----------------------------------------------------------------------

func test_meter() -> void:
	var p := playback()
	check("meter: 0 before anything was rendered", silent(p), str(readings(p)))
	p.queue_note_at(patch(), 69.0, 1.0, 0, 22050)
	run(p, 22016)
	check("meter: RMS of a 440 Hz sine within 4 %", absf(p.get_level() - RMS) < 0.04 * RMS, "%f, sine %f" % [p.get_level(), RMS])
	check("meter: peak within 1 %", absf(p.get_peak() - AMP) < 0.01 * AMP, "%f" % p.get_peak())
	run(p, 22050 + 6615) # one release time later
	var fallen := p.get_level() / RMS
	check("meter: falls with the release time", fallen > 0.3 and fallen < 0.45, "%f of the level after 150 ms" % fallen)
	run(p, 22050 + SR * 3)
	check("meter: exactly 0 in the silence after the note", silent(p), str(readings(p)))

	var fast := playback()
	fast.sample_rate = 96000
	fast.queue_note_at(patch(), 69.0, 1.0, 0, 48000)
	run(fast, 47616)
	var full := fast.get_level()
	run(fast, 48000 + 14400)
	check("meter: the release time holds at 96 kHz", fast.get_level() / full > 0.3 and fast.get_level() / full < 0.45, "%f" % (fast.get_level() / full))

	var names := ["low", "mid", "high"]
	var tones := [60.0, 800.0, 8000.0]
	for i in 3:
		var tone := playback()
		tone.queue_note_at(patch(), note_of(tones[i]), 1.0, 0)
		run(tone, 22528)
		var own := tone.get_band_level(i)
		var other := maxf(tone.get_band_level((i + 1) % 3), tone.get_band_level((i + 2) % 3))
		check("meter: %d Hz is in the %s band" % [int(tones[i]), names[i]], own > 0.5 * RMS and other < 0.13 * own,
				"own %f, the others up to %f" % [own, other])

	# The same readings and the same sound however the mix is cut, with events inside blocks.
	var seen := {}
	var sound := {}
	for block: int in [64, 500, 1000, 8000]:
		var q := playback()
		q.queue_note_at(patch(), 69.0, 1.0, 0, 7777)
		q.queue_note_at(patch(), note_of(3000.0), 0.5, 3333, 9999)
		var values: Array = []
		var out := PackedVector2Array()
		for at: int in [8000, 12000, 24000]:
			out.append_array(run(q, at, block))
			values.append(readings(q))
		seen[str(values)] = block
		sound[out.to_byte_array()] = block
	check("meter: readings and sound do not depend on the block size", seen.size() == 1 and sound.size() == 1, str(seen.keys()))

	var on := playback(true)
	var off := playback(false)
	for q: SynthAudioStreamPlayback in [on, off]:
		q.queue_note_at(patch([], [gain_effect(0.7)]), 69.0, 1.0, 100, 5000)
	check("meter: the output is bit-identical with it on", run(on, 12000, 300).to_byte_array() == run(off, 12000, 300).to_byte_array(), "")
	check("meter: off reads 0", silent(off), str(readings(off)))

	# Switched on in the middle, off and on again: no stale value.
	var late := playback(false)
	late.queue_note_at(patch(), 69.0, 1.0, 0)
	run(late, 3000)
	late.set_meter_enabled(true)
	run(late, 9000)
	check("meter: switched on while playing", absf(late.get_level() - RMS) < 0.04 * RMS, "%f" % late.get_level())
	late.set_meter_enabled(false)
	late.set_meter_enabled(true)
	check("meter: 0 until a new window is measured", late.get_level() == 0.0, "%f" % late.get_level())

	# A voice that produces NaN must not leave the filters or the followers stuck.
	var bad := playback()
	var broken := patch()
	broken.amplitude_modulation.source = null
	broken.amplitude_modulation.base_value = NAN
	bad.queue_note_at(broken, 69.0, 1.0, 0, 1000)
	var following := patch([gain_effect(1.0, follow(0.5, 1.0))])
	bad.queue_note_at(following, 69.0, 1.0, 2000)
	var fresh := playback()
	fresh.queue_note_at(following, 69.0, 1.0, 2000)
	var after := run(bad, 30000)
	run(fresh, 30000)
	check("meter: recovers after NaN", bad.get_non_finite_sample_count() > 0 and is_finite(after[29999].x) and bad.get_level() > 0.1
			and absf(bad.get_level() - fresh.get_level()) < 0.001 and bad.get_band_level(1) > 0.1,
			"level %f, a playback without the bad note %f" % [bad.get_level(), fresh.get_level()])

# --- The source -----------------------------------------------------------------

func test_source() -> void:
	# A master gain that follows the voice mix: gain = 0.2828 * 2.
	var unit := unit_peak()
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(patch([], [gain_effect(1.0, follow(0.0, 1.0, 2.0))]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	var out := m.render(22050)
	var early := top(out, 0, 512)
	var steady := top(out, 17000, 22050)
	var expected := unit * RMS * 2.0
	check("source: reads the level of one chunk ago", early == 0.0 and top(out, 512, 1600) > 0.01, "first 512 frames %f" % early)
	check("source: gain = level * sensitivity", absf(steady - expected) < 0.04 * expected, "%f, expected %f" % [steady, expected])

	var bounded := SynthOfflineMixer.new()
	bounded.init(SR)
	bounded.add_track(patch([], [gain_effect(1.0, follow(0.25, 0.5, 1000.0))]))
	bounded.schedule_note(0, 69.0, 1.0, 0, -1)
	var held := bounded.render(22050)
	check("source: bounded by min and max", absf(top(held, 0, 512) - unit * 0.25) < 0.001 and absf(top(held, 2000, 22050) - unit * 0.5) < 0.001,
			"%f and %f" % [top(held, 0, 512), top(held, 2000, 22050)])

	# Feedback: a voice effect raises the level it follows.
	var loop := playback()
	loop.queue_note_at(patch([gain_effect(1.0, follow(0.1, 1.0, 50.0))]), 69.0, 1.0, 0)
	check("source: feedback stays within max", top(run(loop, 44100), 0, 44100) <= unit + 0.001, "")

	var alone := follow(0.3, 0.9)
	check("source: on its own it reads min", is_equal_approx(alone.get_value(SynthNoteContext.new()), 0.3), str(alone.get_value(SynthNoteContext.new())))

	# Two players do not hear each other: a quiet one stays as quiet as alone.
	var quiet := patch([gain_effect(1.0, follow(0.0, 1.0, 1.0))], [], 0.1)
	var one := playback()
	one.queue_note_at(patch([gain_effect(1.0, follow(0.5, 1.0))]), 69.0, 1.0, 0)
	var two := playback()
	two.queue_note_at(quiet, 57.0, 1.0, 0)
	var single := playback()
	single.queue_note_at(quiet, 57.0, 1.0, 0)
	var a := PackedVector2Array()
	for block in 40:
		one.render_offline(512)
		a.append_array(two.render_offline(512))
	check("source: follows its own playback only", a.to_byte_array() == run(single, 40 * 512).to_byte_array() and one.get_level() > 4.0 * two.get_level(), "")

	# The bands.
	var by_band: Array[float] = []
	for what: int in [SynthLevelModSource.FOLLOW_LOW, SynthLevelModSource.FOLLOW_HIGH]:
		var b := SynthOfflineMixer.new()
		b.init(SR)
		b.add_track(patch([], [gain_effect(1.0, follow(0.0, 1.0, 1.0, what))]))
		b.schedule_note(0, note_of(60.0), 1.0, 0, -1)
		by_band.append(top(b.render(22050), 11025, 22050))
	check("source: can follow one band", by_band[0] > 8.0 * by_band[1], str(by_band))

# The peak a note has through gain_effect(1.0).
func unit_peak() -> float:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(patch([], [gain_effect(1.0)]))
	m.schedule_note(0, 69.0, 1.0, 0, -1)
	return top(m.render(22050), 17000, 22050)

func top(a: PackedVector2Array, from: int, to: int) -> float:
	var peak := 0.0
	for i in range(from, mini(to, a.size())):
		peak = maxf(peak, maxf(absf(a[i].x), absf(a[i].y)))
	return peak

func wah(resonator := false) -> SynthConfiguration:
	var filter := LowPassFilter.new()
	filter.resonance_base_value = 0.6
	var cutoff := filter.cutoff_parameter
	cutoff.mod_max = 8000.0
	drive(cutoff, follow(0.0, 1.0, 3.0), 4000.0, 200.0)
	if resonator:
		var r := ResonatorSynthConfiguration.new()
		r.effect_chain = chain_of([filter, gain_effect(1.0, follow(0.3, 1.0, 4.0))])
		r.master_effect_chain = chain_of([gain_effect(1.0, follow(0.3, 1.0, 4.0))])
		return r
	var c := patch([filter], [gain_effect(1.0, follow(0.3, 1.0, 4.0))])
	c.bottom_waveform = 3
	c.middle_waveform = 3
	c.top_waveform = 3
	# And the pitch, which a note otherwise reads once per block.
	drive(c.pitch_modulation, follow(0.0, 1.0, 3.0), 2.0)
	return c

func test_blocks() -> void:
	for resonator: bool in [false, true]:
		var label := "resonator" if resonator else "va"
		var results := {}
		var mixed := {}
		for block: int in [64, 333, 512, 1000, 24000]:
			var sound := wah(resonator)
			var m := SynthOfflineMixer.new()
			m.init(SR)
			m.add_track(sound)
			m.schedule_note(0, 45.0, 1.0, 100, 9000)
			m.schedule_note(0, 57.0, 0.8, 3333, 15001)
			var out := PackedVector2Array()
			while out.size() < 24000:
				out.append_array(m.render(mini(block, 24000 - out.size())))
			mixed[out.to_byte_array()] = block
			var p := playback(false)
			p.queue_note_at(sound, 45.0, 1.0, 100, 9000)
			p.queue_note_at(sound, 57.0, 0.8, 3333, 15001)
			results[run(p, 24000, block).to_byte_array()] = block
		check("blocks: %s offline mixer is bit-identical for every block size" % label, mixed.size() == 1, "%d different renders" % mixed.size())
		check("blocks: %s playback is bit-identical for every block size" % label, results.size() == 1, "%d different renders" % results.size())

		var stereo := {}
		var mono := {}
		for block: int in [64, 512, 4096]:
			stereo[SynthOfflineRenderer.render_note_stereo(wah(resonator), 45.0, 1.0, 0.4, 0.3, SR, block).to_byte_array()] = block
			mono[SynthOfflineRenderer.render_note(wah(resonator), 45.0, 1.0, 0.4, 0.3, SR, block).to_byte_array()] = block
		check("blocks: %s SynthOfflineRenderer too" % label, stereo.size() == 1 and mono.size() == 1, "%d and %d" % [stereo.size(), mono.size()])
	var moved := SynthOfflineRenderer.render_note(wah(), 45.0, 1.0, 0.4)
	var still := patch([], [], AMP)
	still.bottom_waveform = 3
	still.middle_waveform = 3
	still.top_waveform = 3
	check("blocks: the source does change the render", moved.to_byte_array() != SynthOfflineRenderer.render_note(still, 45.0, 1.0, 0.4).to_byte_array(), "")

# --- A note_on on a context that was mixed before -------------------------------

# A voice whose gain is 0.1 unless its level source hears it.
func own_gain(release := 150.0, what := SynthLevelModSource.FOLLOW_LEVEL) -> SynthLevelModSource:
	var source := follow(0.1, 1.0, 50.0, what)
	source.release_ms = release
	return source

func test_note_on_again() -> void:
	for resonator: bool in [false, true]:
		var label := "resonator" if resonator else "va"
		var sound: SynthConfiguration = patch([gain_effect(1.0, own_gain())])
		if resonator:
			sound = ResonatorSynthConfiguration.new()
			sound.effect_chain = chain_of([gain_effect(1.0, own_gain())])
		var player := make_player(sound)
		player.meter_enabled = true
		await wait_frames(player, 4096)
		var levels: Array[float] = []
		# At once, then 100 ms after get_context(), then again on the same context.
		var note := player.get_context()
		player.play_note_on_context(note, 57, 1.0)
		await wait_frames(player, 8192)
		levels.append(player.get_level())
		player.play_note_off_context(note)
		await wait_frames(player, SR)
		note = player.get_context()
		await wait_frames(player, 4410)
		for i in 2:
			if i == 1:
				await wait_frames(player, SR)
			player.play_note_on_context(note, 57, 1.0)
			await wait_frames(player, 8192)
			levels.append(player.get_level())
		check("source: %s note_on after the first block, and again" % label,
				levels[0] > 0.05 and levels[1] > 0.5 * levels[0] and levels[2] > 0.5 * levels[0], str(levels))
		player.queue_free()

	var again := {}
	for resonator: bool in [false, true]:
		var renders := {}
		for block: int in [64, 333, 1000]:
			var p := playback(false)
			var note := p.queue_note(wah(resonator), 45.0, 1.0)
			var out := run(p, 12000, block)
			note.note_on(52.0, 1.0)
			out.append_array(run(p, 24000, block))
			renders[out.to_byte_array()] = block
		again[resonator] = renders.size()
	check("blocks: a note_on again is bit-identical for every block size", again.values() == [1, 1], str(again))

# --- Settings and taps -----------------------------------------------------------

class Warnings extends Logger:
	var count := 0
	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if (code + rationale).contains("SynthLevelModSource settings"):
			count += 1

func setting(i: int) -> VASynthConfiguration:
	return patch([gain_effect(1.0, own_gain(100.0 + i))])

# The level a new note has.
func level_of(player: AudioSynthPlayer) -> float:
	await wait_frames(player, 4096)
	var note := player.get_context()
	note.note_on(69.0, 1.0)
	await wait_frames(player, 8192)
	var level := player.get_level()
	note.note_off_deferred()
	await wait_frames(player, 4096)
	return level

func test_settings() -> void:
	var warnings := Warnings.new()
	OS.add_logger(warnings)
	var player := make_player(setting(0))
	player.meter_enabled = true

	# As the audition strip does it, and a game that restarts after each change.
	for i in range(1, 40):
		player.stop()
		player.configuration = setting(i)
		player.restart_stream()
	check("settings: 39 changes of a stopped player", await level_of(player) > 0.4 and warnings.count == 0, str(warnings.count))
	for i in range(40, 80):
		player.configuration = setting(i)
		player.restart_stream()
	check("settings: 40 changes, each with restart_stream()", await level_of(player) > 0.4 and warnings.count == 0, str(warnings.count))
	player.stop()
	for i in range(80, 120):
		player.configuration = setting(i)
	check("settings: 40 changes, then a note starts the player", await level_of(player) > 0.4 and warnings.count == 0, str(warnings.count))

	# A playing player that is never started again: 32 settings, then silence.
	player.restart_stream()
	for i in range(200, 231):
		player.configuration = setting(i)
	check("settings: the 32nd still works", await level_of(player) > 0.4 and warnings.count == 0, str(warnings.count))
	player.configuration = setting(231)
	var full := await level_of(player)
	player.configuration = setting(232)
	check("settings: the 33rd reads min_value", full < 0.12 and full > 0.0, "%f" % full)
	check("settings: a full tap warns once", warnings.count == 1, str(warnings.count))
	player.play()
	await process_frame
	check("settings: play() starts over", await level_of(player) > 0.4, "")
	OS.remove_logger(warnings)
	player.queue_free()

func test_taps() -> void:
	var warnings := Warnings.new()
	OS.add_logger(warnings)
	var player := make_player(setting(0))
	player.meter_enabled = true
	player.restart_stream()
	var levels: Array[float] = []
	for i in 3: # The pool takes its voices in turn
		levels.append(await level_of(player))
	check("settings: every voice is connected after restart_stream()", levels.min() > 0.4, str(levels))

	for i in range(1, 40):
		player.configuration = setting(i)
	player.stop()
	var level := await level_of(player)
	check("settings: a full tap, stop(), then a note", level > 0.4, "%f" % level)
	player.queue_free()

	# Only the master chain has too many, and it is bound after the voices.
	var effects: Array = []
	for i in 33:
		effects.append(gain_effect(1.0, own_gain(100.0 + i)))
	var heavy := make_player(patch())
	await process_frame
	warnings.count = 0
	heavy.stop()
	heavy.configuration = patch([], effects)
	heavy.restart_stream()
	check("settings: a tap that the master chain fills warns", warnings.count == 1, str(warnings.count))
	OS.remove_logger(warnings)
	heavy.queue_free()

# The tap starts over with a new clock: nothing is left of the level before.
func test_new_clock() -> void:
	var slow := follow(0.05, 1.0, 2.0)
	slow.release_ms = 2000.0
	var peaks: Array[float] = []
	for effect: ClipDistortion in [gain_effect(1.0), gain_effect(1.0, slow)]:
		var p := playback(false)
		p.queue_note_at(patch([effect]), 69.0, 1.0, 0, 11025)
		run(p, 22050)
		p.sample_rate = 48000
		p.queue_note_at(patch([effect]), 69.0, 0.02, 22050)
		peaks.append(top(run(p, 33075), 2000, 11025)) # From frame 24050
	var gain := peaks[1] / peaks[0]
	check("source: nothing is left over on a new clock", gain < 0.2, "gain %f" % gain)

# Echoes that the level raises are not cut while they are loud.
func test_echo_tails() -> void:
	for case: Array in [[ReverseDelay, "feedback", 0.0, 500.0], [MultiTapDelay, "decay", 0.1, 3000.0]]:
		var delay: SynthAudioEffect = case[0].new()
		var source := follow(0.0, 1.0, 4.0)
		source.release_ms = case[3]
		if delay is ReverseDelay:
			delay.get_parameter("delay_time").base_value = 0.3
		drive(delay.get_parameter(case[1]), source, 0.8, case[2])
		var m := SynthOfflineMixer.new()
		m.init(SR)
		m.add_track(patch([], [delay]))
		m.schedule_note(0, 69.0, 1.0, 0, 11025)
		var out := m.render(SR * 30)
		var last := out.size() - 1
		while last > 0 and out[last] == Vector2.ZERO:
			last -= 1
		var at_end := top(out, last - 2205, last + 1)
		check("source: %s echoes die away, not cut" % case[1], last < out.size() - 1 and at_end < 0.02,
				"ends at %d, peak before that %f" % [last, at_end])

# --- Panned, silent and bad input ------------------------------------------------

# The peaks of both sides of a panned note.
func panned(voice: Array, master: Array) -> Vector2:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	m.add_track(patch(voice, master))
	m.schedule_note(0, 69.0, 1.0, 0, -1, {"pan": 0.75})
	var peak := Vector2.ZERO
	var out := m.render(22050)
	for i in range(11025, 22050):
		peak = peak.max(out[i].abs())
	return peak

func test_sides() -> void:
	var fixed := panned([gain_effect(1.0)], [])
	var voice := panned([gain_effect(1.0, follow(0.25, 1.0, 1000.0))], [])
	check("source: hears a panned voice", fixed.x > 0.05 and voice.is_equal_approx(fixed), "%s, fixed gain %s" % [voice, fixed])
	fixed = panned([], [gain_effect(1.0)])
	var master := panned([], [gain_effect(1.0, follow(0.25, 1.0, 1000.0))])
	check("source: moves both sides of a master effect", master.is_equal_approx(fixed), "%s, fixed gain %s" % [master, fixed])

	# A long release: the level of a loud note is still there after a gap.
	var slow := follow(0.0, 1.0, 1.0)
	slow.release_ms = 2000.0
	var peaks: Array[float] = []
	for effect: ClipDistortion in [gain_effect(1.0), gain_effect(1.0, slow)]:
		var m := SynthOfflineMixer.new()
		m.init(SR)
		m.add_track(patch([], [effect]))
		m.schedule_note(0, 69.0, 1.0, 0, 11025)
		m.schedule_note(0, 69.0, 0.1, 44100, -1)
		peaks.append(top(m.render(55125), 46000, 55125))
	# The quiet note alone would give a gain of 0.03.
	var held := peaks[1] / peaks[0]
	check("source: falls through silence, not to nothing", held > 0.1 and held < 0.8, "gain %f" % held)

	# NaN in the first samples of a voice that SynthOfflineRenderer does not screen.
	var broken := patch([gain_effect(1.0, follow(0.1, 1.0, 50.0))])
	broken.pulse_width_modulation.mod_amount = INF
	broken.pulse_width_modulation.source = broken.amplitude_modulation.source.duplicate()
	var out := SynthOfflineRenderer.render_note(broken, 69.0, 1.0, 0.5)
	var bad := 0
	var late := 0.0
	for i in out.size():
		if not is_finite(out[i]):
			bad += 1
		elif i > 11025:
			late = maxf(late, absf(out[i]))
	check("source: hears on after NaN", bad > 0 and bad < 4410 and late > 0.2, "%d bad samples, then up to %f" % [bad, late])

# A ducking reverb is measured with the room it has in silence.
func test_held_tail() -> void:
	var ends: Array[int] = []
	for ducking: bool in [false, true]:
		var reverb := Reverb.new()
		var room: ModulatedParameter = reverb.get_parameter("room_size")
		room.base_value = 1.0
		if ducking:
			drive(room, follow(1.0, 0.0, 4.0))
		var m := SynthOfflineMixer.new()
		m.init(SR)
		m.add_track(patch([], [reverb]))
		m.schedule_note(0, 69.0, 1.0, 0, 4410)
		var out := m.render(SR * 8)
		var last := out.size() - 1
		while last > 0 and out[last] == Vector2.ZERO:
			last -= 1
		ends.append(last)
	check("source: the tail of a ducking reverb is not cut early", ends[1] > 0.8 * ends[0], "ends at %s frames, fixed room first" % str(ends))

# --- Live -----------------------------------------------------------------------

func wait_frames(player: AudioSynthPlayer, frames: int) -> void:
	var until := player.get_mixed_frames() + frames
	var deadline := Time.get_ticks_msec() + 5000
	while player.get_mixed_frames() < until and Time.get_ticks_msec() < deadline:
		await process_frame

func make_player(sound: SynthConfiguration) -> AudioSynthPlayer:
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	root.add_child(player)
	return player

func test_player() -> void:
	var player := make_player(patch())
	check("player: off by default", not player.meter_enabled, "")
	player.meter_enabled = true
	var other := make_player(patch())
	other.meter_enabled = true
	var note := player.get_context()
	note.note_on(69.0, 1.0)
	await wait_frames(player, 16384)
	check("player: level, peak and bands", absf(player.get_level() - RMS) < 0.05 * RMS and absf(player.get_peak() - AMP) < 0.02
			and player.get_band_level(AudioSynthPlayer.BAND_MID) > player.get_band_level(AudioSynthPlayer.BAND_HIGH),
			"%f %f" % [player.get_level(), player.get_peak()])
	check("player: another player hears nothing of it", other.get_level() == 0.0, "%f" % other.get_level())
	player.stream_paused = true
	check("player: 0 while paused", player.get_level() == 0.0 and player.get_peak() == 0.0, "%f" % player.get_level())
	player.stream_paused = false
	player.volume_db = -40.0
	await wait_frames(player, 8192)
	check("player: measured before the node's volume", absf(player.get_level() - RMS) < 0.05 * RMS, "%f" % player.get_level())
	player.stop()
	check("player: 0 after stop()", player.get_level() == 0.0 and player.get_peak() == 0.0, "%f" % player.get_level())
	player.play()
	await process_frame
	await wait_frames(player, 4096)
	note = player.get_context()
	note.note_on(69.0, 1.0)
	await wait_frames(player, 8192)
	var before := player.get_level()
	player.stop()
	player.play()
	check("player: stop() and play() in one frame read 0", before > 0.1 and player.get_level() == 0.0, "%f, then %f" % [before, player.get_level()])
	await process_frame
	await wait_frames(player, 4096)
	note = player.get_context()
	note.note_on(69.0, 1.0)
	await wait_frames(player, 16384)
	check("player: measures again after play()", absf(player.get_level() - RMS) < 0.05 * RMS, "%f" % player.get_level())
	player.queue_free()

	# Panned fully to one side: the louder channel.
	var panned := make_player(patch())
	panned.meter_enabled = true
	panned.schedule_note(69, 1.0, panned.get_mixed_frames() + 1024, -1, {"pan": 1.0})
	await wait_frames(panned, 16384)
	check("player: a panned note reads its louder channel", panned.get_level() > 0.9 * RMS and panned.get_level() < 1.5 * RMS,
			"%f, centred %f" % [panned.get_level(), RMS])
	panned.queue_free()

	var host := AudioStreamPlayer2D.new()
	host.position = Vector2(100000, 0)
	root.add_child(host)
	var hosted := make_player(patch())
	hosted.meter_enabled = true
	hosted.set_host(host)
	await wait_frames(hosted, 4096)
	note = hosted.get_context()
	note.note_on(69.0, 1.0)
	await wait_frames(hosted, 16384)
	check("player: a hosted synth reports its own level, however far the host", absf(hosted.get_level() - RMS) < 0.05 * RMS, "%f" % hosted.get_level())
	hosted.queue_free()
	host.queue_free()
	other.queue_free()

# The live output of a player, captured on a bus, against the offline mixer.
func test_live_is_offline() -> void:
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, BUS)
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 2.0
	AudioServer.add_bus_effect(bus, capture)
	var sound := patch([], [gain_effect(1.0, follow(0.25, 1.0, 3.0))])
	var player := make_player(sound)
	player.bus = BUS
	await wait_frames(player, 4096)
	AudioServer.lock()
	capture.clear_buffer()
	var on := player.get_mixed_frames() + 2000
	player.schedule_note(69, 1.0, on, on + 9000)
	AudioServer.unlock()
	await wait_frames(player, 2000 + 9000 + 4096)
	var heard := capture.get_buffer(capture.get_frames_available())
	var m := SynthOfflineMixer.new()
	m.init(int(AudioServer.get_mix_rate()))
	m.add_track(sound, player.polyphony)
	var offset := on % 512 + 1024 # The same place on the followers' grid
	m.schedule_note(0, 69.0, 1.0, offset, offset + 9000)
	var expected := m.render(offset + 9000)
	var first := func(a: PackedVector2Array) -> int:
		for i in a.size():
			if a[i] != Vector2.ZERO:
				return i
		return -1
	var from_heard: int = first.call(heard)
	var from_expected: int = first.call(expected)
	var worst := INF
	if from_heard >= 0 and from_expected >= 0 and heard.size() >= from_heard + 8000:
		worst = 0.0
		for i in 8000:
			worst = maxf(worst, absf(heard[from_heard + i].x - expected[from_expected + i].x))
	check("live: the player plays what the offline mixer renders", worst < 1.0e-6, "largest difference %f" % worst)
	player.queue_free()
	AudioServer.remove_bus(bus)

func test_cue() -> void:
	var cue := CuePlayer.new()
	root.add_child(cue)
	cue.meter_enabled = true
	var diagnostics := cue.load_source("tempo 120\nstate a:\n  s(\"kick*8\")\n  n(\"0\").s(\"bass\")\nstate b:\n  s(\"kick*8\")\n")
	check("cue: loads", cue.is_loaded(), str(diagnostics))
	if not cue.is_loaded():
		return
	var all_on := true
	for player: AudioSynthPlayer in cue.players.values():
		all_on = all_on and player.meter_enabled
	check("cue: meter_enabled reaches the players", all_on and cue.players.size() == 3, str(cue.players.keys()))
	var releases: Array[float] = []
	for ms: float in [500.0, NAN]:
		cue.meter_release_ms = ms
		releases.append(cue.meter_release_ms)
		for player: AudioSynthPlayer in cue.players.values():
			releases.append(player.meter_release_ms)
	check("cue: meter_release_ms reaches the players, NaN as 0", releases == [500.0, 500.0, 500.0, 500.0, 0.0, 0.0, 0.0, 0.0], str(releases))
	cue.meter_release_ms = 150.0
	check("cue: 0 before play", cue.get_level() == 0.0, "")
	cue.play()
	var clock: AudioSynthPlayer = cue.players.values()[0]
	await wait_frames(clock, SR / 2)
	cue.play_quantized("snare", 60, "now")
	await wait_frames(clock, 4096)
	AudioServer.lock()
	var total := cue.get_level()
	var bass := cue.get_level("bass")
	var kick := cue.get_level("kick")
	var snare := cue.get_level("snare")
	var low := cue.get_band_level(AudioSynthPlayer.BAND_LOW, "bass")
	var sum := 0.0
	for player: AudioSynthPlayer in cue.players.values():
		sum += pow(player.get_level(), 2.0)
	AudioServer.unlock()
	check("cue: the power sum of its players and one-shots", total > 0.0 and bass > 0.0 and snare > 0.0
			and is_equal_approx(total, sqrt(sum + snare * snare)) and is_equal_approx(total, sqrt(bass * bass + kick * kick + snare * snare)),
			"total %f bass %f kick %f snare %f" % [total, bass, kick, snare])
	check("cue: a band of one instrument", low > 0.0, "%f" % low)
	check("cue: a known instrument that does not play is 0", cue.get_level("pad") == 0.0 and cue._unmetered.is_empty(), "")
	check("cue: an unknown instrument is 0 and warned about once", cue.get_level("nobody") == 0.0 and cue.get_level("nobody") == 0.0
			and cue._unmetered.size() == 1, str(cue._unmetered))
	cue.meter_enabled = false
	check("cue: 0 when switched off", cue.get_level() == 0.0, "")
	cue.stop()
	cue.queue_free()

func _initialize() -> void:
	test_meter()
	test_source()
	test_blocks()
	test_sides()
	test_held_tail()
	test_new_clock()
	test_echo_tails()
	_live()

func _live() -> void:
	await process_frame
	await test_player()
	await test_note_on_again()
	await test_settings()
	await test_taps()
	await test_live_is_offline()
	await test_cue()
	await process_frame
	quit(0 if failures.is_empty() else 1)
