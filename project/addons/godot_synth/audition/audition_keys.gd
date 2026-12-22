@tool
extends RefCounted
# Geometry of the two-octave key strip and the computer keyboard layout.
# No drawing and no editor access, so tests/test_audition.gd can run it.
# Notes are MIDI numbers; "offset" is semitones above the strip's lowest C.

# Two octaves and the closing C.
const KEY_COUNT := 25
const WHITE_COUNT := 15
const DEFAULT_BASE_NOTE := 48 # C3, with middle C (60) as C4.
const MIN_BASE_NOTE := 0
const MAX_BASE_NOTE := 96 # The top key, base + 24, stays within 127.
const BLACK_WIDTH := 0.6 # Of a white key.
const BLACK_HEIGHT := 0.62 # Of the strip.

const _BLACK: Array[int] = [1, 3, 6, 8, 10]
const _NAMES: Array[String] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

# Physical key codes (US layout positions): the home row plays the white keys and
# the row above it the black ones.
const COMPUTER_KEYS := {
	KEY_A: 0, KEY_W: 1, KEY_S: 2, KEY_E: 3, KEY_D: 4, KEY_F: 5, KEY_T: 6, KEY_G: 7,
	KEY_Y: 8, KEY_H: 9, KEY_U: 10, KEY_J: 11, KEY_K: 12, KEY_O: 13, KEY_L: 14,
	KEY_P: 15, KEY_SEMICOLON: 16,
}
const OCTAVE_DOWN_KEY := KEY_Z
const OCTAVE_UP_KEY := KEY_X


static func is_black(offset: int) -> bool:
	return posmod(offset, 12) in _BLACK


static func note_name(note: int) -> String:
	return "%s%d" % [_NAMES[posmod(note, 12)], floori(note / 12.0) - 1]


static func shift_octave(base_note: int, octaves: int) -> int:
	return clampi(base_note + octaves * 12, MIN_BASE_NOTE, MAX_BASE_NOTE)


# The note a physical key plays, or -1 when the key plays nothing.
static func note_for_key(physical_keycode: Key, base_note: int) -> int:
	if not COMPUTER_KEYS.has(physical_keycode):
		return -1
	var note: int = base_note + COMPUTER_KEYS[physical_keycode]
	return note if note <= 127 else -1


static func _white_index(offset: int) -> int:
	var index := 0
	for i in offset:
		if not is_black(i):
			index += 1
	return index


static func key_rect(offset: int, size: Vector2) -> Rect2:
	var white := size.x / WHITE_COUNT
	if is_black(offset):
		var width := white * BLACK_WIDTH
		return Rect2(_white_index(offset) * white - width / 2.0, 0.0, width, size.y * BLACK_HEIGHT)
	return Rect2(_white_index(offset) * white, 0.0, white, size.y)


# The offset of the key under pos, or -1 outside the strip.
static func offset_at(pos: Vector2, size: Vector2) -> int:
	if size.x <= 0.0 or size.y <= 0.0 or not Rect2(Vector2.ZERO, size).has_point(pos):
		return -1
	# Black keys lie on top of the white ones.
	for offset in KEY_COUNT:
		if is_black(offset) and key_rect(offset, size).has_point(pos):
			return offset
	for offset in KEY_COUNT:
		if not is_black(offset) and key_rect(offset, size).has_point(pos):
			return offset
	return -1


# What to draw on the key: the character it types, as names like "Semicolon" do not fit.
static func key_label(keycode: int) -> String:
	return String.chr(keycode) if keycode < KEY_SPECIAL else OS.get_keycode_string(keycode)
