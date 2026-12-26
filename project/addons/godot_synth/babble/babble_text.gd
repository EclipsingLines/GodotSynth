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
## [b]Consonant.[/b] For [constant BabbleCharacter.THROAT]: m n hum, l r w y v
## glide, p t k b d g c q x pop, and s z f h j ß sh ch th ph hiss.
## [br]
## [b]Pauses.[/b] Space, comma, full stop and line end, from short to long.
## [br]
## [b]Sentences.[/b] "?" raises the end, "!" lifts and strengthens it, "." lets
## it fall.
## [br]
## [b]Reveal.[/b] A syllable shows with the punctuation that closes it. Combining
## marks, joined emoji, skin tones and flags are never cut apart.

enum Onset { PLAIN, SOFT, HARD, NOISY }
## How the first consonant is made.
enum Consonant { NONE, HUM, GLIDE, POP, HISS }

## Pause lengths in seconds at speed 1. Of several in a row the longest counts.
const PAUSE_SPACE := 0.05
const PAUSE_DASH := 0.15
const PAUSE_COMMA := 0.18
const PAUSE_STOP := 0.34
const PAUSE_ELLIPSIS := 0.45
const PAUSE_LINE := 0.5

# The vowel letters for a, e, i, o, u, and which of those each digit sounds like.
const _VOWEL_LETTERS: Array[String] = ["aàáâãāăą", "eèéêëēĕėęěä", "iìíîïĩīĭįıyýÿ", "oòóôõōŏőöøœå", "uùúûüũūŭůűų"]
const _DIGIT_VOWELS: Array[int] = [3, 0, 4, 2, 3, 0, 2, 1, 1, 0]
const _SOFT := "mnlrwyvñńňĺľłŕř"
const _HARD := "ptkbdgcqxďđťĝğġģķ"
const _NOISY := "sfhzjßẞçćĉċčśŝşšźżžĥħĵþð"
const _HUMS := "mnñńň"
const _VOICED := "bdgďđĝğġģzjźżžĵð"
const _DULL := "fhĥħþð" # hisses like "f"
const _BROAD := "jĵčćŝşš" # like "sh"

const _SPACES := " \t\u000b\u000c\u00a0\u2002\u2003\u2009\u202f\u3000"
const _LINE_ENDS := "\n\r\u2028\u2029"
const _QUESTIONS := "?？؟\u037e"
const _EXCLAIMS := "!！‼"
const _STOPS := ".。．۔।"
const _SILENT := "'’‘ʼ\"“”„«»‹›()[]{}<>¿¡「」『』（）【】《》*_`´^|\\/"
# Silent characters that open something: they show with what follows.
const _OPENERS := "([{<¿¡「『（【《„‚"

enum _Kind { SILENT, PAUSE, VOWEL, CONSONANT, DIGIT, SINGLE, ALPHABET }

## Longest run of consonants without a vowel, and of vowels, in one syllable.
const _MAX_CONSONANTS := 4
const _MAX_VOWELS := 3

# The BBCode tags of RichTextLabel.
static var _tags: PackedStringArray = ("b i u s code char p br hr center left right fill indent url hint img "
		+ "font font_size opentype_features otf lang table cell ul ol li lb rb color bgcolor fgcolor outline_size "
		+ "outline_color dropcap pulse wave tornado shake fade rainbow lrm rlm lre rle lro rlo pdf alm lri rli "
		+ "fsi pdi zwj zwnj wj shy").split(" ")
# The character that a tag without a closing tag shows as.
const _SHOWN_AS := {
	"lb": 0x5b, "rb": 0x5d, "br": 0x0a, "hr": 0x20, "zwj": 0x200d, "lrm": 0x200b, "rlm": 0x200b, "lre": 0x200b,
	"rle": 0x200b, "lro": 0x200b, "rlo": 0x200b, "pdf": 0x200b, "alm": 0x200b, "lri": 0x200b, "rli": 0x200b,
	"fsi": 0x200b, "pdi": 0x200b, "zwnj": 0x200b, "wj": 0x200b, "shy": 0x200b,
}

# Code point to Vector2(_Kind, value): a pause's length, a vowel's position or a
# consonant's onset.
static var _table: Dictionary = _build_table()
static var _graphemes: RegEx = RegEx.create_from_string("\\X")


## The syllables of [param text], in order. Each is a Dictionary:
## [code]from[/code], [code]to[/code]: its characters in [param text] (to is one past the last).
## [code]shown[/code]: characters a label shows once it is heard, without BBCode tags.
## [code]vowel[/code]: a [FormantFilter] position, 0 to 4. [code]onset[/code]: an [enum Onset].
## [code]consonant[/code]: an [enum Consonant]. [code]voiced[/code]: whether the voice sounds through it.
## [code]hiss_tone[/code]: the colour of its hiss or burst, as [member SynthFormantConfiguration.hiss_tone].
## [code]length[/code]: 1 is a normal syllable. [code]pause[/code]: seconds of silence after it.
## [code]tone[/code]: scale steps of sentence melody. [code]stress[/code]: loudness, 1 is normal.
static func parse(text: String, skip_bbcode: bool = false) -> Array[Dictionary]:
	var shown := PackedInt32Array() # code of each visible character
	var at := PackedInt32Array() # and its index in text
	_visible(text, skip_bbcode, shown, at)
	# Per character, where its grapheme (what a reader sees as one) ends.
	var joined := shown.to_byte_array().get_string_from_utf32()
	var ends := PackedInt32Array()
	ends.resize(shown.size())
	for grapheme in _graphemes.search_all(joined):
		for k in range(grapheme.get_start(), grapheme.get_end()):
			ends[k] = grapheme.get_end()

	var out: Array[Dictionary] = []
	var sentence := 0 # first syllable of the running sentence
	var marks := "" # punctuation since the last syllable
	var i := 0
	var n := shown.size()
	while i < n:
		var c := shown[i]
		var kind := _kind(c)
		if kind == _Kind.SILENT:
			i += 1
		elif kind == _Kind.PAUSE:
			var pause := _entry(c).y
			if c == 0x2e and i > 0 and i + 1 < n and _digit_value(shown[i - 1]) >= 0 and _digit_value(shown[i + 1]) >= 0:
				pause = PAUSE_SPACE # a decimal point, not the end of a sentence
			else:
				marks += String.chr(c)
			if not out.is_empty():
				out[-1]["pause"] = maxf(out[-1]["pause"], pause)
			i += 1
		else:
			# A sound: first close the sentence before it.
			if _intonate(out, sentence, marks):
				sentence = out.size()
			marks = ""
			i = _syllable(shown, at, ends, i, out)
	_intonate(out, sentence, marks)
	return out


# Takes one syllable from shown[i] on, appends it, and returns where the next
# one may begin.
static func _syllable(shown: PackedInt32Array, at: PackedInt32Array, ends: PackedInt32Array, i: int,
		out: Array[Dictionary]) -> int:
	var n := shown.size()
	var first := shown[i]
	var kind := _kind(first)
	var end := i + 1
	var vowel: float = BabbleCharacter.VOWELS[first % 5]
	var onset := Onset.PLAIN
	var consonant := {"consonant": Consonant.NONE, "voiced": true, "hiss_tone": 0.5}
	var length := 1.0
	match kind:
		_Kind.DIGIT:
			vowel = BabbleCharacter.VOWELS[_DIGIT_VOWELS[_digit_value(first)]]
		_Kind.SINGLE:
			pass
		_Kind.ALPHABET:
			var second := end
			while second < n and _kind(shown[second]) == _Kind.SILENT:
				second += 1
			if second < n and _kind(shown[second]) == _Kind.ALPHABET:
				end = second + 1
		_:
			var consonants := 0
			var vowels := 0
			var first_consonant := 0
			var after_first := 0 # the character right after it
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
						after_first = shown[j + 1] if j + 1 < n else 0
					consonants += 1
				elif k == _Kind.VOWEL:
					if vowels == _MAX_VOWELS:
						break
					if vowels == 0:
						vowel = _entry(shown[j]).y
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
				onset = int(_entry(first_consonant).y) as Onset
				consonant = _consonant(first_consonant, after_first, onset)
				if vowels == 0:
					vowel = _hum_vowel(first_consonant)
			if vowels > 1:
				length += 0.2
	end = ends[end - 1]
	out.append({
		"from": at[i], "to": at[end - 1] + 1, "shown": _reveal(shown, end), "vowel": vowel,
		"onset": onset, "length": length, "pause": 0.0, "tone": 0, "stress": 1.0,
	})
	out[-1].merge(consonant)
	return end


# How the consonant c, followed by `next`, is made.
static func _consonant(c: int, next: int, onset: Onset) -> Dictionary:
	var lower := String.chr(c).to_lower()
	# sh, ch, th and ph hiss, whatever their first letter does alone.
	if (next | 0x20) == 0x68 and "sctp".contains(lower):
		return {"consonant": Consonant.HISS, "voiced": false, "hiss_tone": 0.5 if "sc".contains(lower) else 0.0}
	var kind := Consonant.GLIDE
	var colour := 0.5
	if onset == Onset.HARD:
		kind = Consonant.POP
		# Lips dull, tongue tip sharp, the back in between.
		colour = 0.0 if "bp".contains(lower) else (0.85 if "tdťďđ".contains(lower) else 0.45)
	elif onset == Onset.NOISY:
		kind = Consonant.HISS
		colour = 0.0 if _DULL.contains(lower) else (0.5 if _BROAD.contains(lower) else 1.0)
	elif _HUMS.contains(lower):
		kind = Consonant.HUM
	var voiced := kind == Consonant.HUM or kind == Consonant.GLIDE or _VOICED.contains(lower)
	return {"consonant": kind, "voiced": voiced, "hiss_tone": colour}


# How far the text shows with a syllable that ends at i: over the punctuation that
# closes it, also the French kind after a space.
static func _reveal(shown: PackedInt32Array, i: int) -> int:
	var n := shown.size()
	var j := i
	while j < n:
		var kind := _kind(shown[j])
		var ch := String.chr(shown[j])
		var space := _SPACES.contains(ch)
		if (kind == _Kind.PAUSE and not space and not _LINE_ENDS.contains(ch)) \
				or (kind == _Kind.SILENT and not _OPENERS.contains(ch)):
			j += 1
			i = j
		elif space and j + 1 < n and ("!?;:".contains(String.chr(shown[j + 1])) \
				or (String.chr(shown[j + 1]) == "»" and (j + 2 == n or _kind(shown[j + 2]) == _Kind.PAUSE))):
			j += 1
		else:
			break
	return i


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


# Shapes the end of the sentence that began at out[first], if the punctuation in
# marks ends it. Returns whether it does.
static func _intonate(out: Array[Dictionary], first: int, marks: String) -> bool:
	var question := _has_any(marks, _QUESTIONS)
	var exclaim := _has_any(marks, _EXCLAIMS)
	var stop := _has_any(marks, _STOPS)
	var last := out.size() - 1
	if last >= first:
		var count := mini(3, last - first + 1)
		var tones: Array = [2, 1] if question else ([3, 2, 1] if exclaim else ([-1] if stop else []))
		for k in mini(tones.size(), count):
			out[last - k]["tone"] = tones[k]
		if exclaim:
			for k in range(first, last + 1):
				out[k]["stress"] = 1.3 if last - k < count else 1.15
	return question or exclaim or stop


static func _has_any(text: String, characters: String) -> bool:
	return Array(text.split("")).any(characters.contains)


static func _build_table() -> Dictionary:
	var table := {}
	var add := func(chars: String, kind: _Kind, value: float) -> void:
		for i in chars.length():
			table[chars.unicode_at(i)] = Vector2(kind, value)
	add.call(_SPACES, _Kind.PAUSE, PAUSE_SPACE)
	add.call(_LINE_ENDS, _Kind.PAUSE, PAUSE_LINE)
	add.call(",;:、，；：،؛·", _Kind.PAUSE, PAUSE_COMMA)
	add.call(_STOPS + _QUESTIONS + _EXCLAIMS, _Kind.PAUSE, PAUSE_STOP)
	add.call("-–—―〜~", _Kind.PAUSE, PAUSE_DASH)
	add.call("…⋯", _Kind.PAUSE, PAUSE_ELLIPSIS)
	add.call(_SILENT, _Kind.SILENT, 0.0)
	add.call(_SOFT, _Kind.CONSONANT, Onset.SOFT)
	add.call(_HARD, _Kind.CONSONANT, Onset.HARD)
	add.call(_NOISY, _Kind.CONSONANT, Onset.NOISY)
	# After the consonants: "y" is in both, and counts as a vowel.
	for i in _VOWEL_LETTERS.size():
		add.call(_VOWEL_LETTERS[i], _Kind.VOWEL, BabbleCharacter.VOWELS[i])
	add.call("æ", _Kind.VOWEL, 0.5)
	return table


static func _entry(c: int) -> Vector2:
	if not _table.has(c):
		c = String.chr(c).to_lower().unicode_at(0)
	return _table.get(c, Vector2(-1.0, 0.0))


static func _kind(c: int) -> _Kind:
	if _digit_value(c) >= 0:
		return _Kind.DIGIT
	var entry := _entry(c)
	if entry.x >= 0.0:
		return int(entry.x) as _Kind
	# Control and formatting characters, combining marks, emoji modifiers.
	if c < 32 or (c >= 0x7f and c < 0xa0) or c == 0xad or (c >= 0x300 and c <= 0x36f) \
			or (c >= 0x591 and c <= 0x5c7) or (c >= 0x64b and c <= 0x65f) or (c >= 0x200b and c <= 0x200f) \
			or (c >= 0x202a and c <= 0x206f) or (c >= 0x20d0 and c <= 0x20ff) or (c >= 0x3099 and c <= 0x309a) \
			or (c >= 0xfe00 and c <= 0xfe0f) or c == 0xfeff or (c >= 0x1f3fb and c <= 0x1f3ff) \
			or (c >= 0xe0000 and c <= 0xe01ef):
		return _Kind.SILENT
	# Letters of other alphabets: Greek to Tibetan and their neighbours, leaving
	# out the symbol blocks. Everything else is a syllable of its own.
	if (c >= 0x370 and c < 0x1100) or (c >= 0x1200 and c < 0x2000):
		return _Kind.ALPHABET
	return _Kind.SINGLE


static func _digit_value(c: int) -> int:
	for zero: int in [0x30, 0x660, 0x6f0, 0x966, 0xff10]:
		if c >= zero and c <= zero + 9:
			return c - zero
	return -1


# A y at the start of a word before a vowel is a consonant ("you").
static func _is_onset_y(shown: PackedInt32Array, i: int) -> bool:
	var after_letter := i > 0 and _kind(shown[i - 1]) in [_Kind.VOWEL, _Kind.CONSONANT]
	return (shown[i] | 0x20) == 0x79 and not after_letter and i + 1 < shown.size() and _kind(shown[i + 1]) == _Kind.VOWEL


# The vowel of a syllable that has none.
static func _hum_vowel(c: int) -> float:
	var lower := String.chr(c).to_lower()
	for group: Array in [["mnbpw", 4], ["sztdjc", 2], ["rlgkh", 3]]:
		if (group[0] as String).contains(lower):
			return BabbleCharacter.VOWELS[group[1]]
	return BabbleCharacter.VOWELS[1]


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


# The "]" that closes the tag opened at text[i], or -1. As in RichTextLabel, one
# inside a quoted value does not count.
static func _tag_end(text: String, i: int) -> int:
	var quote := 0
	for j in range(i + 1, text.length()):
		var c := text.unicode_at(j)
		if quote != 0:
			quote = 0 if c == quote else quote
		elif c == 0x22 or c == 0x27:
			quote = c
		elif c == 0x5d:
			return j
	return -1


# The characters a label shows: their codes, and where each is in text.
static func _visible(text: String, skip_bbcode: bool, shown: PackedInt32Array, at: PackedInt32Array) -> void:
	var n := text.length()
	var i := 0
	while i < n:
		var c := text.unicode_at(i)
		if skip_bbcode and c == 0x5b: # [
			var close := _tag_end(text, i)
			if close > i:
				var tag := text.substr(i + 1, close - i - 1)
				var closing := tag.begins_with("/")
				var name := tag.trim_prefix("/").get_slice(" ", 0).get_slice("=", 0)
				if name in _tags:
					var put: int = tag.get_slice("=", 1).hex_to_int() if name == "char" else _SHOWN_AS.get(name, -1)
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
