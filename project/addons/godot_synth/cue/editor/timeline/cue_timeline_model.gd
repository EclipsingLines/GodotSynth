extends RefCounted
## What the timeline shows, worked out from a CueRenderer result. No nodes. Times are in cycles
## (bars), so that a change of tempo moves nothing.

const SCENARIO_MAX_BARS: int = 128
const DEFAULT_BARS: int = 16

## The marker kinds, which are also the keys of a scenario event.
const KINDS: Array[String] = ["set_state", "stinger", "set_param"]

const NOTE_NAMES: Array[String] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
const ROLE_ORDER: Array[String] = ["lead", "arp", "pad", "bass", "", "drums", "marker"]


static func note_name(midi: float) -> String:
	var note := roundi(midi)
	return "%s%d" % [NOTE_NAMES[posmod(note, 12)], floori(note / 12.0) - 1]


static func frame_to_cycle(tempo_map: Array, sample_rate: int, frame: int) -> float:
	if tempo_map.is_empty() or sample_rate <= 0:
		return 0.0
	var segment: Dictionary = tempo_map[0]
	for next: Dictionary in tempo_map:
		if int(next["start_frame"]) > frame:
			break
		segment = next
	return float(segment["start_cycle"]) + float(frame - int(segment["start_frame"])) / float(sample_rate) * float(segment["cps"])


static func cycle_to_frame(tempo_map: Array, sample_rate: int, cycle: float) -> int:
	if tempo_map.is_empty() or sample_rate <= 0:
		return 0
	var segment: Dictionary = tempo_map[0]
	for next: Dictionary in tempo_map:
		if float(next["start_cycle"]) > cycle:
			break
		segment = next
	return int(segment["start_frame"]) + roundi((cycle - float(segment["start_cycle"])) / float(segment["cps"]) * float(sample_rate))


## "3.2": bar and beat, both from 1.
static func position_text(cycle: float, beats: int) -> String:
	var per_bar := maxi(beats, 1)
	var beat := floori(cycle * per_bar + 1e-4)
	@warning_ignore("integer_division")
	return "%d.%d" % [beat / per_bar + 1, beat % per_bar + 1]


## `result` is a successful CueRenderer.render result. `instruments` is
## {name: {role: String, silent: bool}} of every instrument the cue plays.
## Returns {lanes, sections, requests, switches, stingers, layers, duration, length, beats}.
static func build(result: Dictionary, instruments: Dictionary) -> Dictionary:
	var tempo_map: Array = result.get("tempo_map", [])
	var sample_rate := int(result.get("sample_rate", 0))
	var duration := float(result.get("duration_cycles", 0.0))
	var length := duration

	# Where in the text each note comes from, by frame, track and pitch.
	var sources: Dictionary = {}
	for found: Dictionary in result.get("sources", []):
		sources[[int(found["frame"]), String(found["track"]), float(found["pitch"])]] = found["from"]

	var lanes: Dictionary = {}
	for name: String in instruments:
		lanes[name] = _lane(name, instruments[name])
	for event: Dictionary in result.get("events", []):
		var type := String(event["type"])
		if type != "note" and type != "muted_note":
			continue
		var track := String(event["track"])
		var group := track.get_slice("/", 0)
		var name := track.get_slice("/", 1)
		if not lanes.has(name):
			lanes[name] = _lane(name, {})
		var note := {
			"start": frame_to_cycle(tempo_map, sample_rate, int(event["on_frame"])),
			"end": frame_to_cycle(tempo_map, sample_rate, int(event["off_frame"])),
			"pitch": float(event["note"]),
			"velocity": float(event["velocity"]),
			"group": group,
			"muted": type == "muted_note",
		}
		var source: Variant = sources.get([int(event["on_frame"]), track, float(event["note"])])
		if source != null:
			note["from"] = source
		length = maxf(length, float(note["end"]))
		(lanes[name]["notes"] as Array).append(note)

	_cut_where_silent(lanes, result.get("events", []), tempo_map, sample_rate)

	var ordered: Array = lanes.values()
	for lane: Dictionary in ordered:
		_finish_lane(lane)
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ra := _role_rank(a["role"], a["silent"])
		var rb := _role_rank(b["role"], b["silent"])
		return ra < rb if ra != rb else String(a["name"]) < String(b["name"]))

	var sections: Array = []
	for section: Dictionary in result.get("sections", []):
		sections.append({
			"state": String(section["state"]),
			"part": String(section.get("part", "body")),
			"start": float(section["start_cycle"]),
			"end": float(section["end_cycle"]),
		})

	var requests: Array = []
	var switches: Array = []
	var stingers: Array = []
	var layers: Array = []
	for entry: Dictionary in result.get("log", []):
		var cycle := float(entry.get("cycle", 0.0))
		match String(entry.get("type", "")):
			"request":
				# A cancelled request has nothing left to happen.
				if not bool(entry.get("cancelled", false)):
					requests.append({"at": cycle, "due": float(entry["t_sw"]), "to": String(entry["to"]),
							"by_rule": entry.has("when_line")})
			"switch":
				switches.append({"at": cycle, "from": String(entry["from"]), "to": String(entry["to"]),
						"fade": float(entry.get("fade", 0.0))})
			"stinger":
				stingers.append({"at": cycle, "name": String(entry["name"]), "asked": float(entry.get("requested", cycle))})
			"layer":
				layers.append({"at": cycle, "state": String(entry["state"]), "name": String(entry["name"]),
						"on": bool(entry["on"])})

	return {
		"lanes": ordered,
		"sections": sections,
		"requests": requests,
		"switches": switches,
		"stingers": stingers,
		"layers": layers,
		"duration": duration,
		"length": length,
		"beats": int(result.get("beats", 4)),
	}


## The notes of `lane` that may touch [from, to), as [first, end) indices. The notes are sorted by start.
static func visible_range(lane: Dictionary, from: float, to: float) -> Vector2i:
	var starts: PackedFloat64Array = lane["starts"]
	return Vector2i(starts.bsearch(from - float(lane["longest"])), starts.bsearch(to))


## The first visit of each state in turn, spread evenly over `bars`. Markers as the panel keeps them.
static func default_markers(states: Array, bars: int) -> Array[Dictionary]:
	var markers: Array[Dictionary] = []
	var used: Dictionary = {}
	for i: int in range(1, states.size()):
		var at := float(roundi(float(bars) * i / states.size()))
		if at <= 0.0 or at >= bars or used.has(at):
			continue
		used[at] = true
		markers.append({"at": at, "kind": "set_state", "name": String(states[i]), "value": 0.0})
	return markers


## Why the marker cannot be part of a scenario of `compiled` and `bars`, or "".
static func marker_problem(marker: Dictionary, compiled: Dictionary, bars: float) -> String:
	var kind := String(marker["kind"])
	var tables := {"set_state": "states", "stinger": "stingers", "set_param": "params"}
	if not (compiled.get(tables[kind], {}) as Dictionary).has(marker["name"]):
		return "the cue has no %s '%s'" % [{"set_state": "state", "stinger": "stinger", "set_param": "param"}[kind], marker["name"]]
	if float(marker["at"]) < 0.0 or float(marker["at"]) >= bars:
		return "after the end of the preview"
	return ""


## The scenario JSON of tools/cue_render.gd. Markers that do not fit the cue are left out.
static func scenario(markers: Array, compiled: Dictionary, bars: int) -> Dictionary:
	var events: Array = []
	for marker: Dictionary in markers:
		if marker_problem(marker, compiled, float(bars)) != "":
			continue
		var event := {"at": float(marker["at"]), String(marker["kind"]): String(marker["name"])}
		if marker["kind"] == "set_param":
			event["value"] = float(marker["value"])
		events.append(event)
	return {"duration_cycles": float(bars), "events": events}


## The markers of a scenario's events.
static func markers_of(from: Dictionary) -> Array[Dictionary]:
	var markers: Array[Dictionary] = []
	for event: Dictionary in from.get("events", []):
		for kind: String in KINDS:
			if event.has(kind):
				markers.append({"at": float(event["at"]), "kind": kind, "name": String(event[kind]),
						"value": float(event.get("value", 0.0))})
	return markers


static func marker_label(marker: Dictionary) -> String:
	match String(marker["kind"]):
		"set_state":
			return "> " + String(marker["name"])
		"stinger":
			return "! " + String(marker["name"])
	return "%s = %s" % [marker["name"], String.num(float(marker["value"]), 2)]


# Ends a note where its state's gain has reached 0 and nothing raises it again while the note is
# held: a state that comes back, also in the middle of its fade, makes held notes heard again.
# Layers have gains of their own and are left as written.
static func _cut_where_silent(lanes: Dictionary, events: Array, tempo_map: Array, sample_rate: int) -> void:
	var ramps: Dictionary = {}   # group -> [[frame, order, gain, ramp_frames]]
	for i: int in events.size():
		var event: Dictionary = events[i]
		if event["type"] == "gain_ramp":
			(ramps.get_or_add(event["group"], []) as Array).append(
					[int(event["frame"]), i, float(event["gain"]), int(event["ramp_frames"])])
	for group: String in ramps:
		(ramps[group] as Array).sort()   # as they are applied: by frame, then as they were sent
	for lane: Dictionary in lanes.values():
		for note: Dictionary in lane["notes"]:
			var of_group: Array = ramps.get(note["group"], [])
			var off := cycle_to_frame(tempo_map, sample_rate, note["end"])
			var silent_from := -1
			for i: int in range(of_group.size() - 1, -1, -1):
				if of_group[i][0] >= off:
					continue
				if of_group[i][2] > 0.0:
					break
				silent_from = of_group[i][0] + of_group[i][3]
			if silent_from >= 0 and silent_from < off:
				var at := frame_to_cycle(tempo_map, sample_rate, silent_from)
				if at > float(note["start"]):
					note["end"] = at


static func _lane(name: String, info: Dictionary) -> Dictionary:
	return {"name": name, "role": String(info.get("role", "")), "silent": bool(info.get("silent", false)),
			"notes": [] as Array, "starts": PackedFloat64Array(), "longest": 0.0, "lo": 60.0, "hi": 60.0,
			"pitched": false}


static func _finish_lane(lane: Dictionary) -> void:
	var notes: Array = lane["notes"]
	notes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["start"] < b["start"])
	var starts := PackedFloat64Array()
	starts.resize(notes.size())
	var longest := 0.0
	var lo := INF
	var hi := -INF
	for i: int in notes.size():
		var note: Dictionary = notes[i]
		starts[i] = note["start"]
		longest = maxf(longest, float(note["end"]) - float(note["start"]))
		lo = minf(lo, float(note["pitch"]))
		hi = maxf(hi, float(note["pitch"]))
	lane["starts"] = starts
	lane["longest"] = longest
	if not notes.is_empty():
		lane["lo"] = lo
		lane["hi"] = hi
	# A drum, or anything that only ever plays one pitch, needs no height.
	lane["pitched"] = lane["role"] != "drums" and hi > lo


static func _role_rank(role: String, silent: bool) -> int:
	if silent:
		return ROLE_ORDER.size()
	var at := ROLE_ORDER.find(role)
	return at if at >= 0 else ROLE_ORDER.find("")
