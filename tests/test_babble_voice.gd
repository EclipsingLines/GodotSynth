extends SceneTree
# BabbleVoice: the rule table (many scripts, BBCode, random text), characters,
# note and signal timing on the audio clock, vowels and level in rendered audio,
# stop and replace, scene pause, a 10,000 character line, and freeing.
# Most checks hold AudioServer.lock() and mix the players' playbacks themselves
# with render_offline(), so they are exact and do not depend on timing.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_babble_voice.gd

const TextScript = preload("res://addons/godot_synth/babble/babble_text.gd")
const LevelScript = preload("res://addons/godot_synth/babble/babble_level.gd")
const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const PINNED := {"Ada": [45.647, 7.149, 3, 2472663695], "Bert": [68.275, 7.423, 1, 1891838434],
		"Cleo": [65.359, 7.262, 0, 2935377631]}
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
	var made: Array = TextScript.parse("ma la pa ba sa za sha cha tha fa va hmm a 4").map(func(s: Dictionary) -> String:
		return "%d%s%s" % [s.consonant, "v" if s.voiced else "u", str(s.hiss_tone)])
	var wanted := ["1v0.5", "2v0.5", "3u0.0", "3v0.0", "4u1.0", "4v1.0", "4u0.5", "4u0.5", "4u0.0", "4u0.0", "2v0.5", "4u0.0", "0v0.5", "0v0.5"]
	check("kinds of consonant", made == wanted, str(made))
	var onsets: Array = TextScript.parse("ma ta sa a ße").map(func(s: Dictionary) -> int: return s.onset)
	check("onsets", onsets == [TextScript.Onset.SOFT, TextScript.Onset.HARD, TextScript.Onset.NOISY, TextScript.Onset.PLAIN, TextScript.Onset.NOISY], str(onsets))
	var scripts := {
		"German": "Straße über Öl", "French": "ça où été", "Cyrillic": "Привет, мир!", "Greek": "Καλημέρα κόσμε",
		"Chinese": "你好，世界。", "Japanese": "こんにちは、せかい", "Korean": "안녕하세요", "Arabic": "مرحبا بالعالم",
		"Hebrew": "שלום עולם", "Thai": "สวัสดีครับ", "Hindi": "नमस्ते दुनिया", "emoji": "😀😀👍🏽👨‍👩‍👧",
		"symbols": "@#$% &*+=", "digits": "1234567890", "full width": "ＡＢＣ１２３", "Arabic digits": "١٢٣",
	}
	for name: String in scripts:
		var count := TextScript.parse(scripts[name]).size()
		check(name + " makes sounds", count >= 3 and broken(scripts[name], false) == "", "%d syllables %s" % [count, broken(scripts[name], false)])
	check_reveal()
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


# What the text shows after each syllable of a line.
func revealed(text: String) -> Array:
	return TextScript.parse(text).map(func(s: Dictionary) -> String: return text.left(s.shown))


func check_reveal() -> void:
	for entry: Array in [
		["punctuation shows with its syllable", "Hello there! Go?", ["He", "Hello", "Hello the", "Hello there!", "Hello there! Go?"]],
		["closing quotes and brackets too, opening ones later", "(\"no\"), 'go'.", ["(\"no\"),", "(\"no\"), 'go'."]],
		["French punctuation after a space", "Va ? « Si ! » ou", ["Va ?", "Va ? « Si ! »", "Va ? « Si ! » ou"]],
		["a combining mark with its letter", "cafe\u0301 au", ["ca", "cafe\u0301", "cafe\u0301 au"]],
		["a skin tone with its emoji", "👍🏽!", ["👍🏽!"]],
		["a joined family at once", "👨‍👩‍👧 a", ["👨‍👩‍👧", "👨‍👩‍👧 a"]],
		["flags whole", "🇩🇪🇫🇷", ["🇩🇪", "🇩🇪🇫🇷"]],
		["a keycap whole", "1\ufe0f\u20e3 2", ["1\ufe0f\u20e3", "1\ufe0f\u20e3 2"]],
	]:
		check(entry[0], revealed(entry[1]) == entry[2], str(revealed(entry[1])))
	for text: String in ['[otf=liga]Hello[/otf] you', '[url="a]b"]Hello[/url] you', "[hint='[x] y']Hello[/hint] you"]:
		var rich := RichTextLabel.new()
		rich.bbcode_enabled = true
		rich.text = text
		check("skipped like the label does: " + var_to_str(text), syllables_of(text, true) == ["He", "llo", "you"] and rich.get_parsed_text() == "Hello you",
				"%s, label shows '%s'" % [str(syllables_of(text, true)), rich.get_parsed_text()])
		rich.free()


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
			if not said.begins_with("[") and not visible_text.rstrip("].,!?").ends_with(said.rstrip("].,!?").right(1)):
				wrong = "'%s' ends at '%s'" % [said, visible_text]
		var last: int = syllables[-1].shown
		check("label positions: " + var_to_str(source), wrong == "" and last <= rich.get_total_character_count(), "%s last %d of %d" % [wrong, last, rich.get_total_character_count()])
	rich.free()


func check_characters() -> void:
	var names := BabbleCharacter.PRESET_NAMES
	check("nine ready characters", names.size() == 9, str(names))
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


# Engine errors and warnings while it is added.
class ErrorCounter extends Logger:
	var errors: Array[String] = []

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		errors.append(rationale if rationale != "" else code)


func check_bad_numbers() -> void:
	var line := "ma la na wa ma la"
	for bad: float in [NAN, INF, -INF]:
		var throat := BabbleCharacter.monster()
		for setting: String in ["size", "tension", "growl"]:
			throat.set(setting, bad)
		var safe := throat.sanitized()
		check("%s size, tension and growl are brought back into range" % bad,
				safe.size == 1.0 and safe.tension == 0.5 and safe.growl == 0.0, "%s %s %s" % [safe.size, safe.tension, safe.growl])
		var character := BabbleCharacter.adult()
		for setting: String in ["base_pitch", "pitch_variation", "speed", "brightness", "breathiness", "volume_db"]:
			character.set(setting, bad)
		voice.volume_db = bad
		var audio := speak(line, character, 20.0, bad)
		var player: Node = voice._players[voice._current]
		AudioServer.lock()
		voice.stop()
		var after := PackedVector2Array()
		for i in 100:
			turn(after)
		AudioServer.unlock()
		check("%s settings give a line that ends and is then silent" % bad, finished_count == 1 and heard.size() == 6
				and audio.size() < 3 * int(rate) and peak(audio, 0, audio.size()) > 0.01 and peak(after, 4410, after.size()) < 1.0e-4
				and player.get_non_finite_sample_count() == 0, "%d signals, %d frames, then %f" % [heard.size(), audio.size(), peak(after, 4410, after.size())])
	voice.volume_db = 0.0
	voice.speed_scale = 1.0


func check_replacing_keeps_volume() -> void:
	var quiet := BabbleCharacter.adult()
	quiet.volume_db = -18.0
	var worst := 0.0
	AudioServer.lock()
	for turns_in: int in [8, 14, 20, 26, 32, 38]:
		voice.stop()
		voice.character = quiet
		voice.say("la la la la la la la la")
		var out := PackedVector2Array()
		for i in turns_in:
			turn(out)
		var at := out.size()
		voice.character = BabbleCharacter.adult()
		voice.say("lo lo")
		for i in 4:
			turn(out)
		worst = maxf(worst, peak(out, at, at + int(0.05 * rate)) / peak(out, 0, at))
	voice.stop()
	AudioServer.unlock()
	check("a louder character does not turn up the line it replaces", worst < 1.2, "%.2f times as loud" % worst)


# A stop restarts a player: after two, both have been restarted.
func check_voice_after_stops() -> void:
	voice.character = BabbleCharacter.adult()
	AudioServer.lock()
	var out := PackedVector2Array()
	for i in 3:
		voice.say("la la la la")
		for j in 20:
			turn(out, false)
		voice.stop()
		for j in 10:
			turn(out, false)
	voice.say("la la")
	for i in 30:
		turn(out)
	voice.stop()
	AudioServer.unlock()
	check("the voice is still heard after several stops", peak(out, 0, out.size()) > 0.05, "peak %f" % peak(out, 0, out.size()))


# How far the signal is from repeating every `period` frames: 0 for a steady tone.
func unevenness(samples: PackedVector2Array, from: int, to: int, period: int) -> float:
	var difference := 0.0
	var energy := 0.0
	for i in range(from, to - period):
		difference += pow(samples[i + period].x - samples[i].x, 2.0)
		energy += pow(samples[i].x, 2.0) + pow(samples[i + period].x, 2.0)
	return difference / maxf(energy, 1.0e-12)


func check_hiss_and_strength() -> void:
	var flat := BabbleCharacter.robot()
	flat.base_pitch = 69.0 + 12.0 * log(rate / 300.0 / 440.0) / log(2.0) # a period of 300 frames
	flat.speed = 3.0
	var audio := speak("sa", flat)
	var on: int = queued[0].on
	var hiss := unevenness(audio, on + int(0.004 * rate), on + int(0.022 * rate), 300)
	var after := unevenness(audio, on + int(0.08 * rate), queued[0].off, 300)
	check("s starts with a hiss", hiss > 0.2, "%.3f" % hiss)
	check("which ends", after < 0.02, "%.3f" % after)
	var strength := {}
	for syllable: String in ["a", "ta", "ma"]:
		speak(syllable, flat, 0.1)
		strength[syllable] = queued[0].velocity
	check("a hard onset is stronger, a soft one weaker", strength.ta > 1.08 * strength.a and strength.ma < 0.9 * strength.a, str(strength))


# The copy of the formant table in babble_level.gd against what the filter does.
func check_level_table() -> void:
	var off_by := {}
	for vowel: String in ["a", "e", "i", "o", "u"]:
		for pitch: float in [45.0, 52.0, 57.0, 64.0]:
			var character := BabbleCharacter.robot()
			character.tone = BabbleCharacter.Tone.WARM
			character.base_pitch = pitch
			character.speed = 2.0
			var audio := speak(vowel, character)
			var q: Dictionary = queued[0]
			var from: int = q.on + int(0.15 * rate) # past attack and decay
			var energy := 0.0
			for i in range(from, q.off):
				energy += audio[i].x * audio[i].x
			var measured: float = sqrt(energy / (q.off - from)) / db_to_linear(voice._players[voice._current].volume_db)
			var expected := LevelScript.rms(440.0 * pow(2.0, (pitch - 69.0) / 12.0), q.vowel, character.tone,
					BabbleVoice._cutoff(character), rate)
			# 0.7 is the sustain level of the envelope.
			off_by["%s%d" % [vowel, int(pitch)]] = linear_to_db(measured / (0.7 * q.velocity * expected))
	var values := off_by.values()
	values.sort()
	check("the level estimate matches the filter for every vowel", values[-1] - values[0] < 2.0 and absf(values[10]) < 2.0,
			"%.1f to %.1f dB, %s" % [values[0], values[-1], str(off_by)])


# The quietest note against the average, and the peak, at the ends of the ranges.
func check_range_ends() -> void:
	var weakest := 0.0
	var top := 0.0
	for pitch: float in [0.0, 40.0, 127.0]:
		for tone in 5:
			for setting: Array in [[0.0, 0.0], [1.0, 0.0], [0.6, 1.0]]:
				var character := BabbleCharacter.adult()
				character.base_pitch = pitch
				character.tone = tone
				character.brightness = setting[0]
				character.breathiness = setting[1]
				character.volume_db = 24.0
				voice.volume_db = 12.0
				var audio := speak("ka ke ki ko ku! sha me mi mo mu", character, 120.0, 4.0 if setting[1] > 0.0 else 1.0)
				var powers: Array[float] = []
				var mean := 0.0
				for q: Dictionary in queued.values():
					var energy := 0.0
					for i in range(q.on, q.off):
						energy += audio[i].x * audio[i].x
					powers.append(energy / (q.off - q.on))
					mean += powers[-1] / queued.size()
				weakest = minf(weakest, 10.0 * log(powers.min() / mean) / log(10.0))
				top = maxf(top, peak(audio, 0, audio.size()))
	voice.volume_db = 0.0
	voice.speed_scale = 1.0
	check("no syllable nearly vanishes at the ends of the ranges", weakest > -13.0, "%.1f dB below the line's average" % weakest)
	check("and nothing goes over full scale", top <= 1.0, "%.1f dBFS" % linear_to_db(top))


# Peaks grow as a throat gets lower, smaller and rougher. None may pass full
# scale at the player, at the loudest volumes there are.
func check_throat_peaks() -> void:
	var top := 0.0
	var where := ""
	var lines := 0
	for pitch: float in [36.0, 57.0, 79.0]:
		for size: float in [0.4, 1.0, 2.5]:
			for tension: float in [0.0, 0.5, 1.0]:
				for growl: float in [0.0, 0.5, 1.0]:
					for breath: float in [0.0, 0.5, 1.0]:
						var character := BabbleCharacter.new()
						character.tone = BabbleCharacter.Tone.THROAT
						character.base_pitch = pitch
						character.size = size
						character.tension = tension
						character.growl = growl
						character.breathiness = breath
						character.brightness = 1.0
						character.speed = 14.0 if lines % 2 == 0 else 5.0
						lines += 1
						var audio := speak("ba! sa! mo!", character)
						var most := peak(audio, 0, audio.size())
						if most > top:
							top = most
							where = "pitch %d size %s tension %s growl %s breath %s" % [pitch, size, tension, growl, breath]
	# A growl somewhat over full scale before the limit: rounded off under it,
	# not cut flat at it (which would leave the peak at the ceiling, -0.1 dB).
	var rough := BabbleCharacter.new()
	rough.tone = BabbleCharacter.Tone.THROAT
	rough.base_pitch = 43.0
	rough.growl = 0.5
	rough.speed = 5.0
	var line := speak("Who woke me? Go away, you! Take a bath!", rough)
	var rounded := peak(line, 0, line.size())
	check("a throat's high peaks are rounded, not cut", rounded > 0.8 and rounded < 0.985, "%.4f" % rounded)
	check("no throat passes full scale", lines == 243 and top > 0.5 and top < 0.99, "%.3f at %s" % [top, where])


# The same voice, one setting changed between two lines.
func check_throat_settings() -> void:
	var line := "ma sa la"
	var spoken := func(character: BabbleCharacter) -> PackedVector2Array:
		var audio := speak(line, character)
		return audio.slice(queued[0].on, audio.size() - STEP)
	var base := BabbleCharacter.new()
	base.tone = BabbleCharacter.Tone.THROAT
	var plain := BabbleCharacter.adult()
	# New players, which no throat has turned up yet.
	voice.free()
	voice = new_voice()
	var before: PackedVector2Array = spoken.call(plain)
	var one: PackedVector2Array = spoken.call(base)
	for setting: Array in [["size", 1.5], ["tension", 0.9], ["growl", 0.8]]:
		var changed: BabbleCharacter = base.duplicate()
		changed.set(setting[0], setting[1])
		var two: PackedVector2Array = spoken.call(changed)
		check("a change of %s alone is heard in the next line" % setting[0], not same_start(one, two), "%d frames" % two.size())
		check("and undone by the change back, %s" % setting[0], same_start(one, spoken.call(base)), "")
	var after: PackedVector2Array = spoken.call(plain)
	# By RMS: an oscillator voice's peaks depend on the frame its line starts on.
	# A throat's gain left on the player would be 9 dB.
	var change := linear_to_db(rms_of(after) / rms_of(before))
	check("an oscillator voice is as loud after a throat as before", absf(change) < 1.5, "%.2f dB" % change)


func check_melody() -> void:
	var text := "We walk along the river and we talk about the weather, the harvest, the old mill and the road to town"
	var scale := [0, 2, 4, 7, 9]
	for name: String in BabbleCharacter.PRESET_NAMES:
		var character := BabbleCharacter.preset(name)
		speak(text, character)
		var off_scale := []
		var steps: Array[float] = []
		var far := 0.0
		for i in queued.size():
			var above: float = queued[i].pitch - character.base_pitch
			if not posmod(roundi(above), 12) in scale or absf(above - roundi(above)) > 0.001:
				off_scale.append(above)
			far = maxf(far, absf(above))
			if i > 0:
				steps.append(absf(queued[i].pitch - queued[i - 1].pitch))
		var average: float = steps.reduce(func(a: float, b: float) -> float: return a + b) / steps.size()
		check(name + " moves in small steps on the scale", off_scale.is_empty() and average <= 3.0 and steps.max() <= 7.0
				and far <= character.pitch_variation + 1.0 and (average > 0.5 or character.pitch_variation == 0.0),
				"step %.1f on average, %.0f at most; off the scale %s" % [average, steps.max(), str(off_scale)])
	var critter := 440.0 * pow(2.0, (BabbleCharacter.critter().base_pitch - 69.0) / 12.0)
	check("the critter's first formant is above its pitch for most vowels", LevelScript._FREQUENCIES.filter(
			func(f: Vector3) -> bool: return f.x > critter).size() >= 3, "%.0f Hz" % critter)


func check_bus_volume_and_labels() -> void:
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, &"Talk")
	voice.bus = &"Talk"
	var character := BabbleCharacter.adult()
	character.volume_db = -12.0
	speak("ba", character)
	var player: Node = voice._players[voice._current]
	check("the voice plays on its bus", player.bus == &"Talk", str(player.bus))
	check("the character's volume counts", is_equal_approx(player.volume_db, 18.0 - 12.0), "%f dB" % player.volume_db)
	voice.bus = &"Master"
	AudioServer.remove_bus(AudioServer.bus_count - 1)

	# A voice freed before it ever entered the tree.
	var box := RichTextLabel.new()
	root.add_child(box)
	var loose := BabbleVoice.new()
	loose.say_into(box, "Hi there")
	loose.free()
	check("freeing a voice outside the tree shows the text", box.visible_characters == -1, str(box.visible_characters))

	# What a label shows of a list is not what counting the source gives.
	box.bbcode_enabled = true
	var source := "a\n[ul]\nbo\n[/ul]\nca"
	var unplaced := TextScript.parse(source, true)
	var placed := unplaced.duplicate(true)
	voice.say_into(box, source)
	TextScript.place_in_label(placed, source, box.get_parsed_text())
	var shown := func(s: Dictionary) -> int: return s.shown
	check("say_into counts in the label's own text", voice._syllables.map(shown) == placed.map(shown) and placed.map(shown) != unplaced.map(shown),
			"%s, the source alone gives %s" % [str(voice._syllables.map(shown)), str(unplaced.map(shown))])
	voice.stop()

	var translation := Translation.new()
	translation.locale = TranslationServer.get_locale()
	translation.add_message("GREET", "Good morning to you")
	TranslationServer.add_translation(translation)
	var plain := Label.new()
	root.add_child(plain)
	for control: Control in [box, plain]:
		voice.say_into(control, "GREET")
		check("a %s with a translation key speaks what it shows" % control.get_class(), voice._syllables.size() == 5
				and voice._syllables[-1].shown == 19 and control.get(&"text") == "GREET", "%d syllables" % voice._syllables.size())
		voice.stop()
	TranslationServer.remove_translation(translation)
	plain.free()
	box.free()


# Two voices and one text box: the last to speak into it has it.
func check_shared_label() -> void:
	var box := RichTextLabel.new()
	root.add_child(box)
	var other := BabbleVoice.new()
	root.add_child(other)
	AudioServer.lock()
	var out := PackedVector2Array()
	voice.character = BabbleCharacter.adult()
	reset_records()
	voice.say_into(box, "one two three four five six seven eight")
	for i in 40:
		turn(out, false)
	var before := heard.size()
	other.say_into(box, "nine ten eleven twelve thirteen fourteen fifteen sixteen")
	var wrote := []
	for i in 80:
		turn(out, false) # only the earlier voice moves
		if box.visible_characters != 0:
			wrote.append(box.visible_characters)
	check("an earlier voice speaks on but leaves the shared label alone", wrote.is_empty() and voice.is_speaking() and heard.size() > before, str(wrote))
	voice.stop()
	check("and its stop does not touch it", box.visible_characters == 0, str(box.visible_characters))
	voice.say_into(box, "la")
	other.say_into(box, "bo bo bo bo bo bo bo bo bo bo bo bo")
	while voice.is_speaking():
		turn(out, false)
	check("nor does its end", box.visible_characters == 0 and other.is_speaking(), str(box.visible_characters))
	other.stop()
	check("the owner's stop shows the text and lets go of the label", box.visible_characters == -1 and box.get_meta_list().is_empty(),
			"%d %s" % [box.visible_characters, str(box.get_meta_list())])
	AudioServer.unlock()
	other.free()
	box.free()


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
		same = same and first[i].pitch == queued[i].pitch and first[i].on == queued[i].on and first[i].off == queued[i].off
	check("same character and text, same notes and frames", same and first.size() > 6, "%d notes" % first.size())
	check("and the same length of audio", one.size() == two.size(), "%d %d" % [one.size(), two.size()])
	var seeded := BabbleCharacter.adult()
	speak(text, seeded)
	var a := queued.duplicate(true)
	seeded.voice_seed = 99
	speak(text, seeded)
	check("another seed, another melody", a.values().map(func(q: Dictionary) -> float: return q.pitch) != queued.values().map(func(q: Dictionary) -> float: return q.pitch), str(queued[0].pitch))

	var flat := BabbleCharacter.adult()
	flat.pitch_variation = 0.0
	var tail := func(line: String) -> Array:
		speak(line, flat)
		var out := []
		for i in queued.size():
			out.append(queued[i].pitch)
		return out
	var plain: Array = tail.call("ba ba ba ba")
	var stop: Array = tail.call("ba ba ba ba.")
	var plain_velocity: float = 0.0
	var asked: Array = tail.call("ba ba ba ba?")
	check("a question rises at the end", asked[3] - plain[3] >= 4.0 and asked[2] > plain[2] and asked[0] == plain[0], str(asked))
	check("a full stop falls", stop[3] < plain[3], str(stop))
	tail.call("ba ba ba ba")
	plain_velocity = queued[3].velocity
	var shout: Array = tail.call("ba ba ba ba!")
	check("an exclamation lifts the end", shout[3] > shout[2] and shout[2] > shout[1] and shout[1] > plain[1], str(shout))
	check("and is stronger", queued[3].velocity > plain_velocity * 1.2, "%f %f" % [queued[3].velocity, plain_velocity])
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
		var f0 := 440.0 * pow(2.0, (queued[i].pitch - 69.0) / 12.0)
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


# Of a stretch: its level in dB and the shares of its power below 500 Hz and
# above 3.5 kHz (every 50 Hz up to 12 kHz).
func shape_of(samples: PackedVector2Array, from: int, to: int) -> Vector3:
	var low := 0.0
	var high := 0.0
	var all := 0.0
	for k in range(1, 241):
		var power := pow(level_at(samples, from, to, k * 50.0), 2.0)
		all += power
		if k < 10:
			low += power
		elif k > 70:
			high += power
	var energy := 0.0
	for i in range(from, to):
		energy += samples[i].x * samples[i].x
	return Vector3(linear_to_db(sqrt(energy / (to - from))), low / all, high / all)


func check_consonants() -> void:
	var talker := BabbleCharacter.storyteller()
	talker.pitch_variation = 0.0
	talker.speed = 4.0
	var shapes := {}
	for word: String in ["ma ma", "sa sa", "sha sha", "ba ba", "pa pa", "la la", "a a"]:
		var audio := speak(word, talker)
		var on: int = queued[1].on
		# The consonant: from 5 to 30 ms. The vowel: from 100 to 160 ms.
		var first := shape_of(audio, on + int(0.005 * rate), on + int(0.03 * rate))
		var vowel := shape_of(audio, on + int(0.1 * rate), on + int(0.16 * rate))
		shapes[word.get_slice(" ", 0)] = Vector3(first.x - vowel.x, first.y, first.z)
	var told := "(dB against the vowel, share below 500 Hz, above 3.5 kHz) " + str(shapes)
	check("m hums: low and softer", shapes.ma.y > 0.8 and shapes.ma.x < -3.0 and shapes.ma.x > -16.0 and shapes.a.y < 0.5, told)
	check("s hisses high, sh lower", shapes.sa.z > 0.7 and shapes.sha.z < shapes.sa.z - 0.3 and shapes.sha.y < 0.3, told)
	check("b is closed lips", shapes.ba.x < shapes.ma.x - 6.0 and shapes.ba.z < 0.05, told)
	check("l glides: between closed and open", shapes.la.x > shapes.ba.x + 6.0 and shapes.la.x < shapes.a.x - 2.0 and shapes.la.y < shapes.ma.y, told)
	# p bursts where b does not: the 30 ms from the lips' opening.
	var burst := {}
	for word: String in ["ba ba", "pa pa"]:
		var audio := speak(word, talker)
		var on: int = queued[1].on
		burst[word] = shape_of(audio, on + int(0.035 * rate), on + int(0.06 * rate)).z
	check("p bursts, b does not", burst["pa pa"] > 4.0 * burst["ba ba"], str(burst))


func rms_of(samples: PackedVector2Array) -> float:
	var energy := 0.0
	for frame: Vector2 in samples:
		energy += frame.x * frame.x
	return sqrt(energy / maxi(samples.size(), 1))


func same_start(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	var n := mini(a.size(), b.size())
	return n > 0 and a.slice(0, n) == b.slice(0, n)


func check_throat() -> void:
	var line := "Mama saw a baboon, hush! Lullaby, ssshh... think of your puppy."
	var talker := BabbleCharacter.monster()
	# From the first note on: where that falls varies by a few frames.
	var spoken := func() -> PackedVector2Array:
		var audio := speak(line, talker)
		return audio.slice(queued[0].on, audio.size() - STEP)
	var one: PackedVector2Array = spoken.call()
	var player: Node = voice._players[voice._current]
	check("a throat's line is the same in every run, to the sample", same_start(one, spoken.call()) and same_start(one, spoken.call()) and one.size() > int(rate), "%d frames" % one.size())
	for name: String in ["storyteller", "monster", "sprite", "ghost"]:
		var fast := BabbleCharacter.preset(name)
		fast.speed = 14.0
		var audio := speak(line + " " + line, fast, 120.0, 4.0)
		player = voice._players[voice._current]
		var loud_in_gaps := 0.0
		var late: int = player.get_late_event_count()
		for i in queued.size() - 1:
			# The last millisecond before a note: the one before has let go.
			loud_in_gaps = maxf(loud_in_gaps, peak(audio, queued[i + 1].on - 44, queued[i + 1].on))
		check(name + " at 14 syllables a second: all sound, apart, no event late", finished_count == 1 and queued.size() == heard.size()
				and late == 0 and player.get_stolen_note_count() == 0 and loud_in_gaps < 0.02 and peak(audio, 0, audio.size()) < 1.0,
				"%d syllables, %d late, %d stolen, %f between" % [queued.size(), late, player.get_stolen_note_count(), loud_in_gaps])
	# Names keep their voices: these numbers are the ones of 0.97.
	var pinned := {}
	for name: String in ["Ada", "Bert", "Cleo"]:
		var c := BabbleCharacter.from_name(name)
		var t := BabbleCharacter.from_name(name, true)
		pinned[name] = [snappedf(c.base_pitch, 0.001), snappedf(c.speed, 0.001), c.tone, c.voice_seed]
		check(name + " with a throat keeps pitch, speed and melody", t.tone == BabbleCharacter.Tone.THROAT and t.base_pitch == c.base_pitch
				and t.speed == c.speed and t.voice_seed == c.voice_seed and t.size >= 0.4 and t.size <= 2.5 and c.size == 1.0,
				"size %.2f tension %.2f growl %.2f" % [t.size, t.tension, t.growl])
	check("from_name gives the voices it gave before", str(pinned) == str(PINNED), str(pinned))


# Speaks LINE and checks level, clipping and clicks.
func check_level(label_text: String, character: BabbleCharacter, speed: float) -> void:
	# A player counts since it was made, the extreme voices before included.
	var limited := {}
	for p: Node in voice._players:
		limited[p] = p.get_clipped_sample_count()
	var audio := speak(LINE, character, 120.0, speed)
	var player: Node = voice._players[voice._current]
	var total: Dictionary = Analysis.analyze(audio, int(rate), []).total
	check(label_text + " level", total.lufs > -20.0 and total.lufs < -15.0 and total.peak_dbfs < -1.0,
			"%.1f LUFS, peak %.1f dBFS" % [total.lufs, total.peak_dbfs])
	check(label_text + " no clipped or bad samples", player.get_clipped_sample_count() == limited.get(player, 0) and player.get_non_finite_sample_count() == 0 and player.get_late_event_count() == 0,
			"%d clipped, %d bad, %d late" % [player.get_clipped_sample_count() - limited.get(player, 0), player.get_non_finite_sample_count(), player.get_late_event_count()])
	# A click is a step at a note's start or end that is larger than the steps
	# inside the notes themselves.
	var inside := 0.0
	var edges := 0.0
	var edge := int(0.004 * rate)
	for q: Dictionary in queued.values():
		inside = maxf(inside, largest_step(audio, q.on + 2 * edge, q.off - edge))
		edges = maxf(edges, maxf(largest_step(audio, q.on - edge, q.on + edge), largest_step(audio, q.off - edge, q.off + 2 * edge)))
	# A throat's "s" is noise near 6.5 kHz, whose samples step further than a
	# filtered oscillator's: it only has to stay well under a click.
	var most := 0.35 if character.tone == BabbleCharacter.Tone.THROAT else 0.2
	check(label_text + " no clicks between syllables", edges <= inside and largest_step(audio) < most and queued.size() >= 30,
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
			check_voice_after_stops()
			check_bad_numbers()
			check_replacing_keeps_volume()
			check_hiss_and_strength()
			check_level_table()
			check_range_ends()
			check_melody()
			check_bus_volume_and_labels()
			check_shared_label()
			check_consonants()
			check_throat()
			check_throat_settings()
			check_throat_peaks()
			stage = 1
		1:
			for name: String in BabbleCharacter.PRESET_NAMES:
				check_level(name, BabbleCharacter.preset(name), 1.0)
				check_level(name + " at top speed", BabbleCharacter.preset(name), 4.0)
			for tone in 5:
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
			voice.character = BabbleCharacter.storyteller() # pauses with a throat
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
			var box := RichTextLabel.new()
			root.add_child(box)
			voice.say_into(box, "ga ga ga ga")
			reset_records()
			var counter := ErrorCounter.new()
			OS.add_logger(counter)
			root.remove_child(voice)
			check("leaving the tree ends the line", not voice.is_speaking(), "")
			check("and shows the label's text", box.visible_characters == -1, str(box.visible_characters))
			box.free()
			# Told things while outside.
			voice.say("ba")
			voice.say("ba")
			voice.stop()
			voice.say("ba")
			voice.stop()
			OS.remove_logger(counter)
			check("a used voice outside the tree takes say() and stop() quietly", counter.errors.is_empty(), str(counter.errors))
			root.add_child(voice)
			wait_frames = 3
			stage = 20
		20:
			check("a line stopped outside the tree does not finish later", finished_count == 0, str(finished_count))
			voice.say("ga ga ga ga")
			var home := Node.new()
			root.add_child(home)
			voice.reparent(home)
			check("reparenting cuts the line, without a signal during it", not voice.is_speaking() and finished_count == 0, str(finished_count))
			wait_frames = 3
			stage = 21
		21:
			check("and finished comes after", finished_count == 1, str(finished_count))
			var home := voice.get_parent()
			reset_records()
			voice.say("ga ga ga ga")
			voice.reparent(root)
			home.free()
			voice.say("bo bo") # before the old line's finished is due
			stage = 12
		12:
			if voice.is_speaking():
				return false
			check("and the voice works again after", heard.size() == 2 and finished_count == 1, "%d" % heard.size())
			label = RichTextLabel.new()
			label.bbcode_enabled = true
			root.add_child(label)
			voice.character = BabbleCharacter.monster() # reveals with a throat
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
