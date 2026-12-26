extends SceneTree
# Tunings: the tables, Scala files, the measured pitch of every way a note is sent, drums, and
# the cue language's "tuning".
# Run: bash tests/verify.sh --no-build tests/test_tuning.gd

const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const PlayerScript = preload("res://addons/godot_synth/cue/cue_player.gd")
const HighlighterScript = preload("res://addons/godot_synth/cue/editor/cue_highlighter.gd")
const MixCheckScript = preload("res://addons/godot_synth/cue/cue_mix_check.gd")
const ContextScript = preload("res://addons/godot_synth/cue/editor/cue_context.gd")
const GbnfScript = preload("res://addons/godot_synth/cue/cue_gbnf.gd")
const ExportScript = "res://addons/godot_synth/cue/cue_export_plugin.gd"

const RATE := 44100
const SINE_PATH := "res://test_tuning_sine_tmp.tres"
const FILE_TUNING := "user://test_tuning.tres"
const SCL_TUNING := "user://test_tuning.scl"
# Three equal steps of an octave and a period that is no octave.
const GOOD_SCL := "! a comment\n\n4\n!\n 100.0 one hundred\n5/4\n3/2 fifth\n1900.\n"

var failures: Array[String] = []
var catalog: CueCatalog
var sine: VASynthConfiguration
var player: AudioSynthPlayer
var frames_waited := 0

func check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		print("PASS " + name)
	else:
		print("FAIL " + name + ": " + detail)
		failures.append(name)

func finish() -> void:
	DirAccess.remove_absolute(FILE_TUNING)
	DirAccess.remove_absolute(SCL_TUNING)
	DirAccess.remove_absolute(SINE_PATH)
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)

func _initialize() -> void:
	sine = make_sine()
	ResourceSaver.save(sine, SINE_PATH) # a catalog reads its patches from the project
	catalog = CueCatalog.from_dict({"version": 1, "instruments": {
		"sine": {"config": SINE_PATH, "role": "lead", "default_note": 60},
		"drum": {"config": SINE_PATH, "role": "drums", "default_note": 60},
	}})
	ResourceSaver.save(SynthTuning.equal(19), FILE_TUNING)
	FileAccess.open(SCL_TUNING, FileAccess.WRITE).store_string(GOOD_SCL)
	test_tables()
	test_scala()
	test_offline_pitch()
	test_beats()
	test_drums()
	test_keyboard_tracking()
	test_completion()
	test_loop_and_mix_check()
	test_cue_language()
	test_cue_render()
	test_export_scan()
	player = AudioSynthPlayer.new()
	player.configuration = sine
	root.add_child.call_deferred(player)

func _process(_delta: float) -> bool:
	if player == null or not player.is_inside_tree():
		return false
	frames_waited += 1
	if frames_waited < 3:
		return false
	test_player_paths()
	test_cue_player()
	finish()
	return true

# --- helpers --------------------------------------------------------------------------------

func make_sine() -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 1.0
	amp.mod_type = 0
	var adsr := ADSR.new()
	adsr.attack = 0.005
	adsr.decay = 0.005
	adsr.sustain_level = 1.0
	adsr.release = 0.01
	amp.source = adsr
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	sound.pulse_width_modulation = ModulatedParameter.new()
	sound.top_waveform = 0
	sound.middle_waveform = 0
	sound.bottom_waveform = 0
	return sound

func hertz(note: float) -> float:
	return 440.0 * pow(2.0, (note - 69.0) / 12.0)

func cents_between(a: float, b: float) -> float:
	return 1200.0 * log(a / b) / log(2.0)

# Frequency from the rising zero crossings between the two times.
func measure(frames: PackedVector2Array, from_sec: float = 0.2, to_sec: float = 2.0) -> float:
	var first := -1.0
	var last := -1.0
	var count := 0
	for i: int in range(int(from_sec * RATE) + 1, mini(int(to_sec * RATE), frames.size())):
		var a := frames[i - 1].x
		var b := frames[i].x
		if a < 0.0 and b >= 0.0:
			last = float(i - 1) + a / (a - b)
			if first < 0.0:
				first = last
			count += 1
	if count < 2:
		return 0.0001
	return float(count - 1) * RATE / (last - first)

func check_pitch(name: String, frames: PackedVector2Array, note: float, from_sec: float = 0.2, to_sec: float = 2.0) -> void:
	var found := measure(frames, from_sec, to_sec)
	var off := cents_between(found, hertz(note))
	check(name, absf(off) < 0.5, "%.3f Hz, %.2f cents from note %.4f" % [found, off, note])

func mixed(tuning: SynthTuning, notes: Array, config: SynthConfiguration = null) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	mixer.init(RATE)
	mixer.add_track(sine if config == null else config, 8)
	mixer.set_track_tuning(0, tuning)
	for note: float in notes:
		mixer.schedule_note(0, note, 0.5, 0, -1)
	return mixer.render(RATE * 2)

# The note just C gives the key E above middle C: a pure major third.
func just_e() -> float:
	return 60.0 + 12.0 * log(1.25) / log(2.0)

# --- tables ---------------------------------------------------------------------------------

func table_of(tuning: SynthTuning, root_key: int) -> Array:
	var out := []
	for step: int in 12:
		out.append((tuning.tune(root_key + step) - root_key) * 100.0)
	return out

func check_table(name: String, tuning: SynthTuning, cents: Array, root_key: int = 60) -> void:
	var found := table_of(tuning, root_key)
	for i: int in 12:
		if absf(found[i] - float(cents[i])) > 0.002:
			check(name, false, "step %d is %.4f, not %.4f" % [i, found[i], cents[i]])
			return
	check(name, true)

func test_tables() -> void:
	var ratios := [1.0, 16.0 / 15, 9.0 / 8, 6.0 / 5, 5.0 / 4, 4.0 / 3, 45.0 / 32, 3.0 / 2, 8.0 / 5, 5.0 / 3, 9.0 / 5, 15.0 / 8]
	check_table("just table", SynthTuning.just(), ratios.map(func(r: float) -> float: return cents_between(r, 1.0)))
	# Fifths stacked from Eb to G#, folded into the octave.
	for entry: Array in [["pythagorean table", SynthTuning.pythagorean(), cents_between(1.5, 1.0)],
			["meantone table", SynthTuning.meantone(), cents_between(5.0, 1.0) / 4.0]]:
		var cents := []
		cents.resize(12)
		for fifths: int in range(-3, 9):
			cents[posmod(fifths * 7, 12)] = fposmod(fifths * float(entry[2]), 1200.0)
		check_table(entry[0], entry[1], cents)
	check("meantone fifth and third", absf(table_of(SynthTuning.meantone(), 60)[7] - 696.578) < 0.001
			and absf(table_of(SynthTuning.meantone(), 60)[4] - 386.314) < 0.001)
	check("pythagorean fifth", absf(table_of(SynthTuning.pythagorean(), 60)[7] - 701.955) < 0.001)
	check_table("werckmeister III", SynthTuning.werckmeister(), [0, 90.225, 192.18, 294.135, 390.225, 498.045, 588.27, 696.09, 792.18, 888.27, 996.09, 1092.18])
	check_table("root name", SynthTuning.just("Bb3"), table_of(SynthTuning.just(), 60), 58)
	check("root keeps its pitch", SynthTuning.just("A").tune(69) == 69.0 and SynthTuning.just("D").tune(62) == 62.0)
	check("unknown root", SynthTuning.just("H") == null and SynthTuning.equal(0) == null)

	var equal12 := SynthTuning.equal(12)
	var exact := true
	for key: int in range(-30, 200):
		exact = exact and equal12.tune(key) == float(key)
	check("equal 12 is the identity, negative keys and above 127 too", exact)
	var equal19 := SynthTuning.equal(19)
	check("19 steps: keys map linearly", is_equal_approx(equal19.tune(79), 72.0) and is_equal_approx(equal19.tune(41), 48.0)
			and absf(equal19.tune(61) - (60.0 + 12.0 / 19.0)) < 1e-9, "%f %f" % [equal19.tune(79), equal19.tune(41)])
	var just := SynthTuning.just()
	check("negative key is periodic", absf(just.tune(-8) - (just.tune(64) - 72.0)) < 1e-9)
	check("fraction interpolates", absf(just.tune(64.25) - lerpf(just.tune(64), just.tune(65), 0.25)) < 1e-9)
	var monotone := true
	for i: int in range(1, 4000):
		monotone = monotone and just.tune(40.0 + i * 0.01) > just.tune(40.0 + (i - 1) * 0.01)
	check("monotone", monotone)
	var odd := SynthTuning.new()
	odd.cents = PackedFloat64Array([0.0, 500.0])
	odd.period_cents = 1900.0
	check("period that is no octave", odd.tune(62) == 79.0 and odd.tune(58) == 41.0 and odd.tune(63) == 84.0)

	just.amount = 0.5
	check("amount blends in cents", absf(just.tune(64) - (64.0 + (just_e() - 64.0) / 2.0)) < 1e-6)
	just.amount = 0.0
	check("amount 0 is equal", just.tune(64) == 64.0)
	just.amount = 7.0
	check("amount is clamped", just.amount == 1.0)
	just.amount = NAN
	check("amount refuses NaN", just.amount == 1.0)

	var reference := SynthTuning.just()
	reference.reference_note = 69
	reference.reference_hertz = 432.0
	check("reference pins a key", absf(hertz(reference.tune(69)) - 432.0) < 0.001
			and absf(cents_between(hertz(reference.tune(64)), hertz(reference.tune(60))) - cents_between(1.25, 1.0)) < 0.001)

	check("empty is the identity", SynthTuning.new().tune(63.3) == 63.3)
	odd.cents = PackedFloat64Array([0.0, NAN])
	odd.period_cents = -1.0
	odd.period_cents = INF
	var huge := PackedFloat64Array()
	huge.resize(1025)
	odd.cents = huge
	check("bad values are refused", odd.cents == PackedFloat64Array([0.0, 500.0]) and odd.period_cents == 1900.0)
	var finite := true
	for note: float in [NAN, INF, -INF, 1e300, -1e300]:
		finite = finite and is_finite(odd.tune(note))
	check("finite for any input", finite)

func test_scala() -> void:
	var good := SynthTuning.from_scala(GOOD_SCL)
	check("scala parses", good != null and good.cents.size() == 4 and good.period_cents == 1900.0
			and good.cents[0] == 0.0 and good.cents[1] == 100.0 and absf(good.cents[2] - cents_between(1.25, 1.0)) < 1e-9
			and absf(good.cents[3] - cents_between(1.5, 1.0)) < 1e-9, "" if good == null else str(good.cents))
	var windows := SynthTuning.from_scala("desc\r\n 2\r\n3/2\r\n2\r\n")
	check("scala: CRLF and a whole-number ratio", windows != null and windows.period_cents == 1200.0 and windows.cents.size() == 2)
	for bad: Array in [["empty", ""], ["no count", "d\n"], ["few", "d\n3\n100.0\n2/1\n"],
			["negative", "d\n2\n-3/2\n2\n"], ["zero", "d\n2\n0/1\n2\n"], ["zero denominator", "d\n2\n1/0\n2\n"],
			["word", "d\n2\nfifth\n2\n"], ["nan", "d\n2\nnan.\n2\n"], ["huge count", "d\n100000000\n2\n"],
			["zero period", "d\n1\n0.0\n"], ["negative count", "d\n-1\n"]]:
		check("scala refuses: " + bad[0], SynthTuning.from_scala(bad[1]) == null)
	var none := SynthTuning.from_scala("d\n0\n")
	check("scala: a count of 0 is equal temperament", none != null and none.cents.is_empty() and none.tune(64.5) == 64.5)
	var after := SynthTuning.from_scala("d\n1\n2/1\nnot a pitch\n3/2\n")
	check("scala: text after the scale is ignored", after != null and after.cents.size() == 1 and after.period_cents == 1200.0)
	var pinned := SynthTuning.new()
	pinned.reference_note = 69
	pinned.reference_hertz = 432.0
	check("an empty table keeps the reference", absf(hertz(pinned.tune(69)) - 432.0) < 0.001
			and absf(hertz(pinned.tune(57)) - 216.0) < 0.001)

# --- offline pitch --------------------------------------------------------------------------

func test_offline_pitch() -> void:
	check_pitch("mixer without tuning", mixed(null, [64]), 64.0)
	check_pitch("mixer with just C", mixed(SynthTuning.just(), [64]), just_e())
	check_pitch("mixer with a fraction", mixed(SynthTuning.equal(19), [66.5]), 60.0 + 6.5 * 12.0 / 19.0)
	var samples := SynthOfflineRenderer.render_note(sine, SynthTuning.just().tune(64), 1.0, 2.0)
	var frames := PackedVector2Array()
	for value: float in samples:
		frames.append(Vector2(value, value))
	check_pitch("renderer with tune()", frames, just_e())

# The 5th harmonic of C and the 4th of E meet in a pure third; in equal temperament they beat.
func beat_depth(tuning: SynthTuning) -> float:
	var saw := make_sine()
	saw.top_waveform = 2
	saw.middle_waveform = 2
	saw.bottom_waveform = 2
	var frames := mixed(tuning, [60, 64], saw)
	var at := hertz(60.0) * 5.0 * TAU / RATE
	var low := INF
	var high := 0.0
	var size := RATE / 40
	for start: int in range(RATE / 5, RATE * 2 - size, size / 2):
		var sum := Vector2.ZERO
		for i: int in size:
			var window := 0.5 - 0.5 * cos(TAU * i / size)
			sum += Vector2(cos(at * (start + i)), sin(at * (start + i))) * frames[start + i].x * window
		low = minf(low, sum.length())
		high = maxf(high, sum.length())
	return high / maxf(low, 1e-9)

func test_beats() -> void:
	var pure := beat_depth(SynthTuning.just())
	var equal := beat_depth(null)
	check("a just third does not beat, an equal one does", pure < 1.1 and equal > 2.0, "just %.3f, equal %.3f" % [pure, equal])

func test_drums() -> void:
	var drum := SynthDrumConfiguration.new()
	var plain := mixed(null, [63], drum)
	check("a drum ignores the tuning", mixed(SynthTuning.equal(19), [63], drum) == plain)
	var kit := SynthDrumKitConfiguration.new()
	var layer := SynthLayer.new()
	layer.configuration = drum
	var drums := SynthLayeredConfiguration.new()
	drums.layers = [layer] as Array[SynthLayer]
	var piece := SynthDrumKitPiece.new()
	piece.configuration = drum
	piece.key = 62
	kit.pieces = [piece] as Array[SynthDrumKitPiece]
	for entry: Array in [["kit", kit], ["layers of drums", drums]]:
		check("untuned: " + entry[0], untuned_on_player(entry[1]))
	var mixed_layer := SynthLayer.new()
	mixed_layer.configuration = sine
	var both := SynthLayeredConfiguration.new()
	both.layers = [layer, mixed_layer] as Array[SynthLayer]
	check("layers with a pitched sound are tuned", not untuned_on_player(both))

# Whether a track of this sound plays the same with and without a tuning that moves every key.
func untuned_on_player(config: SynthConfiguration) -> bool:
	var tuning := SynthTuning.equal(5)
	return mixed(tuning, [62], config) == mixed(null, [62], config)

func test_keyboard_tracking() -> void:
	var tracking := KeyboardTrackingModSource.new()
	tracking.note_range = 127.0
	var context := SynthNoteContext.new()
	var value := func(note: float) -> float:
		context.note = note
		return tracking.get_value(context)
	var same := true
	for key: int in range(0, 128):
		# Whole keys: the formula as it was, with the note cut to a whole number.
		same = same and absf(value.call(float(key)) - (0.5 + clampf((int(float(key)) - 60) / 127.0, -1.0, 1.0) * 0.5)) < 1e-6
	check("keyboard tracking: whole keys as before", same)
	check("keyboard tracking: the fraction counts", absf(value.call(63.863) - (0.5 + 3.863 / 254.0)) < 1e-6, str(value.call(63.863)))

func test_completion() -> void:
	var edit := CodeEdit.new()
	edit.text = "tuning "
	var at: Dictionary = ContextScript.new().analyze(edit, 0, 7)
	check("completion offers the tunings", at["place"] == "word" and Array(at["words"]) == Array(CueTuning.NAMES), str(at))
	edit.free()

func loudness_of(source: String) -> float:
	var result: Dictionary = MixCheckScript.run(source, catalog, {"sample_rate": RATE, "bars": 1, "max_bars": 1, "cost": false})
	if not result["ok"] or (result["states"] as Array).is_empty():
		check("the mix check runs", false, str(result["diagnostics"]))
		return 0.0
	return result["states"][0]["lufs"]

func test_loop_and_mix_check() -> void:
	var tuned := "tuning just C\n" + BODY
	for source: Array in [[BODY, 64.0, "cue loop without tuning"], [tuned, just_e(), "cue loop with tuning just"]]:
		var looped: Dictionary = RendererScript.render_loop(source[0], {"bars": 1, "sample_rate": RATE, "stems": true}, catalog)
		if not looped["ok"]:
			check(source[2], false, str(looped["diagnostics"]))
			continue
		check_pitch(source[2], looped["frames"], source[1], 0.3, 1.9)
		check_pitch(source[2] + ", stem", looped["stems"]["sine"], source[1], 0.3, 1.9)
	# One step to the octave puts key 64 four octaves up, where the K weighting hears it louder.
	var plain := loudness_of(BODY)
	var high := loudness_of("tuning equal 1\n" + BODY)
	check("the mix check hears the tuning", high - plain > 1.5, "%.2f and %.2f LUFS" % [plain, high])

# --- the player -----------------------------------------------------------------------------

# Sends with the audio thread held, then mixes the player's own playback here.
func played(send: Callable) -> Array:
	AudioServer.lock()
	player.restart_stream()
	var playback: SynthAudioStreamPlayback = player.get_stream_playback()
	var context: SynthNoteContext = send.call(playback)
	var frames := playback.render_offline(RATE * 2)
	var note := -1.0 if context == null else context.note
	AudioServer.unlock()
	return [frames, note]

# On a live player, where the note of a drum must reach the synth as it was sent.
func test_live_drums(drum_sounds: Dictionary) -> void:
	for sound: String in drum_sounds:
		player.configuration = drum_sounds[sound]
		player.tuning = SynthTuning.equal(5)
		var out := played(func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
			return player.schedule_note(62, 0.8, 0, -1))
		check("live player, untuned: " + sound, out[1] == 62.0, str(out[1]))
		var queued := played(func(p: SynthAudioStreamPlayback) -> SynthNoteContext:
			return p.queue_note(drum_sounds[sound], 62, 0.8))
		check("queue_note, untuned: " + sound, queued[1] == 62.0, str(queued[1]))
	player.tuning = null
	player.configuration = sine

# A context of queue_note() has no player: note_on() on it is tuned all the same.
func test_queued_context() -> void:
	player.tuning = SynthTuning.just()
	for method: String in ["note_on", "note_on_deferred"]:
		var out := played(func(p: SynthAudioStreamPlayback) -> SynthNoteContext:
			var context := p.queue_note(player.configuration, 60, 0.8)
			p.render_offline(64)
			context.call(method, 64, 0.8)
			return context)
		check("queue_note context: " + method, absf(float(out[1]) - just_e()) < 0.0001, str(out[1]))
	player.tuning = null

func test_player_paths() -> void:
	var drum := SynthDrumConfiguration.new()
	var piece := SynthDrumKitPiece.new()
	piece.configuration = drum
	piece.key = 62
	var kit := SynthDrumKitConfiguration.new()
	kit.pieces = [piece] as Array[SynthDrumKitPiece]
	var layer := SynthLayer.new()
	layer.configuration = drum
	var layers := SynthLayeredConfiguration.new()
	layers.layers = [layer] as Array[SynthLayer]
	test_live_drums({"drum": drum, "kit": kit, "layers of drums": layers})
	test_queued_context()
	var config := player.configuration
	var paths := {
		"schedule_note": func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
			return player.schedule_note(64, 0.8, 0, -1),
		"play_note_on_context": func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
			var context := player.get_context()
			player.play_note_on_context(context, 64, 0.8)
			return context,
		"context.note_on": func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
			var context := player.get_context()
			context.note_on(64, 0.8)
			return context,
		"note_on_deferred": func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
			var context := player.get_context()
			context.note_on_deferred(64, 0.8)
			return context,
		"queue_note": func(p: SynthAudioStreamPlayback) -> SynthNoteContext:
			return p.queue_note(config, 64, 0.8),
		"queue_note_at": func(p: SynthAudioStreamPlayback) -> SynthNoteContext:
			return p.queue_note_at(config, 64, 0.8, 0),
	}
	player.tuning = SynthTuning.just()
	for path: String in paths:
		var out := played(paths[path])
		# Once: twice would be tune(just_e()), 13 cents lower again.
		check(path + ": tuned once", absf(float(out[1]) - just_e()) < 0.0001, "note %f, not %f" % [out[1], just_e()])
		check_pitch(path + ": measured", out[0], just_e(), 0.3, 1.9)
	player.tuning = null
	for path: String in paths:
		var out := played(paths[path])
		check(path + ": no tuning, no change", out[1] == 64.0, str(out[1]))
	var quarter := played(func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
		return player.schedule_note(64.5, 0.8, 0, -1))
	check("schedule_note takes a fraction", quarter[1] == 64.5, str(quarter[1]))
	player.tuning = SynthTuning.equal(5)
	var silent := played(func(_p: SynthAudioStreamPlayback) -> SynthNoteContext:
		return player.schedule_note(0, 0.8, 0, -1))
	check("a tuned key never turns negative", silent[1] == 0.0, str(silent[1]))

# --- cues -----------------------------------------------------------------------------------

const BODY := "tempo 60\nstate a:\n  note(\"64\").s(\"sine\")\n"

func errors_of(source: String) -> Array:
	var parsed := CueParser.parse(source)
	var found: Array = parsed["diagnostics"]
	if parsed["ok"]:
		found = CueValidator.validate(parsed["ast"], catalog.validator_catalog())
	return found.filter(func(d: Dictionary) -> bool: return d["severity"] == "error").map(
			func(d: Dictionary) -> String: return "%s %d:%d %s" % [d["code"], d["line"], d["col"], d["message"]])

func compiled_of(source: String) -> SynthTuning:
	var parsed := CueParser.parse(source)
	if not parsed["ok"]:
		return null
	return CueLib.compile(parsed["ast"], 0)["tuning"]

func test_cue_language() -> void:
	var grammar := GbnfScript.load_grammar(FileAccess.get_file_as_string("res://addons/godot_synth/cue/cue.gbnf"))
	for line: String in ["tuning just", "tuning just C // pure", "tuning pythagorean D", "tuning meantone Bb",
			"tuning werckmeister F#", "tuning equal 19", "tuning equal 31 A", "tuning \"%s\"" % FILE_TUNING, "tuning \"%s\"" % SCL_TUNING]:
		var source := line + "\n" + BODY
		var errors := errors_of(source)
		check("cue accepts " + line, errors.is_empty() and compiled_of(source) != null and grammar.accepts(source), str(errors))
	for bad: Array in [["tuning pure", "E_TUNING"], ["tuning equal", "E_TUNING"], ["tuning equal 0", "E_TUNING"],
			["tuning equal 2000", "E_TUNING"], ["tuning just H", "E_TUNING"], ["tuning just 5", "E_TUNING"],
			["tuning \"res://no/such.tres\"", "E_TUNING"], ["tuning \"res://no/such.scl\"", "E_TUNING"],
			["tuning \"just\"", "E_TUNING"], ["tuning \"%s\"" % SINE_PATH, "E_TUNING"],
			["tuning just\ntuning just", "E_DUPLICATE"], ["tuning", "E_SYNTAX"], ["tuning just C D", "E_SYNTAX"]]:
		var errors := errors_of(bad[0] + "\n" + BODY)
		check("cue refuses " + bad[0], not errors.is_empty() and String(errors[0]).begins_with(bad[1]), str(errors))
	var keyed := compiled_of("key Eb4:minor\ntuning just\n" + BODY)
	check("root from the key", keyed != null and keyed.root_note == 63, "" if keyed == null else str(keyed.root_note))
	check("root C without a key", compiled_of("tuning just\n" + BODY).root_note == 60)
	check("written root wins", compiled_of("key D:minor\ntuning just A\n" + BODY).root_note == 69)
	check("a let may be called tuning", errors_of("let tuning = note(\"60\")\nstate a:\n  tuning.s(\"sine\")\n").is_empty())
	var spans: Array = HighlighterScript.new().scan("tuning just C")
	check("highlighted", not spans.is_empty() and spans[0][1] == "keyword", str(spans))

func render_cue(source: String) -> PackedVector2Array:
	var result := RendererScript.render(source, {"duration_cycles": 1, "sample_rate": RATE, "tail_sec": 0.0, "events": []}, catalog)
	if not result["ok"]:
		check("cue renders", false, str(result["diagnostics"]))
		return PackedVector2Array()
	return result["frames"]

func test_cue_render() -> void:
	check_pitch("cue render without tuning", render_cue(BODY), 64.0, 0.3, 1.9)
	check_pitch("cue render with tuning just", render_cue("tuning just C\n" + BODY), just_e(), 0.3, 1.9)
	check_pitch("cue render: a drum is untouched", render_cue("tuning just C\n" + BODY.replace("sine", "drum")), 64.0, 0.3, 1.9)

func note_of_deck(cue_player: CuePlayer, instrument: String = "sine") -> float:
	var deck_player: AudioSynthPlayer = cue_player.players["a/" + instrument]
	return 64.0 if deck_player.tuning == null else deck_player.tuning.tune(64)

func test_cue_player() -> void:
	var cue_player: CuePlayer = PlayerScript.new()
	cue_player.catalog = catalog
	root.add_child(cue_player)
	var source := "tuning just C\ntempo 60\nstate a:\n  stack(note(\"64\").s(\"sine\"), note(\"64\").s(\"drum\"))\n"
	var loaded := cue_player.load_source(source)
	check("cue loads", cue_player.is_loaded(), str(loaded))
	check("live: the cue's tuning, as offline", absf(note_of_deck(cue_player) - just_e()) < 0.0001, str(note_of_deck(cue_player)))
	check("live: drums untuned", cue_player.players["a/drum"].tuning == null)
	cue_player.tuning_amount = 0.5
	check("tuning_amount", absf(note_of_deck(cue_player) - (64.0 + (just_e() - 64.0) * 0.5)) < 0.0001, str(note_of_deck(cue_player)))
	var override := SynthTuning.equal(19)
	cue_player.tuning = override
	check("a new tuning takes the amount",
			absf(note_of_deck(cue_player) - (64.0 + (SynthTuning.equal(19).tune(64) - 64.0) * 0.5)) < 0.0001, str(note_of_deck(cue_player)))
	cue_player.load_source(source)
	check("a loaded cue takes the amount",
			absf(note_of_deck(cue_player) - (64.0 + (SynthTuning.equal(19).tune(64) - 64.0) * 0.5)) < 0.0001, str(note_of_deck(cue_player)))
	cue_player.tuning = null
	cue_player.load_source(source)
	check("a loaded cue's own tuning takes the amount",
			absf(note_of_deck(cue_player) - (64.0 + (just_e() - 64.0) * 0.5)) < 0.0001, str(note_of_deck(cue_player)))
	cue_player.tuning_amount = 1.0
	cue_player.tuning = override
	check("override", is_equal_approx(note_of_deck(cue_player), override.tune(64)))
	override.amount = 0.0
	check("an edit of the override arrives", note_of_deck(cue_player) == 64.0, str(note_of_deck(cue_player)))
	cue_player.tuning = null
	check("back to the cue's own", absf(note_of_deck(cue_player) - just_e()) < 0.0001)
	# The notes the cue sends are tuned once.
	cue_player.play()
	cue_player._pump(1.0)
	var sent: SynthNoteContext = cue_player._sink.last_contexts.get("a/sine")
	check("a note was sent", sent != null)
	if sent != null:
		var live: AudioSynthPlayer = cue_player.players["a/sine"]
		AudioServer.lock()
		live.get_stream_playback().render_offline(RATE)
		var note := sent.note
		AudioServer.unlock()
		check("sent note tuned once", absf(note - just_e()) < 0.0001, str(note))
	var fired := cue_player.play_quantized("sine", 64, "now")
	check("play_quantized follows", bool(fired["scheduled"]) and fired["note"] == 64 and note_of_one_shot(cue_player, "sine") != null)
	cue_player.play_quantized("drum", 64, "now")
	check("play_quantized drums untuned", note_of_one_shot(cue_player, "drum") == null)
	var next := CueFile.new()
	next.source = source.replace("tuning just C", "tuning equal 19")
	var old: AudioSynthPlayer = cue_player.players["a/sine"]
	cue_player.change_cue(next)
	check("change_cue: the old cue keeps its tuning", absf(old.tuning.tune(64) - just_e()) < 0.0001)
	cue_player.stop()
	cue_player.load_source(source)
	cue_player.reload_source(source.replace("tuning just C", "tuning equal 19"))
	check("reload takes the new tuning", is_equal_approx(note_of_deck(cue_player), SynthTuning.equal(19).tune(64)), str(note_of_deck(cue_player)))
	cue_player.queue_free()
	test_no_cue()

# play_quantized() with no cue loaded follows the tuning as it changes.
func test_no_cue() -> void:
	var cue_player: CuePlayer = PlayerScript.new()
	cue_player.catalog = catalog
	root.add_child(cue_player)
	var sounds_at := func() -> float:
		cue_player.play_quantized("sine", 64, "now")
		var tuning := note_of_one_shot(cue_player, "sine")
		return 64.0 if tuning == null else tuning.tune(64)
	cue_player.tuning = SynthTuning.just()
	check("no cue: the tuning", absf(sounds_at.call() - just_e()) < 0.0001)
	cue_player.tuning = SynthTuning.equal(19)
	var other: float = sounds_at.call()
	check("no cue: another tuning", is_equal_approx(other, SynthTuning.equal(19).tune(64)), str(other))
	cue_player.tuning_amount = 0.0
	check("no cue: the amount", note_of_one_shot(cue_player, "sine").tune(64) == 64.0 and sounds_at.call() == 64.0)
	cue_player.tuning_amount = 1.0
	cue_player.tuning = null
	check("no cue: tuning removed", sounds_at.call() == 64.0 and note_of_one_shot(cue_player, "sine") == null)
	cue_player.queue_free()

func note_of_one_shot(cue_player: CuePlayer, instrument: String) -> SynthTuning:
	return cue_player._one_shots.players[instrument].tuning

func test_export_scan() -> void:
	var script: GDScript = load(ExportScript)
	if script == null or not script.can_instantiate():
		print("SKIP export scan: the editor's classes are not there")
		return
	var cue_path := "res://test_tuning_tmp.cue"
	FileAccess.open(cue_path, FileAccess.WRITE).store_string("tempo 60\ntuning \"%s\"\n" % SINE_PATH)
	var found := {}
	script._tuning_files("res://", found)
	DirAccess.remove_absolute(cue_path)
	check("the export finds the file a cue names", found.has(SINE_PATH), str(found.keys()))
