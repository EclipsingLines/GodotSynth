extends RefCounted
## Fingerprints of the sounds that ship with the project: which sounds there are, how each is
## rendered and measured, and what counts as a change. Shared by tests/test_sound_fingerprints.gd
## and tools/sound_fingerprints.gd.

const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")
const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")

const FILE := "res://../tests/fixtures/sound_fingerprints.json"
const PRESETS := "res://addons/godot_synth/presets"
const RECIPES := "res://addons/godot_synth/sfx/recipes"
const CUE := "res://addons/godot_synth/cue/demo/forest_demo.cue"
## Bars rendered of each state of the demo cue. The states after the first include the bar that
## leads into them.
const CUE_BARS := {"explore": 2, "tense": 3, "combat": 3}
## Effects that are meant for the master chain. All others sit on the voice.
const MASTER_EFFECTS: Array[String] = ["Chorus", "PingPongDelay", "Reverb"]

const SR := 44100
const BLOCK := 4096
const BANDS: Array[String] = ["62 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz"]
const SLICES := 8
const FFT := 4096
## Longer, so that two low notes a semitone apart are told apart.
const PITCH_FFT := 16384
## The strongest partials stored, and how many of them a comparison asks to find again. Looking for
## these among all that are stored keeps two nearly equal ones from swapping places into an alarm.
const PARTIALS := 8
const LEADING := 5
## A peak this far under the strongest one is not stored.
const PARTIAL_RANGE_DB := 30.0
## Steps in a bar, for the times of the cue's notes. Divides by 3, 5 and 64.
const TICKS := 960
## A sound has ended when its level stays this far below its peak.
const END_DB := -60.0
## Levels are not stored below this.
const FLOOR_DB := -80.0

# The limits. A change within them is not reported. A run on one build gives the same numbers
# every time, so they only have to leave room for a rounding difference and for harmless changes
# of timing inside the engine, and stay under what a listener notices.
## Loudness and peak: 1 dB is about the smallest step in level that is heard.
const LOUDNESS_DB := 1.0
const PEAK_DB := 1.0
## Time slices and bands each cover a part of the sound, which moves more than the whole.
const PART_DB := 1.5
## A slice or band this far under the loudest one is hardly heard, and its number is unsteady.
const RANGE_DB := 30.0
## The end of a long quiet tail crosses the threshold at an uncertain moment.
const LENGTH_SEC := 0.05
const LENGTH_PART := 0.08
## Side against middle. Below -40 dB a sound counts as mono.
const WIDTH_DB := 2.0
const NARROW_DB := -40.0
## Left against right, in each time slice of a stereo sound.
const BALANCE_DB := 1.5
## A sixth of a semitone.
const PITCH_PART := 0.01
## For a sound with noise that cannot be seeded ("noisy" in the file), every limit is this many
## times wider, and peak and pitch are not compared. Such noise comes from one sequence that the
## whole program shares, so it depends on what was rendered before. Today these are the demo cue's
## states with drums: a cue sends no seed with its notes. What the cue plays is compared exactly.
const NOISY_FACTOR := 2.0


## name -> what to render, sorted by name.
static func sounds() -> Dictionary:
	var out := {}
	for folder: String in DirAccess.get_directories_at(PRESETS):
		for file: String in DirAccess.get_files_at(PRESETS.path_join(folder)):
			if file.ends_with(".tres"):
				out["preset/%s/%s" % [folder, file.get_basename()]] = {"kind": "preset",
						"path": PRESETS.path_join(folder).path_join(file)}
	for file: String in DirAccess.get_files_at(RECIPES):
		if file.ends_with(".tres"):
			out["sfx/" + file.get_basename()] = {"kind": "sfx", "path": RECIPES.path_join(file)}
	var catalog = CatalogScript.load_default()
	for instrument: String in catalog.instrument_names():
		if not catalog.is_silent(instrument):
			out["catalog/" + instrument] = {"kind": "catalog", "instrument": instrument}
	for type: String in ClassDB.get_inheriters_from_class("SynthAudioEffect"):
		if ClassDB.can_instantiate(type):
			out["effect/" + type] = {"kind": "effect", "type": type}
	for state: String in CUE_BARS:
		out["cue/forest_demo/" + state] = {"kind": "cue", "state": state}
	var sorted := {}
	var names := out.keys()
	names.sort()
	for name: String in names:
		sorted[name] = out[name]
	return sorted


## The stereo frames of one sound. Empty if it cannot be rendered. For a cue, [param info] gets
## what it plays, "tempo" and "events", which belong in its fingerprint.
static func render(sound: Dictionary, info: Dictionary = {}) -> PackedVector2Array:
	match String(sound.kind):
		"preset":
			var config := load(sound.path) as SynthConfiguration
			return render_note(config, int(config.get_meta("synth_note", 60)))
		"catalog":
			var catalog = CatalogScript.load_default()
			return render_note(catalog.create_configuration(sound.instrument), catalog.default_note(sound.instrument))
		"effect":
			# The whole time is rendered: a reverse delay is silent for a second before its echo.
			return render_note(effect_sound(sound.type), 48, 0.5, 3.0, 3.0)
		"sfx":
			var recipe := load(sound.path) as SynthSfxRecipe
			return SynthSfxRecipe.render_shot(recipe.roll(1, 0.0), SR, 4.0)
		"cue":
			# "source" is for a test that changes the cue.
			var source: String = sound.source if sound.has("source") else FileAccess.get_file_as_string(CUE)
			return _render_cue(source, sound.state, info)
	return PackedVector2Array()


## One note, held for `hold` seconds, until it has died away or `limit` seconds have passed.
static func render_note(config: SynthConfiguration, note: int, hold: float = 1.0, limit: float = 4.5,
		silence: float = 0.5) -> PackedVector2Array:
	var mixer := SynthOfflineMixer.new()
	var out := PackedVector2Array()
	if not mixer.init(SR):
		return out
	var track := mixer.add_track(config, 4)
	if track < 0:
		return out
	var off := int(hold * SR)
	mixer.schedule_note(track, note, 1.0, 0, off, {"seed": 1})
	var peak := 0.0
	var quiet := 0
	while out.size() < int(limit * SR):
		var block := mixer.render(BLOCK)
		out.append_array(block)
		var loudest := 0.0
		for frame: Vector2 in block:
			loudest = maxf(loudest, maxf(absf(frame.x), absf(frame.y)))
		peak = maxf(peak, loudest)
		quiet = 0 if loudest > peak * db_to_linear(END_DB) else quiet + block.size()
		# By default half a second: longer than the gap between two echoes of the shipped sounds.
		if out.size() > off and quiet >= int(silence * SR):
			break
	return out


## The fixed sound the effects are heard on.
static func effect_sound(type: String) -> VASynthConfiguration:
	var config := VASynthConfiguration.new()
	config.bottom_waveform = 3
	config.middle_waveform = 6
	config.top_waveform = 3
	var envelope := ADSR.new()
	envelope.attack = 0.005
	envelope.decay = 0.2
	envelope.sustain_level = 0.5
	envelope.release = 0.1
	var amplitude := ModulatedParameter.new()
	amplitude.mod_max = 1.0
	amplitude.source = envelope
	amplitude.mod_amount = 0.5
	config.amplitude_modulation = amplitude
	config.headroom_db = 6.0
	var chain := EffectChain.new()
	chain.add_effect(ClassDB.instantiate(type))
	if MASTER_EFFECTS.has(type):
		config.master_effect_chain = chain
	else:
		config.effect_chain = chain
	return config


static func _render_cue(source: String, state: String, info: Dictionary) -> PackedVector2Array:
	var scenario: Dictionary = RendererScript.default_scenario()
	scenario.sample_rate = SR
	scenario.duration_cycles = CUE_BARS[state]
	scenario.tail_sec = 1.0
	if state != "explore":
		scenario.events = [{"at": 0.0, "set_state": state}]
	var result: Dictionary = RendererScript.render(source, scenario, CatalogScript.load_default())
	if not result.ok:
		return PackedVector2Array()
	info.tempo = snappedf(result.cps * result.beats * 60.0, 0.01)
	info.events = _played(result.events, result.cps / SR * TICKS)
	return result.frames


# Track -> "count hash" of its notes: when, which note, how hard, how long and with what settings.
# All is rounded, so that the same music gives the same text on every platform.
static func _played(events: Array, ticks_per_frame: float) -> Dictionary:
	var tracks := {}
	for event: Dictionary in events:
		if event.type != "note" and event.type != "muted_note":
			continue
		var track: String = event.track + (" (layer off)" if event.type == "muted_note" else "")
		var line := "%d %d %d %d" % [roundi(event.on_frame * ticks_per_frame), roundi(event.note * 100.0),
				roundi(event.velocity * 128.0), roundi((event.off_frame - event.on_frame) * ticks_per_frame)]
		var keys: Array = event.controls.keys()
		keys.sort()
		for key: Variant in keys:
			var value: Variant = event.controls[key]
			line += " %s=%s" % [key, "%.3f" % value if value is float else str(value)]
		if not tracks.has(track):
			tracks[track] = PackedStringArray()
		tracks[track].append(line)
	var out := {}
	var names := tracks.keys()
	names.sort()
	for track: String in names:
		var lines: PackedStringArray = tracks[track]
		lines.sort()
		out[track] = "%d %s" % [lines.size(), "\n".join(lines).sha1_text().left(8)]
	return out


static func _db(power: float) -> float:
	return maxf(10.0 * log(maxf(power, 1.0e-20)) / log(10.0), FLOOR_DB)


## The fingerprint of rendered frames: {length (s), peak, loudness (dB, K-weighted and ungated),
## width (side against middle, dB), partials (Hz of the strongest peaks of the spectrum, strongest
## first), slices (8 parts of the length, dB against the whole), bands (octaves, dB against the
## whole), balance (left against right in each slice, dB; empty for a mono sound)}.
static func measure(frames: PackedVector2Array) -> Dictionary:
	var window := SR / 100
	var windows := PackedFloat64Array()
	windows.resize(ceili(frames.size() / float(window)))
	var peak := 0.0
	var side := 0.0
	var mid := 0.0
	for w in windows.size():
		var sum := 0.0
		for i in range(w * window, mini((w + 1) * window, frames.size())):
			var frame := frames[i]
			peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
			sum += frame.x * frame.x + frame.y * frame.y
			var m := frame.x + frame.y
			var s := frame.x - frame.y
			mid += m * m
			side += s * s
		windows[w] = sum
	var threshold := pow(peak * db_to_linear(END_DB), 2.0) * window
	var last := windows.size()
	while last > 0 and windows[last - 1] <= threshold:
		last -= 1
	var length := mini(last * window, frames.size())

	var total := 0.0
	for w in last:
		total += windows[w]
	var mean := total / maxi(length, 1)
	var width := _db(side / maxf(mid, 1.0e-20))
	var slices: Array[float] = []
	var balance: Array[float] = []
	for k in SLICES:
		var from := k * length / SLICES
		var to := (k + 1) * length / SLICES
		var sum_left := 0.0
		var sum_right := 0.0
		for i in range(from, to):
			var frame := frames[i]
			sum_left += frame.x * frame.x
			sum_right += frame.y * frame.y
		slices.append(_db((sum_left + sum_right) / maxi(to - from, 1) / maxf(mean, 1.0e-20)))
		if width > NARROW_DB:
			balance.append(_db(sum_left / maxi(to - from, 1)) - _db(sum_right / maxi(to - from, 1)))

	# Half a window of silence at both ends, so that the start of a hit counts too.
	var left := PackedFloat32Array()
	var right := PackedFloat32Array()
	left.resize(length + FFT)
	right.resize(length + FFT)
	for i in length:
		var frame := frames[i]
		left[i + FFT / 2] = frame.x
		right[i + FFT / 2] = frame.y
	var spectrum_left := SynthAnalyzer.get_spectrum(left, FFT)
	var spectrum_right := SynthAnalyzer.get_spectrum(right, FFT)
	var weighting := Analysis.k_weighting_coefficients(SR)
	var power := PackedFloat64Array()
	power.resize(spectrum_left.size())
	var bands := PackedFloat64Array()
	bands.resize(BANDS.size())
	var plain := 0.0
	var weighted := 0.0
	for bin in range(1, power.size()):
		power[bin] = pow(10.0, spectrum_left[bin] / 10.0) + pow(10.0, spectrum_right[bin] / 10.0)
		var hz := bin * float(SR) / FFT
		# The first and the last band take what lies below and above them.
		bands[clampi(roundi(log(hz / 62.5) / log(2.0)), 0, BANDS.size() - 1)] += power[bin]
		plain += power[bin]
		weighted += power[bin] * _gain(weighting.pre, hz) * _gain(weighting.rlb, hz)
	var levels: Array[float] = []
	for band in bands:
		levels.append(_db(band / maxf(plain, 1.0e-20)))

	return {
		"length": length / float(SR),
		"peak": _db(peak * peak),
		"loudness": maxf(-0.691 + _db(mean) + _db(weighted / maxf(plain, 1.0e-20)), FLOOR_DB),
		"width": width,
		"partials": _partials(frames, length),
		"slices": slices,
		"bands": levels,
		"balance": balance,
	}


# The strongest peaks of the spectrum of the whole sound, in Hz, strongest first.
static func _partials(frames: PackedVector2Array, length: int) -> Array[float]:
	var left := PackedFloat32Array()
	var right := PackedFloat32Array()
	left.resize(length + PITCH_FFT)
	right.resize(length + PITCH_FFT)
	for i in length:
		var frame := frames[i]
		left[i + PITCH_FFT / 2] = frame.x
		right[i + PITCH_FFT / 2] = frame.y
	var spectrum_left := SynthAnalyzer.get_spectrum(left, PITCH_FFT)
	var spectrum_right := SynthAnalyzer.get_spectrum(right, PITCH_FFT)
	var power := PackedFloat64Array()
	power.resize(spectrum_left.size())
	# Below 30 Hz it is a thump or an offset, not a pitch.
	var first := ceili(30.0 * PITCH_FFT / SR)
	var top := 0.0
	for bin in range(first - 2, power.size()):
		power[bin] = pow(10.0, spectrum_left[bin] / 10.0) + pow(10.0, spectrum_right[bin] / 10.0)
		if bin >= first:
			top = maxf(top, power[bin])
	var floor_power := maxf(top * pow(10.0, -PARTIAL_RANGE_DB / 10.0), 1.0e-12)
	var peaks: Array[Vector2] = []
	for bin in range(first, power.size() - 2):
		var here := power[bin]
		if here > floor_power and here >= power[bin - 1] and here >= power[bin - 2] \
				and here > power[bin + 1] and here >= power[bin + 2]:
			var a := log(maxf(power[bin - 1], 1.0e-20))
			var b := log(here)
			var c := log(maxf(power[bin + 1], 1.0e-20))
			var offset := 0.5 * (a - c) / (a - 2.0 * b + c) if a - 2.0 * b + c < 0.0 else 0.0
			peaks.append(Vector2((bin + offset) * SR / PITCH_FFT, here))
	peaks.sort_custom(func(x: Vector2, y: Vector2) -> bool: return x.y > y.y)
	var out: Array[float] = []
	for peak: Vector2 in peaks.slice(0, PARTIALS):
		out.append(peak.x)
	return out


# The power gain of a biquad at a frequency.
static func _gain(filter: Dictionary, hz: float) -> float:
	var w := TAU * hz / SR
	var b: PackedFloat64Array = filter.b
	var a: PackedFloat64Array = filter.a
	var top := Vector2(b[0] + b[1] * cos(w) + b[2] * cos(2.0 * w), b[1] * sin(w) + b[2] * sin(2.0 * w))
	var bottom := Vector2(a[0] + a[1] * cos(w) + a[2] * cos(2.0 * w), a[1] * sin(w) + a[2] * sin(2.0 * w))
	return top.length_squared() / bottom.length_squared()


## What differs, in words, or nothing.
static func compare(before: Dictionary, after: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var noisy: bool = before.get("noisy", false)
	var factor := NOISY_FACTOR if noisy else 1.0
	var loudness: float = after.loudness - before.loudness
	if absf(loudness) > LOUDNESS_DB * factor:
		out.append("%.1f dB %s" % [absf(loudness), "louder" if loudness > 0.0 else "softer"])
	var peak: float = after.peak - before.peak
	if not noisy and absf(peak) > PEAK_DB:
		out.append("peak %+.1f dB" % peak)
	var length: float = after.length - before.length
	if absf(length) > maxf(LENGTH_SEC, LENGTH_PART * before.length) * factor:
		out.append("%.2f s %s" % [absf(length), "longer" if length > 0.0 else "shorter"])
	for list: String in ["bands", "slices"]:
		var old: Array = before[list]
		var new: Array = after[list]
		var floor_db: float = old.max() - RANGE_DB
		for i in old.size():
			var change: float = new[i] - old[i]
			if maxf(old[i], new[i]) > floor_db and absf(change) > PART_DB * factor:
				var what: String = "band " + BANDS[i] if list == "bands" else "part %d of %d in time" % [i + 1, SLICES]
				out.append("%s %+.1f dB" % [what, change])
	if maxf(before.width, after.width) > NARROW_DB \
			and absf(maxf(after.width, NARROW_DB) - maxf(before.width, NARROW_DB)) > WIDTH_DB * factor:
		out.append("stereo %s (side %.1f to %.1f dB)" % ["wider" if after.width > before.width else "narrower", before.width, after.width])
	var old_balance: Array = before.get("balance", [])
	var new_balance: Array = after.get("balance", [])
	for i in mini(old_balance.size(), new_balance.size()):
		if before.slices[i] > before.slices.max() - RANGE_DB and absf(new_balance[i] - old_balance[i]) > BALANCE_DB * factor:
			out.append("left against right %+.1f to %+.1f dB in part %d of %d" % [old_balance[i], new_balance[i], i + 1, SLICES])
			break
	if not noisy:
		var said := _compare_partials(before.get("partials", []), after.get("partials", []))
		if not said.is_empty():
			out.append(said)
	if before.has("tempo") and absf(after.get("tempo", 0.0) - before.tempo) > 0.005:
		out.append("tempo %s, was %s" % [after.get("tempo"), before.tempo])
	var old_events: Dictionary = before.get("events", {})
	var new_events: Dictionary = after.get("events", {})
	for track: String in old_events:
		if not new_events.has(track):
			out.append("%s no longer plays (%s notes before)" % [track, old_events[track].get_slice(" ", 0)])
		elif new_events[track] != old_events[track]:
			var count: String = new_events[track].get_slice(" ", 0)
			var old_count: String = old_events[track].get_slice(" ", 0)
			out.append("%s plays other notes (%s)" % [track,
					"still " + count if count == old_count else count + ", was " + old_count])
	for track: String in new_events:
		if not old_events.has(track):
			out.append("%s now plays (%s notes)" % [track, new_events[track].get_slice(" ", 0)])
	return out


# The pitch has changed when the strongest partial of one side is not on the other, or most of the
# leading ones are not. That also covers partials that appear or vanish.
static func _compare_partials(old: Array, new: Array) -> String:
	var found := func(hz: float, among: Array) -> bool:
		return among.any(func(other: float) -> bool: return absf(other / hz - 1.0) <= PITCH_PART)
	if old.is_empty() and new.is_empty():
		return ""
	if not old.is_empty() and not new.is_empty() and found.call(old[0], new) and found.call(new[0], old):
		var lead := old.slice(0, LEADING)
		var lost := lead.filter(func(hz: float) -> bool: return not found.call(hz, new)).size()
		if lost * 2 <= lead.size():
			return ""
	return "other pitch: strongest partials %s Hz, were %s Hz" % [_list(new.slice(0, 3)), _list(old.slice(0, 3))]


## The committed fingerprints, name -> fingerprint. Empty if there is no file.
static func read() -> Dictionary:
	if not FileAccess.file_exists(FILE):
		return {}
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(FILE))
	return data if data is Dictionary else {}


## What the file holds for these fingerprints, new ones and ones it was read from alike: one line
## per sound, sorted, so that a diff shows which sounds changed.
static func text(prints: Dictionary) -> String:
	var names := prints.keys()
	names.sort()
	var lines := PackedStringArray()
	for name: String in names:
		var p: Dictionary = prints[name]
		var line := "\"%s\": {\"length\": %.2f, \"peak\": %.1f, \"loudness\": %.1f, \"width\": %.1f, \"partials\": [%s], \"slices\": [%s], \"bands\": [%s]" % [
				name, p.length, p.peak, p.loudness, p.width, _list(p.partials), _list(p.slices), _list(p.bands)]
		var balance: Array = p.get("balance", []) # Left out of the file for a mono sound
		if not balance.is_empty():
			line += ", \"balance\": [%s]" % _list(balance)
		if p.has("events"):
			line += ", \"tempo\": %.2f, \"events\": %s" % [p.tempo, JSON.stringify(p.events)]
		if p.get("noisy", false):
			line += ", \"noisy\": true"
		lines.append(line + "}")
	return "{\n" + ",\n".join(lines) + "\n}\n"


static func write(prints: Dictionary) -> bool:
	var file := FileAccess.open(FILE, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(text(prints))
	return true


static func _list(values: Array) -> String:
	return ", ".join(PackedStringArray(values.map(func(v: float) -> String: return "%.1f" % v)))


## As [method measure], rounded as the file stores it, so that both sides of a comparison are.
static func rounded(print_of: Dictionary) -> Dictionary:
	var out := print_of.duplicate()
	out.length = snappedf(out.length, 0.01)
	for key: String in ["peak", "loudness", "width"]:
		out[key] = snappedf(out[key], 0.1)
	for key: String in ["partials", "slices", "bands", "balance"]:
		out[key] = out[key].map(func(v: float) -> float: return snappedf(v, 0.1))
	return out
