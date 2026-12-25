class_name CueMidiExport
extends RefCounted
## Writes what a cue played in [method CueRenderer.render] as a [SynthMidiFile].
##
## A cycle is one bar. The file has one track per instrument. Instruments with the role "drums"
## are on channel 10 with General MIDI percussion keys, chosen by name; the others take the other
## channels in the order of their names, and share them past 15. The velocity is that of the note
## times its "gain". Fades, ducks, bound gains, other controls and notes of a layer that is off
## are not written, and a silent instrument has no notes.

const MidiFile = preload("res://addons/godot_synth/midi/synth_midi_file.gd")

const PPQ := 960
const DRUM_CHANNEL := 9
## A tempo of the cue is written as it is where the file then drifts no further than this.
const NOMINAL_TEMPO_SEC := 0.0001
## The General MIDI key of a drum instrument, by the first of these its name has: a whole word
## (the name split at "_" and digits) or, for the longer ones, a part of it.
const DRUM_WORDS: Array = [
	["openhat", 46], ["ohat", 46], ["oh", 46], ["kick", 36], ["bd", 36], ["snare", 38], ["sd", 38],
	["rim", 37], ["clap", 39], ["hat", 42], ["hh", 42], ["crash", 49], ["cymbal", 49], ["ride", 51],
	["cowbell", 56], ["tom", 45],
]
const DRUM_PARTS: Array[String] = ["openhat", "kick", "snare", "clap", "hat", "crash", "cymbal", "cowbell"]
## A drum instrument with none of those words keeps its note where General MIDI has percussion,
## and else gets this key (side stick).
const DRUM_FALLBACK := 37


## [param result] is a successful [method CueRenderer.render] result. Returns {file: SynthMidiFile,
## notes: int, skipped: int}, "notes" being those in the file and "skipped" those outside 0 to 127.
static func build(result: Dictionary, catalog: CueCatalog, title: String = "") -> Dictionary:
	var file: MidiFile = MidiFile.new()
	file.title = title
	file.ticks_per_quarter = PPQ
	var sample_rate := float(result["sample_rate"])
	var beats := maxi(1, int(result["beats"]))
	var tempo := _tempo_course(result["tempo_map"], sample_rate, beats)
	file.add_time_signature(0, beats, 4)
	var written := 0
	for piece: Dictionary in tempo:
		if piece["usec"] != written:
			written = piece["usec"]
			file.add_tempo(piece["tick"], written)
	file.end_tick = roundi(float(result["duration_cycles"]) * beats * PPQ)
	for section: Dictionary in result["sections"]:
		var text := String(section["state"])
		if String(section.get("part", "body")) != "body":
			text += " (" + String(section["part"]) + ")"
		file.add_marker(_tick(tempo, int(section["start_frame"]) / sample_rate), text)

	var notes := {} # instrument -> Array of note events
	for event: Dictionary in result["events"]:
		if event["type"] != "note" or float(event["velocity"]) <= 0.0:
			continue
		var track := String(event["track"])
		var of_instrument: Array = notes.get_or_add(track.substr(track.rfind("/") + 1), [])
		of_instrument.append(event)
	var instruments := notes.keys()
	instruments.sort()
	var next_channel := 0
	var skipped := 0
	for instrument: String in instruments:
		var drums := catalog.role(instrument) == "drums"
		var channel := DRUM_CHANNEL
		if not drums:
			channel = next_channel % 15
			if channel >= DRUM_CHANNEL:
				channel += 1
			next_channel += 1
		var index := file.add_track(instrument)
		for event: Dictionary in notes[instrument]:
			# Rounded as the render rounds it.
			var key := roundi(float(event["note"]))
			if drums:
				key = drum_key(instrument, key)
			if key < 0 or key > 127:
				skipped += 1
				continue
			file.add_note(index, channel, key, clampi(roundi(float(event["velocity"]) * 127.0), 1, 127),
					_tick(tempo, int(event["on_frame"]) / sample_rate),
					_tick(tempo, int(event["off_frame"]) / sample_rate))
	return {"file": file, "notes": file.get_note_count(), "skipped": skipped}


static func drum_key(instrument: String, note: int) -> int:
	var name := instrument.to_lower()
	var words := RegEx.create_from_string("[a-z]+").search_all(name).map(
			func(found: RegExMatch) -> String: return found.get_string())
	for entry: Array in DRUM_WORDS:
		var word: String = entry[0]
		if word in words or (word in DRUM_PARTS and word in name.replace("_", "")):
			return entry[1]
	return note if note >= 35 and note <= 81 else DRUM_FALLBACK


# The render's tempo map as the file has it: {tick, sec, usec} per stretch of one tempo. Each
# tempo is chosen to end where the render's segment does, so that rounding does not add up.
static func _tempo_course(segments: Array, sample_rate: float, beats: int) -> Array[Dictionary]:
	var starts: Array[Dictionary] = []
	for segment: Dictionary in segments:
		var start := {"tick": roundi(float(segment["start_cycle"]) * beats * PPQ),
				"sec": int(segment["start_frame"]) / sample_rate,
				"usec": 1.0e6 / (float(segment["cps"]) * beats)}
		if not starts.is_empty() and starts.back()["tick"] >= start["tick"]:
			starts.back()["usec"] = start["usec"]
		else:
			starts.append(start)
	var out: Array[Dictionary] = []
	var sec := 0.0
	for i in starts.size():
		var tick: int = starts[i]["tick"]
		var usec := roundi(starts[i]["usec"])
		var quarters := 0.0
		if i + 1 < starts.size():
			quarters = float(int(starts[i + 1]["tick"]) - tick) / PPQ
			var target: float = starts[i + 1]["sec"]
			if absf(sec + quarters * usec * 1.0e-6 - target) > NOMINAL_TEMPO_SEC:
				usec = roundi((target - sec) * 1.0e6 / quarters)
		usec = clampi(usec, 1, MidiFile.MAX_TEMPO)
		out.append({"tick": tick, "sec": sec, "usec": usec})
		sec += quarters * usec * 1.0e-6
	return out


# The tick at which the file is [param sec] seconds in.
static func _tick(tempo: Array[Dictionary], sec: float) -> int:
	var low := 0
	var high := tempo.size() - 1
	while low < high:
		var middle := (low + high + 1) / 2
		if float(tempo[middle]["sec"]) <= sec:
			low = middle
		else:
			high = middle - 1
	var piece: Dictionary = tempo[low]
	return int(piece["tick"]) + roundi((sec - float(piece["sec"])) * 1.0e6 / int(piece["usec"]) * PPQ)
