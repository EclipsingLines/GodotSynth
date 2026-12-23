extends SceneTree
# BabbleVoice: the rule table (many scripts, BBCode, random text), characters,
# note and signal timing on the audio clock, vowels and level in rendered audio,
# stop and replace, scene pause, a 10,000 character line, and freeing.
# Most checks hold AudioServer.lock() and mix the players' playbacks themselves
# with render_offline(), so they are exact and do not depend on timing.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_babble_voice.gd

const TextScript = preload("res://addons/godot_synth/babble/babble_text.gd")
const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const DEMO := "res://addons/godot_synth/babble/demo/babble_demo.tscn"
const STEP := 441 # frames mixed between two calls of the voice's _process
const LINE := "Hello there! Are you ready? Take the lantern, the cave is very dark. So... shhh, stay close!\nZoo moo see saw."

var failures: Array[String] = []
var voice: BabbleVoice
var rate := 44100.0
var heard: Array[Dictionary] = [] # syllable signals: index, from, to, at (frame mixed)
var queued: Dictionary = {} # index -> the voice's record of the queued note
var finished_count := 0
var frames := 0
var stage := 0
var wait_frames := 0
var mark := 0
var mark_frames := 0
var clock := 0.0
var label: RichTextLabel


func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)


func finish() -> bool:
	paused = false
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
	return true


func syllables_of(text: String, bbcode := false) -> Array:
	return TextScript.parse(text, bbcode).map(func(s: Dictionary) -> String: return text.substr(s.from, s.to - s.from))


func vowels_of(text: String) -> Array:
	return TextScript.parse(text).map(func(s: Dictionary) -> int: return int(s.vowel))


# Every syllable is well formed and in order. Returns what is wrong, or "".
func broken(text: String, bbcode: bool) -> String:
	var last_to := 0
	var last_shown := 0
	for s: Dictionary in TextScript.parse(text, bbcode):
		if s.from < last_to or s.to <= s.from or s.to > text.length():
			return "range %d..%d" % [s.from, s.to]
		if s.shown <= last_shown or s.shown > text.length():
			return "shown %d after %d" % [s.shown, last_shown]
		if s.vowel < 0.0 or s.vowel > 4.0 or s.pause < 0.0 or s.length < 1.0 or s.length > 2.0:
			return "vowel %f pause %f length %f" % [s.vowel, s.pause, s.length]
		last_to = s.to
		last_shown = s.shown
	return ""


func check_rules() -> void:
	check("latin syllables", syllables_of("Hello there, ready?") == ["He", "llo", "the", "re", "rea", "dy"], str(syllables_of("Hello there, ready?")))
	check("closing consonants join the word's last syllable", syllables_of("cats and dogs") == ["cats", "and", "dogs"], str(syllables_of("cats and dogs")))
	check("five vowels", vowels_of("ma me mi mo mu") == [0, 1, 2, 3, 4], str(vowels_of("ma me mi mo mu")))
	check("accented letters count as their base letter", vowels_of("má mé mï mô mü") == [0, 1, 2, 3, 4], str(vowels_of("má mé mï mô mü")))
	check("no vowel still sounds", syllables_of("hmm brr TV") == ["hmm", "brr", "TV"], str(syllables_of("hmm brr TV")))
	check("y before a vowel opens a syllable", syllables_of("you my") == ["you", "my"], str(syllables_of("you my")))
	check("digits one by one", syllables_of("42 7") == ["4", "2", "7"], str(syllables_of("42 7")))
	check("a decimal point is no full stop", TextScript.parse("3.5")[0].pause == TextScript.PAUSE_SPACE, str(TextScript.parse("3.5")[0]))
	var onsets: Array = TextScript.parse("ma ta sa a ße").map(func(s: Dictionary) -> int: return s.onset)
	check("onsets", onsets == [TextScript.Onset.SOFT, TextScript.Onset.HARD, TextScript.Onset.NOISY, TextScript.Onset.PLAIN, TextScript.Onset.NOISY], str(onsets))
	var scripts := {
		"German": "Straße über Öl", "French": "ça où été", "Cyrillic": "Привет, мир!", "Greek": "Καλημέρα κόσμε",
		"Chinese": "你好，世界。", "Japanese": "こんにちは、せかい", "Korean": "안녕하세요", "Arabic": "مرحبا بالعالم",
		"Hebrew": "שלום עולם", "Thai": "สวัสดี", "Hindi": "नमस्ते दुनिया", "emoji": "😀😀👍🏽👨‍👩‍👧",
		"symbols": "@#$% &*+=", "digits": "1234567890", "full width": "ＡＢＣ１２３", "Arabic digits": "١٢٣",
	}
	for name: String in scripts:
		var count := TextScript.parse(scripts[name]).size()
		check(name + " makes sounds", count >= 3 and broken(scripts[name], false) == "", "%d syllables %s" % [count, broken(scripts[name], false)])
	check("an emoji family is one syllable per person", TextScript.parse("👨‍👩‍👧").size() == 3, str(syllables_of("👨‍👩‍👧")))
	for text: String in ["", "   ", "...", "?!\n\n", "—, —", "\u200b\ufe0f"]:
		check("only pauses: " + var_to_str(text), TextScript.parse(text).is_empty(), str(syllables_of(text)))

	var rng := RandomNumberGenerator.new()
	rng.seed = 1234
	var pool := " \n\t.,!?…-[]/=abcdefghijklmnopqrstuvwxyzAEIOUyß0123456789éü'\""
	var blocks := [0x20, 0x300, 0x370, 0x400, 0x5d0, 0x600, 0x3000, 0x4e00, 0xac00, 0x1f300, 0xfe00, 0x2000]
	var wrong := ""
	var silent := ""
	for round in 600:
		var text := ""
		for i in rng.randi_range(0, 60):
			if rng.randf() < 0.7:
				text += pool[rng.randi_range(0, pool.length() - 1)]
			elif rng.randf() < 0.9:
				text += String.chr(blocks[rng.randi_range(0, blocks.size() - 1)] + rng.randi_range(0, 120))
			else:
				text += ["[b]", "[/b]", "[br]", "[lb]", "[img]x", "[/img]", "[color=red]", "[", "[char=41]"].pick_random()
		for bbcode: bool in [false, true]:
			var problem := broken(text, bbcode)
			if problem != "" and wrong == "":
				wrong = "%s: %s" % [var_to_str(text), problem]
		var plain := text.replace("[", "").replace("]", "")
		if plain.contains("a") and TextScript.parse(plain).is_empty():
			silent = var_to_str(plain)
	check("600 random lines parse into ordered syllables", wrong == "", wrong)
	check("a random line with a letter is never silent", silent == "", silent)


func check_bbcode() -> void:
	var text := "[b]Hi[/b] [color=#ff0000]you[/color]"
	check("BBCode tags are skipped on request", syllables_of(text, true) == ["Hi", "you"], str(syllables_of(text, true)))
	check("and are read without it", syllables_of(text).size() > 2, str(syllables_of(text)))
	var s: Array[Dictionary] = TextScript.parse(text, true)
	check("positions match the text with its tags", s[0].from == text.find("Hi") and s[1].from == text.find("you") and s[1].to == text.find("you") + 3, "%d %d %d" % [s[0].from, s[1].from, s[1].to])
	check("an unknown tag is text", syllables_of("[no tag]", true) == ["no", "tag"], str(syllables_of("[no tag]", true)))

	# What a RichTextLabel shows after each syllable is its parsed text up to it.
	var rich := RichTextLabel.new()
	rich.bbcode_enabled = true
	root.add_child(rich)
	for source: String in ["no [i]go[/i]", "la[br]lo [lb]me[rb] [char=41]a", "go [img]res://icon.svg[/img] on", "da [url=x]be[/url] [wave amp=2]mu[/wave]",
			"ma[hr]me", "ti [ul]ta\nto[/ul] tu", "a\n[ul]\nbo\n[/ul]\nca", "[table=2][cell]ba[/cell]\n[cell]be[/cell][/table] bi", "ka [indent]ko[/indent] ku",
			"[center]po[/center] pa"]:
		rich.text = source
		var parsed := rich.get_parsed_text()
		var syllables: Array[Dictionary] = TextScript.parse(source, true)
		TextScript.place_in_label(syllables, source, parsed)
		var wrong := ""
		for syllable: Dictionary in syllables:
			# The label's count leaves out the tabs it adds for lists.
			var visible_text := ""
			for c in parsed:
				if c != "\t" and visible_text.length() < syllable.shown:
					visible_text += c
			var said := source.substr(syllable.from, syllable.to - syllable.from)
			if not said.begins_with("[") and not visible_text.ends_with(said.substr(said.length() - 1)):
				wrong = "'%s' ends at '%s'" % [said, visible_text]
		var last: int = syllables[-1].shown
		check("label positions: " + var_to_str(source), wrong == "" and last <= rich.get_total_character_count(), "%s last %d of %d" % [wrong, last, rich.get_total_character_count()])
	rich.free()


func check_characters() -> void:
	var names := BabbleCharacter.PRESET_NAMES
	check("five ready characters", names.size() == 5, str(names))
	var apart := ""
	for a in names.size():
		for b in range(a + 1, names.size()):
			var x := BabbleCharacter.preset(names[a])
			var y := BabbleCharacter.preset(names[b])
			if absf(x.base_pitch - y.base_pitch) < 4.0 and x.tone == y.tone and absf(x.speed - y.speed) < 1.5:
				apart = "%s and %s" % [names[a], names[b]]
	check("ready characters differ in pitch, tone or speed", apart == "", apart)
	var ada := BabbleCharacter.from_name("Ada")
	var again := BabbleCharacter.from_name("Ada")
	var bert := BabbleCharacter.from_name("Bert")
	check("a name always gives the same voice", ada.base_pitch == again.base_pitch and ada.speed == again.speed and ada.voice_seed == again.voice_seed, str(ada.base_pitch))
	check("another name gives another", ada.base_pitch != bert.base_pitch and ada.voice_seed != bert.voice_seed, "%f %f" % [ada.base_pitch, bert.base_pitch])


func _on_syllable(index: int, from: int, to: int) -> void:
	heard.append({"index": index, "from": from, "to": to, "at": voice._players[voice._current].get_mixed_frames()})


func new_voice() -> BabbleVoice:
	var v := BabbleVoice.new()
	root.add_child(v)
	v.syllable.connect(_on_syllable)
	v.finished.connect(func() -> void: finished_count += 1)
	return v


func reset_records() -> void:
	heard.clear()
	queued.clear()
	finished_count = 0


# One turn of the voice and STEP frames of its players, mixed and summed with
# their volume. Call with the AudioServer locked.
func turn(out: PackedVector2Array, keep: bool = true) -> void:
	voice._process(0.0)
	for q: Dictionary in voice._queued:
		queued[q.index] = q.duplicate()
	var sum := PackedVector2Array()
	sum.resize(STEP)
	for player: Node in voice._players:
		var mixed: PackedVector2Array = player.get_stream_playback().render_offline(STEP)
		var gain := db_to_linear(player.volume_db)
		for i in STEP:
			sum[i] += mixed[i] * gain
	if keep:
		out.append_array(sum)


# Speaks text to its end (or for `seconds`) and returns what was mixed. Frames
# of `queued` count from the start of the returned audio.
func speak(text: String, character: BabbleCharacter, seconds: float = 120.0, speed: float = 1.0) -> PackedVector2Array:
	reset_records()
	voice.character = character
	voice.speed_scale = speed
	var out := PackedVector2Array()
	AudioServer.lock()
	voice.stop()
	voice.say(text)
	voice._process(0.0)
	var player: Node = voice._players[voice._current]
	var start: int = player.get_mixed_frames()
	for q: Dictionary in voice._queued:
		queued[q.index] = q.duplicate()
	while voice.is_speaking() and out.size() < int(seconds * rate):
		turn(out)
	for q: Dictionary in queued.values():
		q.on -= start
		q.off -= start
	for h: Dictionary in heard:
		h.at -= start
	AudioServer.unlock()
	return out


func largest_step(samples: PackedVector2Array, from: int = 1, to: int = -1) -> float:
	var step := 0.0
	for i in range(maxi(from, 1), samples.size() if to < 0 else mini(to, samples.size())):
		step = maxf(step, absf(samples[i].x - samples[i - 1].x))
	return step


func peak(samples: PackedVector2Array, from: int, to: int) -> float:
	var top := 0.0
	for i in range(maxi(from, 0), mini(to, samples.size())):
		top = maxf(top, absf(samples[i].x))
	return top


func check_timing() -> void:
	var character := BabbleCharacter.adult()
	var audio := speak("ba ba, ba. ba\nba ba", character)
	check("the line ends", finished_count == 1 and not voice.is_speaking(), "%d finished" % finished_count)
	check("a signal per syllable, in order", heard.map(func(h: Dictionary) -> int: return h.index) == range(6) and queued.size() == 6, str(heard.size()))
	check("signal ranges", heard[1].from == 3 and heard[1].to == 5, str(heard[1]))
	check("silence before the first note", peak(audio, 0, queued[0].on) == 0.0 and queued[0].on >= int(0.05 * rate), "on %d" % queued[0].on)
	check("sound from the first note's frame", peak(audio, queued[0].on, queued[0].on + 441) > 0.01, "%f" % peak(audio, queued[0].on, queued[0].on + 441))
	var late := []
	for h: Dictionary in heard:
		var on: int = queued[h.index].on
		if h.at < on or h.at > on + STEP:
			late.append([h.index, h.at - on])
	check("each signal comes when its frame is mixed (no latency)", late.is_empty(), str(late))
	var gaps := []
	for i in 5:
		gaps.append(queued[i + 1].on - queued[i].off)
	check("pauses grow from space to comma to full stop to line end", gaps[0] < gaps[1] and gaps[1] < gaps[2] and gaps[2] < gaps[3] and gaps[4] == gaps[0], str(gaps))
	var length: int = queued[0].off - queued[0].on
	var expected := roundi((1.0 / character.speed - maxf(0.18 / character.speed, 0.028)) * rate)
	check("syllable length follows the speed", absi(length - expected) <= 2, "%d, expected %d" % [length, expected])
	check("quiet between syllables", peak(audio, queued[2].off + int(0.06 * rate), queued[3].on) < 0.001, "%f" % peak(audio, queued[2].off + int(0.06 * rate), queued[3].on))

	# The same line with 100 ms output latency: the signals come that much later.
	reset_records()
	AudioServer.lock()
	voice.say("ba ba ba")
	voice._latency = 0.1
	var out := PackedVector2Array()
	while voice.is_speaking():
		turn(out, false)
	AudioServer.unlock()
	var lags := []
	for h: Dictionary in heard:
		# time_since_last_mix, at most the latency, brings it forward again.
		lags.append(h.at - queued[h.index].on)
	check("output latency delays the signals", heard.size() == 3 and lags.all(func(l: int) -> bool: return l >= 0 and l <= int(0.1 * rate) + STEP) and lags.max() > 0, str(lags))


func check_determinism_and_shapes() -> void:
	var text := "Who goes there? Stop! I mean it."
	var one := speak(text, BabbleCharacter.critter())
	var first := queued.duplicate(true)
	var two := speak(text, BabbleCharacter.critter())
	var same := first.size() == queued.size()
	for i: int in first:
		same = same and first[i].note == queued[i].note and first[i].on == queued[i].on and first[i].off == queued[i].off
	check("same character and text, same notes and frames", same and first.size() > 6, "%d notes" % first.size())
	check("and the same length of audio", one.size() == two.size(), "%d %d" % [one.size(), two.size()])
	var seeded := BabbleCharacter.adult()
	speak(text, seeded)
	var a := queued.duplicate(true)
	seeded.voice_seed = 99
	speak(text, seeded)
	check("another seed, another melody", a[0].note != queued[0].note or a[1].note != queued[1].note or a[2].note != queued[2].note, str(queued[0].note.note))

	var flat := BabbleCharacter.adult()
	flat.pitch_variation = 0.0
	var tail := func(line: String) -> Array:
		speak(line, flat)
		var out := []
		for i in queued.size():
			out.append(queued[i].note.note + queued[i].note.controls.pitch)
		return out
	var plain: Array = tail.call("ba ba ba ba")
	var stop: Array = tail.call("ba ba ba ba.")
	var plain_velocity: float = 0.0
	var asked: Array = tail.call("ba ba ba ba?")
	check("a question rises at the end", asked[3] - plain[3] >= 4.0 and asked[2] > plain[2] and asked[0] == plain[0], str(asked))
	check("a full stop falls", stop[3] < plain[3], str(stop))
	tail.call("ba ba ba ba")
	plain_velocity = queued[3].note.velocity
	var shout: Array = tail.call("ba ba ba ba!")
	check("an exclamation lifts the end", shout[3] > shout[2] and shout[2] > shout[1] and shout[1] > plain[1], str(shout))
	check("and is stronger", queued[3].note.velocity > plain_velocity * 1.2, "%f %f" % [queued[3].note.velocity, plain_velocity])
	var two_sentences: Array = tail.call("ba ba? ba ba")
	check("a question shapes its own sentence only", two_sentences[1] > plain[1] and two_sentences[2] == plain[2] and two_sentences[3] == plain[3], str(two_sentences))


# Level of one frequency in [from, to), by Goertzel with a Hann window.
func level_at(samples: PackedVector2Array, from: int, to: int, frequency: float) -> float:
	var c := 2.0 * cos(TAU * frequency / rate)
	var s1 := 0.0
	var s2 := 0.0
	var n := to - from
	for i in n:
		var s0: float = samples[from + i].x * (0.5 - 0.5 * cos(TAU * i / n)) + c * s1 - s2
		s2 = s1
		s1 = s0
	return sqrt(maxf(s1 * s1 + s2 * s2 - c * s1 * s2, 0.0)) / n


func check_vowels() -> void:
	# A low flat square has harmonics every 55 Hz or so, enough to see formants.
	var probe := BabbleCharacter.robot()
	probe.base_pitch = 33.0
	probe.speed = 4.0
	probe.brightness = 1.0
	var formants := [[800.0, 1150.0], [350.0, 2000.0], [270.0, 2140.0], [450.0, 800.0], [325.0, 700.0]]
	var text := "ba be bi bo bu bu bi ba bo be ba bu be bo bi ba ba bo bo be"
	var audio := speak(text + " " + text, probe)
	var expected := vowels_of(text + " " + text)
	var wrong := []
	for i in expected.size():
		var from: int = queued[i].on + int(0.03 * rate)
		var to: int = queued[i].off
		var f0 := 440.0 * pow(2.0, (queued[i].note.note + queued[i].note.controls.pitch - 69.0) / 12.0)
		var scores := []
		for vowel: Array in formants:
			var score := 0.0
			for formant: float in vowel:
				# The strongest odd harmonic near the formant, the square's 1/n taken out.
				var n := int(formant / f0)
				var best := 0.0
				for h in [n - 1, n, n + 1, n + 2]:
					if h % 2 == 1 and absf(h * f0 - formant) <= f0 * 1.05:
						best = maxf(best, level_at(audio, from, to, h * f0) * h)
				score += linear_to_db(maxf(best, 1.0e-9))
			scores.append(score)
		var got := scores.find(scores.max())
		if got != expected[i]:
			wrong.append([i, expected[i], got])
	check("each syllable has the formants of its own vowel", wrong.is_empty() and expected.size() == 40, "%d syllables, wrong (index, wanted, got): %s" % [expected.size(), str(wrong)])


# Speaks LINE and checks level, clipping and clicks.
func check_level(label_text: String, character: BabbleCharacter, speed: float) -> void:
	var audio := speak(LINE, character, 120.0, speed)
	var player: Node = voice._players[voice._current]
	var total: Dictionary = Analysis.analyze(audio, int(rate), []).total
	check(label_text + " level", total.lufs > -20.0 and total.lufs < -15.0 and total.peak_dbfs < -1.0,
			"%.1f LUFS, peak %.1f dBFS" % [total.lufs, total.peak_dbfs])
	check(label_text + " no clipped or bad samples", player.get_clipped_sample_count() == 0 and player.get_non_finite_sample_count() == 0 and player.get_late_event_count() == 0,
			"%d clipped, %d bad, %d late" % [player.get_clipped_sample_count(), player.get_non_finite_sample_count(), player.get_late_event_count()])
	# A click is a step at a note's start or end that is larger than the steps
	# inside the notes themselves.
	var inside := 0.0
	var edges := 0.0
	var edge := int(0.004 * rate)
	for q: Dictionary in queued.values():
		inside = maxf(inside, largest_step(audio, q.on + 2 * edge, q.off - edge))
		edges = maxf(edges, maxf(largest_step(audio, q.on - edge, q.on + edge), largest_step(audio, q.off - edge, q.off + 2 * edge)))
	check(label_text + " no clicks between syllables", edges <= inside and largest_step(audio) < 0.2 and queued.size() >= 30,
			"largest step %.3f at edges, %.3f inside, %d syllables" % [edges, inside, queued.size()])


func check_stop_and_replace() -> void:
	var character := BabbleCharacter.adult()
	reset_records()
	voice.character = character
	voice.speed_scale = 1.0
	var out := PackedVector2Array()
	AudioServer.lock()
	voice.say("la la la la la la la la la la la la")
	voice._process(0.0)
	while heard.size() < 3:
		turn(out)
	for i in 4:
		turn(out) # in the middle of the third syllable
	var at := out.size()
	var before := largest_step(out)
	voice.stop()
	check("stop ends speaking at once", not voice.is_speaking(), "")
	for i in 60:
		turn(out)
	check("stop fades to silence", peak(out, at, at + 441) > 0.0 and peak(out, at + int(0.04 * rate), out.size()) == 0.0,
			"then %f" % peak(out, at + int(0.04 * rate), out.size()))
	check("stop without a click", largest_step(out, at - 1) <= before, "%.3f, %.3f while speaking" % [largest_step(out, at - 1), before])
	check("no signals after stop, finished not emitted", heard.size() == 3 and finished_count == 0, "%d, %d" % [heard.size(), finished_count])

	reset_records()
	voice.say("no no no no no no no no no no")
	voice._process(0.0)
	while heard.size() < 2:
		turn(out)
	for i in 3:
		turn(out)
	at = out.size()
	voice.say("yes yes yes")
	heard.clear()
	queued.clear()
	while voice.is_speaking():
		turn(out)
	check("a new line replaces the old one", heard.map(func(h: Dictionary) -> int: return h.index) == [0, 1, 2] and heard[-1].to == 11 and finished_count == 1, str(heard.map(func(h: Dictionary) -> int: return h.index)))
	check("replacing does not click", largest_step(out, at - 1) < 0.2 and peak(out, at, out.size()) > 0.05, "%.3f" % largest_step(out, at - 1))

	# Several lines at once, before and between turns: only the last is heard.
	reset_records()
	voice.say("one one one")
	voice.say("two two two")
	voice._process(0.0)
	voice.say("three three")
	turn(out)
	voice.say("four")
	voice.say("bo bo")
	heard.clear()
	while voice.is_speaking():
		turn(out)
	check("of lines said in a row the last is spoken", heard.size() == 2 and finished_count == 1, "%d signals" % heard.size())
	var rest := out.size()
	for i in 20:
		turn(out)
	check("and nothing of the others is left", peak(out, rest + int(0.05 * rate), out.size()) < 1.0e-4, "%f" % peak(out, rest + int(0.05 * rate), out.size()))

	# A handler that stops or replaces the line.
	reset_records()
	var replace := func(index: int, _from: int, _to: int) -> void:
		if index == 1:
			voice.say("zu")
	voice.syllable.connect(replace)
	voice.say("ka ka ka ka")
	while voice.is_speaking():
		turn(out, false)
	voice.syllable.disconnect(replace)
	check("say() from a syllable handler", heard.map(func(h: Dictionary) -> int: return h.index) == [0, 1, 0] and finished_count == 1, str(heard.map(func(h: Dictionary) -> int: return h.index)))
	AudioServer.unlock()


func check_long_line() -> void:
	var words := ["lantern", "cave", "dark", "you", "go", "Привет", "你好", "42", "...", "[b]", "really?"]
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var text := ""
	while text.length() < 10000:
		text += words[rng.randi_range(0, words.size() - 1)] + " "
	var total := TextScript.parse(text).size()
	reset_records()
	voice.character = BabbleCharacter.critter()
	voice.speed_scale = 4.0
	var memory := Performance.get_monitor(Performance.MEMORY_STATIC)
	var most_queued := 0
	var fewest_slots := 1 << 20
	var out := PackedVector2Array()
	AudioServer.lock()
	voice.say(text)
	var turns := 0
	while voice.is_speaking() and turns < 100000:
		turn(out, false)
		turns += 1
		most_queued = maxi(most_queued, voice._queued.size())
		fewest_slots = mini(fewest_slots, voice._players[voice._current].get_free_event_slots())
		queued.clear()
	var late: int = voice._players[voice._current].get_late_event_count()
	AudioServer.unlock()
	var grown := Performance.get_monitor(Performance.MEMORY_STATIC) - memory
	var in_order := heard.size() == total
	for i in heard.size():
		in_order = in_order and heard[i].index == i
	check("a 10,000 character line is spoken to its end", in_order and finished_count == 1 and text.length() >= 10000, "%d of %d syllables" % [heard.size(), total])
	check("with a bounded queue", most_queued <= BabbleVoice.MAX_QUEUED and fewest_slots > 700 and late == 0, "%d queued, %d free events, %d late" % [most_queued, fewest_slots, late])
	# The records of this test (a signal per syllable) are most of it.
	check("and bounded memory", grown < 8.0e6, "%.1f MB more" % (grown / 1.0e6))
	voice.speed_scale = 1.0


func check_stall() -> void:
	reset_records()
	voice.character = BabbleCharacter.adult()
	var out := PackedVector2Array()
	AudioServer.lock()
	voice.say("da da da da da da da da da da da da da da da da")
	for i in 30:
		turn(out)
	var player: Node = voice._players[voice._current]
	player.get_stream_playback().render_offline(int(2.0 * rate)) # one very long frame
	var resumed: int = player.get_mixed_frames()
	while voice.is_speaking():
		turn(out)
	AudioServer.unlock()
	var after: Array = queued.values().filter(func(q: Dictionary) -> bool: return q.on >= resumed)
	var spaced := true
	for i in range(1, after.size()):
		spaced = spaced and after[i].on - after[i - 1].on > int(0.1 * rate)
	check("after a frame longer than the window the line goes on, in time", player.get_late_event_count() == 0 and after.size() > 5 and spaced and heard.size() == 16,
			"%d late, %d queued after, %d signals" % [player.get_late_event_count(), after.size(), heard.size()])


func check_speed_and_volume() -> void:
	reset_records()
	voice.character = BabbleCharacter.adult()
	var out := PackedVector2Array()
	AudioServer.lock()
	voice.say("go go go go go go go go go go go go go go go go")
	voice._process(0.0)
	var first_window := voice._queued.size()
	voice.speed_scale = 2.0
	voice.volume_db = -6.0
	var volume: float = voice._players[voice._current].volume_db
	while voice.is_speaking():
		turn(out)
	AudioServer.unlock()
	var slow: int = queued[1].on - queued[0].on
	var fast: int = queued[15].on - queued[14].on
	check("a speed change applies to the syllables not yet queued", first_window < 8 and absi(queued[first_window - 1].on - queued[first_window - 2].on - slow) <= 2 and absi(slow - 2 * fast) <= 3,
			"%d queued at the old speed, %d then %d frames apart" % [first_window, slow, fast])
	check("a volume change applies at once", absf(volume - 12.0) < 0.01, "%f dB" % volume)
	voice.speed_scale = 1.0
	voice.volume_db = 0.0


func _initialize() -> void:
	rate = AudioServer.get_mix_rate()
	check_rules()
	check_characters()


func _process(delta: float) -> bool:
	frames += 1
	clock += delta
	if clock > 200.0:
		check("test finished in time", false, "stage %d" % stage)
		return finish()
	if wait_frames > 0:
		wait_frames -= 1
		return false
	match stage:
		0:
			if frames < 3:
				return false
			check_bbcode()
			voice = new_voice()
			check("nothing is made before the first line", voice.get_child_count(true) == 0 and not voice.is_speaking(), "")
			check_timing()
			check_determinism_and_shapes()
			check_vowels()
			stage = 1
		1:
			for name: String in BabbleCharacter.PRESET_NAMES:
				check_level(name, BabbleCharacter.preset(name), 1.0)
				check_level(name + " at top speed", BabbleCharacter.preset(name), 4.0)
			for tone in 4:
				var character := BabbleCharacter.adult()
				character.tone = tone
				check_level("tone %d" % tone, character, 1.0)
			stage = 2
		2:
			check_stop_and_replace()
			check_long_line()
			check_stall()
			check_speed_and_volume()
			stage = 3
		3:
			# From here on the audio server runs on its own.
			reset_records()
			voice.say("ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta ta")
			stage = 4
		4:
			if heard.size() < 3:
				return false
			paused = true
			# The server mixes the paused playback once more to fade it out.
			create_timer(0.2, true).timeout.connect(func() -> void: stage = 5)
			stage = -1
		5:
			mark = heard.size()
			mark_frames = voice._players[voice._current].get_mixed_frames()
			create_timer(0.6, true).timeout.connect(func() -> void: stage = 7)
			stage = 6
		7:
			check("a paused tree pauses the signals", heard.size() == mark and voice.is_speaking(), "%d, then %d" % [mark, heard.size()])
			check("and the voice's audio clock", voice._players[voice._current].get_mixed_frames() == mark_frames, "%d then %d" % [mark_frames, voice._players[voice._current].get_mixed_frames()])
			voice.say("po po po")
			reset_records()
			create_timer(0.3, true).timeout.connect(func() -> void: stage = 9)
			stage = 8
		9:
			check("a line said while paused waits", heard.is_empty() and voice.is_speaking(), str(heard.size()))
			paused = false
			stage = 10
		10:
			if voice.is_speaking():
				return false
			check("and is spoken after", heard.map(func(h: Dictionary) -> int: return h.index) == [0, 1, 2] and finished_count == 1, str(heard.size()))
			# Out of the tree and back.
			voice.say("ga ga ga ga")
			wait_frames = 5
			stage = 11
		11:
			root.remove_child(voice)
			check("leaving the tree ends the line", not voice.is_speaking(), "")
			root.add_child(voice)
			reset_records()
			voice.say("bo bo")
			stage = 12
		12:
			if voice.is_speaking():
				return false
			check("and the voice works again after", heard.size() == 2 and finished_count == 1, "%d" % heard.size())
			label = RichTextLabel.new()
			label.bbcode_enabled = true
			root.add_child(label)
			voice.say_into(label, "[b]Hi[/b] there")
			check("say_into hides the text first", label.visible_characters == 0, str(label.visible_characters))
			voice.syllable.connect(_on_reveal)
			reset_records()
			stage = 13
		13:
			if voice.is_speaking():
				return false
			voice.syllable.disconnect(_on_reveal)
			var shown := heard.map(func(h: Dictionary) -> int: return h.get("shown", -2))
			check("say_into reveals in step, then all", shown == [2, 6, 8] and label.visible_characters == -1, "%s then %d" % [str(shown), label.visible_characters])
			voice.say_into(label, "more more")
			voice.stop()
			check("stop shows the whole text", label.visible_characters == -1, str(label.visible_characters))
			voice.say_into(label, "...")
			stage = 14
		14:
			if voice.is_speaking():
				return false
			check("a line of pauses only finishes", label.visible_characters == -1, "")
			label.free()
			voice.say("fa fa fa fa fa fa")
			wait_frames = 8
			stage = 15
		15:
			voice.free()
			wait_frames = 5
			stage = 16
		16:
			check("freed while speaking", not is_instance_valid(voice), "")
			voice = new_voice()
			voice.syllable.connect(func(_i: int, _f: int, _t: int) -> void: voice.queue_free())
			voice.say("mi mi mi mi")
			stage = 17
		17:
			if is_instance_valid(voice):
				return false
			check("freed from its own signal", true, "")
			var demo: Node = load(DEMO).instantiate()
			root.add_child(demo)
			demo._say()
			check("the demo speaks", demo.voice.is_speaking() and demo.text_label.visible_characters == 0, "")
			wait_frames = 30
			stage = 18
		18:
			return finish()
	return false


func _on_reveal(_index: int, _from: int, _to: int) -> void:
	heard[-1]["shown"] = label.visible_characters
