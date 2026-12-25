class_name CueMidiImport
extends RefCounted
## Writes the notes of a Standard MIDI File as a cue: one bar is one cycle, each marker starts a
## state, each voice of a track is a line.
##
## [method convert_file] and [method convert] return a [Dictionary]: [code]ok[/code],
## [code]source[/code] (the cue), [code]warnings[/code] (what was changed or left out),
## [code]error[/code] and [code]parts[/code]: one {id, name, channel, drums, notes, instrument} per
## track, or per channel of a track that uses several. A result that failed over the options has
## [code]usage[/code] true. The instrument "drums" reads a part's notes by General MIDI drum key.
##
## Options, all optional:
## [br]- [code]grid[/code]: "auto" (default), "straight", "triplet" or a number of steps per bar.
## [br]- [code]map[/code]: {part name or id: instrument}. An empty instrument leaves the part out.
## [br]- [code]tracks[/code]: names or ids of the only parts to import.
## [br]- [code]even_velocities[/code]: true writes one velocity per line.
## [br]- [code]catalog[/code]: a [CueCatalog]; without it the project's.
## [br]- [code]file[/code]: the name written in the header comment.

const Reader = preload("res://addons/godot_synth/midi/synth_midi_reader.gd")
const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const LibScript = preload("res://addons/godot_synth/cue/cue_lib.gd")
const MidiExportScript = preload("res://addons/godot_synth/cue/cue_midi_export.gd")

## How far from a grid point a note may start and still be on it, as a part of a bar.
const TOLERANCE := 1.0 / 192.0
## With a larger part of the notes off every grid than this, the file is refused.
const MAX_OFF_GRID := 0.05
const MAX_BARS := 512
const MAX_NOTES := 20000
const MAX_STEPS := 192
## The most lines one track may need in a state, for notes that overlap.
const MAX_VOICES := 32
const DRUM_CHANNEL := 9
## Track names that say drums, whatever the channel.
const DRUM_NAMES: Array[String] = ["drum", "drums", "drumkit", "percussion", "perc"]
## Words of a track name, and the role they stand for.
const ROLE_WORDS: Array = [["bass", "bass"], ["pad", "pad"], ["chord", "pad"], ["string", "pad"], ["arp", "arp"],
		["arpeggio", "arp"], ["arpeggiator", "arp"], ["pluck", "arp"], ["lead", "lead"], ["melody", "lead"], ["marker", "marker"]]
## Velocities (of 127) that differ no more than this are written as one.
const SAME_VELOCITY := 4
## A longer `<...>` is written as cat() with a bar on each line.
const LINE_LENGTH := 90

const NOTE_NAMES: Array[String] = ["c", "c#", "d", "d#", "e", "f", "f#", "g", "g#", "a", "a#", "b"]
const FLAT_NAMES: Array[String] = ["c", "db", "d", "eb", "e", "f", "gb", "g", "ab", "a", "bb", "b"]
const RESERVED: Array[String] = ["tempo", "seed", "let", "param", "state", "transition", "stinger",
		"bind", "on", "fade", "fill", "len", "now", "beat", "bar", "bars", "beats", "layer", "when",
		"margin", "sync", "intro", "outro", "skip", "key", "chords", "hold", "for", "duck"]
## General MIDI percussion: key -> [instrument, what it is, seconds it rings (0: as it is)].
const DRUMS := {
	35: ["kick", "kick", 0.0], 36: ["kick", "kick", 0.0], 37: ["snare", "side stick", 0.0],
	38: ["snare", "snare", 0.0], 39: ["snare", "clap", 0.0], 40: ["snare", "snare", 0.0],
	41: ["kick", "tom", 0.0], 42: ["hat", "hi-hat", 0.0], 43: ["kick", "tom", 0.0],
	44: ["hat", "hi-hat", 0.0], 45: ["kick", "tom", 0.0], 46: ["hat", "open hi-hat", 0.4],
	47: ["kick", "tom", 0.0], 48: ["kick", "tom", 0.0], 49: ["hat", "crash", 1.2],
	50: ["kick", "tom", 0.0], 51: ["hat", "ride", 0.6], 52: ["hat", "cymbal", 1.2],
	53: ["hat", "ride bell", 0.6], 55: ["hat", "splash", 0.8], 57: ["hat", "crash", 1.2],
	59: ["hat", "ride", 0.6],
}


static func convert_file(path: String, options: Dictionary = {}) -> Dictionary:
	var midi := Reader.read_file(path)
	var named := options.duplicate()
	named.get_or_add("file", path.get_file())
	return _convert_midi(midi, named)


static func convert(bytes: PackedByteArray, options: Dictionary = {}) -> Dictionary:
	return _convert_midi(Reader.read(bytes), options)


static func _convert_midi(midi: Dictionary, options: Dictionary) -> Dictionary:
	if not midi["ok"]:
		return _failed(midi["error"], [], [])
	var warnings: Array[String] = []
	warnings.assign(midi["warnings"])
	var catalog: CueCatalog = options.get("catalog")
	if catalog == null:
		catalog = CatalogScript.load_project()
	var parts := _parts(midi)
	var problem := _choose_instruments(parts, options, catalog, warnings)
	if not problem.is_empty():
		return _usage_failure(problem, warnings, parts)
	var used := parts.filter(func(part: Dictionary) -> bool: return part["instrument"] != "")
	var total_notes := 0
	for part: Dictionary in used:
		total_notes += (part["raw"] as Array).size()
	if total_notes == 0:
		return _failed("there are no notes to import", warnings, parts)
	if total_notes > MAX_NOTES:
		return _failed("%d notes are more than a cue can hold (%d at most): import a shorter part" % [total_notes, MAX_NOTES], warnings, parts)

	# The meter. A cue has one.
	var tpq: int = midi["ticks_per_quarter"]
	var numerator := 4
	var denominator := 4
	var last_note := 0
	for part: Dictionary in used:
		for note: Dictionary in part["raw"]:
			last_note = maxi(last_note, note["off"])
	var seen_signature := false
	for signature: Dictionary in midi["signatures"]:
		if not seen_signature and signature["tick"] <= tpq / 8:
			numerator = signature["numerator"]
			denominator = signature["denominator"]
			seen_signature = true
		elif signature["numerator"] != numerator or signature["denominator"] != denominator:
			if signature["tick"] < last_note:
				var at: float = signature["tick"] / (tpq * 4.0 * numerator / denominator)
				return _failed("the meter changes from %d/%d to %d/%d at bar %d, and a cue has one meter: export the parts separately" % [
						numerator, denominator, signature["numerator"], signature["denominator"], floori(at) + 1], warnings, parts)
			break
		seen_signature = true
	if numerator > 32:
		return _failed("a meter of %d/%d has too many beats for a cue" % [numerator, denominator], warnings, parts)
	var bar_ticks := tpq * 4.0 * numerator / denominator
	# A 16th note, in bars. A note that sounds no further than this into a bar where nothing starts
	# does not make the piece longer.
	var tail := minf(denominator / (16.0 * numerator), 0.5)

	var grid := _grids(options.get("grid", "auto"), numerator)
	if grid.has("error"):
		return _usage_failure(grid["error"], warnings, parts)
	var unit: int = grid["unit"]

	# A track end where the last note ends says nothing of its own: only one past every note does.
	# One on a bar line is where a clip was cut, so there the length of a drum note does not count.
	var every_note := 0
	var every_pitched := 0
	for part: Dictionary in parts:
		var hits: bool = part["by_key"] or catalog.role(part["instrument"]) == "drums" \
				or (part["instrument"] == "" and part["drums"])
		for note: Dictionary in part["raw"]:
			every_note = maxi(every_note, note["off"])
			every_pitched = maxi(every_pitched, note["on"] if hits else note["off"])
	var slack := bar_ticks * TOLERANCE
	var track_end := 0
	for track: Dictionary in midi["tracks"]:
		var end: int = track["end_tick"]
		var on_a_line := absf(end - roundf(end / bar_ticks) * bar_ticks) <= slack
		if end > every_note + slack or (on_a_line and end > every_pitched + slack):
			track_end = maxi(track_end, end)
	var last_end := maxi(last_note, track_end)
	if last_end / bar_ticks > MAX_BARS + tail:
		return _failed("the file is %d bars long; the most is %d" % [ceili(last_end / bar_ticks), MAX_BARS], warnings, parts)

	problem = _quantize(used, bar_ticks, grid, warnings)
	if not problem.is_empty():
		return _failed(problem, warnings, parts)

	# Where the notes end. The length of a drum note says nothing, and a short tail over a bar line
	# is how notes are played, not another bar.
	var sounding := 1
	for part: Dictionary in used:
		var hits: bool = part["by_key"] or catalog.role(part["instrument"]) == "drums"
		for note: Dictionary in part["notes"]:
			sounding = maxi(sounding, note["on"] / unit + 1)
			if not hits:
				sounding = maxi(sounding, ceili(float(note["off"]) / unit - tail))
	var bars := maxi(sounding, ceili(track_end / bar_ticks - tail))
	if bars > sounding:
		var empty := "bar %d is" % bars if bars == sounding + 1 else "bars %d to %d are" % [sounding + 1, bars]
		warnings.append("%s empty: a track of the file ends there" % empty)

	var sections := _sections(midi["markers"], bar_ticks, bars, warnings)
	_section_tempos(sections, midi["tempos"], bar_ticks, denominator, warnings)
	_left_out(midi, warnings)

	var flats := false
	if not (midi["keys"] as Array).is_empty():
		flats = midi["keys"][0]["sharps"] < 0

	# A cue has limits on what it may cost to play. Where the music as written is past them, it is
	# written again more compactly, first without losing anything.
	var written := {}
	var checked := {}
	var compact := 0
	while compact < 3:
		written = _write(sections, used, unit, numerator, denominator, flats, catalog, options, compact)
		if written.has("error"):
			return _failed(written["error"], warnings, parts)
		# Far too long: the form between comes nowhere near and takes a while, so on to the shortest.
		var far: bool = written["source"].length() > 2 * CueValidator.MAX_SOURCE_LENGTH
		checked = CheckerScript.check_source(written["source"], "import", catalog.validator_catalog())
		if not (checked["diagnostics"] as Array).any(func(diagnostic: Dictionary) -> bool:
				return String(diagnostic["code"]).begins_with("E_LIMIT")):
			break
		compact = 2 if far and compact == 0 else compact + 1
	var source: String = written["source"]
	warnings.append_array(written["warnings"])
	for diagnostic: Dictionary in checked["diagnostics"]:
		var line := "line %d: %s: %s" % [diagnostic["line"], diagnostic["code"], diagnostic["message"]]
		if diagnostic["severity"] == "error":
			var failed := _failed("the cue would not load (%s). Split the music with markers into shorter sections, or import fewer tracks" % line, warnings, parts)
			failed["source"] = source
			return failed
		warnings.append(line)
	return {"ok": true, "source": source, "warnings": warnings, "error": "", "parts": _public(parts)}


static func _failed(message: String, warnings: Array, parts: Array) -> Dictionary:
	return {"ok": false, "source": "", "warnings": warnings, "error": message, "parts": _public(parts)}


static func _usage_failure(message: String, warnings: Array, parts: Array) -> Dictionary:
	var failed := _failed(message, warnings, parts)
	failed["usage"] = true
	return failed


static func _public(parts: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for part: Dictionary in parts:
		out.append({"id": part["id"], "name": part["name"], "channel": part["channel"], "drums": part["drums"],
				"notes": (part["raw"] as Array).size(), "instrument": part.get("instrument", "")})
	return out


# --- tracks and instruments ---

static func _parts(midi: Dictionary) -> Array[Dictionary]:
	var parts: Array[Dictionary] = []
	var names := {}
	var tracks: Array = midi["tracks"]
	for t in tracks.size():
		var track: Dictionary = tracks[t]
		var by_channel := {}
		for note: Dictionary in track["notes"]:
			(by_channel.get_or_add(note["channel"], []) as Array).append(note)
		var channels := by_channel.keys()
		channels.sort()
		for channel: int in channels:
			var name: String = track["name"]
			if name.is_empty():
				name = "drums" if channel == DRUM_CHANNEL else "track %d" % (t + 1)
			if channels.size() > 1:
				name += " ch%d" % (channel + 1)
			var unique := name
			var n := 2
			while names.has(unique):
				unique = "%s %d" % [name, n]
				n += 1
			names[unique] = true
			# Where a track has several channels, as in format 0, its name is not that of any one.
			parts.append({"id": parts.size(), "name": unique, "track_name": track["name"], "channel": channel + 1,
					"own_name": track["name"] if channels.size() == 1 else "",
					"drums": channel == DRUM_CHANNEL, "program": int((track["programs"] as Dictionary).get(channel, -1)),
					"raw": by_channel[channel]})
	return parts


static func _choose_instruments(parts: Array[Dictionary], options: Dictionary, catalog: CueCatalog, warnings: Array[String]) -> String:
	var map: Dictionary = options.get("map", {})
	var only: Array = options.get("tracks", [])
	var known := {}
	for part: Dictionary in parts:
		for key: Variant in [part["id"], part["name"], part["track_name"]]:
			known[key] = true
	for key: Variant in map.keys() + only:
		if not known.has(key):
			return "there is no track '%s'; the file has: %s" % [key, ", ".join(PackedStringArray(parts.map(
					func(part: Dictionary) -> String: return part["name"])))]
	for part: Dictionary in parts:
		var chosen: Variant = null
		for key: Variant in [part["id"], part["name"], part["track_name"]]:
			if map.has(key):
				chosen = String(map[key])
				break
		part["by_key"] = false
		var wanted := only.is_empty() or only.has(part["id"]) or only.has(part["name"]) or only.has(part["track_name"])
		if not wanted or chosen == "":
			part["instrument"] = ""
		elif chosen == "drums" and not catalog.has_instrument("drums"):
			part["instrument"] = "drums"   # chosen note by note
			part["by_key"] = true
		elif chosen != null:
			if not catalog.has_instrument(chosen):
				return "unknown instrument '%s'; there are: drums, %s" % [chosen, ", ".join(catalog.instrument_names())]
			part["instrument"] = chosen
		elif part["drums"] or (_named_drum(part["own_name"], catalog) == "" and _says_kit(part["own_name"])):
			part["instrument"] = "drums"
			part["by_key"] = true
			if not part["drums"]:
				warnings.append("track '%s' is not on channel 10: its name says drums, so it is read by drum key" % part["name"])
		else:
			part["instrument"] = _instrument_for(part, catalog)
			if part["instrument"] == "":
				warnings.append("no instrument for track '%s': left out" % part["name"])
	return ""


# The words of a name, "SynthBass" being two.
static func _words(text: String) -> Array:
	var apart := RegEx.create_from_string("([a-z])([A-Z])").sub(text, "$1 $2", true)
	return RegEx.create_from_string("[a-z]+").search_all(apart.to_lower()).map(
			func(found: RegExMatch) -> String: return found.get_string())


static func _says_kit(name: String) -> bool:
	var words := _words(name)
	# Steel drums play tunes.
	return not words.has("steel") and words.any(func(word: String) -> bool: return word in DRUM_NAMES)


# The one drum instrument a name is about ("Kick 2", "Snare Drum", "Bass Drum", "HiHat"), or "".
static func _named_drum(name: String, catalog: CueCatalog) -> String:
	var words := _words(name)
	var named: Array[String] = []
	for instrument: String in catalog.instrument_names():
		var own := instrument.to_lower()
		if catalog.role(instrument) == "drums" and (name.to_lower() == own or words.has(own) or words.has(own + "s")):
			named.append(instrument)
	for i in words.size() - 1:
		if words[i] == "bass" and words[i + 1] in ["drum", "drums"] and catalog.has_instrument("kick") and not named.has("kick"):
			named.append("kick")
	# Among the words of a melodic instrument it is something else: "Kick Bass" is a bass.
	var melodic := ROLE_WORDS.any(func(pair: Array) -> bool: return words.has(pair[0]) or words.has(pair[0] + "s"))
	if words.has("drum") or words.has("drums"):
		melodic = false
	return named[0] if named.size() == 1 and not melodic else ""


# By name, then General MIDI program, then what the notes look like.
static func _instrument_for(part: Dictionary, catalog: CueCatalog) -> String:
	var name := String(part["own_name"]).to_lower()
	var words := _words(part["own_name"])
	for instrument: String in catalog.instrument_names():
		if name == instrument.to_lower():
			return instrument
	var drum := _named_drum(part["own_name"], catalog)
	if drum != "":
		return drum
	var role := ""
	for pair: Array in ROLE_WORDS:
		if words.has(pair[0]) or words.has(pair[0] + "s"):
			role = pair[1]
			break
	var program: int = part["program"]
	if role == "" and program >= 32 and program <= 39:
		role = "bass"
	elif role == "" and ((program >= 88 and program <= 95) or (program >= 48 and program <= 55)):
		role = "pad"
	elif role == "" and program >= 80 and program <= 87:
		role = "lead"
	if role == "":
		var notes: Array = part["raw"]
		var keys: Array = notes.map(func(note: Dictionary) -> int: return note["key"])
		keys.sort()
		var onsets := {}
		for note: Dictionary in notes:
			onsets[note["on"]] = true
		if keys[keys.size() / 2] < 52:
			role = "bass"
		elif notes.size() >= onsets.size() * 2:
			role = "pad"
		else:
			role = "lead"
	for instrument: String in catalog.instrument_names():
		if catalog.role(instrument) == role and instrument == role:
			return instrument
	for wanted: String in [role, "lead", "pad", "arp", "bass"]:
		for instrument: String in catalog.instrument_names():
			if catalog.role(instrument) == wanted:
				return instrument
	return ""


# [instrument, seconds it rings] for a percussion key, or [] when the catalog has none for it.
static func _drum(key: int, catalog: CueCatalog, substitutes: Dictionary) -> Array:
	var same: int = {35: 36, 40: 38, 44: 42}.get(key, key)
	for instrument: String in catalog.instrument_names():
		if catalog.role(instrument) != "drums":
			continue
		var own := MidiExportScript.drum_key(instrument, -1)
		if own == same and (own != MidiExportScript.DRUM_FALLBACK or instrument.contains("rim")):
			return [instrument, 0.0]
	var entry: Array = DRUMS.get(key, ["hat", "percussion", 0.0])
	var instrument: String = entry[0]
	if not catalog.has_instrument(instrument):
		return []
	if same not in [36, 38, 42, 46]:
		substitutes["drum key %d (%s) is played on %s" % [key, entry[1], instrument]] = true
	return [instrument, entry[2]]


# --- time ---

static func _grids(choice: Variant, beats: int) -> Dictionary:
	var steps: Array[int] = []
	var text := str(choice).strip_edges().to_lower()
	var fine := 24 * beats
	if text in ["auto", "", "straight", "triplet"]:
		var candidates: Array[int] = [1]
		if beats % 2 == 0:
			candidates.append(2)
		if text == "triplet":
			candidates.append_array([beats, 3 * beats, 6 * beats, 12 * beats])
		elif text == "straight":
			candidates.append_array([beats, 2 * beats, 4 * beats, 8 * beats])
		else:
			candidates.append_array([beats, 2 * beats, 3 * beats, 4 * beats, 6 * beats, 8 * beats, 12 * beats])
		for step: int in candidates:
			if step <= MAX_STEPS and not steps.has(step):
				steps.append(step)
		steps.sort()
	elif text.is_valid_float() and text.to_float() == floorf(text.to_float()) and text.to_float() >= 1 and text.to_float() <= MAX_STEPS:
		var fixed := int(text.to_float())
		for step in range(1, fixed + 1):
			if fixed % step == 0:
				steps.append(step)
	else:
		return {"error": "grid is auto, straight, triplet or a number of steps per bar (1 to %d), not '%s'" % [MAX_STEPS, choice]}
	var unit := fine
	for step: int in steps:
		unit = unit / _gcd(unit, step) * step
	return {"steps": steps, "unit": unit, "finest": steps.back()}


static func _gcd(a: int, b: int) -> int:
	while b != 0:
		var rest := a % b
		a = b
		b = rest
	return absi(a)


# The point of one of the grids at `position` (in bars), as {units, step}, or {} when none is close.
static func _snap(position: float, steps: Array, unit: int, tolerance: float) -> Dictionary:
	for step: int in steps:
		var nearest := roundf(position * step)
		if absf(position - nearest / step) <= tolerance:
			return {"units": int(nearest) * (unit / step), "step": step}
	return {}


# Puts each part's "raw" notes on the grid as "notes": {key, velocity, on, off} in units.
static func _quantize(parts: Array, bar_ticks: float, grid: Dictionary, warnings: Array[String]) -> String:
	var steps: Array = grid["steps"]
	var unit: int = grid["unit"]
	var finest: int = grid["finest"]
	var total := 0
	var moved := 0
	var worst: Array[Dictionary] = []
	for part: Dictionary in parts:
		var by_bar := {}
		for note: Dictionary in part["raw"]:
			var bar := floori(note["on"] / bar_ticks + TOLERANCE)
			(by_bar.get_or_add(bar, []) as Array).append(note)
		var notes: Array[Dictionary] = []
		for bar: int in by_bar:
			var of_bar: Array = by_bar[bar]
			total += of_bar.size()
			# The coarsest grid with the fewest notes off it.
			var best := 0
			var best_off := of_bar.size() + 1
			for step: int in steps:
				var off := 0
				for note: Dictionary in of_bar:
					var position: float = note["on"] / bar_ticks - bar
					if absf(position - roundf(position * step) / step) > TOLERANCE:
						off += 1
				if off < best_off:
					best = step
					best_off = off
				if off == 0:
					break
			if best_off > 0:
				moved += best_off
				worst.append({"bar": bar + 1, "off": best_off, "of": of_bar.size(), "part": part["name"]})
			for note: Dictionary in of_bar:
				var position: float = note["on"] / bar_ticks - bar
				var on: int = bar * unit + int(roundf(position * best)) * (unit / best)
				var start: float = note["on"] / bar_ticks
				var end: float = note["off"] / bar_ticks
				var whole := floorf(end + TOLERANCE)
				# Where the file ends it, if that is a grid point; else the onset grid, generously.
				var snapped := _snap(end - whole, steps, unit, TOLERANCE)
				if snapped.is_empty():
					snapped = _snap(end - whole, [best], unit, 0.15 * (end - start))
				var off: int = int(whole) * unit
				if snapped.is_empty():
					off += int(roundf((end - whole) * finest)) * (unit / finest)
				else:
					off += int(snapped["units"])
				notes.append({"key": note["key"], "velocity": note["velocity"], "on": on,
						"off": maxi(off, on + unit / finest)})
		notes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a["on"] < b["on"] if a["on"] != b["on"] else a["key"] < b["key"])
		# A legato line, each note a little over the next, is not two voices.
		var onsets: Array = notes.map(func(note: Dictionary) -> int: return note["on"])
		for note: Dictionary in notes:
			var next := onsets.bsearch(note["on"], false)
			if next < onsets.size() and note["off"] > onsets[next] and note["off"] - onsets[next] <= unit / finest:
				note["off"] = onsets[next]
		part["notes"] = notes
	if moved > total * MAX_OFF_GRID:
		worst.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a["off"] > b["off"] if a["off"] != b["off"] else a["bar"] < b["bar"])
		var places: Array[String] = []
		for entry: Dictionary in worst.slice(0, 5):
			places.append("bar %d of '%s' (%d of %d)" % [entry["bar"], entry["part"], entry["off"], entry["of"]])
		return "%d of %d notes are off the grid, the most in %s. Quantize the music in the DAW and export it again, or try another grid" % [
				moved, total, ", ".join(places)]
	if moved > 0:
		warnings.append("%d of %d notes were off the grid and moved onto it, the first in bar %d of '%s'" % [
				moved, total, worst[0]["bar"], worst[0]["part"]])
	return ""


# --- sections ---

static func _state_name(text: String, taken: Dictionary) -> String:
	var name := ""
	for c: String in text.to_lower().left(40):
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9"):
			name += c
		elif not name.is_empty() and not name.ends_with("_"):
			name += "_"
	name = name.trim_suffix("_")
	if name.is_empty():
		name = "section"
	elif name[0] >= "0" and name[0] <= "9":
		name = "s_" + name
	if RESERVED.has(name) or LibScript.has_function(name):
		name += "_part"
	var unique := name
	var n := 2
	while taken.has(unique):
		unique = "%s_%d" % [name, n]
		n += 1
	taken[unique] = true
	return unique


static func _sections(markers: Array, bar_ticks: float, bars: int, warnings: Array[String]) -> Array[Dictionary]:
	var at := {}   # bar -> marker text
	for marker: Dictionary in markers:
		var position: float = marker["tick"] / bar_ticks
		var bar := roundi(position)
		if bar >= bars:
			continue
		if absf(position - bar) > TOLERANCE:
			warnings.append("marker '%s' is not at a bar line; its state starts at bar %d" % [marker["text"], bar + 1])
		if at.has(bar):
			warnings.append("two markers at bar %d: '%s' is left out" % [bar + 1, at[bar]])
		at[bar] = marker["text"]
	if not at.has(0):
		at[0] = "main" if at.is_empty() else "start"
	var starts := at.keys()
	starts.sort()
	var taken := {}
	var sections: Array[Dictionary] = []
	for i in starts.size():
		var end: int = starts[i + 1] if i + 1 < starts.size() else bars
		sections.append({"name": _state_name(at[starts[i]], taken), "from": starts[i], "to": end})
	return sections


# A state has one tempo: the one that holds longest in its section, so that a short glide into it
# does not decide.
static func _section_tempos(sections: Array[Dictionary], tempos: Array, bar_ticks: float, denominator: int, warnings: Array[String]) -> void:
	var slack := bar_ticks * TOLERANCE
	for section: Dictionary in sections:
		var from: float = section["from"] * bar_ticks
		var to: float = section["to"] * bar_ticks
		var usec := 500000
		var since := from
		var held := {}   # usec -> ticks
		var first_change := -1
		for tempo: Dictionary in tempos:
			if tempo["tick"] <= from + slack:
				usec = tempo["usec"]
			elif tempo["tick"] < to - slack:
				held[usec] = held.get(usec, 0.0) + tempo["tick"] - since
				since = tempo["tick"]
				if first_change < 0 and absi(tempo["usec"] - usec) > usec / 1000:
					first_change = tempo["tick"]
				usec = tempo["usec"]
		held[usec] = held.get(usec, 0.0) + to - since
		for value: int in held:
			if held[value] > held.get(usec, 0.0):
				usec = value
		# The cue counts the beats of the meter, the file quarter notes.
		section["bpm"] = 60000000.0 / usec * denominator / 4.0
		if first_change >= 0:
			warnings.append("the tempo changes inside state '%s' (bar %d): the whole state plays at %s, the tempo that holds longest" % [
					section["name"], floori(first_change / bar_ticks) + 1, _number(section["bpm"])])


static func _left_out(midi: Dictionary, warnings: Array[String]) -> void:
	var bends := 0
	var controllers := {}
	for track: Dictionary in midi["tracks"]:
		bends += int(track["bends"])
		for number: int in track["controllers"]:
			controllers[number] = true
	if bends > 0:
		warnings.append("pitch bend is left out")
	if controllers.has(64):
		warnings.append("the sustain pedal is left out: notes end where their keys were released")
	var others := controllers.keys().filter(func(number: int) -> bool: return number != 64 and number < 120)
	if not others.is_empty():
		others.sort()
		warnings.append("controllers %s are left out" % ", ".join(PackedStringArray(others.map(
				func(number: int) -> String: return str(number)))))


# --- the text ---

# {source, warnings}. `compact`: 0 as it reads best; 1 fewer lines and no "@" weights, the lengths
# as legato(), which costs a cue much less to play; 2 also one velocity per line.
static func _write(sections: Array[Dictionary], parts: Array, unit: int, numerator: int, denominator: int,
		flats: bool, catalog: CueCatalog, options: Dictionary, compact: int) -> Dictionary:
	var warnings: Array[String] = []
	var tail := minf(denominator / (16.0 * numerator), 0.5)
	if compact >= 1:
		warnings.append("the music is heavy for a cue: note lengths are written as legato() to keep it within the limits")
	if compact >= 2:
		warnings.append("velocities are evened out, one per line, to keep the cue within its limits")
	var meter := "" if numerator == 4 and denominator == 4 else " %d/%d" % [numerator, denominator]
	var file_bpm := _number(sections[0]["bpm"])
	var text := PackedStringArray()
	text.append("// Imported from %s. One cycle is one bar." % String(options.get("file", "a MIDI file")).replace("\n", " "))
	for part: Dictionary in parts:
		text.append("// Track \"%s\": %s" % [part["name"],
				"drums, a line for each" if part["by_key"] else part["instrument"]])
	text.append("tempo %s%s" % [file_bpm, meter])

	var substitutes := {}
	var crossing := 0
	var crowded := {}
	var states := PackedStringArray()
	for section: Dictionary in sections:
		var bars: int = section["to"] - section["from"]
		var from: int = section["from"] * unit
		var to: int = section["to"] * unit
		var lines := PackedStringArray()
		var sounding := {}   # instrument -> [[time, +1 or -1]]
		var even: bool = options.get("even_velocities", false)
		for part: Dictionary in parts:
			var groups := {}   # [instrument, ring] -> events
			for note: Dictionary in part["notes"]:
				if note["on"] < from or note["on"] >= to:
					continue
				var instrument: String = part["instrument"]
				var ring := 0.0
				if part["by_key"]:
					var drum := _drum(note["key"], catalog, substitutes)
					if drum.is_empty():
						substitutes["drum key %d has no instrument: left out" % note["key"]] = true
						continue
					instrument = drum[0]
					ring = drum[1]
				var drums := catalog.role(instrument) == "drums"
				var off: int = note["off"] - from
				if off > to - from + tail * unit and not drums:
					crossing += 1
				(groups.get_or_add([instrument, ring], []) as Array).append({"on": note["on"] - from,
						"off": mini(off, to - from), "key": note["key"], "velocity": note["velocity"]})
			for group: Array in groups:
				var instrument: String = group[0]
				var drums := catalog.role(instrument) == "drums"
				if drums:
					lines.append(_drum_line(_evened(groups[group], 2 if even else compact), instrument, group[1],
							part["by_key"], unit, bars, numerator))
					continue
				for note: Dictionary in groups[group]:
					var changes: Array = sounding.get_or_add(instrument, [])
					changes.append([note["on"], 1])
					changes.append([note["off"], -1])
				var notes: Array = _evened(groups[group], 2) if even else groups[group]
				var voices := _voices(notes, flats, compact >= 1)
				if voices.size() > MAX_VOICES:
					return {"error": "track '%s' has more than %d notes that overlap each other: that is more than a cue can hold" % [
							part["name"], MAX_VOICES]}
				for voice: Array in voices:
					lines.append(_voice_line(_evened(voice, compact), instrument, unit, bars, numerator, compact >= 1))
		for instrument: String in sounding:
			var changes: Array = sounding[instrument]
			changes.sort()
			var now := 0
			for change: Array in changes:
				now += change[1]
				if now > catalog.polyphony(instrument):
					crowded[instrument] = true
		var header := "state %s" % section["name"]
		if _number(section["bpm"]) != file_bpm:
			header += " tempo " + _number(section["bpm"])
		states.append("")
		states.append("// bar %d" % (section["from"] + 1) if bars == 1 else "// bars %d to %d" % [section["from"] + 1, section["to"]])
		states.append(header + ":")
		if lines.is_empty():
			lines.append("silence")
		for line: String in lines:
			states.append("  " + line)
	text.append_array(states)
	if sections.size() > 1:
		text.append("")
		for i in sections.size():
			text.append("transition %s -> %s on bar" % [sections[i]["name"], sections[(i + 1) % sections.size()]["name"]])

	for message: String in substitutes:
		warnings.append(message)
	if crossing > 0:
		warnings.append("notes that sound past the end of their section are cut there: %d" % crossing)
	for instrument: String in crowded:
		warnings.append("'%s' plays more notes at once than its %d voices: the oldest are cut off" % [instrument, catalog.polyphony(instrument)])
	return {"source": "\n".join(text) + "\n", "warnings": warnings}


# The notes, with their mean velocity from level 2 on.
static func _evened(notes: Array, compact: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.assign(notes)
	if compact < 2 or notes.is_empty():
		return out
	var sum := 0
	for note: Dictionary in notes:
		sum += note["velocity"]
	var mean := roundi(float(sum) / notes.size())
	for i in out.size():
		out[i] = out[i].duplicate()
		out[i]["velocity"] = mean
	return out


static func _number(value: float, decimals: int = 3) -> String:
	if absf(value - roundf(value)) < 0.0001:
		return str(int(roundf(value)))
	return String.num(value, decimals).rstrip("0").rstrip(".")


static func _key_name(key: int, flats: bool) -> String:
	if key < 12:
		return str(key)   # note names have no octave below 0
	return (FLAT_NAMES if flats else NOTE_NAMES)[key % 12] + str(key / 12 - 1)


# Splits notes into voices, in each of which one note or chord sounds at a time. An event is
# {on, off, atom, velocity}. With `overlap` a voice only has to have one onset at a time, as where
# the lengths are written as legato().
static func _voices(notes: Array, flats: bool, overlap: bool) -> Array[Array]:
	var chords := {}   # [on, off] -> notes
	for note: Dictionary in notes:
		(chords.get_or_add([note["on"], note["off"]], []) as Array).append(note)
	var events: Array[Dictionary] = []
	for span: Array in chords:
		var of_chord: Array = chords[span]
		of_chord.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["velocity"] < b["velocity"])
		# Notes of one chord that differ much in velocity are written apart.
		var first := 0
		for i in range(1, of_chord.size() + 1):
			if i < of_chord.size() and of_chord[i]["velocity"] - of_chord[first]["velocity"] <= SAME_VELOCITY + 2:
				continue
			var keys := {}
			var velocity := 0
			for k in range(first, i):
				keys[of_chord[k]["key"]] = true
				velocity += of_chord[k]["velocity"]
			var sorted := keys.keys()
			sorted.sort()
			var names := PackedStringArray(sorted.map(func(key: int) -> String: return _key_name(key, flats)))
			events.append({"on": span[0], "off": span[1], "velocity": roundi(float(velocity) / (i - first)),
					"atom": names[0] if names.size() == 1 else "[%s]" % ",".join(names),
					"pitch": float(sorted[0] + sorted[-1]) / 2.0})
			first = i
	events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["on"] < b["on"] if a["on"] != b["on"] else a["pitch"] < b["pitch"])
	var voices: Array[Array] = []
	for event: Dictionary in events:
		var best := -1
		var distance := INF
		for i in voices.size():
			var last: Dictionary = voices[i].back()
			var busy_to: int = last["on"] + 1 if overlap else last["off"]
			if busy_to <= event["on"] and absf(last["pitch"] - event["pitch"]) < distance:
				best = i
				distance = absf(last["pitch"] - event["pitch"])
		if best < 0:
			if voices.size() > MAX_VOICES:
				break
			voices.append([event])
		else:
			voices[best].append(event)
	return voices


# The least number of bars after which the events repeat, a divisor of `bars`.
static func _period(events: Array, unit: int, bars: int, with_velocity: bool) -> int:
	for period in range(1, bars):
		if bars % period != 0:
			continue
		var size := period * unit
		var first := {}
		var counts := {}
		var crosses := false
		for event: Dictionary in events:
			var block: int = event["on"] / size
			if event["off"] > (block + 1) * size:
				crosses = true
				break
			var what := [event["on"] - block * size, event["off"] - block * size, event["atom"],
					event["velocity"] if with_velocity else 0]
			if block == 0:
				first[what] = true
			elif not first.has(what):
				crosses = true
				break
			counts[block] = int(counts.get(block, 0)) + 1
		if crosses or counts.size() != bars / period:
			continue
		if counts.values().all(func(count: int) -> bool: return count == first.size()):
			return period
	return bars


static func _drum_line(notes: Array, instrument: String, ring: float, percussion: bool, unit: int, bars: int, beats: int) -> String:
	var hits := {}   # on -> velocity
	for note: Dictionary in notes:
		hits[note["on"]] = maxi(int(hits.get(note["on"], 0)), note["velocity"])
	var onsets := hits.keys()
	onsets.sort()
	# A hit is as long as the steps of its bar, whatever the file says: drums ring by themselves.
	var step := {}   # bar -> units
	for on: int in onsets:
		var bar := on / unit
		step[bar] = _gcd(step.get(bar, unit), on - bar * unit)
	var events: Array[Dictionary] = []
	for on: int in onsets:
		events.append({"on": on, "off": on + step[on / unit], "atom": instrument, "velocity": hits[on]})
	var line := _pattern_line("s", events, unit, bars, beats, 1.0)
	if ring > 0.0 and percussion:
		line += ".decay(%s)" % _number(ring)
	return line


static func _voice_line(events: Array[Dictionary], instrument: String, unit: int, bars: int, beats: int, unweighted: bool) -> String:
	if unweighted:
		return _unweighted_line(events, instrument, unit, bars, beats)
	# Notes that all end the same part of the way to the next are written full, with legato().
	var legato := 1.0
	var slots: Array[int] = []
	for i in events.size():
		var on: int = events[i]["on"]
		var next: int = (on / unit + 1) * unit
		if i + 1 < events.size():
			next = mini(next, events[i + 1]["on"])
		slots.append(next - on)
	for part: int in [2, 4]:
		for count: int in range(1, part):
			var fits := legato == 1.0 and events.size() > 1
			for i in events.size():
				fits = fits and (events[i]["off"] - events[i]["on"]) * part == slots[i] * count
			if fits:
				legato = float(count) / part
	var written: Array[Dictionary] = []
	for i in events.size():
		var event: Dictionary = events[i].duplicate()
		if legato < 1.0:
			event["off"] = event["on"] + slots[i]
		written.append(event)
	var line := _pattern_line("note", written, unit, bars, beats, legato)
	# Before .velocity() and the rest, so that a long line stays readable.
	var at := line.find(".velocity(")
	if at < 0:
		return line + ".s(\"%s\")" % instrument
	return line.insert(at, ".s(\"%s\")" % instrument)


# Every note one step of its bar, however long it is, and a legato() pattern for the lengths.
static func _unweighted_line(events: Array[Dictionary], instrument: String, unit: int, bars: int, beats: int) -> String:
	var step := {}   # bar -> units
	for event: Dictionary in events:
		var bar: int = event["on"] / unit
		step[bar] = _gcd(step.get(bar, unit), event["on"] - bar * unit)
	var written: Array[Dictionary] = []
	var lengths: Array[String] = []
	for event: Dictionary in events:
		var short := event.duplicate()
		short["off"] = event["on"] + step[event["on"] / unit]
		written.append(short)
		lengths.append(_number((event["off"] - event["on"]) / float(step[event["on"] / unit]), 4))
	var line := _pattern_line("note", written, unit, bars, beats, 1.0)
	var at := line.find(".velocity(")
	line = line if at >= 0 else line + ".s(\"%s\")" % instrument
	if at >= 0:
		line = line.insert(at, ".s(\"%s\")" % instrument)
	if lengths.all(func(length: String) -> bool: return length == lengths[0]):
		return line if lengths[0] == "1" else line + ".legato(%s)" % lengths[0]
	return line + ".legato(%s)" % _values(written, lengths, unit, bars, beats)


# `constructor("...")` for the events, with .legato() and .velocity() where needed.
static func _pattern_line(constructor: String, events: Array[Dictionary], unit: int, bars: int, beats: int, legato: float) -> String:
	var low := 127
	var high := 0
	var sum := 0
	for event: Dictionary in events:
		low = mini(low, event["velocity"])
		high = maxi(high, event["velocity"])
		sum += event["velocity"]
	var varies := high - low > SAME_VELOCITY
	var line := _render(constructor, events, unit, _period(events, unit, bars, false), beats)
	if legato < 1.0:
		line += ".legato(%s)" % _number(legato)
	if varies:
		var values: Array[String] = []
		for event: Dictionary in events:
			values.append(_velocity(event["velocity"]))
		line += ".velocity(%s)" % _values(events, values, unit, bars, beats)
	else:
		var average := roundi(float(sum) / events.size())
		if absi(average - 102) > 1:   # 0.8, the default
			line += ".velocity(%s)" % _velocity(average)
	return line


# One value per note as a pattern: in each bar each value from its onset to the next. A bar where no
# note starts takes its neighbour's, as nothing reads it.
static func _values(events: Array[Dictionary], of_events: Array[String], unit: int, bars: int, beats: int) -> String:
	var by_bar := {}
	for i in events.size():
		(by_bar.get_or_add(events[i]["on"] / unit, []) as Array).append({"on": events[i]["on"], "value": of_events[i]})
	var values: Array[Dictionary] = []
	var shape: Array = by_bar[events[0]["on"] / unit]
	var shape_bar: int = events[0]["on"] / unit
	for bar in bars:
		if by_bar.has(bar):
			shape = by_bar[bar]
			shape_bar = bar
		var of_bar: Array[Dictionary] = []
		for i in shape.size():
			var from: int = 0 if i == 0 else shape[i]["on"] - shape_bar * unit
			var to: int = shape[i + 1]["on"] - shape_bar * unit if i + 1 < shape.size() else unit
			var atom: String = shape[i]["value"]
			if not of_bar.is_empty() and of_bar.back()["atom"] == atom:
				of_bar.back()["off"] = bar * unit + to
			else:
				of_bar.append({"on": bar * unit + from, "off": bar * unit + to, "atom": atom, "velocity": 0})
		values.append_array(of_bar)
	return _render("", values, unit, _period(values, unit, bars, false), beats)


static func _velocity(velocity: int) -> String:
	return _number(velocity / 127.0)


# The events of one line over `period` bars, as `constructor("...")`, cat() or seq().slow().
# Without a constructor only the string (velocities, whose events never cross a bar).
static func _render(constructor: String, events: Array[Dictionary], unit: int, period: int, beats: int) -> String:
	var shown: Array[Dictionary] = []
	for event: Dictionary in events:
		if event["on"] < period * unit:
			shown.append(event)
	# Bar lines that no note sounds across.
	var crossed := {}
	var by_bar: Array[Array] = []
	for bar in period:
		by_bar.append([] as Array[Dictionary])
	for event: Dictionary in shown:
		by_bar[event["on"] / unit].append(event)
		for bar in range(event["on"] / unit + 1, (event["off"] - 1) / unit + 1):
			crossed[bar] = true
	var lines: Array[int] = [0]
	for bar in range(1, period):
		if not crossed.has(bar):
			lines.append(bar)
	lines.append(period)
	if lines.size() == period + 1:
		var bar_texts: Array[String] = []
		for bar in period:
			bar_texts.append(" ".join(_encode(by_bar[bar], bar * unit, (bar + 1) * unit, beats)))
		if bar_texts.all(func(text: String) -> bool: return text == bar_texts[0]):
			return _quoted(constructor, bar_texts[0])
		var items: Array = bar_texts.map(func(text: String) -> String: return _group(text))
		var joined := "<%s>" % " ".join(PackedStringArray(_runs(items)))
		if joined.length() <= LINE_LENGTH or constructor.is_empty():
			return _quoted(constructor, joined)
		var calls := PackedStringArray()
		for text: String in bar_texts:
			calls.append("    " + _quoted(constructor, text))
		return "cat(\n%s)" % ",\n".join(calls)

	# A note sounds over a bar line: one sequence over all the bars, weighted by their number.
	var whole := _segments(shown, lines, unit, beats)
	var text := "[%s]/%d" % [whole, period]
	if lines.size() == 2:
		text = "[%s]/%d" % [" ".join(_encode(shown, 0, period * unit, beats)), period]
	if text.length() > LINE_LENGTH:
		for chunk: int in [4, 2, 8]:
			if period % chunk != 0 or period == chunk or not range(0, period, chunk).all(
					func(bar: int) -> bool: return lines.has(bar)):
				continue
			var calls := PackedStringArray()
			for start in range(0, period, chunk):
				var inner: Array[int] = lines.filter(func(bar: int) -> bool: return bar >= start and bar <= start + chunk)
				var part := _segments(_inside(shown, start * unit, (start + chunk) * unit), inner, unit, beats)
				calls.append("    " + _quoted(constructor, part))
			return "seq(\n%s).slow(%d)" % [",\n".join(calls), period]
	return _quoted(constructor, text)


static func _quoted(constructor: String, text: String) -> String:
	if constructor.is_empty():
		return "\"%s\"" % text
	return "%s(\"%s\")" % [constructor, text]


static func _inside(events: Array[Dictionary], from: int, to: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for event: Dictionary in events:
		if event["on"] >= from and event["on"] < to:
			out.append(event)
	return out


# The stretches between the bar lines in `lines`, each weighted by its bars.
static func _segments(events: Array[Dictionary], lines: Array[int], unit: int, beats: int) -> String:
	if lines.size() == 2:
		var from := lines[0] * unit
		var to := lines[1] * unit
		return " ".join(_encode(events, from, to, beats))
	var tokens: Array[String] = []
	var common := 0
	for i in lines.size() - 1:
		common = _gcd(common, lines[i + 1] - lines[i])
	for i in lines.size() - 1:
		var from := lines[i] * unit
		var to := lines[i + 1] * unit
		var bars := lines[i + 1] - lines[i]
		var token := _group(" ".join(_encode(_inside(events, from, to), from, to, beats)))
		if bars > common:
			token += "@%d" % (bars / common)
		tokens.append(token)
	return " ".join(PackedStringArray(tokens))


# In brackets when it is more than one step.
static func _group(text: String) -> String:
	var depth := 0
	for c: String in text:
		if c == "[" or c == "<":
			depth += 1
		elif c == "]" or c == ">":
			depth -= 1
		elif c == " " and depth == 0:
			return "[%s]" % text
	return text


# Equal neighbours as token!n.
static func _runs(tokens: Array) -> Array[String]:
	var out: Array[String] = []
	var i := 0
	while i < tokens.size():
		var token: String = tokens[i]
		var n := 1
		while i + n < tokens.size() and tokens[i + n] == token:
			n += 1
		if not token.contains("@") and (n >= 3 or (n == 2 and token.length() > 4)):
			var whole := "[%s]" % token if token.contains("*") and not token.begins_with("[") else token
			out.append("%s!%d" % [whole, n])
		else:
			for k in n:
				out.append(token)
		i += n
	return out


# The steps of a sequence that fills [from, to) with the events, which do not overlap.
static func _encode(events: Array[Dictionary], from: int, to: int, beats: int) -> Array[String]:
	var out: Array[String] = []
	if events.is_empty():
		out.append("~")
		return out
	var step := to - from
	for event: Dictionary in events:
		step = _gcd(_gcd(step, event["on"] - from), event["off"] - from)
	var steps := (to - from) / step

	# The same thing on every step.
	var even := events.size() == steps
	for i in events.size():
		even = even and events[i]["atom"] == events[0]["atom"] and events[i]["off"] - events[i]["on"] == step \
				and events[i]["on"] == from + i * step
	if even:
		out.append(events[0]["atom"] if steps == 1 else "%s*%d" % [events[0]["atom"], steps])
		return out

	var flat: Array[String] = []
	var at := from
	for i in events.size() + 1:
		var on: int = events[i]["on"] if i < events.size() else to
		var rest := (on - at) / step
		# Each rest is a step (~!n), never ~@n: a weight costs a cue much more to play.
		for k in rest:
			flat.append("~")
		if i == events.size():
			break
		var weight: int = (events[i]["off"] - on) / step
		flat.append(events[i]["atom"] if weight == 1 else "%s@%d" % [events[i]["atom"], weight])
		at = events[i]["off"]
	var best := _runs(flat)
	var best_score := _score(best)

	for count: int in [2, 3, beats, 4]:
		if count < 2 or count >= steps or (to - from) % count != 0:
			continue
		var size := (to - from) / count
		if events.any(func(event: Dictionary) -> bool: return (event["on"] - from) / size != (event["off"] - 1 - from) / size):
			continue
		var parts: Array[String] = []
		for k in count:
			var start := from + k * size
			parts.append(_group(" ".join(_encode(_inside(events, start, start + size), start, start + size, beats))))
		var tokens: Array[String] = []
		if parts.all(func(part: String) -> bool: return part == parts[0]) and parts[0] != "~":
			var part := parts[0]
			if part.contains("*") and not part.begins_with("["):
				part = "[%s]" % part
			tokens.append("%s*%d" % [part, count])
		else:
			tokens = _runs(parts)
		var score := _score(tokens)
		if score < best_score:
			best = tokens
			best_score = score
	return best


# Shorter reads better, and more than eight steps in a row do not.
static func _score(tokens: Array[String]) -> int:
	var length := 0
	for token: String in tokens:
		length += token.length() + 1
	return length + (24 if tokens.size() > 8 else 0)


# --- the command line ---

## The command line of tools/cue_import_midi.gd. Returns {lines, exit_code, error}.
static func run(args: PackedStringArray) -> Dictionary:
	var midi_path := ""
	var out_path := ""
	var catalog_path := ""
	var force := false
	var options := {}
	var map := {}
	var i := 0
	while i < args.size():
		var arg := String(args[i])
		if arg == "--force":
			force = true
			i += 1
		elif arg == "--even-velocities":
			options["even_velocities"] = true
			i += 1
		elif arg in ["--out", "--grid", "--map", "--catalog"]:
			if i + 1 >= args.size() or String(args[i + 1]).begins_with("--"):
				return _usage()
			var value := String(args[i + 1])
			match arg:
				"--out":
					out_path = value
				"--grid":
					options["grid"] = value
				"--catalog":
					catalog_path = value
				"--map":
					var split := value.rfind("=")
					if split < 1:
						return _usage()
					var instrument := value.substr(split + 1)
					map[value.left(split)] = "" if instrument == "none" else instrument
			i += 2
		elif arg.begins_with("--") or not midi_path.is_empty():
			return _usage()
		else:
			midi_path = arg
			i += 1
	if midi_path.is_empty() or out_path.is_empty():
		return _usage()
	if out_path.ends_with("/") or out_path.ends_with("\\"):
		return _cli_error("--out names a file, not a folder: " + out_path)
	if out_path.get_extension().to_lower() != "cue":
		out_path += ".cue"
	if not FileAccess.file_exists(midi_path):
		return _cli_error("cannot read " + midi_path)
	if FileAccess.file_exists(out_path) and not force:
		return _cli_error(out_path + " exists: give --force to overwrite it")
	if not catalog_path.is_empty():
		if not FileAccess.file_exists(catalog_path):
			return _cli_error("cannot read " + catalog_path)
		var catalog := CatalogScript.load_file(catalog_path)
		if not catalog.errors.is_empty():
			return _cli_error("invalid catalog " + catalog_path + ": " + str(catalog.errors))
		options["catalog"] = catalog
	options["map"] = map

	var result := convert_file(midi_path, options)
	if result.get("usage", false):
		return _cli_error(result["error"])
	var output := {"ok": result["ok"]}
	if result["ok"]:
		var file := FileAccess.open(out_path, FileAccess.WRITE)
		if file == null:
			return _cli_error("cannot write " + out_path)
		file.store_string(result["source"])
		var written := file.get_error()
		file.close()
		if written != OK:
			return _cli_error("cannot write " + out_path)
		output["out"] = out_path
	else:
		output["error"] = result["error"]
	output["warnings"] = result["warnings"]
	output["tracks"] = result["parts"]
	var printed: Array[String] = [JSON.stringify(output, "", false)]
	return {"lines": printed, "exit_code": 0 if result["ok"] else 1, "error": ""}


static func _usage() -> Dictionary:
	return _cli_error("usage: cue_import_midi <file.mid> --out <file.cue> [--grid auto|straight|triplet|<steps>] [--map <track>=<instrument|none>]... [--catalog <instruments.json>] [--even-velocities] [--force]")


static func _cli_error(message: String) -> Dictionary:
	var lines: Array[String] = []
	return {"lines": lines, "exit_code": 2, "error": message}
