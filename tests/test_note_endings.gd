extends SceneTree
# When a note ends: the amplitude the engine really plays decides it, other envelopes
# have no say, a note that cannot fall silent by itself is faded out, a held note at
# sustain 0 frees its voice, and effects ring out before the voice leaves the mix.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_note_endings.gd

const SR := 44100
const SINE := 0
const SQUARE := 1

const ADDITIVE := 0
const MULTIPLICATIVE := 1

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func adsr(attack: float, decay: float, sustain: float, release: float) -> ADSR:
	var env := ADSR.new()
	env.attack = attack
	env.decay = decay
	env.sustain_level = sustain
	env.release = release
	return env

func param(base: float, source: ModulationSource = null, amount := 1.0, type := ADDITIVE) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.base_value = base
	p.mod_amount = amount
	p.mod_type = type
	p.source = source
	return p

# A sine voice with the given amplitude.
func patch(amplitude: ModulatedParameter) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	sound.amplitude_modulation = amplitude
	var pitch := ModulatedParameter.new()
	pitch.mod_min = -48.0
	pitch.mod_max = 48.0
	sound.pitch_modulation = pitch
	sound.pulse_width_modulation = param(0.5)
	sound.top_waveform = SINE
	sound.middle_waveform = SINE
	sound.bottom_waveform = SINE
	return sound

func enveloped(attack: float, decay: float, sustain: float, release: float) -> VASynthConfiguration:
	return patch(param(0.0, adsr(attack, decay, sustain, release)))

func with_effect(sound: VASynthConfiguration, effect: SynthAudioEffect) -> VASynthConfiguration:
	var chain := EffectChain.new()
	chain.add_effect(effect)
	sound.effect_chain = chain
	return sound

func echo(time: float, feedback: float, mix := 1.0) -> DelayEffect:
	var delay := DelayEffect.new()
	delay.delay_time_parameter.base_value = time
	delay.feedback_parameter.base_value = feedback
	delay.mix_parameter.base_value = mix
	return delay

func frame(seconds: float) -> int:
	return int(round(seconds * SR))

func new_playback() -> SynthAudioStreamPlayback:
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = SR
	return playback

# Mixes `seconds` on `playback` in calls of `block` frames.
func pull(playback: SynthAudioStreamPlayback, seconds: float, block := 512) -> PackedVector2Array:
	var out := PackedVector2Array()
	var left := frame(seconds)
	while left > 0:
		out.append_array(playback.render_offline(mini(block, left)))
		left -= block
	return out

func peak(out: PackedVector2Array, from: float, to: float) -> float:
	var p := 0.0
	for i in range(frame(from), mini(frame(to), out.size())):
		p = maxf(p, absf(out[i].x))
	return p

# Time of the last sample that is not exactly zero, -1 if there is none.
func last_sound(out: PackedVector2Array) -> float:
	for i in range(out.size() - 1, -1, -1):
		if out[i].x != 0.0:
			return float(i) / SR
	return -1.0

# Largest step between neighbouring samples in [from, to): a cut shows as one.
func max_step(out: PackedVector2Array, from: float, to: float) -> float:
	var step := 0.0
	for i in range(maxi(frame(from), 1), mini(frame(to), out.size())):
		step = maxf(step, absf(out[i].x - out[i - 1].x))
	return step

# One note on a fresh playback. off < 0: never released.
func play(sound: SynthConfiguration, off: float, seconds: float, velocity := 1.0, note := 45.0) -> Dictionary:
	var playback := new_playback()
	var context := playback.queue_note_at(sound, note, velocity, 0, -1 if off < 0.0 else frame(off))
	var out := pull(playback, seconds)
	return {"out": out, "context": context, "voices": playback.get_active_voice_count(), "playback": playback}

func ended(r: Dictionary) -> bool:
	return r.context.is_note_finished() and r.voices == 0

func state(r: Dictionary) -> String:
	return "%s, %d voices, last sound %.4f s" % [r.context.get_note_state_name(), r.voices, last_sound(r.out)]

func test_other_envelopes_have_no_say() -> void:
	var sound := enveloped(0.01, 0.01, 1.0, 0.5)
	var pitch := sound.pitch_modulation
	pitch.mod_amount = 12.0
	pitch.source = adsr(0.001, 0.01, 0.0, 0.01)
	var r := play(sound, 0.2, 1.0)
	check("pitch envelope with sustain 0 does not cut a held note", peak(r.out, 0.1, 0.2) > 0.9, state(r))
	check("pitch envelope with a short release does not cut the release", peak(r.out, 0.4, 0.45) > 0.3, state(r))
	check("the amplitude release still ends the note", ended(r) and absf(last_sound(r.out) - 0.7) < 0.02, state(r))

	var filter := LowPassFilter.new()
	filter.cutoff_parameter.base_value = 1000.0
	filter.cutoff_parameter.source = adsr(0.001, 0.01, 0.0, 0.01)
	filter.cutoff_parameter.mod_amount = 100.0
	r = play(with_effect(enveloped(0.01, 0.01, 1.0, 0.5), filter), 0.2, 1.2)
	check("filter envelope does not cut a note", peak(r.out, 0.4, 0.45) > 0.2 and ended(r), state(r))

func test_fade_without_envelope() -> void:
	var lfo := LFO.new()
	lfo.rate = 3.0
	var cases := {"constant": param(0.8), "LFO": param(0.6, lfo, 0.3)}
	for label: String in cases:
		var sound := patch(cases[label])
		var held := play(sound, -1.0, 6.0)
		check(label + " amplitude: a held note stays", not ended(held) and peak(held.out, 5.9, 6.0) > 0.2, state(held))
		var r := play(sound, 0.2, 0.3)
		var last := last_sound(r.out)
		check(label + " amplitude: ends 5 to 10 ms after note-off", ended(r) and last > 0.205 and last < 0.21, state(r))
		check(label + " amplitude: fades", peak(r.out, 0.206, 0.208) < 0.6 * peak(r.out, 0.18, 0.2), "%f" % peak(r.out, 0.206, 0.208))
		check(label + " amplitude: no click", max_step(r.out, 0.19, 0.22) < 1.05 * max_step(r.out, 0.1, 0.19), "%f against %f" % [max_step(r.out, 0.19, 0.22), max_step(r.out, 0.1, 0.19)])

func test_floor() -> void:
	# Amplitude between 0.3 and 0.9: the envelope's release, then the fade.
	var sound := patch(param(0.3, adsr(0.01, 0.01, 1.0, 0.2), 0.6))
	var r := play(sound, 0.2, 0.6)
	check("floor: the release is heard", peak(r.out, 0.28, 0.3) > 0.55, "%f" % peak(r.out, 0.28, 0.3))
	check("floor: the floor is reached", peak(r.out, 0.37, 0.39) > 0.29, "%f" % peak(r.out, 0.37, 0.39))
	var last := last_sound(r.out)
	check("floor: then faded out", ended(r) and last > 0.402 and last < 0.415, state(r))
	check("floor: no click", max_step(r.out, 0.39, 0.43) < 1.05 * max_step(r.out, 0.05, 0.2), "%f" % max_step(r.out, 0.39, 0.43))

func test_inverted_envelope_swells() -> void:
	var amplitude := param(0.0, adsr(0.01, 0.01, 1.0, 0.3), 0.8)
	amplitude.invert_mod = true
	var r := play(patch(amplitude), 0.2, 0.8)
	check("an inverted envelope is not ended at note-off while silent", peak(r.out, 0.4, 0.45) > 0.4 and ended(r), state(r))

func test_sustain_zero() -> void:
	var percussive := enveloped(0.005, 0.1, 0.0, 0.2)
	var r := play(percussive, -1.0, 0.3)
	check("sustain 0: a held note frees its voice", ended(r), state(r))
	check("sustain 0: after the whole decay", last_sound(r.out) > 0.095 and last_sound(r.out) < 0.11, state(r))
	check("sustain 0: the note reads as off", not r.context.is_note_on(), state(r))
	var context: SynthNoteContext = r.context
	context.note_off(context.absolute_time)
	r.playback.queue_note_off(context)
	var after := pull(r.playback, 0.1)
	check("sustain 0: a later note-off is harmless", context.is_note_finished() and r.playback.get_active_voice_count() == 0 and last_sound(after) < 0.0,
			context.get_note_state_name())

	r = play(enveloped(0.01, 0.01, 1.0, 0.1), -1.0, 0.2, 0.0)
	check("velocity 0: a held note frees its voice", ended(r), state(r))
	r = play(enveloped(0.01, 0.01, 1.0, 0.1), 0.05, 0.2, 0.0)
	check("velocity 0: released", ended(r), state(r))

func test_held_notes_that_stay() -> void:
	# A slow attack that starts at 0.
	var r := play(enveloped(1.0, 0.1, 0.0, 0.1), -1.0, 0.9)
	check("attack from 0 is not ended", not ended(r) and peak(r.out, 0.8, 0.9) > 0.7, state(r))
	r = play(enveloped(1.0, 0.1, 0.0, 0.1), -1.0, 1.4)
	check("and ends after its decay", ended(r), state(r))

	# Tremolo that rests at exactly 0 half of the time.
	var lfo := LFO.new()
	lfo.rate = 2.0
	lfo.wave_type = SQUARE
	var tremolo := param(0.0, lfo)
	r = play(patch(tremolo), -1.0, 2.0)
	check("tremolo through 0 is not ended", not ended(r) and peak(r.out, 1.0, 1.24) > 0.9 and peak(r.out, 1.3, 1.45) == 0.0, state(r))

	# A script turns the amplitude down to 0 and up again, on envelopes that sustain
	# and on one that has decayed but sits on a base value.
	var cases := {
		"multiplicative": [patch(param(0.8, adsr(0.01, 0.01, 0.8, 0.1), 0.2, MULTIPLICATIVE)), 0.8],
		"sustain 0 on a base value": [patch(param(0.3, adsr(0.01, 0.01, 0.0, 0.1), 0.5)), 0.3],
	}
	for label: String in cases:
		var sound: VASynthConfiguration = cases[label][0]
		var playback := new_playback()
		var context := playback.queue_note_at(sound, 45.0, 1.0, 0)
		pull(playback, 0.2)
		# The context does not reach the engine's parameters; a player does.
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		var track := mixer.add_track(sound, 1)
		mixer.schedule_note(track, 45.0, 1.0, 0, -1)
		mixer.schedule_parameter(track, "amplitude", 0.0, frame(0.2))
		mixer.schedule_parameter(track, "amplitude", cases[label][1], frame(0.5))
		var out := mixer.render(frame(0.8))
		check(label + ": amplitude 0 for a while does not end the note", peak(out, 0.3, 0.5) == 0.0 and peak(out, 0.6, 0.8) > 0.2,
				"%f then %f" % [peak(out, 0.3, 0.5), peak(out, 0.6, 0.8)])
		check(label + ": held note still there", not context.is_note_finished() and playback.get_active_voice_count() == 1, context.get_note_state_name())

	# get_context() without note_on: waiting, not over.
	var idle := new_playback()
	var waiting := idle.queue_note_at(enveloped(0.01, 0.01, 0.0, 0.1), 45.0, 1.0, SR)
	pull(idle, 0.5)
	check("a note that has not started is not ended", not waiting.is_note_finished(), waiting.get_note_state_name())

func test_engine_reported_level() -> void:
	# What an engine that decides for itself does, from outside.
	var playback := new_playback()
	var context := playback.queue_note_at(enveloped(0.01, 0.01, 1.0, 1.0), 45.0, 1.0, 0)
	pull(playback, 0.1)
	context.start_release(context.absolute_time)
	context.update_amplitude(0.0)
	var out := pull(playback, 0.1)
	check("start_release() and update_amplitude(0) end a note", context.is_note_finished() and playback.get_active_voice_count() == 0 and last_sound(out) < 0.001,
			"%s, last sound %f" % [context.get_note_state_name(), last_sound(out)])

func test_tails() -> void:
	# Wet-only echoes, further apart than the voice's dry signal lasts.
	var sound := with_effect(enveloped(0.001, 0.02, 1.0, 0.02), echo(1.5, 0.5))
	var r := play(sound, 0.05, 8.0)
	check("first slow echo is heard", peak(r.out, 1.5, 1.6) > 0.5, "%f" % peak(r.out, 1.5, 1.6))
	check("third slow echo is heard", peak(r.out, 4.5, 4.6) > 0.1, "%f" % peak(r.out, 4.5, 4.6))
	check("voice still there for the next echo", not ended(r), state(r))
	pull(r.playback, 30.0)
	check("and leaves once the echoes are inaudible", r.context.is_note_finished() and r.playback.get_active_voice_count() == 0, r.context.get_note_state_name())

	# A reverse delay gives a sound back up to two delay times later.
	var reverse := ReverseDelay.new()
	reverse.delay_time_parameter.base_value = 1.0
	reverse.feedback_parameter.base_value = 0.0
	reverse.mix_parameter.base_value = 1.0
	r = play(with_effect(enveloped(0.001, 0.02, 1.0, 0.02), reverse), 0.05, 2.5)
	check("reversed sound is still heard", peak(r.out, 1.8, 2.0) > 0.3, "%f" % peak(r.out, 1.8, 2.0))

	# A dry voice has nothing to wait for.
	var playback := new_playback()
	var context := playback.queue_note_at(enveloped(0.001, 0.02, 1.0, 0.02), 45.0, 1.0, 0, frame(0.05))
	pull(playback, 0.08, 64)
	check("a dry voice leaves at the note's end", context.is_note_finished() and playback.get_active_voice_count() == 0, context.get_note_state_name())

	# A filter has no tail length: the voice leaves shortly after it has gone quiet.
	var filter := LowPassFilter.new()
	filter.cutoff_parameter.base_value = 500.0
	r = play(with_effect(enveloped(0.001, 0.02, 1.0, 0.02), filter), 0.05, 0.3)
	check("a filtered voice leaves soon after", ended(r), state(r))

	# An effect that keeps itself going: the voice is faded out and freed anyway.
	var runaway := echo(0.05, 0.3)
	runaway.feedback_parameter.mod_max = 1.0
	runaway.feedback_parameter.base_value = 1.0
	sound = with_effect(enveloped(0.001, 0.02, 1.0, 0.02), runaway)
	r = play(sound, 0.1, 5.5)
	check("self-sustaining effect: still sounding after 5 s", not ended(r) and peak(r.out, 5.0, 5.5) > 0.3, state(r))
	var rest := pull(r.playback, 1.5)
	check("self-sustaining effect: voice freed by the limit", r.context.is_note_finished() and r.playback.get_active_voice_count() == 0, r.context.get_note_state_name())
	check("self-sustaining effect: faded, not cut", max_step(rest, 0.0, 1.5) < 1.05 * max_step(r.out, 4.5, 5.5), "%f against %f" % [max_step(rest, 0.0, 1.5), max_step(r.out, 4.5, 5.5)])

func first_difference(a: Variant, b: Variant) -> int:
	if a.size() != b.size():
		return mini(a.size(), b.size())
	for i in a.size():
		if a[i] != b[i]:
			return i
	return -1

func test_same_sample_everywhere() -> void:
	var floor_patch := patch(param(0.3, adsr(0.003, 0.05, 0.6, 0.07), 0.6))
	var cases := {
		"release": enveloped(0.003, 0.05, 0.6, 0.07),
		"fade": patch(param(0.8)),
		"release and fade": floor_patch,
		"sustain 0": enveloped(0.003, 0.07, 0.0, 0.07),
		"echo": with_effect(enveloped(0.003, 0.05, 0.6, 0.07), echo(0.05, 0.2, 0.5)),
	}
	# Note-off inside a block of every size used here.
	const OFF := 12345
	const TOTAL := 44100
	for label: String in cases:
		var sound: VASynthConfiguration = cases[label]
		var release_at := -1.0 if label == "sustain 0" else (OFF - 0.5) / SR
		var reference := SynthOfflineRenderer.render_note_stereo(sound, 45.0, 1.0, float(TOTAL) / SR, release_at, SR, 512)
		for block: int in [64, 100]:
			var other := SynthOfflineRenderer.render_note_stereo(sound, 45.0, 1.0, float(TOTAL) / SR, release_at, SR, block)
			check("%s: renderer, blocks of %d" % [label, block], first_difference(reference, other) < 0, "differs at %d" % first_difference(reference, other))
		var off := -1 if label == "sustain 0" else OFF
		var mixer := SynthOfflineMixer.new()
		mixer.init(SR)
		mixer.schedule_note(mixer.add_track(sound, 1), 45.0, 1.0, 0, off)
		var mixed := mixer.render(TOTAL)
		check(label + ": mixer", first_difference(reference, mixed) < 0, "differs at %d" % first_difference(reference, mixed))
		# The live mix, pulled in odd sizes.
		for block: int in [441, 4096]:
			var playback := new_playback()
			playback.queue_note_at(sound, 45.0, 1.0, 0, off)
			var live := pull(playback, float(TOTAL) / SR, block)
			check("%s: playback, pulls of %d" % [label, block], first_difference(reference, live) < 0, "differs at %d" % first_difference(reference, live))

# Active voices after every quarter of a beat of a drum pattern that never sends a note-off.
func test_drum_pattern() -> void:
	var drum := enveloped(0.001, 0.08, 0.0, 0.1)
	var playback := new_playback()
	for k in 16:
		playback.queue_note_at(drum, 36.0, 1.0, k * frame(0.25))
	var counts := []
	for k in 16:
		pull(playback, 0.0625)
		counts.append(playback.get_active_voice_count())
		pull(playback, 0.1875)
		counts.append(playback.get_active_voice_count())
	var expected := []
	for k in 16:
		expected.append_array([1, 0])
	check("drum pattern without note-offs: one voice per hit, freed between hits", counts == expected, str(counts))

	# The mixer knows too, so a small pool does not cut a hit that still sounds:
	# two hits, silence, the same two hits again must sound the same again.
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	var long_drum := enveloped(0.001, 0.5, 0.0, 0.1)
	long_drum.reset_phase_on_note = true
	var track := mixer.add_track(long_drum, 2)
	var second := frame(1.5)
	for at: int in [0, second]:
		mixer.schedule_note(track, 45.0, 1.0, at, -1)
		mixer.schedule_note(track, 52.0, 1.0, at + frame(0.1), -1)
	var out := mixer.render(2 * second)
	var worst := 0.0
	for i in second:
		worst = maxf(worst, absf(out[second + i].x - out[i].x))
	check("mixer: held hits at sustain 0 free their voices", worst < 0.001, "differs by %f" % worst)

func _initialize() -> void:
	test_other_envelopes_have_no_say()
	test_fade_without_envelope()
	test_floor()
	test_inverted_envelope_swells()
	test_sustain_zero()
	test_held_notes_that_stay()
	test_engine_reported_level()
	test_tails()
	test_same_sample_everywhere()
	test_drum_pattern()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
