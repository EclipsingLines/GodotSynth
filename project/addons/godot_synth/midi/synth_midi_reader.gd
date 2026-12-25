class_name SynthMidiReader
extends RefCounted
## Reads a Standard MIDI File (format 0 or 1) into plain data. The file may come from anywhere: a
## broken one gives a message with the place in it, never a script error.
##
## [method read] returns a [Dictionary]: [code]ok[/code] and [code]error[/code], and for a file that
## could be read [code]format[/code], [code]ticks_per_quarter[/code], [code]tempos[/code]
## ({tick, usec}, microseconds per quarter note), [code]signatures[/code]
## ({tick, numerator, denominator}), [code]keys[/code] ({tick, sharps, minor}), [code]markers[/code]
## ({tick, text}), [code]warnings[/code] and [code]tracks[/code], each {name, end_tick, notes,
## programs, bends, controllers}. A note is {channel, key, velocity, on, off}, channels from 0,
## times in ticks from the start. "programs" maps a channel to its first program, "controllers" a
## controller number to how often it occurs. SysEx, other meta events and unknown chunks are
## skipped.

const MAX_BYTES := 8 * 1024 * 1024
## Events of all tracks together.
const MAX_EVENTS := 200000
const MAX_TRACKS := 256
const MAX_TEXT := 256
const MAX_TICK := 0x0FFFFFFF


static func read_file(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _failed("cannot read " + path)
	if file.get_length() > MAX_BYTES:
		return _failed("the file is larger than %d bytes" % MAX_BYTES)
	return read(file.get_buffer(file.get_length()))


static func read(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() > MAX_BYTES:
		return _failed("the file is larger than %d bytes" % MAX_BYTES)
	if bytes.size() < 14 or bytes.slice(0, 4) != "MThd".to_ascii_buffer():
		return _failed("not a Standard MIDI File (it does not start with MThd)")
	var header_length := _u32(bytes, 4)
	if header_length < 6 or header_length > bytes.size() - 8:
		return _failed("byte 4: the header says it is %d bytes long" % header_length)
	var format := (bytes[8] << 8) | bytes[9]
	var declared := (bytes[10] << 8) | bytes[11]
	var division := (bytes[12] << 8) | bytes[13]
	if format > 1:
		return _failed("MIDI format %d is not supported: save the file as format 0 or 1" % format)
	if division & 0x8000 != 0:
		return _failed("the file counts time in SMPTE frames, not in beats: export it with ticks per quarter note")
	if division == 0:
		return _failed("byte 12: 0 ticks per quarter note")
	if declared > MAX_TRACKS:
		return _failed("byte 10: %d tracks, more than the %d that are read" % [declared, MAX_TRACKS])

	var out := {"ok": true, "error": "", "format": format, "ticks_per_quarter": division,
			"tempos": [] as Array[Dictionary], "signatures": [] as Array[Dictionary],
			"keys": [] as Array[Dictionary], "markers": [] as Array[Dictionary],
			"tracks": [] as Array[Dictionary], "warnings": [] as Array[String]}
	var tracks: Array[Dictionary] = out["tracks"]
	var count := [0]   # events so far
	var unclosed := 0
	var position := 8 + header_length
	while tracks.size() < declared:
		if position + 8 > bytes.size():
			return _failed("byte %d: the file ends after %d of its %d tracks" % [position, tracks.size(), declared])
		var length := _u32(bytes, position + 4)
		if length > bytes.size() - position - 8:
			return _failed("byte %d: a chunk says it is %d bytes long, but %d are left" % [position + 4, length, bytes.size() - position - 8])
		if bytes.slice(position, position + 4) == "MTrk".to_ascii_buffer():
			var track := _read_track(bytes, position + 8, position + 8 + length, out, count)
			if track.has("error"):
				return _failed(track["error"])
			unclosed += int(track["unclosed"])
			track.erase("unclosed")
			tracks.append(track)
		position += 8 + length
	if unclosed > 0:
		(out["warnings"] as Array[String]).append("%d notes never end; they end with their track" % unclosed)
	for list: String in ["tempos", "signatures", "keys", "markers"]:
		# Events of one tick stay in the order of the file.
		var events: Array[Dictionary] = out[list]
		for i in events.size():
			events[i]["index"] = i
		events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a["tick"] < b["tick"] if a["tick"] != b["tick"] else a["index"] < b["index"])
		for event: Dictionary in events:
			event.erase("index")
	return out


# The events between `from` and `end`. {error} or the track.
static func _read_track(bytes: PackedByteArray, from: int, end: int, out: Dictionary, count: Array) -> Dictionary:
	var notes: Array[Dictionary] = []
	var track := {"name": "", "end_tick": 0, "notes": notes, "programs": {}, "bends": 0,
			"controllers": {}, "unclosed": 0}
	var open := {}   # channel * 128 + key -> Array of indices into notes, the oldest first
	var position := from
	var tick := 0
	var status := 0
	while position < end:
		count[0] += 1
		if count[0] > MAX_EVENTS:
			return {"error": "byte %d: the file has more than %d events, which is the limit" % [position, MAX_EVENTS]}
		var delta := _variable(bytes, position, end)
		if delta.x < 0:
			return {"error": "byte %d: a time that does not end" % position}
		tick += delta.x
		position = delta.y
		if tick > MAX_TICK:
			return {"error": "byte %d: the track is longer than %d ticks" % [position, MAX_TICK]}
		if position >= end:
			return {"error": "byte %d: the track ends inside an event" % position}
		var first := bytes[position]
		if first == 0xFF or first == 0xF0 or first == 0xF7:
			position += 1
			var type := -1
			if first == 0xFF:
				if position >= end:
					return {"error": "byte %d: the track ends inside an event" % position}
				type = bytes[position]
				position += 1
			var length := _variable(bytes, position, end)
			if length.x < 0 or length.x > end - length.y:
				return {"error": "byte %d: an event is longer than what is left of its track" % position}
			position = length.y
			status = 0
			if type == 0x2F:
				break
			if type >= 0:
				_meta(type, bytes.slice(position, position + length.x), tick, track, out)
			position += length.x
			continue
		if first & 0x80 != 0:
			if first >= 0xF0:
				return {"error": "byte %d: status %d does not belong in a file" % [position, first]}
			status = first
			position += 1
		elif status == 0:
			return {"error": "byte %d: data where a status byte has to be" % position}
		var kind := status & 0xF0
		var channel := status & 0x0F
		var size := 1 if kind == 0xC0 or kind == 0xD0 else 2
		if size > end - position:
			return {"error": "byte %d: the track ends inside an event" % position}
		var a := bytes[position]
		var b := bytes[position + 1] if size == 2 else 0
		if a > 127 or b > 127:
			return {"error": "byte %d: a data byte above 127" % position}
		position += size
		match kind:
			0x90 when b > 0:
				var list: Array = open.get_or_add(channel * 128 + a, [])
				list.append(notes.size())
				notes.append({"channel": channel, "key": a, "velocity": b, "on": tick, "off": -1})
			0x80, 0x90:
				var list: Array = open.get(channel * 128 + a, [])
				if not list.is_empty():
					notes[list.pop_front()]["off"] = tick
			0xB0:
				track["controllers"][a] = int(track["controllers"].get(a, 0)) + 1
			0xC0:
				if not (track["programs"] as Dictionary).has(channel):
					track["programs"][channel] = a
			0xE0:
				# A wheel at rest changes nothing.
				if a != 0 or b != 0x40:
					track["bends"] += 1
	track["end_tick"] = tick
	for note: Dictionary in notes:
		if note["off"] < 0:
			note["off"] = tick
			track["unclosed"] += 1
	return track


static func _meta(type: int, data: PackedByteArray, tick: int, track: Dictionary, out: Dictionary) -> void:
	match type:
		0x03:
			if String(track["name"]).is_empty():
				track["name"] = _text(data)
		0x06:
			out["markers"].append({"tick": tick, "text": _text(data)})
		0x51 when data.size() == 3:
			var usec := (data[0] << 16) | (data[1] << 8) | data[2]
			if usec > 0:
				out["tempos"].append({"tick": tick, "usec": usec})
		0x58 when data.size() >= 2:
			if data[0] > 0 and data[1] < 8:
				out["signatures"].append({"tick": tick, "numerator": data[0], "denominator": 1 << data[1]})
		0x59 when data.size() == 2:
			var sharps := data[0] - 256 if data[0] > 127 else int(data[0])
			out["keys"].append({"tick": tick, "sharps": clampi(sharps, -7, 7), "minor": data[1] == 1})


# A variable-length quantity at `position`: its value and where it ends, or a value of -1.
static func _variable(bytes: PackedByteArray, position: int, end: int) -> Vector2i:
	var value := 0
	for i in 4:
		if position + i >= end:
			break
		value = (value << 7) | (bytes[position + i] & 0x7F)
		if bytes[position + i] & 0x80 == 0:
			return Vector2i(value, position + i + 1)
	return Vector2i(-1, position)


# One line of text: UTF-8 where it is that, else Latin-1, without control characters.
static func _text(data: PackedByteArray) -> String:
	var short := data.slice(0, MAX_TEXT)
	var utf8 := _is_utf8(short)
	var text := ""
	if utf8:
		var clean := PackedByteArray()
		for byte: int in short:
			if byte >= 32 and byte != 127:
				clean.append(byte)
		text = clean.get_string_from_utf8()
	else:
		for byte: int in short:
			if byte >= 32 and (byte < 127 or byte >= 160):
				text += String.chr(byte)
	return text.strip_edges()


static func _is_utf8(data: PackedByteArray) -> bool:
	var i := 0
	while i < data.size():
		var byte := data[i]
		var more := 0
		var code := byte
		var least := 0
		if byte >= 0xF0 and byte <= 0xF4:
			more = 3
			code = byte & 0x07
			least = 0x10000
		elif byte >= 0xE0 and byte <= 0xEF:
			more = 2
			code = byte & 0x0F
			least = 0x800
		elif byte >= 0xC2 and byte <= 0xDF:
			more = 1
			code = byte & 0x1F
			least = 0x80
		elif byte >= 0x80:
			return false
		if i + more >= data.size():
			return false
		for k in more:
			if data[i + 1 + k] & 0xC0 != 0x80:
				return false
			code = (code << 6) | (data[i + 1 + k] & 0x3F)
		if code < least or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF):
			return false
		i += more + 1
	return true


static func _u32(bytes: PackedByteArray, position: int) -> int:
	return (bytes[position] << 24) | (bytes[position + 1] << 16) | (bytes[position + 2] << 8) | bytes[position + 3]


static func _failed(message: String) -> Dictionary:
	return {"ok": false, "error": message}
