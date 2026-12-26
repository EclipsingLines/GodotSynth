@tool
extends RefCounted
## Turns a recorded take into pattern lines of a cue. No editor and no nodes.
##
## A note is {on, off, note, velocity}: on and off in cycles (bars) since recording began, the
## velocity 0 to 1. [method build] puts them on a grid and writes them the way the MIDI import does
## ([CueMidiImport]: voices, bars, <...>, "@" weights, legato(), velocity()).

const Import = preload("res://addons/godot_synth/cue/cue_midi_import.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

const GRIDS: Array[String] = ["auto", "8", "16", "triplet"]
## Units per beat: the grids "auto" and "triplet" choose from all divide it.
const PER_BEAT := 24
## For "auto" and "triplet", which parts a beat may be cut into, and what each costs (in beats).
## The finer grid has to fit that much better to be chosen.
const PENALTY := {1: 0.0, 2: 0.01, 3: 0.035, 4: 0.03, 6: 0.08, 8: 0.09}
## The furthest, in beats, a note may be from the grid chosen for its beat (where one is that close).
const REACH := 0.09
## A note this far before recording began, in beats, is still the first downbeat on any grid.
const EARLY := 0.25
## A note held for this part of the way to the next one is written up to it.
const LEGATO := 0.7
## Velocities (of 127) that all lie within this are written as one.
const EVEN := 20


## Options: instrument (needed), catalog (a [CueCatalog], needed), bars (the length of the loop),
## grid ("auto", "triplet", or a number of steps per bar), beats and beat_unit (the meter, 4 and 4),
## offset (the whole bar of the loop at which recording began), flats (true).
##
## Returns {ok, error, lines: PackedStringArray, text, notes, moved, warnings}. notes are those
## written, on and off in cycles from the start of the loop. moved counts the notes whose start the
## grid changed by more than 1/192 bar.
static func build(take: Array, options: Dictionary) -> Dictionary:
	var instrument: String = options.get("instrument", "")
	var catalog: CueCatalog = options.get("catalog")
	var warnings: Array[String] = []
	if catalog == null or not catalog.has_instrument(instrument):
		return _failed("there is no instrument '%s'" % instrument, warnings)
	var bars := maxi(1, int(options.get("bars", 1)))
	var beats := maxi(1, int(options.get("beats", 4)))
	var grid := str(options.get("grid", "auto"))
	var fixed := int(grid) if grid.is_valid_int() else 0
	if grid not in ["auto", "triplet"] and (fixed < 1 or fixed > Import.MAX_STEPS):
		return _failed("the grid is auto, triplet or a number of steps per bar, not '%s'" % grid, warnings)
	var unit := fixed if fixed > 0 else PER_BEAT * beats
	var total := bars * unit
	var drums := catalog.role(instrument) == "drums"

	var raw: Array[Dictionary] = []
	var before := 0
	var out_of_range := 0
	for note: Dictionary in take:
		var key := int(note["note"])
		if key < 0 or key > 127:
			out_of_range += 1
		elif float(note["on"]) * beats < -EARLY and (fixed == 0 or roundf(float(note["on"]) * fixed) < 0.0):
			before += 1
		else:
			raw.append(note)
	if out_of_range > 0:
		warnings.append("notes outside MIDI 0 to 127 are left out: %d" % out_of_range)
	if before > 0:
		warnings.append("notes played before the count-in ended are left out: %d" % before)
	if raw.is_empty():
		return _failed("nothing was played, so there is nothing to insert", warnings)

	var chosen := {} if fixed > 0 else _beat_grids(raw, beats, grid == "triplet")
	var shift := posmod(int(options.get("offset", 0)), bars) * unit
	var moved := 0
	var cut := 0
	var found := {}   # [on, key] -> {on, off, key, velocity, held}
	for note: Dictionary in raw:
		var position: float = float(note["on"]) * unit
		var step := 1
		var on := 0
		if fixed > 0:
			on = roundi(position)
		else:
			var b: float = float(note["on"]) * beats
			var beat := _beat_of(b)
			step = PER_BEAT / int(chosen[beat])
			on = beat * PER_BEAT + roundi((b - beat) * PER_BEAT / step) * step
		if absf(position - on) > unit / 192.0:
			moved += 1
		on = posmod(maxi(on, 0) + shift, total)
		var held: float = maxf(0.0, (float(note["off"]) - float(note["on"])) * unit)
		var off := on + maxi(1, roundi(held / step)) * step
		var key := int(note["note"])
		var velocity := clampi(roundi(float(note.get("velocity", 0.8)) * 127.0), 1, 127)
		var same: Array = [on, 0 if drums else key]
		if found.has(same):
			warnings.append("two strikes of one note fell on one step: written once")
			found[same]["off"] = maxi(found[same]["off"], off)
			found[same]["velocity"] = maxi(found[same]["velocity"], velocity)
		else:
			found[same] = {"on": on, "off": off, "key": key, "velocity": velocity, "held": held, "step": step}
	var notes: Array[Dictionary] = []
	notes.assign(found.values())
	notes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["on"] < b["on"] if a["on"] != b["on"] else a["key"] < b["key"])

	# Lengths: up to the next note where the key was held nearly that long.
	var onsets: Array = notes.map(func(note: Dictionary) -> int: return note["on"])
	for note: Dictionary in notes:
		var index := onsets.bsearch(note["on"], false)
		var next: int = onsets[index] if index < onsets.size() else total
		var slot: int = next - note["on"]
		var slack := maxi(note["step"], unit / (beats * 4))
		if note["held"] >= LEGATO * slot and note["held"] <= slot + slack:
			note["off"] = next
		if note["off"] > total:
			if note["off"] - total > note["step"]:
				cut += 1
			note["off"] = total
	# The same key again ends the note before it.
	var sounding := {}
	for note: Dictionary in notes:
		var last: Dictionary = sounding.get(note["key"], {})
		if not last.is_empty() and last["off"] > note["on"]:
			last["off"] = note["on"]
		sounding[note["key"]] = note
	# Keys of one chord let go a step apart are one chord.
	var first := 0
	for i in range(1, notes.size() + 1):
		if i < notes.size() and notes[i]["on"] == notes[first]["on"]:
			continue
		var low: int = total
		var high := 0
		for k in range(first, i):
			low = mini(low, notes[k]["off"])
			high = maxi(high, notes[k]["off"])
		if high - low <= notes[first]["step"]:
			for k in range(first, i):
				notes[k]["off"] = high
		first = i
	if cut > 0:
		warnings.append("notes held over the end of the loop are cut there: %d" % cut)
	_even_out(notes)

	var numerator := beats
	var flats: bool = options.get("flats", true)
	var checker := catalog.validator_catalog()
	var lines := PackedStringArray()
	# Where a cue could not afford the take as written, it is written more compactly.
	for compact in 3:
		if compact == 2:
			# The last resort: one velocity.
			notes = Import._evened(notes, 2)
		lines = PackedStringArray()
		if drums:
			lines.append(Import._drum_line(notes, instrument, 0.0, false, unit, bars, numerator))
		else:
			var voices: Array[Array] = Import._voices(notes, flats, compact > 0)
			if voices.size() > Import.MAX_VOICES:
				return _failed("more notes overlap than a cue can hold", warnings)
			for voice: Array in voices:
				var events: Array[Dictionary] = []
				events.assign(voice)
				lines.append(Import._voice_line(events, instrument, unit, bars, numerator, compact > 0))
		var meter := "" if beats == 4 and int(options.get("beat_unit", 4)) == 4 else " %d/%d" % [beats, int(options.get("beat_unit", 4))]
		var trial := "tempo 120%s\nstate take:\n%s\n" % [meter, indented(lines)]
		var errors: Array = (CheckerScript.check_source(trial, "take", checker)["diagnostics"] as Array).filter(
				func(d: Dictionary) -> bool: return d["severity"] == "error")
		if errors.is_empty():
			break
		if compact > 1 or not String(errors[0]["code"]).begins_with("E_LIMIT"):
			return _failed("the take cannot be written as a cue (%s): record fewer bars or notes" % errors[0]["message"], warnings)

	var written: Array[Dictionary] = []
	for note: Dictionary in notes:
		written.append({"on": float(note["on"]) / unit, "off": float(note["off"]) / unit,
				"note": note["key"], "velocity": note["velocity"] / 127.0})
	return {"ok": true, "error": "", "lines": lines, "text": "\n".join(lines), "notes": written,
			"moved": moved, "warnings": warnings}


## The lines as they stand in a state.
static func indented(lines: PackedStringArray) -> String:
	var out := PackedStringArray()
	for line: String in lines:
		out.append("  " + line)
	return "\n".join(out)


static func _failed(message: String, warnings: Array[String]) -> Dictionary:
	return {"ok": false, "error": message, "lines": PackedStringArray(), "text": "", "notes": [],
			"moved": 0, "warnings": warnings}


# The beat a position (in beats) belongs to: just before a beat it is that beat's.
static func _beat_of(position: float) -> int:
	return floori(position + 0.1)


# beat -> the parts it is cut into, chosen by how far its notes are from each grid.
static func _beat_grids(notes: Array[Dictionary], beats: int, triplets: bool) -> Dictionary:
	var by_beat := {}
	for note: Dictionary in notes:
		var position: float = float(note["on"]) * beats
		(by_beat.get_or_add(_beat_of(position), []) as Array).append(position - _beat_of(position))
	var chosen := {}
	for beat: int in by_beat:
		var best := 0
		var best_cost := INF
		for parts: int in ([1, 3, 6] if triplets else PENALTY.keys()):
			var sum := 0.0
			var worst := 0.0
			for at: float in by_beat[beat]:
				var off := absf(at - roundf(at * parts) / parts)
				sum += off * off
				worst = maxf(worst, off)
			var cost: float = sqrt(sum / by_beat[beat].size()) + PENALTY[parts]
			# A grid that leaves a note out of reach only counts where none is in reach.
			if worst > REACH:
				cost += 10.0
			if cost < best_cost:
				best_cost = cost
				best = parts
		chosen[beat] = best
	return chosen


# Nobody strikes two keys alike: near velocities are one, others go to steps of 16.
static func _even_out(notes: Array[Dictionary]) -> void:
	var low := 127
	var high := 0
	var sum := 0
	for note: Dictionary in notes:
		low = mini(low, note["velocity"])
		high = maxi(high, note["velocity"])
		sum += note["velocity"]
	for note: Dictionary in notes:
		note["velocity"] = roundi(float(sum) / notes.size()) if high - low <= EVEN \
				else clampi(snappedi(note["velocity"], 16), 1, 127)
