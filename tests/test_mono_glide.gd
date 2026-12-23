extends SceneTree
# Mono and legato voices and glide: pitch and level measured in rendered audio,
# what the notes' contexts read as, and that live and offline renders agree.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_mono_glide.gd

const SR := 44100
const SINE := 0
const POLY := SynthConfiguration.VOICE_POLY
const MONO := SynthConfiguration.VOICE_MONO
const LEGATO := SynthConfiguration.VOICE_LEGATO
const ALWAYS := SynthConfiguration.GLIDE_ALWAYS
const PEAK := 0.2 # amplitude 0.25 at sustain 0.8

var failures: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)

func param(value: float, low := 0.0, high := 1.0) -> ModulatedParameter:
	var p := ModulatedParameter.new()
	p.mod_min = low
	p.mod_max = high
	p.base_value = value
	return p

func patch(mode := POLY, glide := 0.0, attack := 0.005, sustain := 0.8, release := 0.02) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := param(0.0)
	amp.mod_amount = 0.25
	amp.mod_type = 2 # absolute
	var env := ADSR.new()
	env.attack = attack
	env.decay = 0.01
	env.sustain_level = sustain
	env.release = release
	amp.source = env
	sound.amplitude_modulation = amp
	sound.pitch_modulation = param(0.0, -48.0, 48.0)
	sound.pulse_width_modulation = param(0.5)
	sound.bottom_waveform = SINE
	sound.middle_waveform = SINE
	sound.top_waveform = SINE
	sound.voice_mode = mode
	sound.glide_time = glide
	return sound

# Notes as [on, off, midi, velocity, controls]; the last two are optional.
func mixer_for(sound: SynthConfiguration, notes: Array, polyphony := 4) -> SynthOfflineMixer:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(sound, polyphony)
	for n: Array in notes:
		m.schedule_note(t, n[2], n[3] if n.size() > 3 else 1.0, n[0], n[1], n[4] if n.size() > 4 else {})
	return m

func render(sound: SynthConfiguration, notes: Array, frames: int, block := 0) -> PackedVector2Array:
	var m := mixer_for(sound, notes)
	if block <= 0:
		return m.render(frames)
	var out := PackedVector2Array()
	while out.size() < frames:
		out.append_array(m.render(mini(block, frames - out.size())))
	return out

# The pitch in MIDI notes of every period from rising zero crossing to the next,
# as [frame of its middle, pitch].
func periods(x: PackedVector2Array, from: int, to: int) -> Array:
	var out: Array = []
	var last := -1.0
	for i in range(maxi(from, 1), mini(to, x.size())):
		if x[i - 1].x < 0.0 and x[i].x >= 0.0:
			var at := float(i - 1) + x[i - 1].x / (x[i - 1].x - x[i].x)
			if last >= 0.0:
				out.append([(at + last) * 0.5, 69.0 + 12.0 * log(SR / (at - last) / 440.0) / log(2.0)])
			last = at
	return out

# The average pitch between two frames.
func pitch(x: PackedVector2Array, from: int, to: int) -> float:
	var found := periods(x, from, to)
	if found.size() < 2:
		return -1.0
	var cycles := 0.0
	var frames := 0.0
	for p: Array in found:
		cycles += 1.0
		frames += SR / (440.0 * pow(2.0, (p[1] - 69.0) / 12.0))
	return 69.0 + 12.0 * log(SR * cycles / frames / 440.0) / log(2.0)

func near(name: String, x: PackedVector2Array, from: int, to: int, midi: float, tolerance := 0.02) -> void:
	var got := pitch(x, from, to)
	check(name, absf(got - midi) <= tolerance, "%.4f, expected %.4f" % [got, midi])

# The pitch at a frame of a glide, between the periods around it.
func pitch_at(x: PackedVector2Array, frame: int) -> float:
	var found := periods(x, frame - 2000, frame + 2000)
	for i in range(1, found.size()):
		if found[i][0] >= frame:
			return remap(frame, found[i - 1][0], found[i][0], found[i - 1][1], found[i][1])
	return -1.0

func glides_past(name: String, x: PackedVector2Array, frame: int, midi: float) -> void:
	var got := pitch_at(x, frame)
	check(name, absf(got - midi) <= 0.2, "%.4f, expected %.4f" % [got, midi])

func peak(x: PackedVector2Array, from: int, to: int) -> float:
	var p := 0.0
	for i in range(from, to):
		p = maxf(p, absf(x[i].x))
	return p

# The largest step from one sample to the next.
func step_of(x: PackedVector2Array, from: int, to: int) -> float:
	var s := 0.0
	for i in range(from, to):
		s = maxf(s, absf(x[i].x - x[i - 1].x))
	return s

func difference(a: PackedVector2Array, b: PackedVector2Array) -> float:
	if a.size() != b.size():
		return INF
	var d := 0.0
	for i in a.size():
		d = maxf(d, maxf(absf(a[i].x - b[i].x), absf(a[i].y - b[i].y)))
	return d

func test_defaults() -> void:
	var fresh := VASynthConfiguration.new()
	check("defaults: poly, no glide", fresh.voice_mode == POLY and fresh.glide_time == 0.0 and fresh.glide_mode == SynthConfiguration.GLIDE_OVERLAP, "")
	var notes := [[0, 20000, 57], [5000, 30000, 64], [25000, 40000, 60]]
	check("poly ignores glide_time unless glide is always", difference(render(patch(), notes, 44100), render(patch(POLY, 0.3), notes, 44100)) == 0.0, "differs")
	for bad: float in [-1.0, NAN]:
		fresh.glide_time = bad
		check("glide_time %f is not taken as it is" % bad, fresh.glide_time == 0.0, str(fresh.glide_time))

func test_glide() -> void:
	var on := 22050
	var length := int(0.2 * SR)
	var x := render(patch(LEGATO, 0.2), [[0, 60000, 45], [on, 60000, 57]], 55000)
	near("before the glide", x, 2000, on, 45.0)
	glides_past("midway", x, on + length / 2, 51.0)
	glides_past("a quarter in", x, on + length / 4, 48.0)
	near("the end pitch is exact", x, on + length + 500, 55000, 57.0, 0.002)
	check("the end pitch is the plain note's", absf(pitch(x, 33000, 55000) - pitch(render(patch(), [[0, 60000, 57]], 55000), 33000, 55000)) < 0.001, "")
	# 60 semitones a second: a period of 5 to 9 ms moves by 0.6 at most. A step
	# of a whole block of 512 would be 0.7 or nothing.
	var track := periods(x, on - 1000, on + length + 1000)
	var jump := 0.0
	var back := 0.0
	for i in range(1, track.size()):
		jump = maxf(jump, track[i][1] - track[i - 1][1])
		back = maxf(back, track[i - 1][1] - track[i][1])
	check("no steps in a glide", jump < 0.6 and back < 0.01, "up %.3f, down %.3f" % [jump, back])
	check("no click at a legato takeover", step_of(x, on - 200, on + 2000) < step_of(x, 33000, 40000) * 1.02,
			"%f against %f" % [step_of(x, on - 200, on + 2000), step_of(x, 33000, 40000)])
	# Frame exact: nothing changes before the second note's frame.
	var alone := render(patch(LEGATO, 0.2), [[0, 60000, 45]], 55000)
	check("the glide starts on the note's frame", difference(x.slice(0, on), alone.slice(0, on)) == 0.0 and difference(x.slice(on, on + 64), alone.slice(on, on + 64)) > 0.0, "")

	# A new note during a glide starts from the pitch heard now.
	x = render(patch(LEGATO, 0.2), [[0, 60000, 45], [on, 60000, 57], [on + length / 2, 60000, 45]], 55000)
	var half := on + length / 2
	glides_past("a note during a glide starts where it is", x, half + 200, 51.0 - 12.0 * 200.0 / length / 2.0)
	near("and ends on its own note", x, half + length + 500, 55000, 45.0, 0.005)
	check("without a jump", step_of(x, half - 200, half + 200) < step_of(x, on - 200, half) * 1.02, "")

	# Glide modes.
	var gap := [[0, 8000, 45], [22050, 60000, 57]]
	near("overlap: none after a gap", render(patch(MONO, 0.2), gap, 40000), 23000, 26000, 57.0, 0.05)
	var sound := patch(MONO, 0.2)
	sound.glide_mode = ALWAYS
	near("always: from the last note", render(sound, gap, 40000), 22050 + length / 2 - 400, 22050 + length / 2 + 400, 51.0, 0.4)
	near("always: the first note does not glide", render(sound, gap, 8000), 1000, 8000, 45.0, 0.01)
	sound = patch(POLY, 0.2)
	sound.glide_mode = ALWAYS
	x = render(sound, gap, 40000)
	near("poly, always: from the last note", x, 22050 + length / 2 - 400, 22050 + length / 2 + 400, 51.0, 0.4)
	near("poly, always: ends on the note", x, 33000, 40000, 57.0, 0.005)

func test_per_note() -> void:
	var on := 22050
	for mode: int in [MONO, LEGATO]:
		var x := render(patch(mode, 0.2), [[0, 40000, 45], [on, 40000, 57, 1.0, {"glide": 0.0}]], 30000)
		near("mode %d: a note's glide 0 jumps" % mode, x, on + 500, on + 3000, 57.0, 0.05)
		x = render(patch(mode), [[0, 40000, 45], [on, 40000, 57, 1.0, {"glide": 0.4}]], 30000)
		glides_past("mode %d: a note's own glide time" % mode, x, on + 3300, 45.0 + 12.0 * 3300.0 / (0.4 * SR))
	# A note's control reaches the voice it takes over.
	var panned := render(patch(LEGATO), [[0, 40000, 45], [on, 40000, 57, 1.0, {"pan": 0.0}]], 30000)
	var left := 0.0
	var right := 0.0
	for i in range(on + 1000, 30000):
		left = maxf(left, absf(panned[i].x))
		right = maxf(right, absf(panned[i].y))
	check("a control of the new note is applied at the takeover", left > 0.2 and right < 0.001, "left %f, right %f" % [left, right])
	# The loudness of the first note stays: velocity must not jump.
	var x := render(patch(LEGATO), [[0, 40000, 45, 1.0], [on, 40000, 57, 0.25]], 30000)
	check("legato keeps the first note's velocity", absf(peak(x, on + 1000, 30000) - PEAK) < 0.005, str(peak(x, on + 1000, 30000)))
	x = render(patch(MONO), [[0, 40000, 45, 1.0], [on, 40000, 57, 0.25]], 30000)
	check("mono plays the new note's velocity", absf(peak(x, on + 1000, 30000) - PEAK * 0.25) < 0.003, str(peak(x, on + 1000, 30000)))

func test_attacks_and_return() -> void:
	var on := 22050
	var off := 33075
	var notes := [[0, 55000, 45], [on, off, 57]]
	for mode: int in [MONO, LEGATO]:
		var x := render(patch(mode, 0.0, 0.1), notes, 60000)
		var early := peak(x, on + 200, on + 600)
		var back := peak(x, off + 200, off + 600)
		if mode == LEGATO:
			check("legato: no new attack", early > PEAK * 0.9, str(early))
			check("legato: none on the way back", back > PEAK * 0.9, str(back))
		else:
			check("mono: a new attack", early < PEAK * 0.3, str(early))
			check("mono: and one on the way back", back < PEAK * 0.3, str(back))
		near("mode %d: the new note" % mode, x, on + 6000, off, 57.0)
		near("mode %d: back to the held note" % mode, x, off + 6000, 45000, 45.0)
		check("mode %d: one voice" % mode, peak(x, on + 6000, off) < PEAK * 1.02, str(peak(x, on + 6000, off)))
		check("mode %d: no click" % mode, step_of(x, on - 100, off + 3000) < step_of(x, on + 6000, off) * 1.4,
				"%f against %f" % [step_of(x, on - 100, off + 3000), step_of(x, on + 6000, off)])
		check("mode %d: silent at the end" % mode, peak(x, 57000, 60000) == 0.0, str(peak(x, 57000, 60000)))
	# The note released while it is not sounding changes nothing.
	var x := render(patch(LEGATO), [[0, on, 45], [11025, 44100, 57]], 40000)
	near("a release under the sounding note changes nothing", x, on + 500, 40000, 57.0)
	# Legato: a note during the release of the last one is a new attack.
	x = render(patch(LEGATO, 0.0, 0.1, 0.8, 0.5), [[0, 11025, 45], [13000, 40000, 57]], 30000)
	check("legato: a note after the release starts anew", peak(x, 13200, 13600) < PEAK * 0.3, str(peak(x, 13200, 13600)))

	# Note-off and the next note-on on one frame do not overlap, in either order.
	for order: Array in [[[0, on, 45], [on, 40000, 57]], [[on, 40000, 57], [0, on, 45]]]:
		x = render(patch(LEGATO, 0.2, 0.1), order, 30000)
		check("legato 1 is no overlap (new attack)", peak(x, on + 200, on + 600) < PEAK * 0.4, str(peak(x, on + 200, on + 600)))
		near("legato 1 is no overlap (no glide)", x, on + 3000, on + 8000, 57.0, 0.05)
	x = render(patch(LEGATO, 0.0, 0.1), [[0, on + 1, 45], [on, 40000, 57]], 30000)
	check("an overlap of one frame is one", peak(x, on + 200, on + 600) > PEAK * 0.9, str(peak(x, on + 200, on + 600)))

	# A silent note does not take the sound of a held one.
	x = render(patch(LEGATO), [[0, 44100, 45], [on, 44100, 57, 0.0]], 30000)
	near("velocity 0 leaves the held note", x, on + 500, 30000, 45.0)
	check("at its level", peak(x, on + 500, 30000) > PEAK * 0.9, "")
	# A chord on one frame: the last one sounds.
	x = render(patch(MONO), [[0, 30000, 45], [0, 30000, 52], [0, 30000, 57]], 30000)
	near("a chord in mono is its last note", x, 3000, 20000, 57.0)

func crowded() -> Array:
	return [[1000, 30000, 45], [5000, 20000, 57], [9000, 12001, 64], [15000, 40000, 52, 1.0, {"glide": 0.01}],
			[41000, 50000, 60], [50000, 58000, 48], [55001, 62000, 72, 0.5, {"pan": 0.2}]]

func test_block_sizes() -> void:
	for mode: int in [POLY, MONO, LEGATO]:
		var sound := patch(mode, 0.15, 0.02)
		sound.glide_mode = ALWAYS
		var whole := render(sound, crowded(), 66000)
		for block: int in [64, 512, 1000]:
			check("mode %d: blocks of %d" % [mode, block], difference(whole, render(sound, crowded(), 66000, block)) == 0.0, str(difference(whole, render(sound, crowded(), 66000, block))))

func test_resonator() -> void:
	# A resonator has no glide and no takeover: mono works, with a new attack.
	var string := ResonatorSynthConfiguration.new()
	string.voice_mode = LEGATO
	string.glide_time = 0.5
	var x := render(string, [[0, 40000, 45], [22050, 40000, 57]], 40000)
	var sound := ResonatorSynthConfiguration.new()
	sound.voice_mode = MONO
	check("resonator: legato plays as mono", difference(x, render(sound, [[0, 40000, 45], [22050, 40000, 57]], 40000)) == 0.0, "differs")
	check("resonator: the second note is heard", peak(x, 22050, 30000) > 0.01, str(peak(x, 22050, 30000)))

var rate := 0
var capture := AudioEffectCapture.new()
var captured := PackedVector2Array()

func live(sound: SynthConfiguration, polyphony := 4) -> AudioSynthPlayer:
	var player := AudioSynthPlayer.new()
	player.polyphony = polyphony
	sound.output_bus = "Capture"
	player.configuration = sound
	root.add_child(player)
	while player.get_mixed_frames() <= 0:
		player.schedule_parameter("pulse_width", 0.5, 0)
		await process_frame
	return player

# Waits until the player has mixed p_frame, keeping what it plays.
func until(player: AudioSynthPlayer, p_frame: int) -> void:
	while player.get_mixed_frames() <= p_frame:
		captured.append_array(capture.get_buffer(capture.get_frames_available()))
		await process_frame

func soon(player: AudioSynthPlayer) -> int:
	return (player.get_mixed_frames() / 512 + 10) * 512

func state(context: SynthNoteContext) -> String:
	return context.get_note_state_name()

func held(context: SynthNoteContext) -> bool:
	return context.is_note_on() and not context.is_note_finished()

func done(player: AudioSynthPlayer) -> void:
	player.stop()
	player.free()

func test_live_states() -> void:
	var tick := rate / 20
	for mode: int in [MONO, LEGATO]:
		var tag := "mode %d: " % mode
		var player: AudioSynthPlayer = await live(patch(mode, 0.05))
		var at := soon(player)
		var a := player.schedule_note(45, 1.0, at, -1)
		var b := player.schedule_note(57, 1.0, at + tick, -1)
		var c := player.schedule_note(64, 1.0, at + 2 * tick, -1)
		await until(player, at + 3 * tick)
		check(tag + "held notes under the sounding one are not finished", held(a) and held(b) and held(c), state(a) + state(b) + state(c))
		check(tag + "one voice, nothing stolen", player.get_stolen_note_count() == 0, str(player.get_stolen_note_count()))
		b.note_off(0.0)
		await until(player, player.get_mixed_frames() + tick)
		check(tag + "released under another: finished", b.is_note_finished() and held(a) and held(c), state(b))
		c.note_off_deferred()
		await until(player, player.get_mixed_frames() + 2 * tick)
		check(tag + "released, back to the held one: finished", c.is_note_finished() and held(a), state(c) + state(a))
		a.note_off_deferred()
		await until(player, player.get_mixed_frames() + 4 * tick)
		check(tag + "the last one rings out and finishes", a.is_note_finished(), state(a))

		# get_context() and note_on() on the context itself.
		var d := player.get_context()
		var e := player.get_context()
		d.note_on(45.0, 1.0)
		await until(player, player.get_mixed_frames() + tick)
		check(tag + "a context not started takes nothing", held(d) and e.is_note_ready(), state(d) + state(e))
		e.note_on_deferred(57.0, 1.0)
		await until(player, player.get_mixed_frames() + tick)
		check(tag + "started later, it takes over", held(d) and held(e), state(d) + state(e))
		e.note_off(e.absolute_time)
		await until(player, player.get_mixed_frames() + 2 * tick)
		check(tag + "note_off() on the context goes back", e.is_note_finished() and held(d), state(e) + state(d))

		var silent := player.schedule_note(57, 0.0, soon(player), -1)
		await until(player, player.get_mixed_frames() + 2 * tick)
		check(tag + "a silent note is finished at once", silent.is_note_finished() and held(d), state(silent))

		player.stop_all_notes()
		var f := player.schedule_note(60, 1.0, soon(player), -1)
		await until(player, player.get_mixed_frames() + 4 * tick)
		check(tag + "stop_all_notes releases the held ones too", d.is_note_finished() and held(f), state(d) + state(f))

		var g := player.schedule_note(62, 1.0, soon(player), -1)
		await until(player, player.get_mixed_frames() + 2 * tick)
		var waiting := player.get_context()
		var later := player.schedule_note(64, 1.0, player.get_mixed_frames() + rate, -1)
		await until(player, player.get_mixed_frames() + tick)
		player.stop()
		# The node lets a stopped playback fade out first.
		await create_timer(1.0).timeout
		check(tag + "stop() finishes sounding, held, waiting and queued notes",
				f.is_note_finished() and g.is_note_finished() and waiting.is_note_finished() and later.is_note_finished(),
				state(f) + state(g) + state(waiting) + state(later))
		player.free()

	# More held notes than the stack takes: the oldest go.
	var player: AudioSynthPlayer = await live(patch(LEGATO))
	var at := soon(player)
	var notes: Array[SynthNoteContext] = []
	for i in 20:
		notes.append(player.schedule_note(40 + i, 1.0, at + i * 600, -1))
	await until(player, at + 20 * 600 + tick)
	var gone := notes.filter(func(n: SynthNoteContext) -> bool: return n.is_note_finished()).size()
	check("stack of 16: the oldest three of 20 are dropped", gone == 3 and notes[0].is_note_finished() and notes[2].is_note_finished() and held(notes[3]), str(gone))
	for i in range(19, -1, -1):
		notes[i].note_off_deferred()
		await until(player, player.get_mixed_frames() + 512)
	await until(player, player.get_mixed_frames() + 4 * tick)
	check("and all are finished after their releases", notes.all(func(n: SynthNoteContext) -> bool: return n.is_note_finished()), "")

	# Settings change while the player runs.
	var sound: VASynthConfiguration = player.configuration
	sound.voice_mode = POLY
	at = soon(player)
	var one := player.schedule_note(45, 1.0, at, -1)
	var two := player.schedule_note(57, 1.0, at, -1)
	await until(player, at + tick)
	check("voice_mode applies to a running player", held(one) and held(two) and player.get_stolen_note_count() == 0, state(one) + state(two))
	done(player)

	# A one-shot (sustain 0) that ends by itself takes the held notes with it.
	for mode: int in [MONO, LEGATO]:
		player = await live(patch(mode, 0.0, 0.005, 0.0))
		at = soon(player)
		var first := player.schedule_note(45, 1.0, at, -1)
		var second := player.schedule_note(57, 1.0, at + 200, -1)
		await until(player, at + 6 * tick)
		check("mode %d: a one-shot ends and no held note waits for ever" % mode, first.is_note_finished() and second.is_note_finished(), state(first) + state(second))
		var third := player.schedule_note(45, 1.0, soon(player), -1)
		await until(player, player.get_mixed_frames() + 6 * tick)
		check("mode %d: and the next one plays" % mode, third.is_note_finished(), state(third))
		done(player)

func test_live_matches_offline() -> void:
	for mode: int in [MONO, LEGATO]:
		var sound := patch(mode, 0.1, 0.02)
		var expected := render(sound.duplicate(true), crowded(), rate)
		var player: AudioSynthPlayer = await live(sound)
		player.restart_stream()
		var start := 512 * 40
		capture.clear_buffer()
		captured = PackedVector2Array()
		for n: Array in crowded():
			player.schedule_note(n[2], n[3] if n.size() > 3 else 1.0, start + n[0], start + n[1], n[4] if n.size() > 4 else {})
		await until(player, start + rate + 4096)
		var a := 0
		while a < captured.size() and captured[a] == Vector2.ZERO:
			a += 1
		var b := 0
		while b < expected.size() and expected[b] == Vector2.ZERO:
			b += 1
		var count := mini(captured.size() - a, expected.size() - b)
		var worst := 0.0
		for i in count:
			worst = maxf(worst, absf(captured[a + i].x - expected[b + i].x))
		check("mode %d: live equals offline" % mode, count > rate / 2 and worst < 1.0e-5, "%d samples, differs by %f" % [count, worst])
		done(player)

# A player's pitch_scale and a glide at once: both are followed.
func test_pitch_scale() -> void:
	var sound := patch(LEGATO, 0.2)
	var player: AudioSynthPlayer = await live(sound)
	player.pitch_scale = 2.0
	await until(player, player.get_mixed_frames() + rate / 10)
	capture.clear_buffer()
	captured = PackedVector2Array()
	var at := soon(player)
	player.schedule_note(45, 1.0, at, -1)
	player.schedule_note(57, 1.0, at + rate, -1)
	await until(player, at + 2 * rate)
	var from := 0
	while from < captured.size() and captured[from] == Vector2.ZERO:
		from += 1
	near("pitch_scale 2: the first note", captured, from + rate / 4, from + rate * 3 / 4, 57.0, 0.01)
	glides_past("pitch_scale 2: midway through the glide", captured, from + rate + rate / 10, 63.0)
	near("pitch_scale 2: the end of the glide", captured, from + rate * 3 / 2, from + rate * 7 / 4, 69.0, 0.01)
	done(player)

# The pattern of docs/modulation.md for a tone that follows a value.
func test_tone() -> void:
	var player: AudioSynthPlayer = await live(patch(LEGATO, 0.3))
	capture.clear_buffer()
	captured = PackedVector2Array()
	player.get_context().note_on(45.0, 1.0)
	await until(player, player.get_mixed_frames() + rate / 2)
	player.get_context().note_on(57.5, 1.0)
	await until(player, player.get_mixed_frames() + rate)
	var from := 0
	while from < captured.size() and captured[from] == Vector2.ZERO:
		from += 1
	var end := captured.size()
	near("a followed value: arrives", captured, end - rate / 4, end, 57.5, 0.01)
	var track := periods(captured, from + 1000, end)
	var jump := 0.0
	for i in range(1, track.size()):
		jump = maxf(jump, absf(track[i][1] - track[i - 1][1]))
	check("a followed value: by sliding", jump < 0.6, str(jump))
	player.stop_all_notes()
	await until(player, player.get_mixed_frames() + rate / 4)
	check("a followed value: stop_all_notes ends it", player.get_stolen_note_count() == 0, "")
	done(player)

# Keyboard tracking follows the pitch heard: a gain that rises with the note
# climbs with the glide, not in one step.
func test_keyboard_tracking() -> void:
	var sound := patch(LEGATO, 0.2)
	var tracking := KeyboardTrackingModSource.new()
	tracking.center_note = 57
	tracking.note_range = 24.0
	sound.amplitude_modulation = param(0.0)
	sound.amplitude_modulation.source = tracking
	sound.amplitude_modulation.mod_amount = 0.5
	sound.amplitude_modulation.mod_type = 2
	var x := render(sound, [[0, 60000, 45], [22050, 60000, 57]], 40000)
	var before := peak(x, 18000, 22050)
	var middle := peak(x, 22050 + 4100, 22050 + 4600)
	var after := peak(x, 35000, 40000)
	check("keyboard tracking follows the glide", before < middle - 0.02 and middle < after - 0.02, "%f %f %f" % [before, middle, after])

# legato(1.1) and a mono patch of the project: the notes slide in a cue.
func test_cue() -> void:
	var path := "res://test_mono_glide_acid.tres"
	ResourceSaver.save(patch(LEGATO, 0.0), path)
	var catalog := CueCatalog.from_dict({"version": 1, "instruments": {"acid": {"config": path, "role": "bass", "description": "Acid."}}})
	check("a mono patch has the glide control", "glide" in catalog.control_names("acid"), str(catalog.control_names("acid")))
	var poly := "res://test_mono_glide_poly.tres"
	ResourceSaver.save(patch(), poly)
	var plain := CueCatalog.from_dict({"version": 1, "instruments": {"acid": {"config": poly, "role": "bass", "description": "Poly."}}})
	check("a poly patch has not", not "glide" in plain.control_names("acid"), str(plain.control_names("acid")))
	var scenario := CueRenderer.default_scenario()
	scenario.duration_cycles = 1.0
	# 0.5 cycles a second: notes of one second, at 110 and 220 Hz.
	var source := "tempo 120\nstate main:\n  note(\"a2 a3\").s(\"acid\").legato(%s).glide(0.3)\n"
	for legato: String in ["1.1", "1"]:
		var result := CueRenderer.render(source % legato, scenario, catalog)
		var x: PackedVector2Array = result.get("frames", PackedVector2Array())
		check("legato(%s): the cue renders" % legato, x.size() >= 2 * SR, str(result.get("diagnostics", result.keys())))
		if x.size() < 2 * SR:
			continue
		if legato == "1":
			near("legato(1): no slide", x, SR + 1500, SR + 6000, 57.0, 0.05)
		else:
			glides_past("legato(1.1): slides", x, SR + int(0.15 * SR), 51.0)
			near("legato(1.1): arrives", x, SR + SR / 2, SR + SR * 3 / 4, 57.0, 0.01)
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(poly)

func watchdog() -> void:
	await create_timer(60.0).timeout
	check("finished in time", false, "a live step did not end")
	quit(1)

func _initialize() -> void:
	test_defaults()
	test_glide()
	test_per_note()
	test_attacks_and_return()
	test_block_sizes()
	test_resonator()
	test_keyboard_tracking()
	test_cue()
	rate = int(AudioServer.get_mix_rate())
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Capture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)
	run.call_deferred()

func run() -> void:
	watchdog()
	await test_live_states()
	await test_pitch_scale()
	await test_tone()
	await test_live_matches_offline()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
