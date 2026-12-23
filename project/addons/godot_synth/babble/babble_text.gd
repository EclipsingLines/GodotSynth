extends RefCounted
## The rule table of [BabbleVoice]: turns a line of text into syllables and pauses.
##
## This is not speech synthesis. It only has to sound like somebody talking.
## [br][br]
## [b]Syllables.[/b] In Latin script, consonants plus the vowels after them make
## one syllable; consonants at the end of a word join the last one. A word with
## no vowel ("hmm", "brr") still sounds. Accented letters count as their base
## letter. Digits, CJK characters, kana, Hangul, emoji and symbols are one
## syllable each. Other alphabets (Cyrillic, Greek, Arabic, ...) are one
## syllable per two letters.
## [br]
## [b]Vowel.[/b] a, e, i, o, u pick that vowel (y sounds like i). Where there is
## no vowel to go by, the character code picks one.
## [br]
## [b]Onset.[/b] The first consonant: m n l r w y v are soft, p t k b d g c q x
## are hard, s f h z j and ß are noisy.
## [br]
## [b]Pauses.[/b] Space, comma, full stop and line end, from short to long.
## [br]
## [b]Sentences.[/b] "?" raises the end, "!" lifts and strengthens it, "." lets
## it fall.

enum Onset { PLAIN, SOFT, HARD, NOISY }

## Vowel positions of the [FormantFilter].
const VOWEL_A := 0.0
const VOWEL_E := 1.0
const VOWEL_I := 2.0
const VOWEL_O := 3.0
const VOWEL_U := 4.0

## Pause lengths in seconds at speed 1. Of several in a row the longest counts.
const PAUSE_SPACE := 0.05
const PAUSE_DASH := 0.15
const PAUSE_COMMA := 0.18
const PAUSE_STOP := 0.34
const PAUSE_ELLIPSIS := 0.45
const PAUSE_LINE := 0.5

const _VOWEL_LETTERS: Array = [
	["aàáâãāăą", VOWEL_A], ["æ", 0.5], ["eèéêëēĕėęěä", VOWEL_E],
	["iìíîïĩīĭįıyýÿ", VOWEL_I], ["oòóôõōŏőöøœå", VOWEL_O], ["uùúûüũūŭůűų", VOWEL_U],
]
const _SOFT := "mnlrwyvñńňĺľłŕř"
const _HARD := "ptkbdgcqxďđťĝğġģķ"
const _NOISY := "sfhzjßçćĉċčśŝşšźżžĥħĵþð"
const _DIGIT_VOWELS: Array[float] = [
	VOWEL_O, VOWEL_A, VOWEL_U, VOWEL_I, VOWEL_O, VOWEL_A, VOWEL_I, VOWEL_E, VOWEL_E, VOWEL_A,
]

const _SPACES := " \t\u000b\u000c\u00a0\u2002\u2003\u2009\u202f\u3000"
const _LINE_ENDS := "\n\r\u2028\u2029"
const _COMMAS := ",;:、，；：،؛·"
const _STOPS := ".。．۔।"
const _QUESTIONS := "?？؟\u037e"
const _EXCLAIMS := "!！‼"
const _DASHES := "-–—―〜~"
const _ELLIPSES := "…⋯"
const _SILENT := "'’‘ʼ\"“”„«»‹›()[]{}<>¿¡「」『』（）【】《》*_`´^|\\/"

enum _Kind { SILENT, PAUSE, VOWEL, CONSONANT, DIGIT, SINGLE, ALPHABET }

## Longest run of consonants without a vowel, and of vowels, in one syllable.
const _MAX_CONSONANTS := 4
const _MAX_VOWELS := 3

const _TAGS: Array[String] = [
	"b", "i", "u", "s", "code", "char", "p", "br", "hr", "center", "left", "right", "fill",
	"indent", "url", "hint", "img", "font", "font_size", "opentype_features", "lang", "table",
	"cell", "ul", "ol", "li", "lb", "rb", "color", "bgcolor", "fgcolor", "outline_size",
	"outline_color", "dropcap", "pulse", "wave", "tornado", "shake", "fade", "rainbow",
	"lrm", "rlm", "lre", "rle", "lro", "rlo", "pdf", "alm", "lri", "rli", "fsi", "pdi",
	"zwj", "zwnj", "wj", "shy",
]


## The syllables of [param text], in order. Each is a Dictionary:
## [code]from[/code], [code]to[/code]: its characters in [param text] (to is one past the last).
## [code]shown[/code]: characters a label shows up to and including it, without BBCode tags.
## [code]vowel[/code]: a [FormantFilter] position, 0 to 4. [code]onset[/code]: an [enum Onset].
## [code]length[/code]: 1 is a normal syllable. [code]pause[/code]: seconds of silence after it.
## [code]tone[/code]: semitones of sentence melody. [code]stress[/code]: loudness, 1 is normal.
static func parse(text: String, skip_bbcode: bool = false) -> Array[Dictionary]:
	var shown := PackedInt32Array() # code of each visible character
	var at := PackedInt32Array() # and its index in text
	_visible(text, skip_bbcode, shown, at)

	var out: Array[Dictionary] = []
	var sentence := 0 # first syllable of the running sentence
	var question := false
	var exclaim := false
	var stop := false
	var i := 0
	var n := shown.size()
	while i < n:
		var c := shown[i]
		var kind := _kind(c)
		if kind == _Kind.SILENT:
			i += 1
			continue
		if kind == _Kind.PAUSE:
			var ch := String.chr(c)
			var pause := _pause(ch)
			if ch == "." and i > 0 and i + 1 < n and _is_digit(shown[i - 1]) and _is_digit(shown[i + 1]):
				pause = PAUSE_SPACE # a decimal point, not the end of a sentence
			else:
				question = question or _QUESTIONS.contains(ch)
				exclaim = exclaim or _EXCLAIMS.contains(ch)
				stop = stop or _STOPS.contains(ch)
			if not out.is_empty():
				out[-1]["pause"] = maxf(out[-1]["pause"], pause)
			i += 1
			continue
		# A sound: first close the sentence before it.
		if question or exclaim or stop:
			_intonate(out, sentence, question, exclaim)
			sentence = out.size()
			question = false
			exclaim = false
			stop = false
		i = _syllable(shown, at, i, out)
	_intonate(out, sentence, question, exclaim, stop)
	return out


# Takes one syllable from shown[i] on, appends it, and returns where the next
# one may begin.
static func _syllable(shown: PackedInt32Array, at: PackedInt32Array, i: int, out: Array[Dictionary]) -> int:
	var n := shown.size()
	var first := shown[i]
	var kind := _kind(first)
	var end := i + 1
	var vowel := float(first % 5)
	var onset := Onset.PLAIN
	var length := 1.0
	match kind:
		_Kind.DIGIT:
			vowel = _DIGIT_VOWELS[_digit_value(first)]
		_Kind.SINGLE:
			pass
		_Kind.ALPHABET:
			end = _skip_silent(shown, end)
			if end < n and _kind(shown[end]) == _Kind.ALPHABET:
				end += 1
		_:
			var consonants := 0
			var vowels := 0
			var first_consonant := 0
			var j := i
			while j < n:
				var k := _kind(shown[j])
				if k == _Kind.SILENT:
					j += 1
					continue
				if k == _Kind.CONSONANT or (k == _Kind.VOWEL and _is_onset_y(shown, j)):
					if vowels > 0 or consonants == _MAX_CONSONANTS:
						break
					if consonants == 0:
						first_consonant = shown[j]
					consonants += 1
				elif k == _Kind.VOWEL:
					if vowels == _MAX_VOWELS:
						break
					if vowels == 0:
						vowel = _vowel_of(shown[j])
					vowels += 1
				else:
					break
				j += 1
				end = j
			# Consonants that no vowel follows belong to this syllable.
			if vowels > 0:
				var tail := _closing_consonants(shown, end)
				if tail > end:
					end = tail
					length += 0.1
			if first_consonant != 0:
				onset = _onset_of(first_consonant)
				if vowels == 0:
					vowel = _hum_vowel(first_consonant)
			if vowels > 1:
				length += 0.2
	out.append({
		"from": at[i], "to": at[end - 1] + 1, "shown": end, "vowel": vowel, "onset": onset,
		"length": length, "pause": 0.0, "tone": 0.0, "stress": 1.0,
	})
	return end


# The end of the consonants from shown[i] on, if the word ends after them;
# otherwise i, as they then open the next syllable.
static func _closing_consonants(shown: PackedInt32Array, i: int) -> int:
	var j := i
	var end := i
	var count := 0
	while j < shown.size():
		var k := _kind(shown[j])
		if k == _Kind.VOWEL:
			return i
		if k == _Kind.CONSONANT:
			count += 1
			if count > _MAX_CONSONANTS:
				return i
			end = j + 1
		elif k != _Kind.SILENT:
			break
		j += 1
	return end


static func _skip_silent(shown: PackedInt32Array, i: int) -> int:
	var j := i
	while j < shown.size() and _kind(shown[j]) == _Kind.SILENT:
		j += 1
	return j if j < shown.size() and _kind(shown[j]) == _Kind.ALPHABET else i


# Shapes the end of the sentence that began at out[first].
static func _intonate(out: Array[Dictionary], first: int, question: bool, exclaim: bool, stop: bool = true) -> void:
	var last := out.size() - 1
	if last < first:
		return
	if question:
		out[last]["tone"] = 5.0
		if last > first:
			out[last - 1]["tone"] = 2.0
	elif exclaim:
		for k in mini(3, last - first + 1):
			out[last - k]["tone"] = 4.0 - k
	elif stop:
		out[last]["tone"] = -2.0
		if last > first:
			out[last - 1]["tone"] = -1.0
	if exclaim:
		for k in range(first, last + 1):
			out[k]["stress"] = 1.15
		for k in mini(3, last - first + 1):
			out[last - k]["stress"] = 1.3


static func _pause(ch: String) -> float:
	if _SPACES.contains(ch):
		return PAUSE_SPACE
	if _LINE_ENDS.contains(ch):
		return PAUSE_LINE
	if _COMMAS.contains(ch):
		return PAUSE_COMMA
	if _DASHES.contains(ch):
		return PAUSE_DASH
	if _ELLIPSES.contains(ch):
		return PAUSE_ELLIPSIS
	return PAUSE_STOP


static func _kind(c: int) -> _Kind:
	if _is_digit(c):
		return _Kind.DIGIT
	var ch := String.chr(c)
	if _SPACES.contains(ch) or _LINE_ENDS.contains(ch) or _COMMAS.contains(ch) or _STOPS.contains(ch) \
			or _QUESTIONS.contains(ch) or _EXCLAIMS.contains(ch) or _DASHES.contains(ch) or _ELLIPSES.contains(ch):
		return _Kind.PAUSE
	# Control and formatting characters, combining marks, emoji modifiers.
	if c < 32 or (c >= 0x7f and c < 0xa0) or c == 0xad or (c >= 0x300 and c <= 0x36f) \
			or (c >= 0x591 and c <= 0x5c7) or (c >= 0x64b and c <= 0x65f) or (c >= 0x200b and c <= 0x200f) \
			or (c >= 0x202a and c <= 0x206f) or (c >= 0x20d0 and c <= 0x20ff) or (c >= 0x3099 and c <= 0x309a) \
			or (c >= 0xfe00 and c <= 0xfe0f) or c == 0xfeff or (c >= 0x1f3fb and c <= 0x1f3ff) \
			or (c >= 0xe0000 and c <= 0xe01ef) or _SILENT.contains(ch):
		return _Kind.SILENT
	var lower := ch.to_lower()
	for entry: Array in _VOWEL_LETTERS:
		if (entry[0] as String).contains(lower):
			return _Kind.VOWEL
	if (c >= 0x61 and c <= 0x7a) or (c >= 0x41 and c <= 0x5a) or _SOFT.contains(lower) \
			or _HARD.contains(lower) or _NOISY.contains(lower) or c == 0x1e9e:
		return _Kind.CONSONANT
	# Letters of other alphabets: Greek to Tibetan and their neighbours, leaving
	# out the symbol blocks. Everything else is a syllable of its own.
	if (c >= 0x370 and c < 0x1100) or (c >= 0x1200 and c < 0x2000):
		return _Kind.ALPHABET
	return _Kind.SINGLE


static func _is_digit(c: int) -> bool:
	return _digit_value(c) >= 0


static func _digit_value(c: int) -> int:
	for zero: int in [0x30, 0x660, 0x6f0, 0x966, 0xff10]:
		if c >= zero and c <= zero + 9:
			return c - zero
	return -1


static func _vowel_of(c: int) -> float:
	var lower := String.chr(c).to_lower()
	for entry: Array in _VOWEL_LETTERS:
		if (entry[0] as String).contains(lower):
			return entry[1]
	return VOWEL_E


# A y at the start of a word before a vowel is a consonant ("you").
static func _is_onset_y(shown: PackedInt32Array, i: int) -> bool:
	if shown[i] != 0x79 and shown[i] != 0x59:
		return false
	if i > 0:
		var before := _kind(shown[i - 1])
		if before == _Kind.VOWEL or before == _Kind.CONSONANT:
			return false
	return i + 1 < shown.size() and _kind(shown[i + 1]) == _Kind.VOWEL


static func _onset_of(c: int) -> Onset:
	var lower := String.chr(c).to_lower()
	if _SOFT.contains(lower):
		return Onset.SOFT
	if _HARD.contains(lower):
		return Onset.HARD
	if _NOISY.contains(lower) or c == 0x1e9e:
		return Onset.NOISY
	return Onset.PLAIN


# The vowel of a syllable that has none.
static func _hum_vowel(c: int) -> float:
	var lower := String.chr(c).to_lower()
	if "mnbpw".contains(lower):
		return VOWEL_U
	if "sztdjc".contains(lower):
		return VOWEL_I
	if "rlgkh".contains(lower):
		return VOWEL_O
	return VOWEL_E


## Moves every syllable's [code]shown[/code] to where its last character is in
## [param parsed], a [RichTextLabel]'s [method RichTextLabel.get_parsed_text].
## The label drops some line breaks and adds others around tables and lists.
static func place_in_label(syllables: Array[Dictionary], text: String, parsed: String) -> void:
	var shown := PackedInt32Array()
	_visible(text, true, shown, PackedInt32Array())
	var counts := PackedInt32Array() # per character of shown, those the label shows up to it
	var j := 0
	var count := 0
	for c: int in shown:
		var ch := String.chr(c)
		if not (_SPACES.contains(ch) or _LINE_ENDS.contains(ch) or c == 0x200b):
			var k := parsed.find(ch, j)
			if k >= 0 and k - j <= 16:
				# A tab the label adds for a list is not one of its characters.
				count += k + 1 - j - parsed.substr(j, k + 1 - j).count("\t")
				j = k + 1
		counts.append(count)
	for s: Dictionary in syllables:
		s["shown"] = counts[s["shown"] - 1]


# The characters a label shows: their codes, and where each is in text.
static func _visible(text: String, skip_bbcode: bool, shown: PackedInt32Array, at: PackedInt32Array) -> void:
	var n := text.length()
	var i := 0
	while i < n:
		var c := text.unicode_at(i)
		if skip_bbcode and c == 0x5b: # [
			var close := text.find("]", i + 1)
			if close > i:
				var tag := text.substr(i + 1, close - i - 1)
				var closing := tag.begins_with("/")
				var name := tag.trim_prefix("/").get_slice(" ", 0).get_slice("=", 0)
				if name in _TAGS:
					var put := -1
					match name:
						"lb":
							put = 0x5b
						"rb":
							put = 0x5d
						"br":
							put = 0x0a
						"hr":
							put = 0x20
						"char":
							put = tag.get_slice("=", 1).hex_to_int()
						"lrm", "rlm", "lre", "rle", "lro", "rlo", "pdf", "alm", "lri", "rli", "fsi", "pdi", "zwj", "zwnj", "wj", "shy":
							put = 0x200b
					var next := close + 1
					if name == "img" and not closing:
						# An image shows as one character; its path does not show.
						var img_end := text.find("[/img]", next)
						next = n if img_end < 0 else img_end + 6
						put = 0x20
					if put >= 0 and not closing:
						shown.append(put)
						at.append(i)
					i = next
					continue
		shown.append(c)
		at.append(i)
		i += 1
