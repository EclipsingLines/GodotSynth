extends SceneTree
# Note starts and stop-all: a reused voice starts from clean modulation state (and,
# when asked, a clean oscillator phase), and RELEASE_ALL releases notes instead of
# resetting their contexts.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_note_start.gd

const SR := 44100
# Second notes start on a multiple of the mixer's 512-frame chunk, so their block
# boundaries line up with a note that starts at frame 0.
const SECOND := 44032
const ONSET := 2048
# A voice taken from a note that still sounds lets it die away over 3 ms, mixed into the
# start of the next one: comparisons with a fresh voice begin after that.
const STEAL_FADE := 133
const RELEASING := 2 # SynthNoteContext.NOTE_STATE_RELEASING

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func make_config(attack := 0.05, decay := 0.05, sustain := 0.4, release := 0.05) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 1.0
	amp.mod_type = 2 # absolute
	var adsr := ADSR.new()
	adsr.attack = attack
	adsr.decay = decay
	adsr.sustain_level = sustain
	adsr.release = release
	amp.source = adsr
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	sound.pulse_width_modulation = ModulatedParameter.new()
	sound.bottom_waveform = 0
	sound.middle_waveform = 0
	sound.top_waveform = 0
	return sound

func make_playback() -> SynthAudioStreamPlayback:
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = SR
	return playback

func peak(a: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(from, mini(to, a.size())):
		p = maxf(p, maxf(absf(a[i].x), absf(a[i].y)))
	return p

# Largest sample difference between a[a_from, a_from + count) and b[b_from, ...).
func max_diff(a: PackedVector2Array, a_from: int, b: PackedVector2Array, b_from: int, count: int) -> float:
	var d := 0.0
	for i in count:
		d = maxf(d, absf(a[a_from + i].x - b[b_from + i].x))
		d = maxf(d, absf(a[a_from + i].y - b[b_from + i].y))
	return d

# One note on a one-voice mixer track: the onset a fresh voice produces.
func fresh_onset(config: SynthConfiguration, note: float) -> PackedVector2Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(config, 1)
	m.schedule_note(t, note, 1.0, 0, -1)
	return m.render(ONSET)

# Two notes on the same (only) voice; off < 0 keeps the first one held.
func reused_voice(config: SynthConfiguration, first: float, off: int, second: float) -> PackedVector2Array:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(config, 1)
	m.schedule_note(t, first, 1.0, 0, off)
	m.schedule_note(t, second, 1.0, SECOND, -1)
	return m.render(SECOND + ONSET)

func test_release_all_long_release() -> void:
	var playback := make_playback()
	var ctx := playback.queue_note(make_config(0.01, 0.01, 1.0, 1.0), 69.0, 1.0)
	playback.render_offline(SR / 2)
	var time_before := ctx.get_note_time()
	playback.release_all()
	var out := playback.render_offline(SR / 10)
	check("stop-all: held note still audible 0.1 s later", peak(out, SR / 20, out.size()) > 0.5, "peak %f" % peak(out, SR / 20, out.size()))
	check("stop-all: note is releasing", ctx.get_note_state() == RELEASING, ctx.get_note_state_name())
	check("stop-all: note time carries on", ctx.get_note_time() > time_before + 0.09, "%f before, %f after" % [time_before, ctx.get_note_time()])
	playback.render_offline(SR * 2)
	var silent := playback.render_offline(SR / 10)
	check("stop-all: decays to silence", peak(silent, 0, silent.size()) < 0.001, "peak %f" % peak(silent, 0, silent.size()))
	check("stop-all: voice leaves the mix", playback.get_active_voice_count() == 0, str(playback.get_active_voice_count()))
	check("stop-all: note finished", ctx.is_note_finished(), ctx.get_note_state_name())

# Stop-all while a released note is only ringing out its delay tail.
func test_release_all_during_tail() -> void:
	var config := make_config(0.01, 0.01, 1.0, 0.05)
	var delay := DelayEffect.new()
	delay.delay_time_parameter.base_value = 0.1
	delay.feedback_parameter.base_value = 0.3
	delay.mix_parameter.base_value = 0.5
	var chain := EffectChain.new()
	chain.add_effect(delay)
	config.effect_chain = chain
	var playback := make_playback()
	var ctx := playback.queue_note_at(config, 69.0, 1.0, 0, SR / 10)
	playback.render_offline(SR / 4)
	check("stop-all in tail: voice still ringing", playback.get_active_voice_count() == 1 and not ctx.is_note_on(), str(playback.get_active_voice_count()))
	playback.release_all()
	playback.render_offline(SR * 8)
	check("stop-all in tail: voice leaves the mix", playback.get_active_voice_count() == 0, "%d voices, note %s" % [playback.get_active_voice_count(), ctx.get_note_state_name()])
	check("stop-all in tail: note finished", ctx.is_note_finished(), ctx.get_note_state_name())

# Peak of each 128-sample window from `from`: the envelope of a high sine,
# whatever its phase.
func envelope(a: PackedVector2Array, from: int) -> PackedFloat32Array:
	var env := PackedFloat32Array()
	for w in ONSET / 128:
		env.append(peak(a, from + w * 128, from + (w + 1) * 128))
	return env

func test_envelope_restarts() -> void:
	# name, attack, decay, sustain, release, frame of the first note's note-off
	var cases := [
		["from sustain", 0.05, 0.05, 0.4, 0.05, -1],
		["from silent sustain", 0.05, 0.05, 0.0, 0.05, -1],
		["from decay", 0.05, 2.0, 0.4, 0.05, -1],
		["from release", 0.05, 0.05, 0.4, 2.0, SR / 2],
	]
	for c: Array in cases:
		var config := make_config(c[1], c[2], c[3], c[4])
		var fresh := envelope(fresh_onset(config, 105.0), 0)
		var reused := envelope(reused_voice(config, 105.0, c[5], 105.0), SECOND)
		var d := 0.0
		for i in range(ceili(STEAL_FADE / 128.0), fresh.size()):
			d = maxf(d, absf(reused[i] - fresh[i]))
		check("reused voice attacks like a fresh one, " + c[0], d < 0.05, "envelopes differ by up to %f" % d)

# A filter envelope on the voice's effect chain restarts with the note too.
func test_effect_envelope_restarts() -> void:
	var config := make_config(0.001, 0.001, 1.0, 0.05)
	var env := ADSR.new()
	env.attack = 0.2
	env.decay = 0.01
	env.sustain_level = 1.0
	var cutoff := ModulatedParameter.new()
	cutoff.base_value = 100.0
	cutoff.mod_min = 20.0
	cutoff.mod_max = 20000.0
	cutoff.mod_amount = 3000.0
	cutoff.source = env
	var filter := LowPassFilter.new()
	filter.set_parameter("cutoff", cutoff)
	var chain := EffectChain.new()
	chain.add_effect(filter)
	config.effect_chain = chain
	var fresh := fresh_onset(config, 93.0)
	config.set("reset_phase_on_note", true)
	# First note held, so both envelopes are in sustain when the voice is taken.
	var reused := reused_voice(config, 93.0, -1, 93.0)
	# The old note's fade goes through the filter too, which takes a little longer to settle.
	var fresh_peak := peak(fresh, 3 * STEAL_FADE, ONSET)
	var reused_peak := peak(reused, SECOND + 3 * STEAL_FADE, SECOND + ONSET)
	check("effect envelope restarts on a reused voice", absf(reused_peak - fresh_peak) < 0.1 * fresh_peak, "fresh %f, reused %f" % [fresh_peak, reused_peak])

# The echo of the first note must still sound after a second note took the voice.
func test_delay_tail_survives() -> void:
	var config := make_config(0.001, 0.001, 1.0, 0.01)
	var delay := DelayEffect.new()
	delay.delay_time_parameter.base_value = 0.5
	delay.feedback_parameter.base_value = 0.0
	delay.mix_parameter.base_value = 0.5
	var chain := EffectChain.new()
	chain.add_effect(delay)
	config.effect_chain = chain
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(config, 1)
	m.schedule_note(t, 69.0, 1.0, 0, SR / 10)
	# Silent second note: everything after it is the first note's echo.
	m.schedule_note(t, 69.0, 0.000001, SR * 3 / 10, SR * 4 / 10)
	var out := m.render(SR)
	var echo := peak(out, SR * 52 / 100, SR * 58 / 100)
	check("delay tail survives a new note on the voice", echo > 0.2, "echo peak %f" % echo)

func kick_config() -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.preset = KickDrumPreset.new()
	return config

func test_kick_and_phase_option() -> void:
	var kick := kick_config()
	check("kick preset turns the phase reset on", kick.get("reset_phase_on_note") == true, str(kick.get("reset_phase_on_note")))
	var fresh := fresh_onset(kick, 36.0)
	var reused := reused_voice(kick, 36.0, SR / 4, 36.0)
	check("kick is audible", peak(fresh, 0, ONSET) > 0.05, "peak %f" % peak(fresh, 0, ONSET))
	# The kick's low-pass filter keeps its memory across notes, like every effect,
	# so allow that residue (about 0.0013, gone within 64 samples).
	var d := max_diff(reused, SECOND, fresh, 0, ONSET)
	check("two kicks on one voice have the same onset", d < 0.002, "max difference %f" % d)
	# Without effects, oscillator and envelopes alone give identical samples.
	var dry := kick_config()
	dry.effect_chain = EffectChain.new()
	d = max_diff(reused_voice(dry, 36.0, SR / 4, 36.0), SECOND, fresh_onset(dry, 36.0), 0, ONSET)
	check("two dry kicks on one voice are identical at the onset", d == 0.0, "max difference %f" % d)
	# A kick still held (its envelope sustains at zero) must not silence the next one.
	var held := reused_voice(kick_config(), 36.0, -1, 36.0)
	d = max_diff(held, SECOND, fresh, 0, ONSET)
	check("kick after a held kick has the same onset", d < 0.002, "max difference %f" % d)

	check("phase reset is off by default", make_config().get("reset_phase_on_note") == false, str(make_config().get("reset_phase_on_note")))
	var other := kick_config()
	other.preset = BassPreset.new()
	check("another preset turns it off again", other.get("reset_phase_on_note") == false, str(other.get("reset_phase_on_note")))

# With the option off the oscillator runs on from where the voice stopped, as before.
func test_default_phase_unchanged() -> void:
	var config := make_config()
	var unset := reused_voice(config, 69.0, SR / 4, 69.0)
	config.set("reset_phase_on_note", false)
	var off := reused_voice(config, 69.0, SR / 4, 69.0)
	check("explicit false renders like the default", unset == off, "renders differ")
	var fresh := fresh_onset(make_config(), 69.0)
	var d := max_diff(unset, SECOND, fresh, 0, ONSET)
	check("default keeps the oscillator phase", d > 0.01, "max difference %f" % d)
	config.set("reset_phase_on_note", true)
	var on := reused_voice(config, 69.0, SR / 4, 69.0)
	d = max_diff(on, SECOND, fresh, 0, ONSET)
	check("phase option gives a fresh onset", d < 0.001, "max difference %f" % d)

# The same note on a fresh voice: offline renderer and mixer agree.
func test_renderer_matches_mixer() -> void:
	var config := kick_config()
	var mono := SynthOfflineRenderer.render_note(config, 36.0, 1.0, float(ONSET) / SR)
	var mixed := fresh_onset(config, 36.0)
	var d := 0.0
	for i in mini(mono.size(), mixed.size()):
		d = maxf(d, absf(clampf(mono[i], -1.0, 1.0) - mixed[i].x))
	check("offline renderer and mixer agree on a kick", mono.size() == ONSET and d < 0.001, "%d samples, max difference %f" % [mono.size(), d])

func _initialize() -> void:
	test_release_all_long_release()
	test_release_all_during_tail()
	test_envelope_restarts()
	test_effect_envelope_restarts()
	test_delay_tail_survives()
	test_kick_and_phase_option()
	test_default_phase_unchanged()
	test_renderer_matches_mixer()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
