extends SceneTree
# Bend and expression of single notes: AudioSynthPlayer.schedule_note_bend and
# schedule_note_expression, SynthNoteContext.bend and express, their ramps,
# SynthExpressionModSource, and the mixer's methods of the same names.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_note_expression.gd

const SR := 44100
const SEVEN := 1.4983071 # A fifth, 7 semitones

var failures: Array[String] = []

func check(name: String, ok: bool, detail := "") -> void:
	print("PASS " + name if ok else "FAIL %s: %s" % [name, detail])
	if not ok:
		failures.append(name)

func hertz(note: float) -> float:
	return 440.0 * pow(2.0, (note - 69.0) / 12.0)

# The amplitude of one frequency in s[from, from + n), Hann window.
func tone(s: PackedVector2Array, f: float, from: int, n := 8192) -> float:
	var re := 0.0
	var im := 0.0
	for i in n:
		var v := s[from + i].x * (0.5 - 0.5 * cos(TAU * i / n))
		re += v * cos(TAU * f * i / SR)
		im += v * sin(TAU * f * i / SR)
	return 4.0 * sqrt(re * re + im * im) / n

# The first frame that differs, or -1.
func first_difference(a: PackedVector2Array, b: PackedVector2Array) -> int:
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			return i
	return -1 if a.size() == b.size() else mini(a.size(), b.size())

func largest_step(s: PackedVector2Array, from: int, to: int) -> float:
	var most := 0.0
	for i in range(from + 1, to):
		most = maxf(most, absf(s[i].x - s[i - 1].x))
	return most

func peak(s: PackedVector2Array, from := 0, to := -1) -> float:
	var most := 0.0
	for i in range(from, s.size() if to < 0 else to):
		most = maxf(most, absf(s[i].x))
	return most

func sine() -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 0
	sound.middle_waveform = 0
	sound.top_waveform = 0
	return sound

func mixer_of(config: SynthConfiguration, polyphony := 8) -> SynthOfflineMixer:
	var mixer := SynthOfflineMixer.new()
	mixer.init(SR)
	mixer.add_track(config, polyphony)
	return mixer

func note(mixer: SynthOfflineMixer, pitch: float, on := 0, off := -1, velocity := 0.3) -> SynthNoteContext:
	mixer.schedule_note(0, pitch, velocity, on, off)
	return mixer.get_last_note()

# One held note; `shape` sends it what it likes.
func rendered(config: SynthConfiguration, pitch: float, frames: int, shape := Callable()) -> PackedVector2Array:
	seed(1)
	var mixer := mixer_of(config)
	var held := note(mixer, pitch)
	if shape.is_valid():
		shape.call(mixer, held)
	return mixer.render(frames)

func _initialize() -> void:
	test_one_of_two()
	test_ramps()
	test_block_size()
	test_stealing()
	test_engines()
	test_source()
	test_arguments()
	test_mono()
	test_note_again()
	test_covered_and_waiting()
	test_shared_grid()
	test_reach()
	await test_live()
	await test_live_note_again()
	await create_timer(0.5).timeout # For the audio server to let go of the playbacks
	if failures.is_empty():
		print("All note expression checks passed.")
	quit(0 if failures.is_empty() else 1)

func test_one_of_two() -> void:
	var both := func(bent: bool) -> PackedVector2Array:
		var mixer := mixer_of(sine())
		note(mixer, 57.0)
		var second := note(mixer, 62.0)
		if bent:
			mixer.schedule_note_bend(0, second, 7.0, 11025)
		return mixer.render(33075)
	var plain: PackedVector2Array = both.call(false)
	var bent: PackedVector2Array = both.call(true)
	var at := 20000
	check("bend moves the bent note", tone(bent, hertz(62.0) * SEVEN, at) > 0.5 * tone(plain, hertz(62.0), at)
			and tone(bent, hertz(62.0), at) < 0.02 * tone(plain, hertz(62.0), at))
	check("bend leaves the other note", absf(tone(bent, hertz(57.0), at) / tone(plain, hertz(57.0), at) - 1.0) < 0.01,
			"%f of %f" % [tone(bent, hertz(57.0), at), tone(plain, hertz(57.0), at)])
	check("nothing before the bend's frame", first_difference(plain, bent) >= 11025, str(first_difference(plain, bent)))
	var whole := rendered(sine(), 57.0, 8192, func(mixer: SynthOfflineMixer, held: SynthNoteContext) -> void:
			mixer.schedule_note_bend(0, held, 12.0, 0))
	check("a bend of 12 is the note an octave up, to the bit", whole == rendered(sine(), 69.0, 8192))

func test_ramps() -> void:
	var plain := rendered(sine(), 57.0, 44100)
	var from := 11111
	var length := 8000
	var ramp := rendered(sine(), 57.0, 44100, func(mixer: SynthOfflineMixer, held: SynthNoteContext) -> void:
			mixer.schedule_note_bend(0, held, 12.0, from, length))
	var first := first_difference(plain, ramp)
	check("a ramp starts on its frame", first > from and first <= from + 18, str(first))
	# A sine of this height at the top frequency cannot move further in a frame.
	var bound := peak(plain) * TAU * hertz(69.0) / SR * 1.1
	check("a ramp has no clicks", largest_step(ramp, 4000, 44100) < bound,
			"%f against %f" % [largest_step(ramp, 4000, 44100), bound])
	var step := rendered(sine(), 57.0, 22050, func(mixer: SynthOfflineMixer, held: SynthNoteContext) -> void:
			mixer.schedule_note_bend(0, held, 12.0, from))
	first = first_difference(plain, step)
	check("a step lands on its frame", first >= from and first <= from + 2, str(first))
	check("a step has no click", largest_step(step, 4000, 22050) < bound)

	# The bend as the frames pass.
	var mixer := mixer_of(sine())
	var held := note(mixer, 57.0)
	mixer.schedule_note_bend(0, held, 12.0, 1000, 4096)
	mixer.render(1000 + 2048 + 1)
	check("half way, half the bend", absf(held.get_bend() - 6.0) < 0.05, str(held.get_bend()))
	mixer.render(2048 - 17)
	check("not there before the end", held.get_bend() < 12.0, str(held.get_bend()))
	mixer.render(32)
	check("there on the ramp's last frame", held.get_bend() == 12.0, str(held.get_bend()))

	# A new ramp goes on from where the running one is.
	mixer = mixer_of(sine())
	held = note(mixer, 57.0)
	mixer.schedule_note_bend(0, held, 12.0, 0, 4096)
	mixer.schedule_note_bend(0, held, 0.0, 2048, 4096)
	mixer.render(2049)
	check("a new ramp starts from the current value", absf(held.get_bend() - 6.0) < 0.001, str(held.get_bend()))
	mixer.render(2048)
	check("and goes its own way", absf(held.get_bend() - 3.0) < 0.05, str(held.get_bend()))

	# A late ramp ends on time.
	mixer = mixer_of(sine())
	held = note(mixer, 57.0)
	mixer.render(4096)
	mixer.schedule_note_bend(0, held, 12.0, 0, 8192)
	mixer.render(4096 - 32)
	check("a late ramp is still running before its end", held.get_bend() > 10.0 and held.get_bend() < 12.0, str(held.get_bend()))
	mixer.render(64)
	check("a late ramp ends on time", held.get_bend() == 12.0 and mixer.get_late_event_count() == 1,
			"%f, %d late" % [held.get_bend(), mixer.get_late_event_count()])

	# The release goes on following.
	mixer = mixer_of(sine())
	var config := sine()
	var envelope := ADSR.new()
	envelope.release = 1.0
	config.amplitude_modulation.source = envelope
	mixer = mixer_of(config)
	held = note(mixer, 57.0, 0, 4410)
	mixer.schedule_note_bend(0, held, 7.0, 8820, 4410)
	var tail := mixer.render(33075)
	check("a released note still bends", tone(tail, hertz(57.0) * SEVEN, 16000) > 4.0 * tone(tail, hertz(57.0), 16000))

# Ramps on the pitch and on a filter, in one render and in pieces.
func test_block_size() -> void:
	var config := filtered(1)
	var run := func(sizes: Array) -> PackedVector2Array:
		var mixer := mixer_of(config)
		var held := note(mixer, 45.0)
		mixer.schedule_note_bend(0, held, 5.0, 333, 5000)
		mixer.schedule_note_expression(0, held, 1, 1.0, 777, 6001)
		mixer.schedule_note_bend(0, held, -3.0, 9001, 100)
		var out := PackedVector2Array()
		var i := 0
		while out.size() < 16384:
			out.append_array(mixer.render(mini(sizes[i % sizes.size()], 16384 - out.size())))
			i += 1
		return out
	var whole: PackedVector2Array = run.call([16384])
	for sizes: Array in [[512], [1, 7, 333, 64, 1000], [13]]:
		var sliced: PackedVector2Array = run.call(sizes)
		check("same render in blocks of %s" % str(sizes), sliced == whole, "differs at %d" % first_difference(whole, sliced))

func test_stealing() -> void:
	var mixer := mixer_of(sine(), 1)
	var old := note(mixer, 57.0)
	mixer.schedule_note_bend(0, old, 7.0, 0)
	var fresh := note(mixer, 62.0, 8192)
	# To the note that lost its voice, after it did.
	mixer.schedule_note_bend(0, old, -12.0, 9000, 100)
	var stolen := mixer.render(32768)
	check("a stolen voice gives the new note no bend", fresh.get_bend() == 0.0
			and tone(stolen, hertz(62.0), 16000) > 4.0 * tone(stolen, hertz(62.0) * SEVEN, 16000)
			and tone(stolen, hertz(62.0), 16000) > 10.0 * tone(stolen, hertz(50.0), 16000))

func saw() -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.bottom_waveform = 3
	sound.middle_waveform = 3
	sound.top_waveform = 3
	return sound

# A saw through a low pass that expression slot `slot` opens.
func filtered(slot: int) -> VASynthConfiguration:
	var filter := LowPassFilter.new()
	var cutoff := filter.cutoff_parameter
	cutoff.base_value = 200.0
	var source := SynthExpressionModSource.new()
	source.slot = slot
	cutoff.source = source
	cutoff.mod_amount = 8000.0
	var chain := EffectChain.new()
	chain.add_effect(filter)
	var sound := saw()
	sound.effect_chain = chain
	return sound

func sample_sound(granular: bool) -> SynthSampleConfiguration:
	var data := PackedByteArray()
	data.resize(SR * 2)
	for i in SR:
		data.encode_s16(i * 2, int(12000.0 * sin(TAU * hertz(60.0) * i / SR)))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SR
	wav.data = data
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_end = SR
	var sound := SynthSampleConfiguration.new()
	sound.sample = wav
	sound.granular = granular
	return sound

func test_engines() -> void:
	var unison := sine()
	unison.unison = 5
	var second := sine()
	second.osc_b_mix = 0.5
	second.osc_b_waveform = 0
	var modal := ResonatorSynthConfiguration.new()
	modal.mode = 1
	var layer := SynthLayer.new()
	layer.configuration = sine()
	var upper := SynthLayer.new()
	upper.configuration = sine()
	upper.transpose = 12.0
	var layers: Array[SynthLayer] = [layer, upper]
	var layered := SynthLayeredConfiguration.new()
	layered.layers = layers
	# A string that follows the note, under an oscillator that does.
	var strung := saw()
	var chain := EffectChain.new()
	chain.add_effect(SynthStringResonator.new())
	strung.effect_chain = chain

	var engines: Dictionary = {
		"virtual analog": sine(), "unison": unison, "oscillator B": second, "string effect": strung,
		"resonator string": ResonatorSynthConfiguration.new(),
		"resonator modal": modal, "formant": SynthFormantConfiguration.new(),
		"sample": sample_sound(false), "granular": sample_sound(true), "layers": layered,
	}
	for name: String in engines:
		var config: SynthConfiguration = engines[name]
		if config.has_method("get_parameters"):
			config.get_parameters()
		var plain := rendered(config, 60.0, 17000)
		var bent := rendered(config, 60.0, 17000, func(mixer: SynthOfflineMixer, held: SynthNoteContext) -> void:
				mixer.schedule_note_bend(0, held, 7.0, 4000, 1000))
		var f := hertz(60.0)
		var before := [tone(plain, f, 8500), tone(plain, f * SEVEN, 8500)]
		var after := [tone(bent, f, 8500), tone(bent, f * SEVEN, 8500)]
		check("%s bends while it sounds" % name, after[1] > 3.0 * before[1] and after[1] > 2.0 * after[0]
				and after[1] > 0.001, "fundamental and fifth %s, bent %s" % [before, after])
		var mixer := mixer_of(config)
		note(mixer, 60.0)
		check("%s: an unused slot changes nothing" % name, plain == rendered(config, 60.0, 17000,
				func(m: SynthOfflineMixer, held: SynthNoteContext) -> void: m.schedule_note_expression(0, held, 2, 1.0, 4000)))

	var drum := SynthDrumConfiguration.new()
	drum.get_parameters()
	var hit := rendered(drum, 36.0, 8192)
	var bent_hit := rendered(drum, 36.0, 8192, func(mixer: SynthOfflineMixer, held: SynthNoteContext) -> void:
			mixer.schedule_note_bend(0, held, 12.0, 0))
	check("a drum hit bends as it follows its note", bent_hit == rendered(drum, 48.0, 8192) and bent_hit != hit)

func test_source() -> void:
	var mixer := mixer_of(filtered(1))
	var shut := note(mixer, 45.0)
	var two := mixer.render(8192)
	mixer.schedule_note_expression(0, shut, 1, 1.0, 8192, 2000)
	var opened := mixer.render(16384)
	var high := hertz(45.0) * 20.0
	check("expression opens one note's filter", tone(opened, high, 4096) > 10.0 * tone(two, high, 0),
			"%f, %f" % [tone(two, high, 0), tone(opened, high, 4096)])

	var source := SynthExpressionModSource.new()
	var context := SynthNoteContext.new()
	context.note_on(60.0, 1.0)
	check("a free slot starts at 0", source.get_value(context) == 0.0 and context.get_expression(3) == 0.0)
	source.slot = 0
	check("slot 0 is the articulation", source.get_value(context) == 1.0)
	context.express(0, 0.25)
	check("express(0) sets the articulation", context.articulation == 0.25)
	context.articulation = 0.75
	check("set_articulation() is read by slot 0", context.get_expression(0) == 0.75 and source.get_value(context) == 0.75)
	source.slot = 3
	source.min_value = 2.0
	source.max_value = 4.0
	context.express(3, 0.5)
	check("the range maps the slot", source.get_value(context) == 3.0)
	var copy := ModulatedParameter.new()
	copy.source = source
	check("duplicate keeps the slot", copy.duplicate().source.slot == 3 and copy.duplicate().source.max_value == 4.0)

func test_arguments() -> void:
	var context := SynthNoteContext.new()
	context.bend(2.0) # Ahead of the note
	context.note_on(60.0, 1.0)
	check("a bend sent ahead of note_on stays", context.get_bend() == 2.0)
	context.express(1, 0.5)
	context.note_on(62.0, 1.0)
	check("a context used again starts at the defaults", context.get_bend() == 0.0 and context.get_expression(1) == 0.0)
	context.bend(1000.0)
	check("the bend is clamped", context.get_bend() == 48.0)
	context.bend(-1000.0)
	check("and downwards", context.get_bend() == -48.0)
	context.bend(NAN)
	context.bend(INF)
	context.express(1, -INF)
	context.express(7, 1.0)
	context.express(-1, 1.0)
	check("bad values and slots are refused", context.get_bend() == -48.0 and context.get_expression(1) == 0.0)
	var mixer := mixer_of(sine())
	var held := note(mixer, 60.0)
	check("mixer refusals", not mixer.schedule_note_bend(0, null, 1.0, 0) and not mixer.schedule_note_bend(1, held, 1.0, 0)
			and not mixer.schedule_note_bend(0, held, NAN, 0) and not mixer.schedule_note_bend(0, held, 1.0, -1)
			and not mixer.schedule_note_expression(0, held, 4, 1.0, 0))
	var player := AudioSynthPlayer.new()
	player.configuration = sine()
	check("player refusals", not player.schedule_note_bend(null, 1.0) and not player.schedule_note_bend(held, 1.0)
			and not player.schedule_note_expression(context, 1, 1.0))
	player.free()

func test_mono() -> void:
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var name := "mono" if mode == SynthConfiguration.VOICE_MONO else "legato"
		var config := sine()
		config.voice_mode = mode
		var mixer := mixer_of(config)
		var under := note(mixer, 57.0)
		var over := note(mixer, 62.0, 4096, 40000)
		mixer.schedule_note_bend(0, over, 7.0, 8192)
		mixer.schedule_note_bend(0, under, -5.0, 8192) # While it is covered
		var out := mixer.render(65536)
		check("%s: the sounding note bends" % name, tone(out, hertz(62.0) * SEVEN, 20000) > 0.05
				and tone(out, hertz(62.0), 20000) < 0.01)
		check("%s: a covered note keeps its own bend for when it is back" % name,
				tone(out, hertz(52.0), 50000) > 0.05 and under.get_bend() == -5.0, str(under.get_bend()))
		mixer = mixer_of(config)
		note(mixer, 57.0)
		mixer.schedule_note_bend(0, mixer.get_last_note(), 7.0, 0)
		var next := note(mixer, 62.0, 4096)
		out = mixer.render(32768)
		check("%s: the next note starts unbent" % name, next.get_bend() == 0.0 and tone(out, hertz(62.0), 20000) > 0.05)

	# A glide starts from the pitch heard, bend included.
	var config := sine()
	config.voice_mode = SynthConfiguration.VOICE_LEGATO
	config.glide_time = 0.2
	var mixer := mixer_of(config)
	var first := note(mixer, 57.0)
	mixer.schedule_note_bend(0, first, 7.0, 0)
	note(mixer, 64.0, 8192) # Where the bent note is: nothing to slide over
	var out := mixer.render(20000)
	check("a glide starts where the bend left the pitch", tone(out, hertz(64.0), 9000) > 0.9 * tone(out, hertz(64.0), 0))

# A context played again: nothing sent before reaches the new note.
func test_note_again() -> void:
	for length: int in [0, 30000]:
		var mixer := mixer_of(sine())
		var held := note(mixer, 57.0)
		var what := "a running ramp" if length > 0 else "a change scheduled for later"
		mixer.schedule_note_bend(0, held, 12.0, 1000 if length > 0 else 20000, length)
		mixer.schedule_note_expression(0, held, 1, 1.0, 1000 if length > 0 else 20000, length)
		mixer.render(8192)
		held.note_on(60.0, 0.3)
		check("%s: a new note reads the defaults at once" % what, held.get_bend() == 0.0 and held.get_expression(1) == 0.0)
		var out := mixer.render(32768)
		check("%s ends with its note" % what, held.get_bend() == 0.0 and held.get_expression(1) == 0.0
				and tone(out, hertz(60.0), 20000) > 0.05, "%f %f" % [held.get_bend(), held.get_expression(1)])
		mixer.schedule_note_bend(0, held, 5.0, 40960)
		mixer.render(64)
		check("%s: and the new note takes its own" % what, held.get_bend() == 5.0, str(held.get_bend()))

# Ramps of notes that are not heard go by the clock too, and a glide reads them.
func test_covered_and_waiting() -> void:
	for mode: int in [SynthConfiguration.VOICE_MONO, SynthConfiguration.VOICE_LEGATO]:
		var name := "mono" if mode == SynthConfiguration.VOICE_MONO else "legato"
		var config := sine()
		config.voice_mode = mode
		config.glide_time = 0.1
		var mixer := mixer_of(config)
		var under := note(mixer, 57.0)
		note(mixer, 62.0, 8192, 30000)
		mixer.schedule_note_bend(0, under, 12.0, 10000, 4000)
		mixer.render(20000)
		check("%s: a covered note's ramp goes on" % name, under.get_bend() == 12.0, str(under.get_bend()))
		mixer.render(10064)
		check("%s: the glide back starts at the pitch heard" % name, absf(under.get_sounding_note() - 62.0) < 0.2,
				str(under.get_sounding_note()))
		mixer.render(8192)
		check("%s: and ends at the bent pitch" % name, absf(under.get_sounding_note() - 69.0) < 0.01,
				str(under.get_sounding_note()))

		mixer = mixer_of(config)
		note(mixer, 57.0)
		var later := note(mixer, 62.0, 20000)
		mixer.schedule_note_bend(0, later, 12.0, 1000, 1000)
		mixer.render(20064)
		check("%s: a note bent ahead is glided to from the pitch heard" % name,
				absf(later.get_sounding_note() - 57.0) < 0.3, str(later.get_sounding_note()))
		mixer.render(8192)
		check("%s: up to its bent pitch" % name, absf(later.get_sounding_note() - 74.0) < 0.01,
				str(later.get_sounding_note()))

	var config := sine()
	config.voice_mode = SynthConfiguration.VOICE_MONO
	config.glide_time = 0.2
	config.glide_mode = SynthConfiguration.GLIDE_ALWAYS
	var mixer := mixer_of(config)
	var first := note(mixer, 57.0, 0, 4096)
	mixer.schedule_note_bend(0, first, 12.0, 0)
	var next := note(mixer, 69.0, 20000)
	mixer.render(20064)
	check("after a bent note has ended, a glide starts at its bent pitch", absf(next.get_sounding_note() - 69.0) < 0.1,
			str(next.get_sounding_note()))

# All ramps step on the same frames, whatever frame they started on.
func test_shared_grid() -> void:
	var mixer := mixer_of(sine())
	var a := note(mixer, 57.0)
	var b := note(mixer, 62.0)
	mixer.schedule_note_bend(0, a, 12.0, 1001, 4096)
	mixer.schedule_note_bend(0, b, 12.0, 1006, 4096)
	mixer.render(1048)
	check("ramps step on one grid of the clock", absf(a.get_bend() - 12.0 * (1040 - 1001) / 4096.0) < 1.0e-6
			and absf(b.get_bend() - 12.0 * (1040 - 1006) / 4096.0) < 1.0e-6, "%f %f" % [a.get_bend(), b.get_bend()])

func layered(inner: SynthConfiguration) -> SynthLayeredConfiguration:
	var layer := SynthLayer.new()
	layer.configuration = inner
	var layers: Array[SynthLayer] = [layer]
	var sound := SynthLayeredConfiguration.new()
	sound.layers = layers
	return sound

# A saw whose low pass follows the key.
func tracked() -> VASynthConfiguration:
	var sound := filtered(1)
	var filter: LowPassFilter = sound.effect_chain.effects[0]
	filter.cutoff_parameter.source = KeyboardTrackingModSource.new()
	return sound

func test_reach() -> void:
	# A source inside a layer reads the note's slots.
	var mixer := mixer_of(layered(filtered(1)))
	var held := note(mixer, 45.0)
	var shut := mixer.render(8192)
	mixer.schedule_note_expression(0, held, 1, 1.0, 8192)
	var opened := mixer.render(16384)
	var high := hertz(45.0) * 20.0
	check("expression reaches a layer", tone(opened, high, 4096) > 10.0 * tone(shut, high, 0),
			"%f, %f" % [tone(shut, high, 0), tone(opened, high, 4096)])

	var tracking := KeyboardTrackingModSource.new()
	var bent := SynthNoteContext.new()
	bent.note_on(48.0, 1.0)
	bent.bend(12.0)
	var above := SynthNoteContext.new()
	above.note_on(60.0, 1.0)
	check("key tracking follows the bend", tracking.get_value(bent) == tracking.get_value(above),
			"%f, %f" % [tracking.get_value(bent), tracking.get_value(above)])
	var shift := func(m: SynthOfflineMixer, note_context: SynthNoteContext) -> void:
			m.schedule_note_bend(0, note_context, 12.0, 0)
	var slid := rendered(layered(tracked()), 48.0, 8192, shift)
	var up := rendered(layered(tracked()), 60.0, 8192)
	var apart := 0.0
	for i in slid.size():
		apart = maxf(apart, absf(slid[i].x - up[i].x))
	check("also inside a layer", apart < 0.001 and peak(up) > 0.01, str(apart))

	# Cutting all notes takes the changes still to come with it.
	mixer = mixer_of(sine())
	held = note(mixer, 57.0)
	mixer.schedule_note_bend(0, held, 7.0, 20000)
	mixer.schedule_silence(0, 10000)
	mixer.render(30000)
	check("silence drops a change scheduled in the mixer", held.get_bend() == 0.0, str(held.get_bend()))

	# The range of the source, set while it plays.
	for field: String in ["min_value", "max_value"]:
		mixer = mixer_of(filtered(1))
		held = note(mixer, 45.0)
		mixer.schedule_note_expression(0, held, 1, 1.0 if field == "max_value" else 0.0, 0)
		var before := mixer.render(8192)
		var took := mixer.schedule_parameter(0, "fx0.cutoff.source." + field, 0.0 if field == "max_value" else 1.0, 8192)
		var after := mixer.render(16384)
		var dark := before if field == "min_value" else after
		var bright := after if field == "min_value" else before
		check("%s of the source can be set by name" % field, took
				and tone(bright, high, 4096 if field == "min_value" else 0) > 10.0 * tone(dark, high, 0 if field == "min_value" else 4096))

	# A note of one track is not another's.
	mixer = mixer_of(sine())
	mixer.add_track(sine())
	held = note(mixer, 57.0)
	var other := mixer_of(sine())
	check("a mixer refuses a note of another track or mixer", not mixer.schedule_note_bend(1, held, 1.0, 0)
			and not other.schedule_note_bend(0, held, 1.0, 0) and mixer.schedule_note_bend(0, held, 1.0, 0))

func test_live_note_again() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = sine()
	root.add_child(player)
	var other := AudioSynthPlayer.new()
	other.configuration = sine()
	root.add_child(other)
	await process_frame
	var a := player.get_context()
	var foreign := other.get_context()
	var mixer := mixer_of(sine())
	check("a playing player refuses a note that is not its own", not player.schedule_note_bend(foreign, 1.0)
			and not player.schedule_note_expression(note(mixer, 57.0), 1, 1.0) and player.schedule_note_bend(a, 0.0))

	for deferred: bool in [false, true]:
		var play := func(context: SynthNoteContext, pitch: float) -> void:
			if deferred:
				context.note_on_deferred(pitch, 0.2)
			else:
				context.note_on(pitch, 0.2)
		var how := "note_on_deferred()" if deferred else "note_on()"
		for apart: bool in [false, true]:
			var when := "a frame later" if apart else "in the same frame"
			var wrong := PackedStringArray()
			for i in 5:
				# Before the first note_on(): for that note.
				var fresh := player.get_context()
				fresh.bend(3.0)
				if apart:
					await process_frame
				play.call(fresh, 57.0)
				await wait_frames(player, 2048)
				if fresh.get_bend() != 3.0:
					wrong.append("first note %f" % fresh.get_bend())
				# Sent to one note, then played again: not for the next.
				fresh.bend(7.0, 0.05)
				fresh.express(1, 1.0)
				player.schedule_note_bend(fresh, -5.0, player.get_mixed_frames() + 8192)
				if apart:
					await process_frame
				play.call(fresh, 60.0)
				await wait_frames(player, 12000)
				if fresh.get_bend() != 0.0 or fresh.get_expression(1) != 0.0:
					wrong.append("next note %f %f" % [fresh.get_bend(), fresh.get_expression(1)])
				# Sent after it: for it.
				play.call(fresh, 62.0)
				fresh.bend(2.0)
				await wait_frames(player, 2048)
				if fresh.get_bend() != 2.0:
					wrong.append("sent after %f" % fresh.get_bend())
				fresh.note_off_deferred()
			check("%s, sent %s: a value stays with its note" % [how, when], wrong.is_empty(), str(wrong))

	var slow := player.get_context()
	slow.note_on_deferred(57.0, 0.2)
	slow.bend(12.0, 1.0)
	slow.express(1, 1.0, 1.0)
	await wait_frames(player, SR / 4)
	check("bend() and express() take their seconds", slow.get_bend() > 1.0 and slow.get_bend() < 11.0
			and slow.get_expression(1) > 0.1 and slow.get_expression(1) < 0.9,
			"%f %f" % [slow.get_bend(), slow.get_expression(1)])

	var cut := player.get_context()
	cut.note_on_deferred(57.0, 0.2)
	await wait_frames(player, 1024)
	player.schedule_note_bend(cut, 7.0, player.get_mixed_frames() + 20000)
	player.schedule_silence()
	await wait_frames(player, 24000)
	check("silence drops a change waiting in the playback", cut.get_bend() == 0.0, str(cut.get_bend()))

	player.stop()
	other.stop()
	player.queue_free()
	other.queue_free()
	await create_timer(0.5).timeout # For the audio server to let go of the playbacks

func wait_frames(player: AudioSynthPlayer, frames: int) -> void:
	var goal := player.get_mixed_frames() + frames
	var until := Time.get_ticks_msec() + 5000
	while player.get_mixed_frames() < goal and Time.get_ticks_msec() < until:
		await process_frame

func test_live() -> void:
	var player := AudioSynthPlayer.new()
	player.configuration = sine()
	root.add_child(player)
	await process_frame
	var a := player.get_context()
	var b := player.get_context()
	a.note_on_deferred(57.0, 0.5)
	b.note_on_deferred(62.0, 0.5)
	b.bend(12.0, 0.05)
	b.express(2, 0.5)
	await wait_frames(player, SR / 5)
	check("live: one note bends", b.get_bend() == 12.0 and a.get_bend() == 0.0 and b.get_expression(2) == 0.5,
			"%f %f" % [b.get_bend(), a.get_bend()])
	check("live: the sounding pitch follows", absf(b.get_sounding_note() - 74.0) < 0.01
			and absf(a.get_sounding_note() - 57.0) < 0.01, "%f %f" % [b.get_sounding_note(), a.get_sounding_note()])

	var later := player.get_mixed_frames() + 4096
	var scheduled := player.schedule_note(60.0, 0.5, later, -1)
	check("live: queued for a scheduled note", player.schedule_note_bend(scheduled, 3.0))
	await wait_frames(player, 8192)
	check("live: a note that had not started has the bend", scheduled.get_bend() == 3.0
			and absf(scheduled.get_sounding_note() - 63.0) < 0.01, str(scheduled.get_bend()))

	b.note_on_deferred(62.0, 0.5)
	await wait_frames(player, 2048)
	check("live: played again, a note starts unbent", b.get_bend() == 0.0 and b.get_expression(2) == 0.0)

	player.stream_paused = true
	await process_frame
	for i in 1500: # More than the queue holds
		a.bend(float(i % 12))
	a.bend(4.0)
	check("live: a paused player takes the values in", a.get_bend() == 4.0, str(a.get_bend()))
	player.stream_paused = false
	await wait_frames(player, 2048)

	var host := AudioStreamPlayer2D.new()
	root.add_child(host)
	player.set_host(host)
	await wait_frames(player, 4096)
	var hosted := player.get_context()
	hosted.note_on_deferred(57.0, 0.5)
	hosted.bend(2.0)
	await wait_frames(player, 4096)
	check("live: with a host", hosted.get_bend() == 2.0, str(hosted.get_bend()))

	player.stop()
	check("live: a stopped player takes nothing", not player.schedule_note_bend(a, 1.0) and not player.playing)
	a.bend(1.0)
	check("live: bend() on it does not start it", not player.playing)
	player.queue_free()
	host.queue_free()
	await process_frame
