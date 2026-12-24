class_name SynthMidiFile
extends RefCounted
## Builds a Standard MIDI File (format 1): a first track with the title, tempos, time signatures
## and markers, then one track per [method add_track]. Times are in ticks from the start,
## [member ticks_per_quarter] to a quarter note.
##
## Notes of one key on one channel that overlap are cut apart when the file is built, the earlier
## one ending where the next starts, so that a program reading the file cannot mix up their ends.
## Two that start on the same tick become one.

const MAX_TICK := 0x0FFFFFFF
const MAX_TEMPO := 0xFFFFFF
const NOTE_OFF_VELOCITY := 64

## Name of the sequence, written to the first track.
var title := ""
var ticks_per_quarter := 960
## The first track lasts at least until this tick, and every other one until its last note.
var end_tick := 0

var _conductor: Array[Dictionary] = []   # {tick, data: PackedByteArray}
var _tracks: Array[Dictionary] = []      # {name, notes: Array[Dictionary]}


## A tempo from [param tick] on, in microseconds per quarter note (500000 is 120 BPM).
func add_tempo(tick: int, usec_per_quarter: int) -> void:
	var usec := clampi(usec_per_quarter, 1, MAX_TEMPO)
	_add_meta(tick, 0x51, PackedByteArray([usec >> 16, (usec >> 8) & 0xFF, usec & 0xFF]))


## [param denominator] is the note value (4 for quarters) and must be a power of two.
func add_time_signature(tick: int, numerator: int, denominator: int = 4) -> void:
	var power := 0
	while (1 << power) < denominator and power < 7:
		power += 1
	_add_meta(tick, 0x58, PackedByteArray([clampi(numerator, 1, 255), power, 24, 8]))


func add_marker(tick: int, text: String) -> void:
	_add_meta(tick, 0x06, text.to_utf8_buffer())


## Returns the index for [method add_note].
func add_track(name: String) -> int:
	_tracks.append({"name": name, "notes": [] as Array[Dictionary]})
	return _tracks.size() - 1


## [param channel] is 0 to 15 (channel 10 of a DAW is 9), [param key] 0 to 127 and
## [param velocity] 1 to 127. A note lasts at least one tick.
func add_note(track: int, channel: int, key: int, velocity: int, on_tick: int, off_tick: int) -> void:
	if track < 0 or track >= _tracks.size() or key < 0 or key > 127 or channel < 0 or channel > 15:
		push_error("SynthMidiFile: no such track, channel or key")
		return
	var on := clampi(on_tick, 0, MAX_TICK - 1)
	(_tracks[track]["notes"] as Array[Dictionary]).append({
		"track": track,
		"channel": channel,
		"key": key,
		"velocity": clampi(velocity, 1, 127),
		"on": on,
		"off": clampi(off_tick, on + 1, MAX_TICK),
	})


## The notes the file gets: those that start on one tick as one are counted once.
func get_note_count() -> int:
	return _separated_notes().size()


func to_bytes() -> PackedByteArray:
	var bytes := "MThd".to_ascii_buffer()
	_append_u32(bytes, 6)
	_append_u16(bytes, 1)
	_append_u16(bytes, _tracks.size() + 1)
	_append_u16(bytes, clampi(ticks_per_quarter, 1, 0x7FFF))

	var first: Array[Dictionary] = []
	if not title.is_empty():
		first.append({"tick": 0, "order": 0, "data": _meta(0x03, title.to_utf8_buffer())})
	for event: Dictionary in _conductor:
		first.append({"tick": event["tick"], "order": 1, "data": event["data"]})
	_append_track(bytes, first, end_tick)

	var notes := _separated_notes()
	for index in _tracks.size():
		var events: Array[Dictionary] = [
			{"tick": 0, "order": 0, "data": _meta(0x03, String(_tracks[index]["name"]).to_utf8_buffer())}]
		for note: Dictionary in notes:
			if note["track"] != index:
				continue
			var channel: int = note["channel"]
			# Ends come before starts of the same tick.
			events.append({"tick": note["on"], "order": 3,
					"data": PackedByteArray([0x90 | channel, note["key"], note["velocity"]])})
			events.append({"tick": note["off"], "order": 2,
					"data": PackedByteArray([0x80 | channel, note["key"], NOTE_OFF_VELOCITY])})
		_append_track(bytes, events, 0)
	return bytes


func save(path: String) -> Error:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_buffer(to_bytes())
	var error := file.get_error()
	file.close()
	return error


## A variable-length quantity: seven bits to a byte, the high bit set on all but the last.
static func variable_length(value: int) -> PackedByteArray:
	var rest := clampi(value, 0, MAX_TICK)
	var out := PackedByteArray([rest & 0x7F])
	rest >>= 7
	while rest > 0:
		out.insert(0, 0x80 | (rest & 0x7F))
		rest >>= 7
	return out


# Copies of the notes, with no two of one channel and key sounding at once.
func _separated_notes() -> Array[Dictionary]:
	var by_key := {} # channel * 128 + key -> Array[Dictionary]
	for track: Dictionary in _tracks:
		for note: Dictionary in track["notes"]:
			var of_key: Array = by_key.get_or_add(int(note["channel"]) * 128 + int(note["key"]), [])
			of_key.append(note.duplicate())
	var out: Array[Dictionary] = []
	for of_key: Array in by_key.values():
		of_key.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a["on"] < b["on"] if a["on"] != b["on"] else a["track"] < b["track"])
		var previous: Dictionary = {}
		for note: Dictionary in of_key:
			if not previous.is_empty() and note["on"] == previous["on"]:
				previous["off"] = maxi(previous["off"], note["off"])
				previous["velocity"] = maxi(previous["velocity"], note["velocity"])
				continue
			if not previous.is_empty() and previous["off"] >= note["on"]:
				previous["off"] = note["on"]
				# In another track the order of the two on one tick is the reader's choice.
				if previous["track"] != note["track"] and note["on"] - 1 > previous["on"]:
					previous["off"] = note["on"] - 1
			out.append(note)
			previous = note
	return out


func _add_meta(tick: int, type: int, data: PackedByteArray) -> void:
	_conductor.append({"tick": clampi(tick, 0, MAX_TICK), "data": _meta(type, data)})


static func _meta(type: int, data: PackedByteArray) -> PackedByteArray:
	var out := PackedByteArray([0xFF, type])
	out.append_array(variable_length(data.size()))
	out.append_array(data)
	return out


static func _append_track(bytes: PackedByteArray, events: Array[Dictionary], at_least: int) -> void:
	# The index keeps events of one tick and kind in the order they were added.
	for i in events.size():
		events[i]["index"] = i
	events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["tick"] != b["tick"]:
			return a["tick"] < b["tick"]
		if a["order"] != b["order"]:
			return a["order"] < b["order"]
		return a["index"] < b["index"])
	var body := PackedByteArray()
	var now := 0
	for event: Dictionary in events:
		body.append_array(variable_length(int(event["tick"]) - now))
		body.append_array(event["data"])
		now = event["tick"]
	body.append_array(variable_length(maxi(now, at_least) - now))
	body.append_array(PackedByteArray([0xFF, 0x2F, 0x00]))
	bytes.append_array("MTrk".to_ascii_buffer())
	_append_u32(bytes, body.size())
	bytes.append_array(body)


static func _append_u16(bytes: PackedByteArray, value: int) -> void:
	bytes.append((value >> 8) & 0xFF)
	bytes.append(value & 0xFF)


static func _append_u32(bytes: PackedByteArray, value: int) -> void:
	_append_u16(bytes, value >> 16)
	_append_u16(bytes, value)
