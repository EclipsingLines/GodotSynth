@tool
extends RefCounted
## Turns a recorded take into pattern lines of a cue. No editor and no nodes.
##
## A note is {on, off, note, velocity}: on and off in cycles (bars) since recording began, the
## velocity 0 to 1. [method build] puts them on a grid and writes them the way the MIDI import does
## ([CueMidiImport]: voices, bars, <...>, "@" weights, legato(), velocity()).

const Import = preload("res://addons/godot_synth/cue/cue_midi_import.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

## The grid choices. The fixed ones are note values, so beats stay on them in every meter.
const GRIDS: Array[String] = ["auto", "8th", "16th", "8th triplet", "16th triplet"]
## How many of each fixed grid make a whole note.
const PER_WHOLE := {"8th": 8, "16th": 16, "8th triplet": 12, "16th triplet": 24}
## Units per quarter note. A bar is this many times its quarters.
const PER_QUARTER := 24
## The parts "auto" may cut a quarter note into: 1, 2, 4, 8 straight, 3 and 6 in triplets.
const PARTS: Array[int] = [1, 2, 3, 4, 6, 8]
## How usual each of PARTS is in music, whatever the take says: straight before triplets, and the
## finest rarest.
const USUAL: Array[float] = [1.0, 1.0, 0.5, 1.0, 0.25, 0.4]
## How loosely the player of a take may strike, in seconds (the deviation of a start), and how late
## they may be as a whole. "auto" takes the pair that explains the take best.
const SPREADS: Array[float] = [0.012, 0.02, 0.03]
const LAGS: Array[float] = [0.0, 0.01]
## How unusual a lag of this many seconds is, as one deviation.
const LAG_DEVIATION := 0.015
## What a grid counts for in the take before any note is looked at, in quarter notes that use it.
const PRIOR := 0.1
const ROUNDS := 6
## A note this far before recording began, in beats, is still the first downbeat on any grid.
const EARLY := 0.25
## A note held for this part of the way to the next one is written up to it.
const LEGATO := 0.7
## Velocities (of 127) that all lie within this are written as one.
const EVEN := 20


## Options: instrument (needed), catalog (a [CueCatalog], needed), bars (the length of the loop),
## grid (one of GRIDS), beats and beat_unit (the meter, 4 and 4), bpm (its beats per minute, 120),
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
	var beat_unit := maxi(1, int(options.get("beat_unit", 4)))
	var grid := str(options.get("grid", "auto"))
	if grid not in GRIDS:
		return _failed("the grid is one of %s, not '%s'" % [", ".join(GRIDS), grid], warnings)
	var quarters := beats * 4.0 / beat_unit
	var unit := roundi(PER_QUARTER * quarters)
	var total := bars * unit
	# The units between two points of a fixed grid, 0 for "auto".
	var fixed: float = PER_QUARTER * 4.0 / PER_WHOLE[grid] if grid != "auto" else 0.0
	var drums := catalog.role(instrument) == "drums"

	var raw: Array[Dictionary] = []
	var before := 0
	var out_of_range := 0
	for note: Dictionary in take:
		var key := int(note["note"])
		if key < 0 or key > 127:
			out_of_range += 1
		elif float(note["on"]) * beats < -EARLY and (fixed == 0.0 or roundf(float(note["on"]) * unit / fixed) < 0.0):
			before += 1
		else:
			raw.append(note)
	if out_of_range > 0:
		warnings.append("notes outside MIDI 0 to 127 are left out: %d" % out_of_range)
	if before > 0:
		warnings.append("notes played before the count-in ended are left out: %d" % before)
	if raw.is_empty():
		return _failed("nothing was played, so there is nothing to insert", warnings)

	var seconds_per_quarter := 60.0 / maxf(1.0, float(options.get("bpm", 120.0))) * beat_unit / 4.0
	var fit := {"grids": {}, "lag": 0.0} if fixed > 0.0 else _auto_grids(raw, quarters, seconds_per_quarter)
	var shift := posmod(int(options.get("offset", 0)), bars) * unit
	var moved := 0
	var cut := 0
	var found := {}   # [on, key] -> {on, off, key, velocity, held}
	for note: Dictionary in raw:
		var position: float = float(note["on"]) * unit
		var bar := 0
		var step: float = fixed
		if fixed == 0.0:
			var meant: float = float(note["on"]) - fit["lag"]
			var window := _window(meant, quarters)
			bar = window.x
			step = float(PER_QUARTER) / int(fit["grids"][window])
		else:
			bar = floori(float(note["on"]) + 0.5 * fixed / unit)
		# Counted from the start of its bar, so a grid that does not divide the bar starts anew.
		var on: int = bar * unit + mini(unit, roundi(roundf((position - fit["lag"] * unit - bar * unit) / step) * step))
		if absf(position - on) > unit / 192.0:
			moved += 1
		on = posmod(maxi(on, 0) + shift, total)
		var held: float = maxf(0.0, (float(note["off"]) - float(note["on"])) * unit)
		# Lengths do not depend on how coarse the starts of this quarter note are.
		var length_step: float = step
		if fixed == 0.0:
			var parts := roundi(PER_QUARTER / step)
			length_step = 4.0 if parts % 3 == 0 else minf(PER_QUARTER / 4.0, step)
		var off: int = on + maxi(1, roundi(maxf(1.0, roundf(held / length_step)) * length_step))
		var key := int(note["note"])
		var velocity := clampi(roundi(float(note.get("velocity", 0.8)) * 127.0), 1, 127)
		var same: Array = [on, 0 if drums else key]
		if found.has(same):
			var twice := "two strikes of one note fell on one step: written once"
			if twice not in warnings:
				warnings.append(twice)
			found[same]["off"] = maxi(found[same]["off"], off)
			found[same]["velocity"] = maxi(found[same]["velocity"], velocity)
		else:
			found[same] = {"on": on, "off": off, "key": key, "velocity": velocity, "held": held, "step": maxi(1, roundi(length_step))}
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
		var slack := maxi(note["step"], PER_QUARTER / 4)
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


# (bar, quarter note of the bar) a position in bars belongs to: just before one it is that one's.
static func _window(position: float, quarters: float) -> Vector2i:
	var bar := floori(position + 0.12 / quarters)
	return Vector2i(bar, floori((position - bar) * quarters + 0.12))


# {grids: window -> the parts its quarter note is cut into, lag: how late the take is, in bars}.
# Each grid is scored by how likely the starts are if they were meant on it: the player's own
# looseness around its points, each point as likely as any other. A finer grid has more points, so
# each is less likely: it wins only where a coarser one fits worse than that. The looseness and the
# lag are those of the whole take, and so is how often each grid is used: a quarter note is read
# unlike the rest only on evidence of its own.
static func _auto_grids(notes: Array[Dictionary], quarters: float, seconds: float) -> Dictionary:
	var best := {}
	var best_score := -INF
	for spread: float in SPREADS:
		for lag: float in LAGS:
			var fit := _fit(notes, quarters, spread / seconds, lag / seconds / quarters)
			var score: float = fit["score"] - 0.5 * pow(lag / LAG_DEVIATION, 2.0)
			if score > best_score:
				best_score = score
				best = fit
	return best


# The grids for a looseness `sigma` (in quarter notes) and a lag (in bars), and how likely the
# starts are then, as a logarithm.
static func _fit(notes: Array[Dictionary], quarters: float, sigma: float, lag: float) -> Dictionary:
	var windows := {}   # window -> the likelihood of its starts on each of PARTS
	for note: Dictionary in notes:
		var position: float = float(note["on"]) - lag
		var window := _window(position, quarters)
		var at: float = (position - window.x) * quarters - window.y
		var scores: Array = windows.get_or_add(window, PARTS.map(func(_parts: int) -> float: return 1.0))
		for i in PARTS.size():
			scores[i] *= _likelihood(at, PARTS[i], sigma)
	var share: Array = PARTS.map(func(_parts: int) -> float: return 1.0 / PARTS.size())
	var grids := {}
	var score := 0.0
	for round_number in ROUNDS:
		var used: Array = PARTS.map(func(_parts: int) -> float: return PRIOR)
		score = 0.0
		for window: Vector2i in windows:
			var weighed: Array = []
			var sum := 0.0
			for i in PARTS.size():
				weighed.append(USUAL[i] * share[i] * windows[window][i])
				sum += weighed[i]
			sum = maxf(sum, 1.0e-300)
			score += log(sum)
			var best := 0
			for i in PARTS.size():
				used[i] += weighed[i] / sum
				if weighed[i] > weighed[best]:
					best = i
			grids[window] = PARTS[best]
		var all := 0.0
		for count: float in used:
			all += count
		share = used.map(func(count: float) -> float: return count / all)
	return {"grids": grids, "lag": lag, "score": score}


# The density of a start at `at` quarter notes, next to 1 for a start anywhere.
static func _likelihood(at: float, parts: int, sigma: float) -> float:
	var spacing := 1.0 / parts
	var off := absf(at - roundf(at * parts) * spacing)
	var near := 0.0
	for k in range(-3, 4):
		near += exp(-0.5 * pow((off + k * spacing) / sigma, 2.0))
	return near * spacing / (sigma * sqrt(TAU)) + 0.001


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
