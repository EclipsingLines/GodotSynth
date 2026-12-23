extends SceneTree
# Which voice a note gets when it starts, what a stolen note sounds like and reads as,
# and that live and offline renders choose alike.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_voice_stealing.gd

const SR := 44100
const SINE := 0
const QUIETEST := 0
const OLDEST := 1
const DROP_NEW := 2
const FADE := 133 # Samples of the 3 ms fade of a stolen note
# A sine voice moves by at most a few thousandths from one sample to the next, and its
# slope by far less; a note cut off or restarted jumps by a tenth and more.
const CLICK := 0.004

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

# A sine with an envelope. Nothing in it is read once per block.
func patch(release := 0.3, attack := 0.005, effects: Array = []) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := param(0.0)
	amp.mod_amount = 0.25
	amp.mod_type = 2 # absolute
	var env := ADSR.new()
	env.attack = attack
	env.decay = 0.01
	env.sustain_level = 0.8
	env.release = release
	amp.source = env
	sound.amplitude_modulation = amp
	sound.pitch_modulation = param(0.0, -48.0, 48.0)
	sound.pulse_width_modulation = param(0.5)
	sound.bottom_waveform = SINE
	sound.middle_waveform = SINE
	sound.top_waveform = SINE
	sound.mod_update_rate = 1
	if not effects.is_empty():
		var chain := EffectChain.new()
		for effect: SynthAudioEffect in effects:
			chain.add_effect(effect)
		sound.effect_chain = chain
	return sound

func echo(time: float, feedback: float, wet: float) -> DelayEffect:
	var delay := DelayEffect.new()
	delay.delay_time_parameter.base_value = time
	delay.feedback_parameter.base_value = feedback
	delay.mix_parameter.base_value = wet
	return delay

# Notes as [on, off, midi, velocity, controls]; the last two are optional.
func mixer_for(sound: SynthConfiguration, polyphony: int, notes: Array, policy := QUIETEST) -> SynthOfflineMixer:
	var m := SynthOfflineMixer.new()
	m.init(SR)
	var t := m.add_track(sound, polyphony, policy)
	for n: Array in notes:
		m.schedule_note(t, n[2], n[3] if n.size() > 3 else 1.0, n[0], n[1], n[4] if n.size() > 4 else {})
	return m

func render(sound: SynthConfiguration, polyphony: int, notes: Array, frames: int, policy := QUIETEST) -> Dictionary:
	var m := mixer_for(sound, polyphony, notes, policy)
	var out := m.render(frames)
	return {"out": out, "stolen": m.get_stolen_note_count(), "late": m.get_late_event_count()}

func hertz(midi: float) -> float:
	return 440.0 * pow(2.0, (midi - 69.0) / 12.0)

# How much of the note `midi` is in x[from, from + SR / 10).
func tone(x: PackedVector2Array, midi: float, from: int) -> float:
	var w := TAU * hertz(midi) / SR
	var re := 0.0
	var im := 0.0
	var count := SR / 10
	for i in count:
		var window := 0.5 - 0.5 * cos(TAU * i / count)
		re += x[from + i].x * window * cos(w * i)
		im += x[from + i].x * window * sin(w * i)
	return 4.0 * sqrt(re * re + im * im) / count

# Which of the notes can be heard from `from`.
func heard(x: PackedVector2Array, notes: Array, from: int) -> Array:
	return notes.filter(func(midi: int) -> bool: return tone(x, midi, from) > 0.02)

# The largest change of slope from one sample to the next: a click.
func roughness(x: PackedVector2Array, from: int, to: int) -> float:
	var worst := 0.0
	for i in range(maxi(from, 1), mini(to, x.size() - 1)):
		worst = maxf(worst, absf(x[i + 1].x - 2.0 * x[i].x + x[i - 1].x))
	return worst

func difference(a: PackedVector2Array, b: PackedVector2Array, from := 0, to := -1) -> float:
	var worst := 0.0
	for i in range(from, mini(a.size(), b.size()) if to < 0 else to):
		worst = maxf(worst, maxf(absf(a[i].x - b[i].x), absf(a[i].y - b[i].y)))
	return worst

# --- Which voice ---------------------------------------------------------------

func test_order_of_choice() -> void:
	const AT := SR
	# A free voice: nothing is taken.
	var r := render(patch(), 3, [[0, -1, 57], [0, -1, 64], [AT, -1, 71]], 2 * SR)
	check("a free voice is used before any note is taken", r.stolen == 0 and heard(r.out, [57, 64, 71], AT + SR / 4) == [57, 64, 71],
			"%d stolen, heard %s" % [r.stolen, str(heard(r.out, [57, 64, 71], AT + SR / 4))])

	# A voice that only rings out its echoes goes before a held note that is older.
	var ringing := patch(0.02, 0.005, [echo(0.3, 0.6, 0.5)])
	r = render(ringing, 2, [[0, -1, 57], [0, SR / 4, 64], [AT, -1, 71]], 2 * SR)
	check("a voice that only rings out goes first, and no note counts as stolen", r.stolen == 0 and 57 in heard(r.out, [57], AT + SR / 4),
			"%d stolen" % r.stolen)
	# Of two such voices the one that has rung longest. It is known by its control, which
	# puts the new note an octave up.
	r = render(patch(0.02, 0.005, [echo(0.45, 0.8, 1.0)]), 2, [[0, SR / 2, 57], [0, SR / 8, 64, 1.0, {"pitch": 12.0}], [AT, -1, 71]], 2 * SR)
	check("of the ringing voices the longest goes first", r.stolen == 0 and heard(r.out, [71, 83], AT + SR / 2) == [83],
			"%d stolen, heard %s" % [r.stolen, str(heard(r.out, [71, 83], AT + SR / 2))])
	# A note that is over is not stolen, even while the one before it still fades.
	r = render(patch(), 1, [[0, -1, 45], [5000, 5000, 52], [5001, -1, 57]], SR / 2)
	check("a note that is over does not count as stolen", r.stolen == 1, "%d stolen" % r.stolen)

	# Released notes before held ones, the quietest first. 57 is held and oldest; 64 and
	# 71 are released, 64 long ago (quiet) and 71 just now (loud).
	var released := [[0, -1, 57], [0, SR * 9 / 10, 71], [0, SR / 4, 64], [AT, -1, 78]]
	r = render(patch(2.0), 3, released, 2 * SR)
	check("the quietest released note is taken before louder and held ones",
			r.stolen == 1 and heard(r.out, [57, 64, 71, 78], AT + SR / 20) == [57, 71, 78],
			"%d stolen, heard %s" % [r.stolen, str(heard(r.out, [57, 64, 71, 78], AT + SR / 20))])
	# Quietness is what comes out: the newer of two notes released together is soft.
	r = render(patch(2.0), 2, [[0, SR / 2, 57], [SR / 4, SR / 2, 64, 0.2], [AT, -1, 71]], 2 * SR)
	check("loudness decides between released notes, not age", heard(r.out, [57, 71], AT + SR / 20) == [57, 71] and tone(r.out, 64, AT + SR / 20) < 0.005,
			"heard %s" % str(heard(r.out, [57, 64, 71], AT + SR / 20)))

	# Only held notes: the one that started first.
	r = render(patch(), 2, [[0, -1, 57], [SR / 8, -1, 64], [AT, -1, 71]], 2 * SR)
	check("of held notes the oldest is taken", r.stolen == 1 and heard(r.out, [57, 64, 71], AT + SR / 4) == [64, 71],
			str(heard(r.out, [57, 64, 71], AT + SR / 4)))

	# Ties: equal notes give equal renders.
	var tie := [[0, -1, 57], [0, -1, 64], [AT, -1, 71]]
	r = render(patch(), 2, tie, 2 * SR)
	check("a tie goes to the note that was scheduled first", heard(r.out, [57, 64, 71], AT + SR / 4) == [64, 71] and r.out == render(patch(), 2, tie, 2 * SR).out,
			str(heard(r.out, [57, 64, 71], AT + SR / 4)))

func test_policies() -> void:
	const AT := SR
	var notes := [[0, -1, 57], [SR / 8, SR / 2, 64], [AT, -1, 71]]
	var sound := patch(2.0)
	var r := render(sound, 2, notes, 2 * SR, QUIETEST)
	check("quietest: the released note goes", heard(r.out, [57, 64, 71], AT + SR / 20) == [57, 71] and r.stolen == 1, str(heard(r.out, [57, 64, 71], AT + SR / 20)))
	r = render(sound, 2, notes, 2 * SR, OLDEST)
	check("oldest: the oldest goes, held or not", heard(r.out, [57, 64, 71], AT + SR / 20) == [64, 71] and r.stolen == 1, str(heard(r.out, [57, 64, 71], AT + SR / 20)))
	r = render(sound, 2, notes, 2 * SR, DROP_NEW)
	var without := render(sound, 2, notes.slice(0, 2), 2 * SR, DROP_NEW)
	check("drop new: the new note is not played and nothing changes for the others", r.out == without.out and r.stolen == 1 and r.late == 0,
			"%d counted, differs by %f" % [r.stolen, difference(r.out, without.out)])
	# A voice that only rings out is still used.
	r = render(patch(0.02, 0.005, [echo(0.3, 0.6, 0.5)]), 1, [[0, SR / 4, 57], [AT, -1, 71]], 2 * SR, DROP_NEW)
	check("drop new still uses a voice that only rings out", r.stolen == 0 and heard(r.out, [71], AT + SR / 4) == [71], "%d counted" % r.stolen)

# --- Clicks ----------------------------------------------------------------------

func test_no_clicks() -> void:
	const AT := 22050 + 77 # Away from the block grid, and not at a zero crossing
	var cases := [
		["a held note", patch(), [[0, -1, 45], [AT, -1, 52]], 1],
		["a released note", patch(2.0), [[0, SR / 4, 45], [AT, -1, 52]], 1],
		["a note with phase reset", patch(), [[0, -1, 45], [AT, -1, 52]], 1],
		["a note with effects", patch(0.3, 0.005, [echo(0.11, 0.5, 0.5)]), [[0, -1, 45], [AT, -1, 52]], 1],
		["four notes at once", patch(), [[0, -1, 45], [0, -1, 49], [0, -1, 52], [0, -1, 56],
				[AT, -1, 46], [AT, -1, 50], [AT, -1, 53], [AT, -1, 57]], 4],
		["by notes 1 ms apart", patch(), [[0, -1, 45], [AT, -1, 52], [AT + 44, -1, 55], [AT + 88, -1, 59]], 1],
		["by a silent note", patch(), [[0, -1, 45], [AT, -1, 52, 0.0]], 1],
	]
	cases[2][1].reset_phase_on_note = true
	for c: Array in cases:
		var r := render(c[1], c[3], c[2], SR)
		var rough := roughness(r.out, AT - 200, AT + 600)
		check("no click when stealing " + c[0], r.stolen > 0 and rough < CLICK * c[3], "%d stolen, roughness %f" % [r.stolen, rough])
	# Blocks of any size keep the fade whole.
	var m := mixer_for(patch(), 1, [[0, -1, 45], [AT, -1, 52, 0.0]])
	var pieces := PackedVector2Array()
	while pieces.size() < SR:
		pieces.append_array(m.render(50))
	check("a silent thief lets the fade end, in blocks of 50 samples", roughness(pieces, AT - 200, AT + 600) < CLICK, str(roughness(pieces, AT - 200, AT + 600)))

# The new note starts on its frame with its whole attack: apart from the old note
# dying away under it for 3 ms, it is the note a free voice would have played.
func test_the_new_note() -> void:
	const AT := 22050 + 77
	for attack: float in [0.0, 0.005]:
		var sound := patch(0.3, attack)
		sound.reset_phase_on_note = true
		var stolen := render(sound, 1, [[0, -1, 45], [AT, -1, 52]], SR)
		var fresh := render(sound, 1, [[AT, -1, 52]], SR)
		var old := render(sound, 1, [[0, -1, 45]], SR)
		var label := " (attack %s s)" % attack
		check("before the steal nothing differs" + label, difference(stolen.out, old.out, 0, AT) == 0.0, "")
		check("3 ms after the steal the new note is the one a free voice plays" + label, difference(stolen.out, fresh.out, AT + FADE) < 1.0e-6,
				str(difference(stolen.out, fresh.out, AT + FADE)))
		# What is left is the old note under a fade from 1 to 0.
		var worst := 0.0
		for i in FADE - 1:
			var weight := 0.5 + 0.5 * cos(PI * i / (FADE - 1))
			worst = maxf(worst, absf((stolen.out[AT + i].x - fresh.out[AT + i].x) - old.out[AT + i].x * weight))
		check("underneath, the old note fades out in 3 ms" + label, worst < 0.002, str(worst))

func test_resonator_steal() -> void:
	const AT := 22050 + 77
	var sound := ResonatorSynthConfiguration.new()
	sound.preset = MarimbaPreset.new()
	var r := render(sound, 1, [[0, -1, 57], [AT, -1, 64]], SR)
	# Its own attack is the reference.
	var alone := render(sound, 1, [[AT, -1, 64]], SR)
	var rough := roughness(r.out, AT - 100, AT + 300)
	check("no click when a resonator voice is stolen", r.stolen == 1 and rough < 1.5 * maxf(roughness(alone.out, AT - 100, AT + 300), roughness(r.out, AT - 2000, AT - 1)),
			"%f, the note alone %f" % [rough, roughness(alone.out, AT - 100, AT + 300)])

# --- Controls --------------------------------------------------------------------

func test_controls() -> void:
	const AT := SR
	var sound := patch()
	sound.reset_phase_on_note = true
	# The control goes to whichever voice the note gets, from the note's frame.
	var r := render(sound, 2, [[0, -1, 57], [0, -1, 64], [AT, -1, 59, 1.0, {"pitch": 12.0}]], 2 * SR)
	check("a note's control reaches the voice it takes", heard(r.out, [57, 64, 71, 59], AT + SR / 4) == [64, 71],
			str(heard(r.out, [57, 64, 71, 59], AT + SR / 4)))
	check("and no other voice, before its frame", heard(r.out, [57, 64, 76], SR / 2) == [57, 64], str(heard(r.out, [57, 64, 76], SR / 2)))
	# A control stays on the voice until it is set again.
	r = render(sound, 2, [[0, SR / 4, 57, 1.0, {"pitch": 12.0}], [0, -1, 64], [AT, -1, 59]], 2 * SR)
	check("a control stays on its voice for the next note there", heard(r.out, [59, 71], AT + SR / 4) == [71], str(heard(r.out, [59, 71], AT + SR / 4)))
	# Free voices are taken in turn, so that one stays unused for as long as possible.
	r = render(sound, 2, [[0, SR / 4, 57, 1.0, {"pitch": 12.0}], [AT, -1, 59]], 2 * SR)
	check("free voices are taken in turn", heard(r.out, [59, 71], AT + SR / 4) == [59], str(heard(r.out, [59, 71], AT + SR / 4)))
	# A dropped note changes nothing.
	var held := [[0, -1, 57]]
	r = render(sound, 1, held + [[AT, -1, 64, 1.0, {"pitch": 12.0}]], 2 * SR, DROP_NEW)
	check("a dropped note's controls are dropped with it", r.out == render(sound, 1, held, 2 * SR).out, "")
	# schedule_parameter still reaches every voice.
	var m := mixer_for(sound, 3, [[0, -1, 57], [0, -1, 64], [AT, -1, 59]])
	m.schedule_parameter(0, "pitch", 12.0, AT / 2)
	var out := m.render(2 * SR)
	check("schedule_parameter reaches every voice", heard(out, [57, 64, 59, 69, 76, 71], AT + SR / 4) == [69, 76, 71],
			str(heard(out, [57, 64, 59, 69, 76, 71], AT + SR / 4)))

# --- Determinism -----------------------------------------------------------------

# Chords, releases and echoes on fewer voices than they need.
func crowded() -> Array:
	var notes := []
	for i in 24:
		var on := i * 2003 + 5
		notes.append([on, on + 3001 + (i % 5) * 2500, 45 + (i * 7) % 24, 0.4 + 0.1 * (i % 6)])
		if i % 3 == 0:
			notes.append([on, on + 1500, 69 + i % 7, 0.5, {"pitch": float(i % 2)}])
	return notes

func test_block_sizes() -> void:
	var sound := patch(0.4, 0.005, [echo(0.07, 0.4, 0.4)])
	var whole := render(sound, 4, crowded(), SR * 2)
	check("the crowded schedule steals", whole.stolen > 5, str(whole.stolen))
	for block: int in [64, 441, 1000]:
		var m := mixer_for(sound, 4, crowded())
		var out := PackedVector2Array()
		while out.size() < SR * 2:
			out.append_array(m.render(mini(block, SR * 2 - out.size())))
		check("same voices and samples in blocks of %d" % block, m.get_stolen_note_count() == whole.stolen and difference(out, whole.out) < 1.0e-6,
				"%d stolen, differs by %f" % [m.get_stolen_note_count(), difference(out, whole.out)])

# --- Robustness, offline ---------------------------------------------------------

func test_many_notes_on_one_frame() -> void:
	var sound := patch()
	sound.reset_phase_on_note = true
	var notes := []
	for i in 900:
		notes.append([1000, -1, 45 if i < 899 else 64])
	var r := render(sound, 1, notes, SR / 2)
	var one := render(sound, 1, [[1000, -1, 64]], SR / 2)
	check("900 notes on one frame and one voice: the last one plays, cleanly", r.stolen == 899 and r.late == 0 and r.out == one.out,
			"%d stolen, %d late, differs by %f" % [r.stolen, r.late, difference(r.out, one.out)])
	r = render(sound, 1, notes, SR / 2, DROP_NEW)
	check("900 notes on one frame, drop new: the first one plays", r.stolen == 899 and heard(r.out, [45, 64], SR / 4) == [45], str(r.stolen))

# The mix never lets go of the last reference to a note: freeing is left to the thread
# that queues events.
func test_nothing_freed_by_the_mix() -> void:
	var playback := SynthAudioStreamPlayback.new()
	playback.sample_rate = SR
	var sound := patch(0.01)
	var context := playback.queue_note_at(sound, 57.0, 1.0, 0, 100)
	var watched: WeakRef = weakref(context)
	context = null
	playback.render_offline(SR / 2)
	check("a finished note's context outlives the mix that finished it", playback.get_active_voice_count() == 0 and watched.get_ref() != null, "")
	for i in 80:
		playback.queue_note_at(sound, 57.0, 1.0, 0, 100)
		playback.render_offline(512)
	playback.render_offline(SR / 4)
	check("and is freed when more notes are queued", watched.get_ref() == null, "still alive")

# --- Live ------------------------------------------------------------------------

var player: AudioSynthPlayer
var capture := AudioEffectCapture.new()
var captured := PackedVector2Array()
var step := 0
var wall := 0.0
var rate := 0
var start := 0
var sent := 0
var contexts: Array[SynthNoteContext] = []
var expected: PackedVector2Array
var watched: WeakRef
var objects := 0

func object_count() -> int:
	return int(Performance.get_monitor(Performance.OBJECT_COUNT))

func live_player(sound: SynthConfiguration, polyphony: int) -> AudioSynthPlayer:
	var p := AudioSynthPlayer.new()
	p.polyphony = polyphony
	sound.output_bus = "Capture"
	p.configuration = sound
	root.add_child(p)
	return p

func _initialize() -> void:
	test_order_of_choice()
	test_policies()
	test_no_clicks()
	test_the_new_note()
	test_resonator_steal()
	test_controls()
	test_block_sizes()
	test_many_notes_on_one_frame()
	test_nothing_freed_by_the_mix()

	rate = int(AudioServer.get_mix_rate())
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "Capture")
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(AudioServer.bus_count - 1, capture)
	expected = render(patch(0.4, 0.005, [echo(0.07, 0.4, 0.4)]), 4, crowded(), SR * 3 / 2).out

func next_step() -> void:
	step += 1
	wall = 0.0

func _process(delta: float) -> bool:
	wall += delta
	if wall > 15.0:
		check("live step finished in time", false, "step %d" % step)
		return finish()
	if player != null and step < 3:
		captured.append_array(capture.get_buffer(capture.get_frames_available()))
	match step:
		0, 1: # The same schedule live: all at once, then a little ahead of time.
			if player == null:
				player = live_player(patch(0.4, 0.005, [echo(0.07, 0.4, 0.4)]), 4)
				start = -1
			elif start < 0 and player.get_mixed_frames() > 0:
				AudioServer.lock()
				player.restart_stream()
				AudioServer.unlock()
				start = 512 * 40 # On the block grid, as an offline render's frame 0 is.
				sent = 0
				capture.clear_buffer()
				captured = PackedVector2Array()
			elif start >= 0:
				# In order of their frames, as written: notes of one frame keep their order.
				var notes := crowded()
				var lead := 1 << 30 if step == 0 else 4096
				while sent < notes.size() and start + notes[sent][0] < player.get_mixed_frames() + lead:
					var n: Array = notes[sent]
					player.schedule_note(n[2], n[3], start + n[0], start + n[1], n[4] if n.size() > 4 else {})
					sent += 1
				if player.get_mixed_frames() > start + SR * 3 / 2 + 4096:
					compare_live("all at once" if step == 0 else "0.1 s ahead")
					player.stop()
					player.free()
					player = null
					next_step()
		2: # What a stolen, a dropped and a never started note read as.
			if player == null:
				player = live_player(patch(), 1)
			elif player.get_mixed_frames() > 0:
				contexts = [player.get_context()]
				var on := player.get_mixed_frames() + rate / 10
				contexts.append(player.schedule_note(57, 1.0, on, on + rate))
				contexts.append(player.schedule_note(64, 1.0, on + rate / 10, -1))
				next_step()
		3:
			if wall > 0.6:
				var idle := contexts[0]
				var first := contexts[1]
				var second := contexts[2]
				check("a note taken before it was started reads as finished", idle.is_note_finished(), idle.get_note_state_name())
				check("a stolen note reads as finished and off", first.is_note_finished() and not first.is_note_on(), first.get_note_state_name())
				check("the player counts the stolen notes", player.get_stolen_note_count() == 2, str(player.get_stolen_note_count()))
				first.note_off(0.0)
				first.note_off_deferred()
				idle.note_on(60.0, 1.0)
				idle.note_on_deferred(60.0, 1.0)
				next_step()
		4:
			if wall > 0.3:
				check("note_off() on a stolen note does not end the one that took its voice", contexts[2].is_note_on() and not contexts[2].is_note_finished(), contexts[2].get_note_state_name())
				check("note_on() does not bring a taken note back", contexts[0].is_note_finished() and not contexts[0].is_note_on(), contexts[0].get_note_state_name())
				player.steal_policy = AudioSynthPlayer.STEAL_DROP_NEW
				contexts.append(player.schedule_note(71, 1.0, player.get_mixed_frames() + 512, -1))
				next_step()
		5:
			if wall > 0.3:
				var dropped := contexts[3]
				check("steal_policy applies to a running player: a dropped note is finished", dropped != null and dropped.is_note_finished() and contexts[2].is_note_on(),
						dropped.get_note_state_name())
				check("a dropped note is counted", player.get_stolen_note_count() == 3, str(player.get_stolen_note_count()))
				player.steal_policy = AudioSynthPlayer.STEAL_QUIETEST
				# A note and a parameter change far ahead, then new voices under them.
				var at := player.get_mixed_frames() + rate / 5
				contexts = [player.schedule_note(57, 1.0, at, at + rate / 5)]
				player.schedule_parameter("pitch", 2.0, at)
				player.polyphony = 3
				player.configuration = patch()
				contexts.append(player.schedule_note(64, 1.0, at, at + rate / 5))
				next_step()
		6:
			if wall > 1.0:
				check("notes pending over a change of voices are played and end", contexts.all(func(c: SynthNoteContext) -> bool: return c.is_note_finished()),
						str(contexts.map(func(c: SynthNoteContext) -> String: return c.get_note_state_name())))
				player.polyphony = 1
				var at := player.get_mixed_frames() + rate
				contexts = [player.schedule_note(57, 1.0, player.get_mixed_frames(), -1), player.schedule_note(64, 1.0, at, -1)]
				player.stop_all_notes()
				watched = weakref(player.schedule_note(45, 1.0, player.get_mixed_frames(), player.get_mixed_frames() + 512))
				next_step()
		7:
			if wall > 2.5:
				check("a finished note nobody holds is freed", watched.get_ref() == null, "still alive")
				# A full queue: every note is either taken whole or refused.
				var at := player.get_mixed_frames() + 100 * rate
				contexts = []
				for i in 1000:
					var c := player.schedule_note(60, 1.0, at, at + 100, {"pitch": 0.0})
					if c != null:
						contexts.append(c)
				check("a full queue refuses notes", contexts.size() > 100 and contexts.size() < 1000 and player.get_late_event_count() > 0, str(contexts.size()))
				player.restart_stream()
				check("restart_stream() finishes what was waiting", contexts.all(func(c: SynthNoteContext) -> bool: return c.is_note_finished()), "")
				contexts = [player.schedule_note(57, 1.0, 0, -1)]
				next_step()
		8:
			if wall > 0.3:
				player.stream_paused = true
				# Godot mixes the stream once more to fade it out: queue after that.
				create_timer(0.2).timeout.connect(func() -> void:
					contexts.append(player.schedule_note(64, 1.0, 0, -1)))
				next_step()
		9:
			if wall > 0.6:
				check("paused: nothing is chosen or finished", contexts.size() == 2 and contexts[1] != null and contexts[1].is_note_ready() and contexts[0].is_note_on(),
						str(contexts.map(func(c: SynthNoteContext) -> String: return "null" if c == null else c.get_note_state_name())))
				player.stream_paused = false
				next_step()
		10:
			if wall > 0.3:
				check("after the pause the waiting note takes its voice", contexts[0].is_note_finished() and contexts[1].is_note_on(), contexts[1].get_note_state_name())
				root.remove_child(player)
				next_step()
		11:
			if wall > 0.3:
				root.add_child(player)
				contexts.append(player.schedule_note(71, 1.0, 0, -1))
				next_step()
		12:
			if wall > 0.5:
				check("leaving and entering the tree: old notes are over, a new one plays", contexts[1].is_note_finished() and contexts[2].is_note_on(),
						"%s, %s" % [contexts[1].get_note_state_name(), contexts[2].get_note_state_name()])
				player.stop()
				next_step()
		13:
			if wall > 0.4:
				check("stop() finishes the notes that were playing", contexts[2].is_note_finished(), contexts[2].get_note_state_name())
				player.free()
				player = null
				next_step()
		14:
			if wall > 0.3:
				player = live_player(patch(), 1)
				# No clearing up from the node, so that only the mix could free anything.
				player.set_process(false)
				next_step()
		15:
			if player.get_mixed_frames() > 0:
				watched = weakref(player.schedule_note(57, 1.0, 0, -1))
				contexts = [player.schedule_note(64, 1.0, player.get_mixed_frames() + 2048, -1)]
				next_step()
		16:
			if wall > 0.4:
				check("the mix does not free the note it replaces", contexts[0].is_note_on() and watched.get_ref() != null, contexts[0].get_note_state_name())
				player.set_process(true)
				next_step()
		17:
			if wall > 1.5:
				check("the node frees it", watched.get_ref() == null, "still alive")
				player.stop()
				player.free()
				player = null
				next_step()
		18:
			if wall > 0.3:
				player = live_player(patch(), 4)
				player.set_process(false)
				next_step()
		19:
			if player.get_mixed_frames() > 0:
				contexts = [player.schedule_note(57, 1.0, 0, -1)]
				next_step()
		20: # New voices under a held note: the old ones go when it has ended.
			if wall > 0.3:
				player.polyphony = 4
				objects = object_count()
				contexts[0].note_off_deferred()
				next_step()
		21:
			if wall > 1.0:
				check("the mix does not free replaced voices", contexts[0].is_note_finished() and object_count() >= objects,
						"%s, %d objects, then %d" % [contexts[0].get_note_state_name(), objects, object_count()])
				player.set_process(true)
				next_step()
		22:
			if wall > 1.5:
				check("the node frees them", object_count() < objects - 20, "%d objects, then %d" % [objects, object_count()])
				player.steal_policy = AudioSynthPlayer.STEAL_DROP_NEW
				player.polyphony = 1
				var now := player.get_mixed_frames()
				contexts = [player.schedule_note(57, 1.0, now, -1), player.schedule_note(64, 1.0, now + 4096, -1)]
				next_step()
		23:
			if wall > 0.5:
				check("steal_policy also holds for new voices", contexts[0].is_note_on() and contexts[1].is_note_finished(),
						"%s, %s" % [contexts[0].get_note_state_name(), contexts[1].get_note_state_name()])
				player.stop()
				player.free()
				player = null
				next_step()
		24:
			if wall > 0.3:
				return finish()
	return false

func compare_live(label: String) -> void:
	# The capture starts at an arbitrary point: both from their first sound on.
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
	check("live equals offline, scheduled " + label, rate == SR and count > SR and worst < 1.0e-5,
			"rate %d, %d samples, differs by %f" % [rate, count, worst])

func finish() -> bool:
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true
