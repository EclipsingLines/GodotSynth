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

func ping_pong(time: float, feedback: float) -> PingPongDelay:
	var delay := PingPongDelay.new()
	delay.get_parameter("delay_time").base_value = time
	delay.get_parameter("feedback").base_value = feedback
	delay.get_parameter("mix").base_value = 1.0
	return delay

# A percussive hit: it ends by itself after 51 ms, also while held.
func hit() -> VASynthConfiguration:
	return enveloped(0.001, 0.05, 0.0, 0.05)

func with_effects(sound: VASynthConfiguration, effects: Array) -> VASynthConfiguration:
	var chain := EffectChain.new()
	for effect: SynthAudioEffect in effects:
		chain.add_effect(effect)
	sound.effect_chain = chain
	return sound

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

	# A note that waits for its frame: waiting, not over.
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

	# Delays in series add up, and so does a delay time raised by modulation.
	var slow := echo(0.5, 0.0)
	slow.delay_time_parameter.source = VelocityModSource.new()
	slow.delay_time_parameter.mod_amount = 1.0
	var chains := {
		"two 1 s delays": [[echo(1.0, 0.0), echo(1.0, 0.0)], 2.0],
		"three 0.5 s delays": [[echo(0.5, 0.0), echo(0.5, 0.0), echo(0.5, 0.0)], 1.5],
		"ping-pong 1 s, delay 0.8 s": [[ping_pong(1.0, 0.0), echo(0.8, 0.0)], 1.8],
		"delay 0.5 s modulated to 1.5 s": [[slow], 1.5],
	}
	for label: String in chains:
		var at: float = chains[label][1]
		for off: float in [-1.0, 0.04]:
			r = play(with_effects(hit(), chains[label][0]), off, at + 0.3)
			check("%s, %s: the echo is heard" % [label, "held" if off < 0.0 else "released"], peak(r.out, at, at + 0.06) > 0.2, "%f, %s" % [peak(r.out, at, at + 0.06), state(r)])

	# The master chain rings on after its voices, for as long as its delays add up to.
	var master := hit()
	var bus := EffectChain.new()
	bus.add_effect(echo(1.0, 0.0))
	bus.add_effect(echo(1.0, 0.0))
	master.master_effect_chain = bus
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.schedule_note(mixer.add_track(master, 1), 45.0, 1.0, 0, -1)
	var mixed := mixer.render(frame(2.3))
	check("master chain, two 1 s delays: the echo is heard", peak(mixed, 2.0, 2.06) > 0.2, "%f" % peak(mixed, 2.0, 2.06))

	# The voice waits for the time between two echoes, not for the whole tail.
	var cases := {"one echo": [echo(0.5, 0.0), 1.2], "feedback 0.5": [echo(0.5, 0.5), 8.0]}
	for label: String in cases:
		var until: float = cases[label][1]
		var playback_wait := new_playback()
		var waiting := playback_wait.queue_note_at(with_effect(hit(), cases[label][0]), 45.0, 1.0, 0)
		var out := pull(playback_wait, until)
		var last := 0
		for i in out.size():
			if absf(out[i].x) >= 1.0e-4:
				last = i
		check(label + ": the voice leaves one echo time after the last echo", waiting.is_note_finished() and until - float(last) / SR > 0.55,
				"last audible %.3f s, %s" % [float(last) / SR, waiting.get_note_state_name()])
		var early := new_playback()
		var early_context := early.queue_note_at(with_effect(hit(), cases[label][0]), 45.0, 1.0, 0)
		pull(early, float(last) / SR + 0.62)
		check(label + ": and not much later", early_context.is_note_finished() and early.get_active_voice_count() == 0, early_context.get_note_state_name())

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
	# The limit can fall on a zero crossing, which hides a cut: try other notes too.
	for note: float in [46.0, 50.0]:
		r = play(sound, 0.1, 5.0, 1.0, note)
		rest = pull(r.playback, 2.0)
		var whole: PackedVector2Array = r.out + rest
		check("self-sustaining effect, note %d: faded, not cut" % int(note), r.context.is_note_finished() and max_step(whole, 4.9, 7.0) < 1.05 * max_step(whole, 4.0, 4.9),
				"%f against %f" % [max_step(whole, 4.9, 7.0), max_step(whole, 4.0, 4.9)])

# Every echo: what a voice puts out is what its effects give for the same dry
# signal when they are never cut off.
func test_no_echo_is_lost() -> void:
	var sparse := MultiTapDelay.new()
	sparse.get_parameter("base_delay").base_value = 0.6
	sparse.get_parameter("spread").base_value = 2.0
	sparse.get_parameter("taps").base_value = 3.0
	sparse.get_parameter("feedback").base_value = 0.0
	sparse.get_parameter("mix").base_value = 1.0
	var reverse := ReverseDelay.new()
	reverse.delay_time_parameter.base_value = 0.7
	reverse.mix_parameter.base_value = 1.0
	var filtered := FilteredDelay.new()
	filtered.get_parameter("mix").base_value = 1.0
	var tape := TapeDelay.new()
	tape.get_parameter("mix").base_value = 1.0
	var comb := CombFilterDelay.new()
	comb.delay_time_parameter.base_value = 0.05
	var reverb := Reverb.new()
	reverb.get_parameter("mix").base_value = 1.0
	# Feedback that only the modulation brings up.
	var fed := echo(0.6, 0.0)
	fed.feedback_parameter.source = VelocityModSource.new()
	fed.feedback_parameter.mod_amount = 0.7
	var cases := {
		"delay with feedback": [echo(0.7, 0.6)],
		"delay, modulated feedback": [fed],
		"two delays with feedback": [echo(0.6, 0.5), echo(0.9, 0.4)],
		"sparse multi-tap": [sparse],
		"ping-pong": [ping_pong(0.7, 0.6)],
		"reverse delay": [reverse],
		"filtered delay": [filtered],
		"tape delay": [tape],
		"comb filter": [comb],
		"reverb behind a delay": [echo(1.2, 0.0), reverb],
	}
	const SECONDS := 9.0
	for label: String in cases:
		# The dry hit on its own, then through fresh copies of the effects.
		var dry := SynthOfflineRenderer.render_note_stereo(hit(), 45.0, 1.0, SECONDS, -1.0, SR, 512)
		var effects: Array = cases[label]
		var chain := EffectChain.new()
		for effect: SynthAudioEffect in effects:
			chain.add_effect(effect.duplicate(true) if effect is Reverb else effect)
		var voice := play(with_effects(hit(), effects), -1.0, SECONDS)
		var context := SynthNoteContext.new()
		context.note_on(45.0, 1.0)
		chain.set_sample_rate(SR)
		chain.reset()
		var worst := 0.0
		var last := 0.0
		for i in dry.size():
			context.update_time(float(i) / SR)
			var expected := chain.process_sample(dry[i].x, context)
			if absf(expected) >= 1.0e-3:
				last = float(i) / SR
			worst = maxf(worst, absf(expected - voice.out[i].x))
		check(label + ": no echo is lost", worst < 1.0e-3 and last > 0.0, "differs by %f, heard until %.2f s, voice %s" % [worst, last, state(voice)])

func ready_player(sound: SynthConfiguration, polyphony: int) -> AudioSynthPlayer:
	var player := AudioSynthPlayer.new()
	player.configuration = sound
	player.polyphony = polyphony
	root.add_child(player)
	return player

# Waits until the player's audio clock has moved `seconds` on.
func wait(player: AudioSynthPlayer, seconds: float) -> void:
	var until := player.get_mixed_frames() + int(seconds * AudioServer.get_mix_rate())
	var from := Time.get_ticks_msec()
	while player.get_mixed_frames() < until and Time.get_ticks_msec() - from < 10000:
		OS.delay_msec(5)

# Ringing voices go before a held note that still sounds.
func test_stealing() -> void:
	var sound := with_effect(enveloped(0.001, 0.02, 1.0, 0.02), echo(0.2, 0.6, 0.5))
	var player := ready_player(sound, 4)
	var held := player.get_context()
	held.note_on(57.0, 1.0)
	var short_notes: Array[SynthNoteContext] = []
	for i in 12:
		var context := player.get_context()
		context.note_on(69.0, 0.5)
		wait(player, 0.03)
		context.note_off(context.absolute_time)
		wait(player, 0.07)
		short_notes.append(context)
	check("live: a held note is not stolen while other voices only ring out", not held.is_note_finished() and held.is_note_on(), held.get_note_state_name())
	check("live: the voice that has rung longest goes first", short_notes[-4].is_note_finished() and not short_notes[-1].is_note_finished() and not short_notes[-2].is_note_finished(),
			str(short_notes.map(func(c: SynthNoteContext) -> String: return c.get_note_state_name())))

	# Several notes in one go each get a voice of their own.
	var at_once: Array[SynthNoteContext] = []
	for i in 3:
		at_once.append(player.get_context())
		at_once[i].note_on(60.0 + i, 0.5)
	wait(player, 0.1)
	check("live: notes started together take different voices", at_once.all(func(c: SynthNoteContext) -> bool: return c.is_note_on() and not c.is_note_finished()) and held.is_note_on(),
			str(at_once.map(func(c: SynthNoteContext) -> String: return c.get_note_state_name())))
	player.free()

	# A context that has had no note_on yet is waiting, not over.
	player = ready_player(enveloped(0.5, 0.5, 0.0, 0.1), 2)
	var idle := player.get_context()
	wait(player, 0.2)
	check("a note in the mix that has not started is not ended", not idle.is_note_finished(), idle.get_note_state_name())
	idle.note_on(60.0, 1.0)
	wait(player, 0.01)
	check("and starts when asked to", not idle.is_note_finished() and idle.is_note_on(), idle.get_note_state_name())
	player.free()

	# Velocity set to 0 while a note is held silences it, it does not end it.
	var playback := new_playback()
	var turned := playback.queue_note_at(enveloped(0.01, 0.01, 1.0, 0.1), 45.0, 1.0, 0)
	pull(playback, 0.1)
	turned.velocity = 0.0
	var silent := pull(playback, 0.1)
	turned.velocity = 1.0
	var back := pull(playback, 0.1)
	check("velocity 0 during a held note does not end it", peak(silent, 0.05, 0.1) == 0.0 and peak(back, 0.05, 0.1) > 0.5 and not turned.is_note_finished(),
			"%f then %f, %s" % [peak(silent, 0.05, 0.1), peak(back, 0.05, 0.1), turned.get_note_state_name()])

# The offline mixer picks voices as the player does.
func test_mixer_stealing() -> void:
	# A held note, one with a long release and a silent one; then a fourth note. It
	# must sound as if every note had a voice of its own.
	for at: float in [0.3, 1.0]:
		var sound := enveloped(0.001, 0.02, 1.0, 3.0)
		sound.reset_phase_on_note = true
		var notes := [[45.0, 0.2, 0, -1], [52.0, 0.2, 0, frame(0.1)], [57.0, 0.0, 0, frame(0.1)], [64.0, 0.2, frame(at), -1]]
		var pooled := SynthOfflineMixer.new()
		pooled.init(SR)
		var track := pooled.add_track(sound, 3)
		var apart := SynthOfflineMixer.new()
		apart.init(SR)
		for n: Array in notes:
			pooled.schedule_note(track, n[0], n[1], n[2], n[3])
			apart.schedule_note(apart.add_track(sound, 1), n[0], n[1], n[2], n[3])
		var out := pooled.render(frame(at + 0.3))
		var expected := apart.render(frame(at + 0.3))
		var worst := 0.0
		for i in out.size():
			worst = maxf(worst, absf(out[i].x - expected[i].x))
		check("mixer at %.1f s: the voice that is over is taken, not one that sounds" % at, worst < 1.0e-5, "differs by %f" % worst)

	# A control that holds the amplitude up keeps a sustain-0 note, and its voice.
	for how: String in ["control", "earlier control", "schedule_parameter", "later schedule_parameter"]:
		var outs: Array[PackedVector2Array] = []
		for pool: int in [2, 3]:
			var sound := enveloped(0.001, 0.05, 0.0, 0.05)
			sound.reset_phase_on_note = true
			var mixer := SynthOfflineMixer.new()
			mixer.init(SR)
			var track := mixer.add_track(sound, pool)
			var controls := {"amplitude": 0.3}
			if how == "earlier control":
				mixer.schedule_note(track, 45.0, 1.0, 0, frame(0.1), controls)
				mixer.schedule_note(track, 45.0, 1.0, 0, -1, {"amplitude": 0.0})
				mixer.schedule_note(track, 45.0, 1.0, frame(1.0), -1)
			elif how == "schedule_parameter":
				mixer.schedule_parameter(track, "amplitude", 0.3, 0)
				mixer.schedule_note(track, 45.0, 1.0, 0, -1)
			elif how == "later schedule_parameter":
				mixer.schedule_note(track, 45.0, 1.0, 0, -1)
				mixer.schedule_parameter(track, "amplitude", 0.3, 0)
			else:
				mixer.schedule_note(track, 45.0, 1.0, 0, -1, controls)
			# Two more notes: with two voices they must leave the held one alone.
			mixer.schedule_note(track, 52.0, 1.0, frame(1.5), frame(1.6))
			mixer.schedule_note(track, 57.0, 1.0, frame(2.5), frame(2.6))
			outs.append(mixer.render(frame(3.0)))
		var worst := 0.0
		for i in outs[0].size():
			worst = maxf(worst, absf(outs[0][i].x - outs[1][i].x))
		check("mixer, %s: a note held up above sustain 0 keeps its voice" % how, worst < 1.0e-5 and peak(outs[0], 2.0, 2.4) > 0.2, "differs by %f, %f" % [worst, peak(outs[0], 2.0, 2.4)])

# The wind has an envelope again: it dies away over its release of 3 s.
func test_wind() -> void:
	var sound := VASynthConfiguration.new()
	sound.set_preset(WindPreset.new())
	sound.effect_chain = null
	var r := play(sound, 3.0, 7.0, 1.0, 60.0)
	check("wind dies away with its release", peak(r.out, 4.0, 4.5) > 0.2 * peak(r.out, 2.5, 3.0) and ended(r) and last_sound(r.out) > 5.5,
			"%f a second after note-off, %f before, %s" % [peak(r.out, 4.0, 4.5), peak(r.out, 2.5, 3.0), state(r)])

# A release longer than the limit is faded out, not cut.
func test_release_limit() -> void:
	var cases := {"release 5 s on a base value": patch(param(0.3, adsr(0.01, 0.01, 1.0, 5.0), 0.5)), "release 8 s": enveloped(0.01, 0.01, 1.0, 8.0)}
	for label: String in cases:
		for note: float in [46.0, 50.0]:
			var r := play(cases[label], 0.5, 6.0, 1.0, note)
			var last := last_sound(r.out)
			check("%s, note %d: faded before the limit" % [label, int(note)], ended(r) and last > 5.4 and last < 5.5 and max_step(r.out, 5.4, 5.6) < 1.05 * max_step(r.out, 5.0, 5.4),
					"step %f against %f, %s" % [max_step(r.out, 5.4, 5.6), max_step(r.out, 5.0, 5.4), state(r)])
	# With effects the voice outlives the limit and the release is played in full.
	var r := play(with_effect(enveloped(0.01, 0.01, 1.0, 8.0), echo(0.1, 0.0, 0.3)), 0.5, 7.0)
	check("release 8 s with an effect is not faded at the limit", peak(r.out, 6.5, 7.0) > 0.1, "%f" % peak(r.out, 6.5, 7.0))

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
	test_no_echo_is_lost()
	test_release_limit()
	test_wind()
	test_mixer_stealing()
	test_same_sample_everywhere()
	test_drum_pattern()

# The player only plays inside a running tree, so its checks come last, in the first frame.
func _process(_delta: float) -> bool:
	test_stealing()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true
